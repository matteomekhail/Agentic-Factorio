-- Offline unit tests for v5 mod features:
--   scripts/stats.lua      (production_stats + record_produced)
--   scripts/equipment.lua  (swap_stack armor preservation + equipment grid RPCs)
--   scripts/plans.lua      (plan_build, plan_upgrade, plan_deconstruct, cancel_plan, plan_status)
-- Run: lua tests/mod/stats_equipment_plans_test.lua
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1 print("FAIL " .. what) end
end
local function check_err(fn, pattern, what)
  local ok, err = pcall(fn)
  if not ok and tostring(err):find(pattern, 1, true) then
    print("ok   " .. what)
  else
    failures = failures + 1
    print("FAIL " .. what .. " (ok=" .. tostring(ok) .. ", err=" .. tostring(err) .. ")")
  end
end

_G.defines = {
  flow_precision_index = {
    five_seconds = 1,
    one_minute = 2,
    ten_minutes = 3,
    one_hour = 4,
    ten_hours = 5,
    fifty_hours = 6,
    two_hundred_fifty_hours = 7,
    one_thousand_hours = 8,
  },
  inventory = {
    character_guns = 1,
    character_ammo = 2,
    character_armor = 3,
    item_main = 4,
  },
  build_check_type = { blueprint_ghost = 5 },
  direction = { north = 0, east = 4, south = 8, west = 12 },
}

_G.prototypes = {
  item = {
    ["iron-plate"] = { type = "item", stack_size = 100 },
    ["automation-science-pack"] = { type = "tool", stack_size = 200 },
    ["power-armor-mk2"] = { type = "armor", stack_size = 1 },
    ["modular-armor"] = { type = "armor", stack_size = 1 },
    ["fission-reactor-equipment"] = {
      type = "item", stack_size = 20,
      place_as_equipment_result = { name = "fission-reactor-equipment" },
    },
    ["personal-laser-defense-equipment"] = {
      type = "item", stack_size = 20,
      place_as_equipment_result = { name = "personal-laser-defense-equipment" },
    },
    ["transport-belt"] = {
      type = "item", stack_size = 100,
      place_result = { name = "transport-belt", type = "transport-belt" },
    },
    ["assembling-machine-1"] = {
      type = "item", stack_size = 50,
      place_result = { name = "assembling-machine-1", type = "assembling-machine" },
    },
  },
  fluid = {
    ["petroleum-gas"] = { name = "petroleum-gas" },
  },
  entity = {
    ["transport-belt"] = { name = "transport-belt", type = "transport-belt", collision_box = { left_top = { x = -0.4, y = -0.4 }, right_bottom = { x = 0.4, y = 0.4 } } },
    ["fast-transport-belt"] = { name = "fast-transport-belt", type = "transport-belt" },
    ["assembling-machine-1"] = { name = "assembling-machine-1", type = "assembling-machine", collision_box = { left_top = { x = -1.2, y = -1.2 }, right_bottom = { x = 1.2, y = 1.2 } } },
    ["character"] = { name = "character", type = "character" },
  },
}

-- ------------------------------------------------------------ stats.lua tests

local flow_log = {}
local item_stats = {
  input_counts = { ["iron-plate"] = 5000, ["automation-science-pack"] = 120 },
  output_counts = { ["iron-plate"] = 4800, ["automation-science-pack"] = 100 },
  get_flow_count = function(spec)
    local vals = {
      ["iron-plate:input:2"] = 900,
      ["iron-plate:output:2"] = 850,
      ["automation-science-pack:input:2"] = 45,
      ["automation-science-pack:output:2"] = 40,
      ["automation-science-pack:input:3"] = 300, -- 30/min over 10m
      ["automation-science-pack:output:3"] = 250,
    }
    return vals[spec.name .. ":" .. spec.category .. ":" .. spec.precision_index] or 0
  end,
  on_flow = function(name, count)
    flow_log[#flow_log + 1] = { name = name, count = count }
  end,
}
local fluid_stats = {
  input_counts = { ["petroleum-gas"] = 25000 },
  output_counts = { ["petroleum-gas"] = 20000 },
  get_flow_count = function(spec)
    if spec.name == "petroleum-gas" and spec.category == "input" and spec.precision_index == 2 then return 1200 end
    if spec.name == "petroleum-gas" and spec.category == "output" and spec.precision_index == 2 then return 1100 end
    return 0
  end,
}

local active_companion = nil
package.loaded["scripts.companion"] = {
  DEFAULT = "AI",
  context = function() return "AI" end,
  get = function() return active_companion end,
  require_companion = function()
    if not active_companion then error("no companion") end
    return active_companion
  end,
  names = function() return { "AI" } end,
}

local mock_force = {
  get_item_production_statistics = function() return item_stats end,
  get_fluid_production_statistics = function() return fluid_stats end,
  logistic_networks = {},
}
local mock_surface = { name = "nauvis" }
active_companion = { valid = true, surface = mock_surface, force = mock_force, position = { x = 0, y = 0 } }
_G.game = { connected_players = {} }

local stats = require("scripts.stats")

do
  local res = stats.production_stats({ window = "1m" })
  check(res.surface == "nauvis" and res.window == "1m" and #res.rows == 3, "stats: 1m returns items and fluids")
  check(res.rows[1].name == "petroleum-gas" and res.rows[1].produced_per_min == 1200, "stats: sorted by highest rate")
  local pack = stats.production_stats({ window = "10m", names = { "automation-science-pack", "petroleum-gas" } })
  check(#pack.rows == 2, "stats: explicit names filter covers both items and fluids")
  check(pack.rows[1].name == "automation-science-pack" and pack.rows[1].produced_per_min == 30 and pack.rows[1].net_per_min == 5,
    "stats: 10m window converts total count to per-minute rate")
  local fluids_only = stats.production_stats({ window = "1m", kind = "fluid" })
  check(#fluids_only.rows == 1 and fluids_only.rows[1].kind == "fluid", "stats: kind=fluid excludes items")
  check_err(function() stats.production_stats({ window = "2m" }) end, "window must be", "stats: rejects bad window")
  check_err(function() stats.production_stats({ names = { "does-not-exist" } }) end, "no item or fluid", "stats: rejects unknown name")

  stats.record_produced(active_companion, "iron-plate", 12)
  check(#flow_log == 1 and flow_log[1].name == "iron-plate" and flow_log[1].count == 12, "stats: record_produced calls on_flow")
end

-- ------------------------------------------------------------ equipment.lua tests

local function make_grid(w, h, cap)
  local list = {}
  local grid = {
    valid = true, width = w, height = h, equipment = list,
    max_solar_energy = 0, available_in_batteries = 0, battery_capacity = 0,
    shield = 0, max_shield = 0, movement_bonus = 0, inventory_bonus = 0,
    get_generator_energy = function()
      local total = 0
      for _, eq in ipairs(list) do
        if eq.name == "fission-reactor-equipment" then total = total + 12500 end
      end
      return total
    end,
    put = function(spec)
      if #list >= (cap or 4) then return nil end
      if spec.position and (spec.position[1] >= w or spec.position[2] >= h) then return nil end
      local eq = {
        valid = true,
        name = spec.name,
        position = { x = spec.position and spec.position[1] or (#list * 2), y = spec.position and spec.position[2] or 0 },
        energy = 0, max_energy = 0, shield = 0, max_shield = 0,
      }
      list[#list + 1] = eq
      return eq
    end,
    find = function(name)
      for _, eq in ipairs(list) do if eq.name == name then return eq end end
      return nil
    end,
    take = function(spec)
      for i, eq in ipairs(list) do
        local match = (spec.equipment and eq == spec.equipment)
          or (spec.position and eq.position.x == spec.position[1] and eq.position.y == spec.position[2])
        if match then
          table.remove(list, i)
          return { name = eq.name, count = 1 }
        end
      end
      return nil
    end,
    take_all = function()
      local out = {}
      while #list > 0 do
        local eq = table.remove(list, 1)
        out[#out + 1] = { name = eq.name, count = 1 }
      end
      return out
    end,
  }
  return grid
end

local function make_stack(name, count, grid)
  local s = { valid_for_read = name ~= nil, name = name, count = count or 0, grid = grid }
  s.swap_stack = function(other)
    s.valid_for_read, other.valid_for_read = other.valid_for_read, s.valid_for_read
    s.name, other.name = other.name, s.name
    s.count, other.count = other.count, s.count
    s.grid, other.grid = other.grid, s.grid
    return true
  end
  return s
end

local spilled = {}
local function make_companion_for_equip()
  local armor_slot = make_stack("power-armor-mk2", 1, make_grid(10, 10, 2))
  local main_slots = {
    make_stack("modular-armor", 1, make_grid(5, 5, 1)),
    make_stack("fission-reactor-equipment", 2),
    make_stack("personal-laser-defense-equipment", 1),
    make_stack(nil, 0),
    make_stack(nil, 0),
  }
  local main = setmetatable({}, {
    __len = function() return #main_slots end,
    __index = function(_, k)
      if type(k) == "number" then return main_slots[k] end
      if k == "get_item_count" then
        return function(name)
          local n = 0
          for _, s in ipairs(main_slots) do if s.valid_for_read and s.name == name then n = n + s.count end end
          return n
        end
      end
      if k == "remove" then
        return function(spec)
          local left = spec.count
          for _, s in ipairs(main_slots) do
            if s.valid_for_read and s.name == spec.name and left > 0 then
              local take = math.min(s.count, left)
              s.count = s.count - take
              left = left - take
              if s.count == 0 then s.valid_for_read, s.name, s.grid = false, nil, nil end
            end
          end
          return spec.count - left
        end
      end
      if k == "insert" then
        return function(spec)
          for _, s in ipairs(main_slots) do
            if s.valid_for_read and s.name == spec.name then s.count = s.count + spec.count return spec.count end
          end
          for _, s in ipairs(main_slots) do
            if not s.valid_for_read then s.valid_for_read, s.name, s.count = true, spec.name, spec.count return spec.count end
          end
          return 0
        end
      end
    end,
  })
  local armor_inv = setmetatable({ armor_slot }, { __len = function() return 1 end })
  local char = {
    valid = true,
    position = { x = 0, y = 0 },
    force = mock_force,
    surface = {
      name = "nauvis",
      spill_item_stack = function(spec) spilled[#spilled + 1] = spec end,
    },
    get_main_inventory = function() return main end,
    get_inventory = function(id)
      if id == defines.inventory.character_armor then return armor_inv end
      return {}
    end,
  }
  return setmetatable(char, {
    __index = function(_, k)
      if k == "grid" then return armor_slot.valid_for_read and armor_slot.grid or nil end
    end,
  }), main
end

local equipment = require("scripts.equipment")

do
  local c, main = make_companion_for_equip()
  active_companion = c

  local r1 = equipment.equip_equipment({ name = "fission-reactor-equipment", count = 1 })
  check(r1.placed == 1 and r1.grid.generator_kw == 750 and main.get_item_count("fission-reactor-equipment") == 1,
    "equipment: equip_equipment consumes 1 item and updates generator kW")

  local r2 = equipment.equip_equipment({ name = "personal-laser-defense-equipment", count = 1 })
  check(r2.placed == 1 and #r2.grid.equipment == 2 and main.get_item_count("personal-laser-defense-equipment") == 0,
    "equipment: second module installed")

  -- Grid capacity stub is 2: trying to insert a third must fail and restore inventory item!
  check_err(function()
    equipment.equip_equipment({ name = "fission-reactor-equipment", count = 1 })
  end, "no free space", "equipment: full grid raises clear error")
  check(main.get_item_count("fission-reactor-equipment") == 1,
    "equipment: failed put restores item to inventory (zero item loss)")

  -- Swap to modular-armor and back: swap_stack must preserve power-armor-mk2's 2 modules!
  equipment.equip({ armor = "modular-armor" })
  local mod_grid = equipment.equipment_grid()
  check(mod_grid.width == 5 and #mod_grid.equipment == 0, "equipment: swapped to modular-armor grid")
  equipment.equip({ armor = "power-armor-mk2" })
  local back_grid = equipment.equipment_grid()
  check(back_grid.width == 10 and #back_grid.equipment == 2,
    "equipment: swap_stack preserves equipment grid across armor swaps")

  -- Unequip by name then all
  local u1 = equipment.unequip_equipment({ name = "personal-laser-defense-equipment" })
  check(u1.removed["personal-laser-defense-equipment"] == 1 and main.get_item_count("personal-laser-defense-equipment") == 1,
    "equipment: unequip_equipment returns item to inventory")
  local u2 = equipment.unequip_equipment({ all = true })
  check(u2.removed["fission-reactor-equipment"] == 1 and #u2.grid.equipment == 0
    and main.get_item_count("fission-reactor-equipment") == 2,
    "equipment: unequip all strips grid and restores inventory")
end

-- ------------------------------------------------------------ plans.lua tests

local world_entities = {}
local function add_ent(e)
  e.valid = true
  e._upgrade_target = e._upgrade_target or nil
  e._decon = e._decon or false
  e.to_be_upgraded = function() return e._upgrade_target ~= nil end
  e.get_upgrade_target = function() return e._upgrade_target and { name = e._upgrade_target } or nil end
  e.order_upgrade = function(spec)
    local tname = type(spec.target) == "table" and spec.target.name or spec.target
    if e.name == "assembling-machine-1" and tname == "transport-belt" then return false end
    e._upgrade_target = tname
    return true
  end
  e.cancel_upgrade = function()
    if not e._upgrade_target then return false end
    e._upgrade_target = nil
    return true
  end
  e.to_be_deconstructed = function() return e._decon end
  e.order_deconstruction = function()
    if e._decon then return false end
    e._decon = true
    return true
  end
  e.cancel_deconstruction = function() e._decon = false end
  e.destroy = function() e.valid = false end
  world_entities[#world_entities + 1] = e
  return e
end

local function in_area(pos, area)
  if not area then return true end
  return pos.x >= area[1][1] and pos.x <= area[2][1] and pos.y >= area[1][2] and pos.y <= area[2][2]
end

local function match_type(e, t)
  if not t then return true end
  if type(t) == "string" then return e.type == t end
  for _, v in ipairs(t) do if e.type == v then return true end end
  return false
end

local plan_surface = {
  name = "nauvis",
  can_place_entity = function(spec)
    return spec.build_check_type == defines.build_check_type.blueprint_ghost and spec.name ~= "blocked-entity"
  end,
  create_entity = function(spec)
    if spec.name ~= "entity-ghost" then error("plan_build must never create non-ghost entities") end
    return add_ent({
      name = "entity-ghost",
      type = "entity-ghost",
      ghost_name = spec.inner_name,
      position = spec.position,
      direction = spec.direction or 0,
      recipe = spec.recipe,
      force = spec.force,
      prototype = { mineable_properties = { minable = true } },
    })
  end,
  find_entities_filtered = function(filter)
    local out = {}
    for _, e in ipairs(world_entities) do
      if e.valid
        and in_area(e.position, filter.area)
        and (not filter.force or e.force == filter.force)
        and (not filter.name or e.name == filter.name)
        and match_type(e, filter.type)
        and (not filter.to_be_deconstructed or e.to_be_deconstructed())
      then
        out[#out + 1] = e
      end
    end
    return out
  end,
  count_entities_filtered = function(filter)
    local n = 0
    for _, e in ipairs(world_entities) do
      if e.valid and in_area(e.position, filter.area)
        and (not filter.force or e.force == filter.force)
        and match_type(e, filter.type)
      then n = n + 1 end
    end
    return n
  end,
}

mock_force.logistic_networks = {
  nauvis = {
    {
      valid = true,
      cells = { {}, {} },
      available_construction_robots = 42,
      all_construction_robots = 50,
      available_logistic_robots = 10,
      all_logistic_robots = 20,
      providers = { {} },
      requesters = { {}, {} },
    },
  },
}

active_companion = {
  valid = true,
  position = { x = 0, y = 0 },
  surface = plan_surface,
  force = mock_force,
  allow_dispatching_robots = true,
  logistic_cell = { valid = true, construction_radius = 15, stationed_construction_robot_count = 10 },
}

package.loaded["scripts.blueprint"] = {
  resolve_for_build = function()
    return {
      label = "Mini Print",
      entities = {
        { name = "transport-belt", item = "transport-belt", position = { x = 0, y = 0 }, direction = 0 },
        { name = "transport-belt", item = "transport-belt", position = { x = 1, y = 0 }, direction = 0 },
      },
      skipped = {},
    }
  end,
  resolve_string_for_build = function()
    return {
      label = "String Print",
      entities = {
        { name = "assembling-machine-1", item = "assembling-machine-1", position = { x = 0, y = 0 }, direction = 0, recipe = "iron-gear-wheel" },
      },
      skipped = {},
    }
  end,
}

local plans = require("scripts.plans")

do
  -- Put a tree at (10, 10) and two real belts at (5, 5), (6, 5)
  local tree = add_ent({ name = "tree-01", type = "tree", position = { x = 10, y = 10 }, force = "neutral", prototype = { mineable_properties = { minable = true } } })
  local belt1 = add_ent({ name = "transport-belt", type = "transport-belt", position = { x = 5, y = 5 }, force = mock_force, prototype = { mineable_properties = { minable = true } } })
  local belt2 = add_ent({ name = "fast-transport-belt", type = "transport-belt", position = { x = 6, y = 5 }, force = mock_force, prototype = { mineable_properties = { minable = true } } })
  add_ent({ name = "roboport", type = "roboport", position = { x = 0, y = 0 }, force = mock_force, prototype = { mineable_properties = { minable = true } } })

  -- Explicit steps: places ghost + marks obstructing tree when force_build=true
  local pb = plans.plan_build({
    steps = {
      { item = "transport-belt", position = { x = 10, y = 10 }, direction = 4 },
      { entity = "character", position = { x = 11, y = 10 } }, -- rejected
    },
  })
  check(pb.placed == 1 and pb.failed == 1 and pb.obstacles_marked == 1 and tree.to_be_deconstructed(),
    "plans: plan_build places ghost, marks tree obstacle, rejects character ghost")

  -- Blueprint label + rotation (direction=4 rotates (1,0) -> (0,1))
  local pb2 = plans.plan_build({ label = "Mini Print", anchor = { x = 20, y = 20 }, direction = 4 })
  check(pb2.placed == 2 and pb2.failed == 0, "plans: plan_build stamps blueprint label as ghosts")

  -- Blueprint string
  local pb3 = plans.plan_build({ blueprint_string = "0eNqrVkrKKU0tKMrMKw==", anchor = { x = 25, y = 25 } })
  check(pb3.placed == 1, "plans: plan_build stamps blueprint export string as ghosts")

  -- Upgrade AND downgrade via plan_upgrade
  local up = plans.plan_upgrade({ from = "transport-belt", to = "fast-transport-belt", center = { x = 5, y = 5 }, radius = 5 })
  check(up.ordered == 1 and belt1.to_be_upgraded() and belt1.get_upgrade_target().name == "fast-transport-belt",
    "plans: plan_upgrade marks tier upgrade")
  local down = plans.plan_upgrade({ from = "fast-transport-belt", to = "transport-belt", center = { x = 5, y = 5 }, radius = 5 })
  check(down.ordered == 1 and belt2.to_be_upgraded() and belt2.get_upgrade_target().name == "transport-belt",
    "plans: plan_upgrade marks tier downgrade")
  check_err(function()
    plans.plan_upgrade({ from = "transport-belt", to = "transport-belt", center = { x = 5, y = 5 }, radius = 5 })
  end, "identical", "plans: plan_upgrade rejects no-op")

  -- Consent-gated robot deconstruction
  check_err(function()
    plans.plan_deconstruct({ confirm = false, center = { x = 5, y = 5 }, radius = 5 })
  end, "consent", "plans: plan_deconstruct enforces confirm=true")
  local dec = plans.plan_deconstruct({ confirm = true, center = { x = 5, y = 5 }, radius = 5, names = { "fast-transport-belt" } })
  check(dec.marked == 1 and belt2.to_be_deconstructed() and not belt1.to_be_deconstructed(),
    "plans: plan_deconstruct marks only filtered buildings")

  -- plan_status summarizes ghosts, upgrades, deconstructions, and logistic networks
  local st = plans.plan_status({ center = { x = 10, y = 10 }, radius = 30 })
  check(st.ghosts_total == 4 and st.upgrades_total == 2 and st.deconstructions_total == 2,
    "plans: plan_status counts ghosts, upgrades/downgrades, and deconstructions")
  check(st.roboports_in_area == 1 and #st.networks == 1 and st.networks[1].available_construction_robots == 42,
    "plans: plan_status reports roboports and network robot counts")
  check(st.personal_roboport ~= nil and st.personal_roboport.stationed_construction_robots == 10,
    "plans: plan_status reports personal roboport status")

  -- cancel_plan clears upgrades, then deconstructions, then ghosts
  local c1 = plans.cancel_plan({ kind = "upgrades", center = { x = 5, y = 5 }, radius = 5 })
  check(c1.upgrades_cancelled == 2 and not belt1.to_be_upgraded() and not belt2.to_be_upgraded(),
    "plans: cancel_plan kind=upgrades cancels upgrade and downgrade orders")
  local c2 = plans.cancel_plan({ kind = "all", center = { x = 10, y = 10 }, radius = 30 })
  check(c2.ghosts_removed == 4 and c2.deconstructions_cancelled == 2,
    "plans: cancel_plan kind=all clears remaining ghosts and deconstructions")
end

-- ------------------------------------------------------------ configure.lua & research.lua tests

_G.defines.inventory.chest = 10
_G.defines.inventory.cargo_wagon = 11
_G.defines.logistic_member_index = { logistic_container = 20 }

local configure = require("scripts.configure")
local research = require("scripts.research")

do
  local bar_val = nil
  local chest_inv = setmetatable({
    supports_bar = function() return true end,
    set_bar = function(v) bar_val = v end,
    get_bar = function() return bar_val or 49 end,
  }, { __len = function() return 48 end })
  local slots = {}
  local section
  section = {
    valid = true,
    filters_count = 0,
    clear_slot = function(i) slots[i] = nil end,
    set_slot = function(i, f) slots[i] = f; section.filters_count = math.max(section.filters_count, i) end,
  }
  local lpoint = {
    valid = true,
    trash_not_requested = false,
    get_section = function(idx) return idx == 1 and section or nil end,
  }
  local chest = add_ent({
    name = "requester-chest", type = "logistic-container", position = { x = 50, y = 50 }, force = mock_force,
    get_inventory = function(id) return id == 10 and chest_inv or nil end,
    get_logistic_point = function() return lpoint end,
  })
  local splitter = add_ent({
    name = "splitter", type = "splitter", position = { x = 55, y = 50 }, force = mock_force,
    splitter_input_priority = "none", splitter_output_priority = "none", splitter_filter = nil,
  })
  local ins_filters = {}
  local inserter = add_ent({
    name = "inserter", type = "inserter", position = { x = 60, y = 50 }, force = mock_force,
    filter_slot_count = 5, use_filters = false, inserter_filter_mode = "whitelist", inserter_stack_size_override = 0,
    set_filter = function(i, v) ins_filters[i] = v end,
  })

  local rc = configure.configure_entity({
    position = { x = 50, y = 50 },
    inventory_slots = 3,
    logistic_requests = { { name = "iron-plate", min = 200, max = 400 } },
    trash_not_requested = true,
  })
  check(bar_val == 4 and slots[1].value.name == "iron-plate" and slots[1].min == 200 and slots[1].max == 400 and lpoint.trash_not_requested,
    "configure: sets chest slot limit (1-based bar=slots+1), logistic requests, and trash_not_requested")
  check(#rc.applied == 3, "configure: reports all 3 chest updates")

  configure.configure_entity({ position = { x = 50, y = 50 }, clear_bar = true })
  check(bar_val == nil, "configure: clear_bar removes inventory slot limit")

  configure.configure_entity({
    position = { x = 55, y = 50 },
    splitter = { input_priority = "left", output_priority = "right", filter = "iron-plate" },
  })
  check(splitter.splitter_input_priority == "left" and splitter.splitter_output_priority == "right" and splitter.splitter_filter == "iron-plate",
    "configure: sets splitter priorities and filter")

  configure.configure_entity({
    position = { x = 60, y = 50 },
    inserter = { filters = { "iron-plate" }, filter_mode = "blacklist", stack_size = 2 },
  })
  check(inserter.use_filters and ins_filters[1] == "iron-plate" and inserter.inserter_filter_mode == "blacklist" and inserter.inserter_stack_size_override == 2,
    "configure: sets inserter filters, mode, and stack size override")

  -- Research list + cancel_research
  local tech_auto = { name = "automation", researched = false, enabled = true, prerequisites = {}, research_unit_count = 10, research_unit_ingredients = { { name = "automation-science-pack", amount = 1 } }, research_unit_energy = 600, order = "a", prototype = {} }
  local tech_logi = { name = "logistics", researched = false, enabled = true, prerequisites = {}, research_unit_count = 20, research_unit_ingredients = { { name = "automation-science-pack", amount = 1 } }, research_unit_energy = 900, order = "b", prototype = {} }
  local tech_steel = { name = "steel-processing", researched = false, enabled = true, prerequisites = {}, research_unit_count = 50, research_unit_ingredients = { { name = "automation-science-pack", amount = 1 } }, research_unit_energy = 300, order = "c", prototype = {} }
  mock_force.technologies = { automation = tech_auto, logistics = tech_logi, ["steel-processing"] = tech_steel }
  mock_force.current_research = tech_auto
  mock_force.research_progress = 0.42
  mock_force.research_queue = { tech_auto, tech_logi }

  local lt = research.list_technologies({ status = "available" })
  check(lt.current == "automation" and lt.progress == 42 and #lt.queue == 2 and #lt.techs == 1 and lt.techs[1].name == "steel-processing",
    "research: list_technologies reports queue, active progress, and available techs")
  check_err(function() research.cancel_research({ technology = "automation" }) end, "in progress",
    "research: cancel_research refuses in-progress head")
  local cr = research.cancel_research({ technology = "logistics" })
  check(cr.cancelled == "logistics" and #cr.queue == 1 and cr.queue[1] == "automation",
    "research: cancel_research dequeues queued technology cleanly")
end

-- ------------------------------------------------------------ router.lua & alerts.lua tests

_G.storage = { vision = { explored = {}, start_granted = {} }, companions = {} }
_G.game.tick = 100
_G.prototypes.entity["underground-belt"] = { name = "underground-belt", type = "underground-belt", max_underground_distance = 5 }
_G.prototypes.entity["pipe"] = { name = "pipe", type = "pipe" }
_G.prototypes.entity["pipe-to-ground"] = { name = "pipe-to-ground", type = "pipe-to-ground", max_underground_distance = 10 }

package.loaded["scripts.vision"] = {
  is_known = function() return true end,
  filter_known = function(list) return list end,
}
package.loaded["scripts.tasks"] = {
  enqueue = function(p) return { task_id = 77, companion = "AI", kind = p.task.type } end,
}

-- Surface with an impassable vertical wall along x=4 from y=-20..20 so router MUST use undergrounds!
local route_surface = {
  name = "nauvis",
  index = 1,
  can_place_entity = function(spec)
    local tx = math.floor(spec.position.x)
    return tx ~= 4
  end,
  count_entities_filtered = function() return 0 end,
  find_entities_filtered = function() return {} end,
}
active_companion = {
  valid = true,
  position = { x = 0, y = 0 },
  surface = route_surface,
  force = { name = "player", index = 1 },
}

local router = require("scripts.router")

do
  local rb = router.route_belt({ from = { x = 1, y = 0 }, to = { x = 7, y = 0 }, mode = "plan" })
  check(rb.step_count > 0 and rb.underground_pairs == 1 and rb.item_bill["underground-belt"] == 2,
    "router: route_belt jumps impassable wall with 1 underground-belt pair")
  local rp = router.route_pipe({ from = { x = 1, y = 0 }, to = { x = 7, y = 0 }, mode = "plan" })
  check(rp.step_count > 0 and rp.underground_pairs == 1 and rp.item_bill["pipe-to-ground"] == 2,
    "router: route_pipe jumps impassable wall with 1 pipe-to-ground pair")
end

-- Ambient alerts delta test
_G.defines.entity_status = { working = 1, no_power = 2, full_output = 3, no_ingredients = 4, item_ingredient_shortage = 5 }
_G.defines.alert_type = { entity_under_attack = 1, no_material_for_construction = 2, not_enough_construction_robots = 3 }
package.loaded["scripts.perceive"] = { power_summary = function() return nil end }
local current_no_power = 0
local current_cycle_noise = 0
local mock_alerts = {}
_G.game.connected_players = {
  {
    force = active_companion.force,
    get_alerts = function() return { [1] = mock_alerts } end,
  },
}
route_surface.find_entities_filtered = function()
  local out = {}
  for i = 1, current_no_power do
    out[#out + 1] = { valid = true, type = "assembling-machine", status = 2 }
  end
  for i = 1, current_cycle_noise do
    out[#out + 1] = { valid = true, type = "assembling-machine", status = 3 }
    out[#out + 1] = { valid = true, type = "furnace", status = 4 }
    out[#out + 1] = { valid = true, type = "assembling-machine", status = 5 }
  end
  return out
end
local alerts_mod = require("scripts.alerts")

do
  -- First call sets baseline (silent)
  check(alerts_mod.line("AI") == nil, "alerts: initial call establishes baseline silently")
  -- Oscillating robot-queue alerts and normal machine-cycle statuses stay silent
  mock_alerts = { [2] = { {}, {}, {} }, [3] = { {}, {} } }
  current_cycle_noise = 12
  _G.game.tick = 200
  check(alerts_mod.line("AI") == nil, "alerts: noisy robot-queue and machine-cycle statuses stay silent")
  -- Urgent attack alert fires on positive delta
  mock_alerts[1] = { {}, {} }
  _G.game.tick = 260
  local atk = alerts_mod.line("AI")
  check(atk ~= nil and atk:find("entity-under-attack 2 (+2 since last call)", 1, true) ~= nil,
    "alerts: urgent attack alert fires on increase")
  -- Expiry of attack alert (2 -> 0) stays silent
  mock_alerts[1] = nil
  _G.game.tick = 320
  check(alerts_mod.line("AI") == nil, "alerts: expired combat alert stays silent (no -N spam)")
  -- Sudden power outage triggers ALERTS line immediately!
  current_no_power = 5
  _G.game.tick = 380
  local l = alerts_mod.line("AI")
  check(l ~= nil and l:find("no-power 5 (+5 since last call)", 1, true) ~= nil,
    "alerts: power outage delta surfaces ALERTS line automatically")
  -- Next call at same count is silent again
  _G.game.tick = 440
  check(alerts_mod.line("AI") == nil, "alerts: returns to silence once steady")
end

print(failures == 0 and "\nALL TESTS PASSED" or ("\n" .. failures .. " FAILURES"))
os.exit(failures == 0 and 0 or 1)
