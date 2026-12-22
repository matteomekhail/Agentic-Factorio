-- inspect: detailed view of ONE entity, located by map position (1.5-tile
-- search, non-characters preferred) or by unit_number (see docs/PROTOCOL.md).
local companion = require("scripts.companion")
local circuit = require("scripts.circuit")

local M = {}

local SEARCH_RADIUS = 1.5

local function round1(v)
  return math.floor(v * 10 + 0.5) / 10
end

local function round2(v)
  return math.floor(v * 100 + 0.5) / 100
end

local function distance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

-- Probe order matters: several defines.inventory values share the same numeric
-- index across entity types (e.g. fuel and chest), so each index is probed
-- once. The fuel slot is relabeled "main" when the entity has no burner.
local INVENTORY_PROBES = {
  { "fuel", "fuel" },
  { "chest", "main" },
  { "furnace_source", "input" },
  { "furnace_result", "output" },
  { "assembling_machine_input", "input" },
  { "assembling_machine_output", "output" },
}

local function collect_inventories(entity)
  local ok_burner, burner = pcall(function() return entity.burner end)
  local has_burner = ok_burner and burner ~= nil

  local result = {}
  local seen = {}
  local found = false
  for _, probe in ipairs(INVENTORY_PROBES) do
    local index = defines.inventory[probe[1]]
    if index and not seen[index] then
      seen[index] = true
      local ok, inv = pcall(entity.get_inventory, index)
      if ok and inv and not inv.is_empty() then
        local label = probe[2]
        if probe[1] == "fuel" and not has_burner then label = "main" end
        local bucket = result[label] or {}
        result[label] = bucket
        for _, item in ipairs(inv.get_contents()) do
          bucket[item.name] = (bucket[item.name] or 0) + item.count
        end
        found = true
      end
    end
  end
  local ok_mod, mod_inv = pcall(entity.get_module_inventory)
  if ok_mod and mod_inv and not mod_inv.is_empty() then
    local bucket = result.modules or {}
    result.modules = bucket
    for _, item in ipairs(mod_inv.get_contents()) do
      bucket[item.name] = (bucket[item.name] or 0) + item.count
    end
    found = true
  end

  if found then return result end
  return nil
end

-- Items sitting on belt-like entities. Transport line contents come back as
-- an array of {name, count, quality} in 2.x (dict in older styles) — handle both.
local BELT_TYPES = {
  ["transport-belt"] = true,
  ["underground-belt"] = true,
  ["splitter"] = true,
  ["loader"] = true,
  ["loader-1x1"] = true,
  ["linked-belt"] = true,
}

local function collect_belt_contents(e)
  if not BELT_TYPES[e.type] then return nil end
  local totals = {}
  local found = false
  local max_index = 2
  pcall(function() max_index = e.get_max_transport_line_index() end)
  for i = 1, max_index do
    local ok, line = pcall(e.get_transport_line, i)
    if ok and line then
      local ok2, contents = pcall(line.get_contents)
      if ok2 and type(contents) == "table" then
        for k, v in pairs(contents) do
          if type(v) == "table" and v.name then
            totals[v.name] = (totals[v.name] or 0) + (v.count or 0)
            found = true
          elseif type(v) == "number" then
            totals[k] = (totals[k] or 0) + v
            found = true
          end
        end
      end
    end
  end
  if found then return totals end
  return nil
end

-- Fluids in pipes, tanks, boilers, engines, crafting machines with fluid boxes.
local function collect_fluids(e, out)
  -- Integer amounts: x.1 fluid precision isn't useful to an LLM, and rounded
  -- decimals serialize as long floats (87.299999…) in JSON.
  local fluids = nil
  local ok, contents = pcall(e.get_fluid_contents)
  if ok and type(contents) == "table" and next(contents) ~= nil then
    fluids = {}
    for name, amount in pairs(contents) do
      fluids[name] = math.floor(amount + 0.5)
    end
  end
  if not fluids then
    local count = 0
    pcall(function() count = #e.fluidbox end)
    if count > 0 then
      for i = 1, count do
        local ok2, f = pcall(function() return e.fluidbox[i] end)
        if ok2 and f and f.name then
          fluids = fluids or {}
          fluids[f.name] = math.floor((fluids[f.name] or 0) + f.amount + 0.5)
        end
      end
      if not fluids then
        out.no_fluids = true -- has a fluid system, but it's dry
      end
    end
  end
  if fluids then out.fluids = fluids end
end

local function locate(params)
  if params.unit_number ~= nil then
    local n = tonumber(params.unit_number)
    local e = n and game.get_entity_by_unit_number(n)
    if not (e and e.valid) then
      error("no entity with unit_number " .. tostring(params.unit_number)
        .. " — it may have been removed or mined")
    end
    return e
  end

  local pos = params.position
  if type(pos) ~= "table" or tonumber(pos.x) == nil or tonumber(pos.y) == nil then
    error("inspect needs either a position {x, y} or a unit_number")
  end
  local target = { x = tonumber(pos.x), y = tonumber(pos.y) }

  local c = companion.get()
  local surface
  if c then
    surface = c.surface
  else
    local player = game.connected_players[1]
    if not player then
      error("no companion and no connected players — call spawn_companion first")
    end
    surface = player.surface
  end

  -- Preference order: buildings/machines > resources > characters. A chest
  -- standing on an ore tile must resolve to the chest, not the ore under it.
  local best, best_d = nil, math.huge
  local best_res, best_res_d = nil, math.huge
  local best_char, best_char_d = nil, math.huge
  for _, e in ipairs(surface.find_entities_filtered({ position = target, radius = SEARCH_RADIUS })) do
    if e.valid then
      local d = distance(e.position, target)
      if e.type == "character" then
        if d < best_char_d then best_char, best_char_d = e, d end
      elseif e.type == "resource" then
        if d < best_res_d then best_res, best_res_d = e, d end
      elseif d < best_d then
        best, best_d = e, d
      end
    end
  end
  local entity = best or best_res or best_char
  if not entity then
    error(string.format(
      "nothing to inspect within %.1f tiles of (%.1f, %.1f) — check the position or look_around first",
      SEARCH_RADIUS, target.x, target.y))
  end
  return entity
end

local function inspect_one(params)
  local e = locate(params)

  local out = {
    name = e.name,
    type = e.type,
    position = { x = round1(e.position.x), y = round1(e.position.y) },
    direction = e.direction,
  }

  local ok, health = pcall(function() return e.health end)
  if ok and health then out.health = round1(health) end

  -- entity.status can throw or be nil on some types
  local ok_status, status = pcall(function() return e.status end)
  if ok_status and status ~= nil then
    for name, value in pairs(defines.entity_status) do
      if value == status then
        out.status = name
        break
      end
    end
  end

  local ok_recipe, recipe = pcall(e.get_recipe)
  if ok_recipe and recipe then out.recipe = recipe.name end

  local ok_progress, progress = pcall(function() return e.crafting_progress end)
  if ok_progress and type(progress) == "number" then
    out.crafting_progress = round2(progress)
  end

  local ok_energy, energy = pcall(function() return e.energy end)
  if ok_energy and type(energy) == "number" and energy > 0 then
    out.energy = math.floor(energy)
  end

  if e.type == "resource" then out.amount = e.amount end

  local inventories = collect_inventories(e)
  if inventories then out.inventories = inventories end

  local belt = collect_belt_contents(e)
  if belt then out.belt_contents = belt end

  collect_fluids(e, out)

  -- Chest / wagon red-bar slot limit.
  pcall(function()
    local inv = e.get_inventory(defines.inventory.chest) or e.get_inventory(defines.inventory.cargo_wagon)
    if inv and inv.supports_bar() then
      local bar = inv.get_bar()
      if bar and bar <= #inv then
        out.inventory_slots_limit = bar - 1
        out.inventory_slots_total = #inv
      end
    end
  end)

  -- Requester / buffer chest logistic requests.
  pcall(function()
    local point = e.get_logistic_point(defines.logistic_member_index.logistic_container)
    if point and point.valid then
      local reqs = {}
      for _, sec in ipairs(point.sections or {}) do
        if sec.valid and sec.active then
          for _, f in ipairs(sec.filters or {}) do
            if f and f.value and f.value.name then
              reqs[#reqs + 1] = { name = f.value.name, min = f.min or 0, max = f.max }
            end
          end
        end
      end
      if #reqs > 0 then out.logistic_requests = reqs end
      if point.trash_not_requested then out.trash_not_requested = true end
    end
  end)

  -- Splitter priority & filter.
  if e.type == "splitter" then
    pcall(function()
      local sp = {}
      if e.splitter_input_priority and e.splitter_input_priority ~= "none" then
        sp.input_priority = e.splitter_input_priority
      end
      if e.splitter_output_priority and e.splitter_output_priority ~= "none" then
        sp.output_priority = e.splitter_output_priority
      end
      if e.splitter_filter and e.splitter_filter.name then
        sp.filter = e.splitter_filter.name
      end
      if next(sp) ~= nil then out.splitter = sp end
    end)
  end

  -- Inserter filters & stack size override.
  if e.type == "inserter" then
    pcall(function()
      local ins = {}
      if e.use_filters then
        local filters = {}
        for i = 1, (e.filter_slot_count or 0) do
          local f = e.get_filter(i)
          if f and f.name then filters[#filters + 1] = f.name end
        end
        ins.filters = filters
        ins.filter_mode = e.inserter_filter_mode
      end
      if (e.inserter_stack_size_override or 0) > 0 then
        ins.stack_size = e.inserter_stack_size_override
      end
      if next(ins) ~= nil then out.inserter = ins end
    end)
  end

  -- Rocket silo parts & launch status.
  if e.type == "rocket-silo" then
    pcall(function()
      out.rocket_parts = e.rocket_parts
      local st = e.rocket_silo_status
      if st ~= nil and defines.rocket_silo_status then
        for name, val in pairs(defines.rocket_silo_status) do
          if val == st then out.rocket_silo_status = name break end
        end
      end
    end)
  end

  -- Train stop name, train limit & priority.
  if e.type == "train-stop" then
    pcall(function()
      local ts = { name = e.backer_name, priority = e.train_stop_priority }
      if e.trains_limit and e.trains_limit < 4294967295 then
        ts.trains_limit = e.trains_limit
      end
      out.train_stop = ts
    end)
  end

  -- Cargo wagon slot filters summary.
  if e.type == "cargo-wagon" then
    pcall(function()
      local inv = e.get_inventory(defines.inventory.cargo_wagon)
      if inv and inv.supports_filters() then
        local counts = {}
        for i = 1, #inv do
          local f = inv.get_filter(i)
          local fname = type(f) == "table" and f.name or (type(f) == "string" and f or nil)
          if fname then counts[fname] = (counts[fname] or 0) + 1 end
        end
        if next(counts) ~= nil then out.wagon_filters = counts end
      end
    end)
  end

  -- Compact circuit wire connection summary.
  local wires = circuit.wire_summary(e)
  if wires then out.wires = wires end

  return out
end

local MAX_TARGETS = 16

-- Single entity ({position}/{unit_number}) or batched: targets = [{x,y},...]
-- inspects up to MAX_TARGETS entities in ONE call — reading machines one at
-- a time costs the brain a full round of thinking per machine.
function M.inspect(params)
  if type(params.targets) == "table" then
    if #params.targets == 0 then
      error("targets must be a non-empty array of {x, y}")
    end
    if #params.targets > MAX_TARGETS then
      error("inspect takes at most " .. MAX_TARGETS .. " targets per call — split the list")
    end
    local out = {}
    for i, t in ipairs(params.targets) do
      local ok, res = pcall(inspect_one, { position = t })
      if ok then
        out[i] = res
      else
        out[i] = {
          error = tostring(res):gsub("^.-:%d+:%s*", ""),
          position = { x = tonumber(t.x), y = tonumber(t.y) },
        }
      end
    end
    return { entities = out }
  end
  return inspect_one(params)
end

return M
