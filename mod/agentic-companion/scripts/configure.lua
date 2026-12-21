-- configure_entity: instant configuration of player-force buildings (matching
-- what a player can configure from remote/map view without walking):
--   * inventory_slots / clear_bar   (chest & cargo-wagon red bar limit)
--   * logistic_requests             (requester / buffer chest logistic slots)
--   * trash_not_requested           (requester chest trash unrequested toggle)
--   * splitter                      (input/output priority & item filter)
--   * inserter                      (item filters, whitelist/blacklist, stack size)
local companion = require("scripts.companion")
local circuit = require("scripts.circuit")

local M = {}

local SEARCH_RADIUS = 1.5

local function surface_and_force()
  local c = companion.get()
  if c then return c.surface, c.force end
  local player = game.connected_players[1]
  if not player then
    error("no companion and no connected players — call spawn_companion first")
  end
  return player.surface, player.force
end

local function locate_force_entity(params, surface, force)
  if params.unit_number ~= nil then
    local n = tonumber(params.unit_number)
    local e = n and game.get_entity_by_unit_number(n)
    if not (e and e.valid) then
      error("no entity with unit_number " .. tostring(params.unit_number))
    end
    if e.force ~= force then
      error("cannot configure " .. e.name .. " — it does not belong to your force")
    end
    return e
  end

  local pos = params.position
  if type(pos) ~= "table" or tonumber(pos.x) == nil or tonumber(pos.y) == nil then
    error("configure_entity needs position={x,y} or unit_number")
  end
  local target = { x = tonumber(pos.x), y = tonumber(pos.y) }
  local best, best_d = nil, math.huge
  for _, e in ipairs(surface.find_entities_filtered({
    position = target,
    radius = SEARCH_RADIUS,
    force = force,
  })) do
    if e.valid and e.type ~= "character" then
      local dx, dy = e.position.x - target.x, e.position.y - target.y
      local d = dx * dx + dy * dy
      if d < best_d then best, best_d = e, d end
    end
  end
  if not best then
    error(string.format("no building of your force within %.1f tiles of (%.1f, %.1f)",
      SEARCH_RADIUS, target.x, target.y))
  end
  return best
end

local function apply_bar(e, params, applied)
  if params.inventory_slots == nil and params.clear_bar ~= true then return end
  local inv = e.get_inventory(defines.inventory.chest)
    or e.get_inventory(defines.inventory.cargo_wagon)
  if not inv or not inv.supports_bar() then
    error(e.name .. " does not have a bar-limitable container inventory")
  end
  if params.clear_bar == true then
    inv.set_bar()
    applied[#applied + 1] = "cleared inventory slot limit (all " .. #inv .. " slots open)"
    return
  end
  local slots = math.floor(tonumber(params.inventory_slots) or -1)
  if slots < 0 or slots > #inv then
    error(string.format("inventory_slots must be between 0 and %d for %s", #inv, e.name))
  end
  if slots == #inv then
    inv.set_bar()
    applied[#applied + 1] = "inventory limit cleared (" .. #inv .. " slots)"
  else
    -- Factorio's bar is the 1-based index of the FIRST barred slot.
    inv.set_bar(slots + 1)
    applied[#applied + 1] = string.format("inventory limited to %d/%d slot(s)", slots, #inv)
  end
end

local function apply_logistic(e, params, applied, is_character)
  if params.logistic_requests == nil and params.trash_not_requested == nil
    and params.personal_logistics_enabled == nil then return end
  if is_character and params.personal_logistics_enabled ~= nil then
    pcall(function()
      e.character_personal_logistic_requests_enabled = params.personal_logistics_enabled == true
    end)
    applied[#applied + 1] = "personal_logistics_enabled=" .. tostring(params.personal_logistics_enabled == true)
  end
  if params.logistic_requests == nil and params.trash_not_requested == nil then return end
  local member = is_character
    and defines.logistic_member_index.character_requester
    or defines.logistic_member_index.logistic_container
  local point
  pcall(function()
    point = e.get_logistic_point(member)
  end)
  if not point or not point.valid then
    if is_character then
      error("personal logistics are unavailable on this character — research logistic-robotics first")
    end
    error(e.name .. " is not a requester or buffer chest with configurable logistic requests")
  end
  if params.trash_not_requested ~= nil then
    point.trash_not_requested = params.trash_not_requested == true
    applied[#applied + 1] = "trash_not_requested=" .. tostring(point.trash_not_requested)
  end
  if params.logistic_requests ~= nil then
    if type(params.logistic_requests) ~= "table" then
      error("logistic_requests must be an array of {name, min, max?, quality?}")
    end
    local section = point.get_section(1)
    if not section then section = point.add_section() end
    if not section or not section.valid then
      error("could not access logistic request section on " .. e.name)
    end
    -- Clear existing slots first so the request list matches the requested state.
    local old_count = section.filters_count or 0
    for i = 1, old_count do
      pcall(section.clear_slot, i)
    end
    local set_n = 0
    for i, req in ipairs(params.logistic_requests) do
      if type(req) ~= "table" or type(req.name) ~= "string" or not prototypes.item[req.name] then
        error("logistic request #" .. i .. " has unknown item '" .. tostring(req and req.name) .. "'")
      end
      local min_n = math.max(0, math.floor(tonumber(req.min) or 0))
      local filter = {
        value = {
          name = req.name,
          quality = (type(req.quality) == "string" and req.quality ~= "") and req.quality or "normal",
          comparator = "=",
        },
        min = min_n,
      }
      if req.max ~= nil then
        local max_n = math.floor(tonumber(req.max) or -1)
        if max_n < min_n then
          error("logistic request #" .. i .. " max must be >= min")
        end
        filter.max = max_n
      end
      section.set_slot(i, filter)
      set_n = set_n + 1
    end
    applied[#applied + 1] = string.format("set %d logistic request(s)", set_n)
  end
end

local VALID_PRIORITY = { left = true, right = true, none = true }

local function apply_splitter(e, sp, applied)
  if sp == nil then return end
  if type(sp) ~= "table" then error("splitter must be an object") end
  if e.type ~= "splitter" then
    error(e.name .. " is not a splitter")
  end
  if sp.input_priority ~= nil then
    if not VALID_PRIORITY[sp.input_priority] then
      error("splitter.input_priority must be 'left', 'right', or 'none'")
    end
    e.splitter_input_priority = sp.input_priority
    applied[#applied + 1] = "input_priority=" .. sp.input_priority
  end
  if sp.output_priority ~= nil then
    if not VALID_PRIORITY[sp.output_priority] then
      error("splitter.output_priority must be 'left', 'right', or 'none'")
    end
    e.splitter_output_priority = sp.output_priority
    applied[#applied + 1] = "output_priority=" .. sp.output_priority
  end
  if sp.clear_filter == true then
    e.splitter_filter = nil
    applied[#applied + 1] = "cleared splitter filter"
  elseif sp.filter ~= nil then
    if type(sp.filter) ~= "string" or not prototypes.item[sp.filter] then
      error("unknown splitter filter item '" .. tostring(sp.filter) .. "'")
    end
    e.splitter_filter = sp.filter
    applied[#applied + 1] = "filter=" .. sp.filter
  end
end

local function apply_inserter(e, ins, applied)
  if ins == nil then return end
  if type(ins) ~= "table" then error("inserter must be an object") end
  if e.type ~= "inserter" then
    error(e.name .. " is not an inserter")
  end
  if ins.clear_filters == true then
    local slots = e.filter_slot_count or 0
    for i = 1, slots do pcall(e.set_filter, i, nil) end
    e.use_filters = false
    applied[#applied + 1] = "cleared inserter filters"
  elseif ins.filters ~= nil then
    if type(ins.filters) ~= "table" then error("inserter.filters must be an array of item names") end
    local slots = e.filter_slot_count or 0
    if #ins.filters > slots then
      error(string.format("%s supports at most %d filter slot(s) (got %d)", e.name, slots, #ins.filters))
    end
    for i = 1, slots do pcall(e.set_filter, i, nil) end
    for i, name in ipairs(ins.filters) do
      if type(name) ~= "string" or not prototypes.item[name] then
        error("unknown inserter filter item '" .. tostring(name) .. "'")
      end
      e.set_filter(i, name)
    end
    e.use_filters = #ins.filters > 0
    applied[#applied + 1] = string.format("set %d inserter filter(s)", #ins.filters)
  end
  if ins.filter_mode ~= nil then
    if ins.filter_mode ~= "whitelist" and ins.filter_mode ~= "blacklist" then
      error("inserter.filter_mode must be 'whitelist' or 'blacklist'")
    end
    e.inserter_filter_mode = ins.filter_mode
    applied[#applied + 1] = "filter_mode=" .. ins.filter_mode
  end
  if ins.stack_size ~= nil then
    local n = math.floor(tonumber(ins.stack_size) or -1)
    if n < 0 then error("inserter.stack_size must be >= 0 (0 resets override)") end
    e.inserter_stack_size_override = n
    applied[#applied + 1] = n == 0 and "stack_size=default" or ("stack_size=" .. n)
  end
end

function M.configure_entity(params)
  local surface, force = surface_and_force()
  local is_self = params.self == true
  local e
  if is_self then
    e = companion.require_companion()
  else
    e = locate_force_entity(params, surface, force)
  end
  local applied = {}

  if not is_self then
    apply_bar(e, params, applied)
    circuit.apply_wagon_filters(e, params, applied)
  end
  apply_logistic(e, params, applied, is_self)
  if not is_self then
    apply_splitter(e, params.splitter, applied)
    apply_inserter(e, params.inserter, applied)
    circuit.apply_train_stop(e, params.train_stop, applied)
    circuit.apply_combinator(e, params.combinator, applied)
    circuit.apply_circuit(e, params.circuit, applied)
  end

  if #applied == 0 then
    error("configure_entity needs at least one setting: inventory_slots/clear_bar, wagon_filters/wagon_slot_counts/clear_wagon_filters, logistic_requests/trash_not_requested/personal_logistics_enabled, splitter, inserter, train_stop, combinator, or circuit")
  end

  return {
    entity = is_self and ("companion " .. companion.context()) or e.name,
    type = e.type,
    position = { x = e.position.x, y = e.position.y },
    applied = applied,
  }
end

return M
