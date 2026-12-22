-- Circuit network, combinator, train-stop, and cargo-wagon filter support for
-- Factorio 2.0/2.1:
--   * connect_wire  — connect/disconnect red, green, or copper wires (single or batch)
--   * read_circuit  — inspect wire connections, live red/green signals, and control behavior
--   * apply_combinator / apply_circuit / apply_train_stop / apply_wagon_filters
--     (invoked from configure_entity)
local companion = require("scripts.companion")

local M = {}

local SEARCH_RADIUS = 1.5
local MAX_WIRE_BATCH = 64
local MAX_READ_BATCH = 16

local function round1(v)
  return math.floor(v * 10 + 0.5) / 10
end

local function surface_and_force()
  local c = companion.get()
  if c then return c.surface, c.force end
  local player = game.connected_players[1]
  if not player then
    error("no companion and no connected players — call spawn_companion first")
  end
  return player.surface, player.force
end

local function locate_entity(spec, surface, force)
  if type(spec) ~= "table" then
    error("entity reference must be {x, y} or {unit_number}")
  end
  if spec.unit_number ~= nil then
    local n = tonumber(spec.unit_number)
    local e = n and game.get_entity_by_unit_number(n)
    if not (e and e.valid) then
      error("no entity with unit_number " .. tostring(spec.unit_number))
    end
    if e.force ~= force then
      error("entity " .. e.name .. " does not belong to your force")
    end
    return e
  end
  local x, y = tonumber(spec.x), tonumber(spec.y)
  if x == nil or y == nil then
    error("entity reference needs x and y (or unit_number)")
  end
  local target = { x = x, y = y }
  local best, best_d = nil, math.huge
  for _, e in ipairs(surface.find_entities_filtered({
    position = target,
    radius = SEARCH_RADIUS,
    force = force,
  })) do
    if e.valid and e.type ~= "character" then
      local dx, dy = e.position.x - x, e.position.y - y
      local d = dx * dx + dy * dy
      if d < best_d then best, best_d = e, d end
    end
  end
  if not best then
    error(string.format("no building of your force within %.1f tiles of (%.1f, %.1f)",
      SEARCH_RADIUS, x, y))
  end
  return best
end

-- -------------------------------------------------------------- signal helpers

local VALID_SIGNAL_TYPES = {
  item = true,
  fluid = true,
  virtual = true,
  entity = true,
  recipe = true,
  ["space-location"] = true,
  ["asteroid-chunk"] = true,
  quality = true,
}

-- Accepts either a signal name string ("iron-plate", "heavy-oil", "signal-A")
-- or a table {type?, name, quality?}. Auto-resolves type from prototypes when omitted.
function M.parse_signal(sig)
  if sig == nil then return nil end
  local stype, name, quality
  if type(sig) == "string" then
    name = sig
  elseif type(sig) == "table" then
    name = sig.name
    stype = sig.type
    quality = sig.quality
  else
    error("signal must be a string name or {type?, name, quality?}")
  end
  if type(name) ~= "string" or name == "" then
    error("signal name must be a non-empty string")
  end
  if stype ~= nil then
    if not VALID_SIGNAL_TYPES[stype] then
      error("unknown signal type '" .. tostring(stype) .. "'")
    end
  else
    if prototypes.virtual_signal and prototypes.virtual_signal[name] then
      stype = "virtual"
    elseif prototypes.item and prototypes.item[name] then
      stype = "item"
    elseif prototypes.fluid and prototypes.fluid[name] then
      stype = "fluid"
    else
      error("unknown signal '" .. name .. "' — check exact item, fluid, or virtual signal name (e.g. 'iron-plate', 'heavy-oil', 'signal-A')")
    end
  end
  if stype == "virtual" and prototypes.virtual_signal and not prototypes.virtual_signal[name] then
    error("unknown virtual signal '" .. name .. "'")
  elseif stype == "item" and prototypes.item and not prototypes.item[name] then
    error("unknown item signal '" .. name .. "'")
  elseif stype == "fluid" and prototypes.fluid and not prototypes.fluid[name] then
    error("unknown fluid signal '" .. name .. "'")
  end
  local out = { type = stype, name = name }
  if type(quality) == "string" and quality ~= "" then
    out.quality = quality
  end
  return out
end

local COMPARATOR_MAP = {
  ["<"] = "<",
  [">"] = ">",
  ["="] = "=",
  ["=="] = "=",
  [">="] = "≥",
  ["≥"] = "≥",
  ["<="] = "≤",
  ["≤"] = "≤",
  ["!="] = "≠",
  ["~="] = "≠",
  ["≠"] = "≠",
}

function M.parse_condition(cond)
  if type(cond) ~= "table" then
    error("condition must be an object {first_signal, comparator, constant? | second_signal?}")
  end
  local cmp = COMPARATOR_MAP[tostring(cond.comparator or "=")]
  if not cmp then
    error("comparator must be one of <, >, =, >=, <=, != (got '" .. tostring(cond.comparator) .. "')")
  end
  local out = {
    comparator = cmp,
    first_signal = M.parse_signal(cond.first_signal),
  }
  if cond.second_signal ~= nil then
    out.second_signal = M.parse_signal(cond.second_signal)
  else
    out.constant = math.floor(tonumber(cond.constant) or 0)
  end
  return out
end

local function parse_wire_networks(wire)
  if wire == nil or wire == "both" then return { red = true, green = true } end
  if wire == "red" then return { red = true, green = false } end
  if wire == "green" then return { red = false, green = true } end
  error("wire filter must be 'red', 'green', or 'both'")
end

local function is_dual_combinator(e)
  return e.type == "arithmetic-combinator"
    or e.type == "decider-combinator"
    or e.type == "selector-combinator"
end

local function resolve_connector_id(e, wire, side)
  local id_map = defines.wire_connector_id
  if wire == "copper" then
    if e.type == "power-switch" then
      if side == "right" then return id_map.power_switch_right_copper end
      return id_map.power_switch_left_copper
    end
    return id_map.pole_copper
  end
  if wire ~= "red" and wire ~= "green" then
    error("wire must be 'red', 'green', or 'copper'")
  end
  if is_dual_combinator(e) then
    if side == "output" then
      return wire == "red" and id_map.combinator_output_red or id_map.combinator_output_green
    end
    return wire == "red" and id_map.combinator_input_red or id_map.combinator_input_green
  end
  return wire == "red" and id_map.circuit_red or id_map.circuit_green
end

-- ---------------------------------------------------------------- connect_wire

local function apply_one_wire(pair, surface, force)
  local wire = pair.wire
  if wire ~= "red" and wire ~= "green" and wire ~= "copper" then
    error("wire must be 'red', 'green', or 'copper'")
  end
  local action = pair.action or "connect"
  if action ~= "connect" and action ~= "disconnect" then
    error("action must be 'connect' or 'disconnect'")
  end
  local a = locate_entity(pair.from, surface, force)
  local b = locate_entity(pair.to, surface, force)
  if a == b then
    error("cannot wire an entity to itself")
  end
  local id_a = resolve_connector_id(a, wire, pair.from_side)
  local id_b = resolve_connector_id(b, wire, pair.to_side)
  local wc_a = a.get_wire_connector(id_a, true)
  local wc_b = b.get_wire_connector(id_b, true)
  if not (wc_a and wc_a.valid) then
    error(a.name .. " does not support " .. wire .. " wire connector")
  end
  if not (wc_b and wc_b.valid) then
    error(b.name .. " does not support " .. wire .. " wire connector")
  end

  local origin = (defines.wire_origin and defines.wire_origin.player) or 1
  local changed
  if action == "connect" then
    -- Respect normal Factorio wire reach (second arg = false: do not ignore reach).
    changed = wc_a.connect_to(wc_b, false, origin)
    if not changed then
      -- Check if already connected vs out of reach.
      local already = false
      for _, conn in ipairs(wc_a.connections or {}) do
        if conn.target == wc_b then already = true break end
      end
      if not already then
        local dx, dy = a.position.x - b.position.x, a.position.y - b.position.y
        error(string.format(
          "could not connect %s wire between %s (%.1f, %.1f) and %s (%.1f, %.1f) — distance %.1f tiles may exceed wire reach (use electric poles as relays)",
          wire, a.name, a.position.x, a.position.y, b.name, b.position.x, b.position.y, math.sqrt(dx * dx + dy * dy)))
      end
    end
  else
    changed = wc_a.disconnect_from(wc_b, origin)
  end

  return {
    action = action,
    wire = wire,
    changed = changed == true,
    from = { name = a.name, x = round1(a.position.x), y = round1(a.position.y), side = pair.from_side },
    to = { name = b.name, x = round1(b.position.x), y = round1(b.position.y), side = pair.to_side },
    network_id = wc_a.network_id,
  }
end

function M.connect_wire(params)
  local surface, force = surface_and_force()
  local list
  if type(params.connections) == "table" then
    if #params.connections == 0 then
      error("connections must be a non-empty array")
    end
    if #params.connections > MAX_WIRE_BATCH then
      error("at most " .. MAX_WIRE_BATCH .. " wire operations per call")
    end
    list = params.connections
  else
    list = { params }
  end

  local results = {}
  local errors = {}
  for i, pair in ipairs(list) do
    local ok, res = pcall(apply_one_wire, pair, surface, force)
    if ok then
      results[#results + 1] = res
    else
      errors[#errors + 1] = { index = i, error = tostring(res) }
      if #list == 1 then error(res) end
    end
  end
  return {
    ok_count = #results,
    failed_count = #errors,
    results = results,
    errors = #errors > 0 and errors or nil,
  }
end

-- ---------------------------------------------------------------- read_circuit

local function read_network_signals(e, conn_id)
  local out = {}
  pcall(function()
    local net = e.get_circuit_network(conn_id)
    if not net then return end
    for _, s in ipairs(net.signals or {}) do
      if s and s.signal and s.signal.name then
        out[#out + 1] = {
          type = s.signal.type or "item",
          name = s.signal.name,
          count = s.count or 0,
        }
      end
    end
    table.sort(out, function(a, b)
      if math.abs(a.count) ~= math.abs(b.count) then return math.abs(a.count) > math.abs(b.count) end
      return a.name < b.name
    end)
  end)
  return out
end

local function read_connectors(e)
  local id_map = defines.wire_connector_id or {}
  local defs
  if is_dual_combinator(e) then
    defs = {
      { label = "input_red", id = id_map.combinator_input_red },
      { label = "input_green", id = id_map.combinator_input_green },
      { label = "output_red", id = id_map.combinator_output_red },
      { label = "output_green", id = id_map.combinator_output_green },
    }
  elseif e.type == "power-switch" then
    defs = {
      { label = "red", id = id_map.circuit_red },
      { label = "green", id = id_map.circuit_green },
      { label = "left_copper", id = id_map.power_switch_left_copper },
      { label = "right_copper", id = id_map.power_switch_right_copper },
    }
  else
    defs = {
      { label = "red", id = id_map.circuit_red },
      { label = "green", id = id_map.circuit_green },
      { label = "copper", id = id_map.pole_copper },
    }
  end
  local out = {}
  for _, d in ipairs(defs) do
    if d.id then
      pcall(function()
        local wc = e.get_wire_connector(d.id, false)
        if wc and wc.valid and #(wc.connections or {}) > 0 then
          local neighbors = {}
          for _, conn in ipairs(wc.connections) do
            local tgt = conn.target and conn.target.owner
            if tgt and tgt.valid then
              neighbors[#neighbors + 1] = {
                name = tgt.name,
                x = round1(tgt.position.x),
                y = round1(tgt.position.y),
              }
            end
          end
          out[d.label] = { network_id = wc.network_id, neighbors = neighbors }
        end
      end)
    end
  end
  return out
end

local function format_cond(c)
  if type(c) ~= "table" then return nil end
  local a = c.first_signal and c.first_signal.name or "?"
  local b = c.second_signal and c.second_signal.name or tostring(c.constant or 0)
  return a .. " " .. tostring(c.comparator or "=") .. " " .. b
end

local function summarize_behavior(e)
  local cb = nil
  pcall(function() cb = e.get_control_behavior() end)
  if not cb then return nil end
  local s = {}
  pcall(function()
    if cb.circuit_enable_disable then
      s.circuit_enable = format_cond(cb.circuit_condition) or "enabled"
    end
  end)
  pcall(function()
    if cb.connect_to_logistic_network then
      s.logistic_enable = format_cond(cb.logistic_condition) or "enabled"
    end
  end)
  if e.type == "constant-combinator" then
    pcall(function()
      s.enabled = cb.enabled
      local sigs = {}
      local sec = cb.get_section(1)
      if sec and sec.valid then
        for _, f in ipairs(sec.filters or {}) do
          if f and f.value and f.value.name then
            sigs[#sigs + 1] = { name = f.value.name, type = f.value.type, count = f.min or 0 }
          end
        end
      end
      s.signals = sigs
    end)
  elseif e.type == "arithmetic-combinator" then
    pcall(function()
      local p = cb.parameters
      local lhs = p.first_signal and p.first_signal.name or tostring(p.first_constant or 0)
      local rhs = p.second_signal and p.second_signal.name or tostring(p.second_constant or 0)
      local out = p.output_signal and p.output_signal.name or "none"
      s.arithmetic = string.format("%s %s %s -> %s", lhs, tostring(p.operation), rhs, out)
    end)
  elseif e.type == "decider-combinator" then
    pcall(function()
      local p = cb.parameters
      local cs = {}
      for _, c in ipairs(p.conditions or {}) do
        cs[#cs + 1] = format_cond(c)
      end
      local os = {}
      for _, o in ipairs(p.outputs or {}) do
        local on = o.signal and o.signal.name or "?"
        os[#os + 1] = on .. (o.copy_count_from_input and "(input)" or ("=" .. tostring(o.constant or 1)))
      end
      s.decider = table.concat(cs, " & ") .. " -> " .. table.concat(os, ", ")
    end)
  elseif e.type == "selector-combinator" then
    pcall(function() s.selector = cb.parameters and cb.parameters.operation or "?" end)
  elseif e.type == "train-stop" then
    pcall(function()
      s.station = e.backer_name
      if e.trains_limit and e.trains_limit < 4294967295 then s.trains_limit = e.trains_limit end
      s.priority = e.train_stop_priority
      if cb.set_trains_limit then s.set_trains_limit = cb.trains_limit_signal and cb.trains_limit_signal.name or "signal-L" end
      if cb.read_trains_count then s.read_trains_count = cb.trains_count_signal and cb.trains_count_signal.name or "signal-C" end
      if cb.read_stopped_train then s.read_stopped_train = cb.stopped_train_signal and cb.stopped_train_signal.name or "signal-T" end
      if cb.read_from_train then s.read_from_train = true end
      if cb.send_to_train then s.send_to_train = true end
    end)
  elseif e.type == "roboport" then
    pcall(function()
      s.read_robot_stats = cb.read_robot_stats
      s.read_items_mode = cb.read_items_mode
    end)
  end
  return next(s) ~= nil and s or nil
end

local function read_one(spec, surface, force)
  local e = locate_entity(spec, surface, force)
  local id_map = defines.wire_connector_id or {}
  local red_id = is_dual_combinator(e) and id_map.combinator_input_red or id_map.circuit_red
  local green_id = is_dual_combinator(e) and id_map.combinator_input_green or id_map.circuit_green
  local out = {
    name = e.name,
    type = e.type,
    position = { x = round1(e.position.x), y = round1(e.position.y) },
    connections = read_connectors(e),
    signals = {
      red = read_network_signals(e, red_id),
      green = read_network_signals(e, green_id),
    },
  }
  if is_dual_combinator(e) then
    out.output_signals = {
      red = read_network_signals(e, id_map.combinator_output_red),
      green = read_network_signals(e, id_map.combinator_output_green),
    }
  end
  local beh = summarize_behavior(e)
  if beh then out.control_behavior = beh end
  return out
end

function M.read_circuit(params)
  local surface, force = surface_and_force()
  if type(params.targets) == "table" and #params.targets > 0 then
    if #params.targets > MAX_READ_BATCH then
      error("read_circuit supports at most " .. MAX_READ_BATCH .. " targets per call")
    end
    local entities = {}
    for _, t in ipairs(params.targets) do
      local ok, res = pcall(read_one, t, surface, force)
      entities[#entities + 1] = ok and res or { error = tostring(res) }
    end
    return { entities = entities }
  end
  local spec = params.unit_number ~= nil and { unit_number = params.unit_number } or params.position
  return read_one(spec, surface, force)
end

-- Compact wire summary for inspect.lua (never raises).
function M.wire_summary(e)
  local out = {}
  local id_map = defines.wire_connector_id or {}
  local checks = is_dual_combinator(e)
    and {
      { "in_red", id_map.combinator_input_red },
      { "in_green", id_map.combinator_input_green },
      { "out_red", id_map.combinator_output_red },
      { "out_green", id_map.combinator_output_green },
    }
    or {
      { "red", id_map.circuit_red },
      { "green", id_map.circuit_green },
    }
  for _, pair in ipairs(checks) do
    pcall(function()
      local wc = e.get_wire_connector(pair[2], false)
      if wc and wc.valid and #(wc.connections or {}) > 0 then
        out[pair[1]] = #wc.connections
      end
    end)
  end
  return next(out) ~= nil and out or nil
end

-- -------------------------------------------------------------- configure hooks

local function set_first_prop(cb, keys, val, label, applied)
  for _, k in ipairs(keys) do
    local ok = pcall(function() cb[k] = val end)
    if ok then
      applied[#applied + 1] = label
      return true
    end
  end
  error("this entity's control behavior does not support " .. keys[1])
end

function M.apply_wagon_filters(e, params, applied)
  if params.clear_wagon_filters ~= true and params.wagon_filters == nil and params.wagon_slot_counts == nil then
    return
  end
  local inv = e.get_inventory(defines.inventory.cargo_wagon)
    or e.get_inventory(defines.inventory.chest)
  if not inv or not inv.supports_filters() then
    error(e.name .. " does not have a slot-filterable inventory")
  end
  if params.clear_wagon_filters == true then
    for i = 1, #inv do pcall(inv.set_filter, i, nil) end
    applied[#applied + 1] = "cleared all " .. #inv .. " slot filters"
  end
  if type(params.wagon_slot_counts) == "table" then
    for i = 1, #inv do pcall(inv.set_filter, i, nil) end
    local names = {}
    for name in pairs(params.wagon_slot_counts) do names[#names + 1] = name end
    table.sort(names)
    local slot = 1
    local parts = {}
    for _, name in ipairs(names) do
      if not prototypes.item[name] then
        error("unknown wagon filter item '" .. tostring(name) .. "'")
      end
      local count = math.floor(tonumber(params.wagon_slot_counts[name]) or 0)
      if count < 0 then error("wagon_slot_counts[" .. name .. "] must be >= 0") end
      if slot + count - 1 > #inv then
        error(string.format("wagon_slot_counts exceeds %d slots on %s", #inv, e.name))
      end
      for _ = 1, count do
        inv.set_filter(slot, name)
        slot = slot + 1
      end
      if count > 0 then parts[#parts + 1] = name .. "x" .. count end
    end
    applied[#applied + 1] = string.format("filtered %d/%d slots (%s)", slot - 1, #inv, table.concat(parts, ", "))
  end
  if type(params.wagon_filters) == "table" then
    local n = 0
    for _, entry in ipairs(params.wagon_filters) do
      local slot = math.floor(tonumber(entry and entry.slot) or 0)
      if slot < 1 or slot > #inv then
        error(string.format("wagon filter slot %s out of range 1..%d", tostring(entry and entry.slot), #inv))
      end
      if entry.item == nil or entry.item == "" then
        inv.set_filter(slot, nil)
      else
        if not prototypes.item[entry.item] then
          error("unknown wagon filter item '" .. tostring(entry.item) .. "'")
        end
        inv.set_filter(slot, entry.item)
      end
      n = n + 1
    end
    applied[#applied + 1] = string.format("updated %d wagon slot filter(s)", n)
  end
end

function M.apply_train_stop(e, ts, applied)
  if ts == nil then return end
  if type(ts) ~= "table" then error("train_stop must be an object") end
  if e.type ~= "train-stop" then error(e.name .. " is not a train-stop") end

  if ts.name ~= nil then
    if type(ts.name) ~= "string" or ts.name == "" then
      error("train_stop.name must be a non-empty string")
    end
    e.backer_name = ts.name
    applied[#applied + 1] = "name='" .. ts.name .. "'"
  end
  if ts.clear_limit == true then
    e.trains_limit = 4294967295
    applied[#applied + 1] = "trains_limit=unlimited"
  elseif ts.trains_limit ~= nil then
    local lim = math.floor(tonumber(ts.trains_limit) or -1)
    if lim < 0 then error("train_stop.trains_limit must be >= 0") end
    e.trains_limit = lim
    applied[#applied + 1] = "trains_limit=" .. lim
  end
  if ts.priority ~= nil then
    local prio = math.floor(tonumber(ts.priority) or -1)
    if prio < 0 or prio > 255 then error("train_stop.priority must be 0..255") end
    e.train_stop_priority = prio
    applied[#applied + 1] = "priority=" .. prio
  end

  local needs_cb = ts.enable_disable ~= nil or ts.circuit_condition ~= nil
    or ts.connect_to_logistic_network ~= nil or ts.logistic_condition ~= nil
    or ts.set_trains_limit ~= nil or ts.trains_limit_signal ~= nil
    or ts.set_priority ~= nil or ts.priority_signal ~= nil
    or ts.send_to_train ~= nil or ts.read_from_train ~= nil
    or ts.read_stopped_train ~= nil or ts.stopped_train_signal ~= nil
    or ts.read_trains_count ~= nil or ts.trains_count_signal ~= nil
  if not needs_cb then return end

  local cb = e.get_or_create_control_behavior()
  if ts.enable_disable ~= nil then
    set_first_prop(cb, { "circuit_enable_disable", "enable_disable" }, ts.enable_disable == true,
      "enable_disable=" .. tostring(ts.enable_disable == true), applied)
  end
  if ts.circuit_condition ~= nil then
    cb.circuit_condition = M.parse_condition(ts.circuit_condition)
    applied[#applied + 1] = "circuit_condition=" .. (format_cond(cb.circuit_condition) or "set")
  end
  if ts.connect_to_logistic_network ~= nil then
    cb.connect_to_logistic_network = ts.connect_to_logistic_network == true
    applied[#applied + 1] = "connect_to_logistic_network=" .. tostring(ts.connect_to_logistic_network == true)
  end
  if ts.logistic_condition ~= nil then
    cb.logistic_condition = M.parse_condition(ts.logistic_condition)
    applied[#applied + 1] = "logistic_condition=" .. (format_cond(cb.logistic_condition) or "set")
  end
  if ts.set_trains_limit ~= nil then
    cb.set_trains_limit = ts.set_trains_limit == true
    applied[#applied + 1] = "set_trains_limit=" .. tostring(ts.set_trains_limit == true)
  end
  if ts.trains_limit_signal ~= nil then
    cb.trains_limit_signal = M.parse_signal(ts.trains_limit_signal)
    applied[#applied + 1] = "trains_limit_signal=" .. cb.trains_limit_signal.name
  end
  if ts.set_priority ~= nil then
    cb.set_priority = ts.set_priority == true
    applied[#applied + 1] = "set_priority=" .. tostring(ts.set_priority == true)
  end
  if ts.priority_signal ~= nil then
    cb.priority_signal = M.parse_signal(ts.priority_signal)
    applied[#applied + 1] = "priority_signal=" .. cb.priority_signal.name
  end
  if ts.send_to_train ~= nil then
    cb.send_to_train = ts.send_to_train == true
    applied[#applied + 1] = "send_to_train=" .. tostring(ts.send_to_train == true)
  end
  if ts.read_from_train ~= nil then
    cb.read_from_train = ts.read_from_train == true
    applied[#applied + 1] = "read_from_train=" .. tostring(ts.read_from_train == true)
  end
  if ts.read_stopped_train ~= nil then
    cb.read_stopped_train = ts.read_stopped_train == true
    applied[#applied + 1] = "read_stopped_train=" .. tostring(ts.read_stopped_train == true)
  end
  if ts.stopped_train_signal ~= nil then
    cb.stopped_train_signal = M.parse_signal(ts.stopped_train_signal)
    applied[#applied + 1] = "stopped_train_signal=" .. cb.stopped_train_signal.name
  end
  if ts.read_trains_count ~= nil then
    cb.read_trains_count = ts.read_trains_count == true
    applied[#applied + 1] = "read_trains_count=" .. tostring(ts.read_trains_count == true)
  end
  if ts.trains_count_signal ~= nil then
    cb.trains_count_signal = M.parse_signal(ts.trains_count_signal)
    applied[#applied + 1] = "trains_count_signal=" .. cb.trains_count_signal.name
  end
end

local VALID_ARITH_OPS = {
  ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true, ["%"] = true,
  ["^"] = true, ["<<"] = true, [">>"] = true, ["AND"] = true, ["OR"] = true, ["XOR"] = true,
}

function M.apply_combinator(e, comb, applied)
  if comb == nil then return end
  if type(comb) ~= "table" then error("combinator must be an object") end
  local cb = e.get_or_create_control_behavior()

  if e.type == "constant-combinator" then
    if comb.enabled ~= nil then
      cb.enabled = comb.enabled == true
      applied[#applied + 1] = "enabled=" .. tostring(comb.enabled == true)
    end
    local sec = cb.get_section(1) or cb.add_section()
    if not sec or not sec.valid then
      error("could not access signal section on constant-combinator")
    end
    if comb.clear == true or comb.signals ~= nil then
      local old = sec.filters_count or 0
      for i = 1, old do pcall(sec.clear_slot, i) end
    end
    if comb.signals ~= nil then
      if type(comb.signals) ~= "table" then
        error("combinator.signals must be an array of {signal, count}")
      end
      for i, item in ipairs(comb.signals) do
        local sig = M.parse_signal(item.signal or item.name or item)
        local slot = math.floor(tonumber(item.index) or i)
        local cnt = math.floor(tonumber(item.count) or 0)
        sec.set_slot(slot, {
          value = { type = sig.type, name = sig.name, quality = sig.quality or "normal", comparator = "=" },
          min = cnt,
        })
      end
      applied[#applied + 1] = string.format("set %d constant signal(s)", #comb.signals)
    elseif comb.clear == true then
      applied[#applied + 1] = "cleared constant signals"
    end
    return
  end

  if e.type == "arithmetic-combinator" then
    local op = tostring(comb.operation or "+")
    if not VALID_ARITH_OPS[op] then
      error("invalid arithmetic operation '" .. op .. "'")
    end
    local p = { operation = op }
    if comb.first_signal ~= nil then
      p.first_signal = M.parse_signal(comb.first_signal)
      if comb.first_wire ~= nil then p.first_signal_networks = parse_wire_networks(comb.first_wire) end
    else
      p.first_constant = math.floor(tonumber(comb.first_constant) or 0)
    end
    if comb.second_signal ~= nil then
      p.second_signal = M.parse_signal(comb.second_signal)
      if comb.second_wire ~= nil then p.second_signal_networks = parse_wire_networks(comb.second_wire) end
    else
      p.second_constant = math.floor(tonumber(comb.second_constant) or 0)
    end
    if comb.output_signal ~= nil then
      p.output_signal = M.parse_signal(comb.output_signal)
    end
    cb.parameters = p
    applied[#applied + 1] = string.format("arithmetic (%s -> %s)", op, p.output_signal and p.output_signal.name or "none")
    return
  end

  if e.type == "decider-combinator" then
    local conds_in = comb.conditions
    local outs_in = comb.outputs
    -- Shorthand single-condition form: {first_signal, comparator, constant|second_signal, output_signal, copy_count_from_input?}
    if conds_in == nil and comb.first_signal ~= nil then
      conds_in = { {
        first_signal = comb.first_signal,
        comparator = comb.comparator or "=",
        constant = comb.constant,
        second_signal = comb.second_signal,
        first_wire = comb.first_wire,
        second_wire = comb.second_wire,
      } }
    end
    if outs_in == nil and comb.output_signal ~= nil then
      outs_in = { {
        signal = comb.output_signal,
        copy_count_from_input = comb.copy_count_from_input ~= false,
        constant = comb.output_constant,
        networks = comb.output_wire,
      } }
    end
    if type(conds_in) ~= "table" or #conds_in == 0 then
      error("decider-combinator requires conditions (non-empty array) or first_signal+comparator")
    end
    if type(outs_in) ~= "table" or #outs_in == 0 then
      error("decider-combinator requires outputs (non-empty array) or output_signal")
    end
    local conditions = {}
    for _, c in ipairs(conds_in) do
      local parsed = M.parse_condition(c)
      parsed.compare_type = (c.compare_type == "and" or c.compare_type == "or") and c.compare_type or "or"
      if c.first_wire ~= nil then parsed.first_signal_networks = parse_wire_networks(c.first_wire) end
      if c.second_wire ~= nil then parsed.second_signal_networks = parse_wire_networks(c.second_wire) end
      conditions[#conditions + 1] = parsed
    end
    local outputs = {}
    for _, o in ipairs(outs_in) do
      local out = {
        signal = M.parse_signal(o.signal or o.output_signal),
        copy_count_from_input = o.copy_count_from_input ~= false,
      }
      if not out.copy_count_from_input and o.constant ~= nil then
        out.constant = math.floor(tonumber(o.constant) or 1)
      end
      if o.networks ~= nil then
        out.networks = parse_wire_networks(o.networks)
      end
      outputs[#outputs + 1] = out
    end
    cb.parameters = { conditions = conditions, outputs = outputs }
    applied[#applied + 1] = string.format("decider (%d condition(s) -> %d output(s))", #conditions, #outputs)
    return
  end

  if e.type == "selector-combinator" then
    local p = { operation = tostring(comb.operation or "select") }
    if comb.select_max ~= nil then p.select_max = comb.select_max == true end
    if comb.index_constant ~= nil then p.index_constant = math.floor(tonumber(comb.index_constant) or 0) end
    if comb.index_signal ~= nil then p.index_signal = M.parse_signal(comb.index_signal) end
    if comb.count_signal ~= nil then p.count_signal = M.parse_signal(comb.count_signal) end
    if comb.random_update_interval ~= nil then
      p.random_update_interval = math.max(1, math.floor(tonumber(comb.random_update_interval) or 60))
    end
    cb.parameters = p
    applied[#applied + 1] = "selector (" .. p.operation .. ")"
    return
  end

  error(e.name .. " is not a combinator")
end

function M.apply_circuit(e, circ, applied)
  if circ == nil then return end
  if type(circ) ~= "table" then error("circuit must be an object") end
  local ok_cb, cb = pcall(function() return e.get_or_create_control_behavior() end)
  if not ok_cb or not cb then
    error(e.name .. " does not support circuit control behavior")
  end

  if circ.enable_disable ~= nil then
    set_first_prop(cb, { "circuit_enable_disable", "circuit_condition_enabled", "enable_disable" },
      circ.enable_disable == true, "circuit_enable_disable=" .. tostring(circ.enable_disable == true), applied)
  end
  if circ.circuit_condition ~= nil then
    cb.circuit_condition = M.parse_condition(circ.circuit_condition)
    applied[#applied + 1] = "circuit_condition=" .. (format_cond(cb.circuit_condition) or "set")
  end
  if circ.connect_to_logistic_network ~= nil then
    cb.connect_to_logistic_network = circ.connect_to_logistic_network == true
    applied[#applied + 1] = "connect_to_logistic_network=" .. tostring(circ.connect_to_logistic_network == true)
  end
  if circ.logistic_condition ~= nil then
    cb.logistic_condition = M.parse_condition(circ.logistic_condition)
    applied[#applied + 1] = "logistic_condition=" .. (format_cond(cb.logistic_condition) or "set")
  end

  -- Generic read_contents (chests, belts, assemblers, furnaces, etc.)
  if circ.read_contents ~= nil then
    set_first_prop(cb, { "read_contents", "circuit_read_contents" }, circ.read_contents == true,
      "read_contents=" .. tostring(circ.read_contents == true), applied)
  end
  if circ.read_contents_mode ~= nil then
    local map = defines.control_behavior and defines.control_behavior.transport_belt
      and defines.control_behavior.transport_belt.content_read_mode or {}
    local v = map[circ.read_contents_mode]
    if v == nil then error("read_contents_mode must be 'pulse', 'hold', or 'entire_belt_hold'") end
    cb.read_contents_mode = v
    applied[#applied + 1] = "read_contents_mode=" .. circ.read_contents_mode
  end

  -- Inserter-specific circuit options
  if circ.set_filters ~= nil then
    cb.circuit_set_filters = circ.set_filters == true
    applied[#applied + 1] = "circuit_set_filters=" .. tostring(circ.set_filters == true)
  end
  if circ.read_hand_contents ~= nil then
    cb.circuit_read_hand_contents = circ.read_hand_contents == true
    applied[#applied + 1] = "read_hand_contents=" .. tostring(circ.read_hand_contents == true)
  end
  if circ.hand_read_mode ~= nil then
    local map = defines.control_behavior and defines.control_behavior.inserter
      and defines.control_behavior.inserter.hand_read_mode or {}
    local v = map[circ.hand_read_mode]
    if v == nil then error("hand_read_mode must be 'pulse' or 'hold'") end
    cb.circuit_hand_read_mode = v
    applied[#applied + 1] = "hand_read_mode=" .. circ.hand_read_mode
  end
  if circ.set_stack_size ~= nil then
    cb.circuit_set_stack_size = circ.set_stack_size == true
    applied[#applied + 1] = "set_stack_size=" .. tostring(circ.set_stack_size == true)
  end
  if circ.stack_control_signal ~= nil then
    cb.circuit_stack_control_signal = M.parse_signal(circ.stack_control_signal)
    applied[#applied + 1] = "stack_control_signal=" .. cb.circuit_stack_control_signal.name
  end

  -- Roboport-specific options
  if circ.read_items_mode ~= nil then
    local map = defines.control_behavior and defines.control_behavior.roboport
      and defines.control_behavior.roboport.read_items_mode or {}
    local v = map[circ.read_items_mode]
    if v == nil then error("read_items_mode must be 'none', 'logistics', or 'missing_requests'") end
    cb.read_items_mode = v
    applied[#applied + 1] = "read_items_mode=" .. circ.read_items_mode
  end
  if circ.read_robot_stats ~= nil then
    cb.read_robot_stats = circ.read_robot_stats == true
    applied[#applied + 1] = "read_robot_stats=" .. tostring(circ.read_robot_stats == true)
  end
  if circ.available_logistic_signal ~= nil then
    cb.available_logistic_output_signal = M.parse_signal(circ.available_logistic_signal)
    applied[#applied + 1] = "available_logistic_signal=" .. cb.available_logistic_output_signal.name
  end
  if circ.total_logistic_signal ~= nil then
    cb.total_logistic_output_signal = M.parse_signal(circ.total_logistic_signal)
    applied[#applied + 1] = "total_logistic_signal=" .. cb.total_logistic_output_signal.name
  end
  if circ.available_construction_signal ~= nil then
    cb.available_construction_output_signal = M.parse_signal(circ.available_construction_signal)
    applied[#applied + 1] = "available_construction_signal=" .. cb.available_construction_output_signal.name
  end
  if circ.total_construction_signal ~= nil then
    cb.total_construction_output_signal = M.parse_signal(circ.total_construction_signal)
    applied[#applied + 1] = "total_construction_signal=" .. cb.total_construction_output_signal.name
  end

  -- Assembling machine / furnace options
  if circ.set_recipe ~= nil then
    cb.circuit_set_recipe = circ.set_recipe == true
    applied[#applied + 1] = "circuit_set_recipe=" .. tostring(circ.set_recipe == true)
  end
  if circ.read_ingredients ~= nil then
    cb.circuit_read_ingredients = circ.read_ingredients == true
    applied[#applied + 1] = "circuit_read_ingredients=" .. tostring(circ.read_ingredients == true)
  end
  if circ.read_working ~= nil then
    cb.circuit_read_working = circ.read_working == true
    applied[#applied + 1] = "circuit_read_working=" .. tostring(circ.read_working == true)
  end
  if circ.working_signal ~= nil then
    cb.circuit_working_signal = M.parse_signal(circ.working_signal)
    applied[#applied + 1] = "working_signal=" .. cb.circuit_working_signal.name
  end
  if circ.read_recipe_finished ~= nil then
    cb.circuit_read_recipe_finished = circ.read_recipe_finished == true
    applied[#applied + 1] = "read_recipe_finished=" .. tostring(circ.read_recipe_finished == true)
  end
  if circ.recipe_finished_signal ~= nil then
    cb.circuit_recipe_finished_signal = M.parse_signal(circ.recipe_finished_signal)
    applied[#applied + 1] = "recipe_finished_signal=" .. cb.circuit_recipe_finished_signal.name
  end

  -- Mining drill
  if circ.read_resources ~= nil then
    cb.circuit_read_resources = circ.read_resources == true
    applied[#applied + 1] = "read_resources=" .. tostring(circ.read_resources == true)
  end
  if circ.resource_read_mode ~= nil then
    local map = defines.control_behavior and defines.control_behavior.mining_drill
      and defines.control_behavior.mining_drill.resource_read_mode or {}
    local v = map[circ.resource_read_mode]
    if v == nil then error("resource_read_mode must be 'this_miner' or 'entire_patch'") end
    cb.resource_read_mode = v
    applied[#applied + 1] = "resource_read_mode=" .. circ.resource_read_mode
  end

  -- Accumulator / reactor / lamp / rail signal / rocket silo
  if circ.read_charge ~= nil then
    cb.read_charge = circ.read_charge == true
    applied[#applied + 1] = "read_charge=" .. tostring(circ.read_charge == true)
  end
  if circ.output_signal ~= nil then
    cb.output_signal = M.parse_signal(circ.output_signal)
    applied[#applied + 1] = "output_signal=" .. cb.output_signal.name
  end
  if circ.read_temperature ~= nil then
    cb.read_temperature = circ.read_temperature == true
    applied[#applied + 1] = "read_temperature=" .. tostring(circ.read_temperature == true)
  end
  if circ.temperature_signal ~= nil then
    cb.temperature_signal = M.parse_signal(circ.temperature_signal)
    applied[#applied + 1] = "temperature_signal=" .. cb.temperature_signal.name
  end
  if circ.read_fuel ~= nil then
    cb.read_fuel = circ.read_fuel == true
    applied[#applied + 1] = "read_fuel=" .. tostring(circ.read_fuel == true)
  end
  if circ.use_colors ~= nil then
    cb.use_colors = circ.use_colors == true
    applied[#applied + 1] = "use_colors=" .. tostring(circ.use_colors == true)
  end
  if circ.always_on ~= nil then
    cb.always_on = circ.always_on == true
    applied[#applied + 1] = "always_on=" .. tostring(circ.always_on == true)
  end
  if circ.close_signal ~= nil then
    cb.close_signal = circ.close_signal == true
    applied[#applied + 1] = "close_signal=" .. tostring(circ.close_signal == true)
  end
  if circ.read_signal ~= nil then
    cb.read_signal = circ.read_signal == true
    applied[#applied + 1] = "read_signal=" .. tostring(circ.read_signal == true)
  end
  if circ.silo_read_mode ~= nil then
    local map = defines.control_behavior and defines.control_behavior.rocket_silo
      and defines.control_behavior.rocket_silo.read_mode or {}
    local v = map[circ.silo_read_mode]
    if v == nil then error("silo_read_mode must be 'none', 'logistic_inventory', or 'orbital_requests'") end
    cb.read_mode = v
    applied[#applied + 1] = "silo_read_mode=" .. circ.silo_read_mode
  end
end

return M
