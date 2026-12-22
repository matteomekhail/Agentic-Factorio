-- Offline unit tests for scripts/circuit.lua & configure_entity circuit extensions:
--   connect_wire (red/green/copper, combinator input/output, disconnect, reach guard)
--   read_circuit (wire neighbors, live red/green signals, behavior summary)
--   configure_entity: constant/arithmetic/decider/selector combinators,
--     inserter/belt/roboport circuit & logistic behaviors, train_stop, wagon filters
-- Run: lua tests/mod/circuit_test.lua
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
  wire_connector_id = {
    circuit_red = 1,
    circuit_green = 2,
    combinator_input_red = 1,
    combinator_input_green = 2,
    combinator_output_red = 3,
    combinator_output_green = 4,
    pole_copper = 5,
    power_switch_left_copper = 5,
    power_switch_right_copper = 6,
  },
  wire_origin = { player = 1, script = 2 },
  inventory = { chest = 10, cargo_wagon = 11 },
  logistic_member_index = { logistic_container = 20, character_requester = 21 },
  control_behavior = {
    inserter = { hand_read_mode = { pulse = 0, hold = 1 } },
    transport_belt = { content_read_mode = { pulse = 0, hold = 1, entire_belt_hold = 2 } },
    roboport = { read_items_mode = { none = 0, logistics = 1, missing_requests = 2 } },
    mining_drill = { resource_read_mode = { this_miner = 0, entire_patch = 1 } },
    rocket_silo = { read_mode = { none = 0, logistic_inventory = 1, orbital_requests = 2 } },
  },
}

_G.prototypes = {
  item = {
    ["iron-plate"] = { name = "iron-plate" },
    ["iron-ore"] = { name = "iron-ore" },
    ["construction-robot"] = { name = "construction-robot" },
    ["repair-pack"] = { name = "repair-pack" },
    ["stone-wall"] = { name = "stone-wall" },
  },
  fluid = {
    ["heavy-oil"] = { name = "heavy-oil" },
    ["light-oil"] = { name = "light-oil" },
  },
  virtual_signal = {
    ["signal-A"] = { name = "signal-A" },
    ["signal-B"] = { name = "signal-B" },
    ["signal-L"] = { name = "signal-L" },
    ["signal-C"] = { name = "signal-C" },
    ["signal-T"] = { name = "signal-T" },
    ["signal-everything"] = { name = "signal-everything" },
  },
}

local entities = {}
local mock_force = { name = "player" }

local function make_connector(owner, id)
  local wc = { valid = true, owner = owner, wire_connector_id = id, network_id = 0, connections = {} }
  wc.connect_to = function(other)
    local dx = owner.position.x - other.owner.position.x
    local dy = owner.position.y - other.owner.position.y
    if dx * dx + dy * dy > 100 then return false end -- 10-tile reach stub
    for _, c in ipairs(wc.connections) do
      if c.target == other then return false end
    end
    local net = math.max(wc.network_id, other.network_id, 10 + id)
    wc.network_id, other.network_id = net, net
    wc.connections[#wc.connections + 1] = { target = other }
    other.connections[#other.connections + 1] = { target = wc }
    return true
  end
  wc.disconnect_from = function(other)
    local removed = false
    for i = #wc.connections, 1, -1 do
      if wc.connections[i].target == other then table.remove(wc.connections, i) removed = true end
    end
    for i = #other.connections, 1, -1 do
      if other.connections[i].target == wc then table.remove(other.connections, i) end
    end
    return removed
  end
  return wc
end

local function make_entity(spec)
  local connectors = {}
  local cb = spec.cb or {}
  local e = {
    valid = true,
    name = spec.name,
    type = spec.type,
    position = spec.position,
    force = mock_force,
    backer_name = spec.backer_name,
    trains_limit = spec.trains_limit or 4294967295,
    train_stop_priority = spec.train_stop_priority or 50,
    get_wire_connector = function(id)
      connectors[id] = connectors[id] or make_connector(nil, id)
      return connectors[id]
    end,
    get_or_create_control_behavior = function() return cb end,
    get_control_behavior = function() return cb end,
    get_circuit_network = function(id)
      return spec.networks and spec.networks[id] or nil
    end,
    get_inventory = spec.get_inventory or function() return nil end,
  }
  e.get_wire_connector = function(id)
    if not connectors[id] then
      local c = make_connector(e, id)
      connectors[id] = c
    end
    return connectors[id]
  end
  entities[#entities + 1] = e
  return e, cb
end

local mock_surface = {
  name = "nauvis",
  find_entities_filtered = function(filter)
    local out = {}
    local p, r = filter.position, filter.radius or 1.5
    for _, e in ipairs(entities) do
      local dx, dy = e.position.x - p.x, e.position.y - p.y
      if dx * dx + dy * dy <= r * r and (not filter.force or e.force == filter.force) then
        out[#out + 1] = e
      end
    end
    return out
  end,
}

local active_companion = { valid = true, surface = mock_surface, force = mock_force, position = { x = 0, y = 0 } }
package.loaded["scripts.companion"] = {
  DEFAULT = "AI",
  context = function() return "AI" end,
  get = function() return active_companion end,
  require_companion = function() return active_companion end,
}
_G.game = { connected_players = {} }

local circuit = require("scripts.circuit")
local configure = require("scripts.configure")

-- 1. Signal & condition parsing
do
  local s1 = circuit.parse_signal("iron-plate")
  local s2 = circuit.parse_signal("heavy-oil")
  local s3 = circuit.parse_signal("signal-A")
  check(s1.type == "item" and s2.type == "fluid" and s3.type == "virtual",
    "circuit: auto-resolves item, fluid, and virtual signal types")
  local c1 = circuit.parse_condition({ first_signal = "heavy-oil", comparator = ">=", second_signal = "light-oil" })
  check(c1.comparator == "≥" and c1.first_signal.type == "fluid" and c1.second_signal.name == "light-oil",
    "circuit: normalizes ASCII >= comparator to Factorio ≥")
  check_err(function() circuit.parse_signal("not-a-real-signal") end, "unknown signal",
    "circuit: rejects unknown signal names")
end

-- 2. Entities & wiring (red/green, combinator input/output, disconnect, reach)
local cc_slots = {}
local cc_sec
cc_sec = {
  valid = true,
  filters_count = 0,
  filters = cc_slots,
  clear_slot = function(i) cc_slots[i] = nil end,
  set_slot = function(i, f) cc_slots[i] = f; cc_sec.filters_count = math.max(cc_sec.filters_count, i) end,
}
local cc, cc_cb = make_entity({
  name = "constant-combinator", type = "constant-combinator", position = { x = 0, y = 0 },
  cb = { enabled = true, get_section = function() return cc_sec end },
  networks = { [1] = { signals = { { signal = { type = "virtual", name = "signal-A" }, count = 50 } } } },
})
local ac, ac_cb = make_entity({
  name = "arithmetic-combinator", type = "arithmetic-combinator", position = { x = 3, y = 0 },
  networks = {
    [1] = { signals = { { signal = { type = "virtual", name = "signal-A" }, count = 50 } } },
    [3] = { signals = { { signal = { type = "virtual", name = "signal-B" }, count = 100 } } },
  },
})
local dc, dc_cb = make_entity({
  name = "decider-combinator", type = "decider-combinator", position = { x = 6, y = 0 },
})
local far_pole = make_entity({
  name = "medium-electric-pole", type = "electric-pole", position = { x = 50, y = 0 },
})

do
  local w = circuit.connect_wire({
    connections = {
      { from = { x = 0, y = 0 }, to = { x = 3, y = 0 }, wire = "red", to_side = "input" },
      { from = { x = 3, y = 0 }, to = { x = 6, y = 0 }, wire = "red", from_side = "output", to_side = "input" },
    },
  })
  check(w.ok_count == 2 and w.failed_count == 0, "connect_wire: batch wires constant -> arith[in] & arith[out] -> decider[in]")

  check_err(function()
    circuit.connect_wire({ from = { x = 0, y = 0 }, to = { x = 50, y = 0 }, wire = "red" })
  end, "wire reach", "connect_wire: enforces Factorio wire reach")

  local rc = circuit.read_circuit({ position = { x = 3, y = 0 } })
  check(rc.connections.input_red ~= nil and rc.connections.output_red ~= nil,
    "read_circuit: reports combinator input and output wire connections")
  check(rc.signals.red[1].name == "signal-A" and rc.output_signals.red[1].name == "signal-B" and rc.output_signals.red[1].count == 100,
    "read_circuit: reads both input and output circuit network signals")

  local disc = circuit.connect_wire({ from = { x = 0, y = 0 }, to = { x = 3, y = 0 }, wire = "red", to_side = "input", action = "disconnect" })
  check(disc.ok_count == 1 and disc.results[1].changed == true, "connect_wire: disconnects cleanly")
end

-- 3. Combinators via configure_entity
do
  configure.configure_entity({
    position = { x = 0, y = 0 },
    combinator = { enabled = true, signals = { { signal = "signal-A", count = 50 } } },
  })
  check(cc_cb.enabled and cc_slots[1].min == 50 and cc_slots[1].value.name == "signal-A",
    "configure: sets constant-combinator signals")

  configure.configure_entity({
    position = { x = 3, y = 0 },
    combinator = { first_signal = "signal-A", operation = "*", second_constant = 2, output_signal = "signal-B" },
  })
  check(ac_cb.parameters.operation == "*" and ac_cb.parameters.second_constant == 2 and ac_cb.parameters.output_signal.name == "signal-B",
    "configure: sets arithmetic-combinator parameters")

  configure.configure_entity({
    position = { x = 6, y = 0 },
    combinator = { first_signal = "signal-B", comparator = ">=", constant = 100, output_signal = "signal-L", copy_count_from_input = false, output_constant = 1 },
  })
  check(#dc_cb.parameters.conditions == 1 and dc_cb.parameters.conditions[1].comparator == "≥"
    and dc_cb.parameters.outputs[1].signal.name == "signal-L" and dc_cb.parameters.outputs[1].constant == 1,
    "configure: sets decider-combinator shorthand condition & output")
end

-- 4. Train stop, cargo wagon filters, inserter & roboport circuit behaviors
local stop, stop_cb = make_entity({
  name = "train-stop", type = "train-stop", position = { x = 0, y = 10 }, backer_name = "Old",
})
local ins, ins_cb = make_entity({
  name = "inserter", type = "inserter", position = { x = 5, y = 10 },
})
local rp, rp_cb = make_entity({
  name = "roboport", type = "roboport", position = { x = 10, y = 10 },
})
local wslots = {}
local wagon_inv = setmetatable({
  supports_filters = function() return true end,
  supports_bar = function() return true end,
  set_filter = function(i, name) wslots[i] = name end,
  get_filter = function(i) return wslots[i] end,
}, { __len = function() return 40 end })
local wagon = make_entity({
  name = "cargo-wagon", type = "cargo-wagon", position = { x = 15, y = 10 },
  get_inventory = function(id) return id == 11 and wagon_inv or nil end,
})

do
  configure.configure_entity({
    position = { x = 0, y = 10 },
    train_stop = {
      name = "Iron Outpost 1", trains_limit = 2, priority = 75,
      set_trains_limit = true, trains_limit_signal = "signal-L",
      read_trains_count = true, trains_count_signal = "signal-C",
    },
  })
  check(stop.backer_name == "Iron Outpost 1" and stop.trains_limit == 2 and stop.train_stop_priority == 75
    and stop_cb.set_trains_limit and stop_cb.trains_limit_signal.name == "signal-L",
    "configure: sets train_stop name, limit, priority, and circuit train limit")

  configure.configure_entity({
    position = { x = 5, y = 10 },
    circuit = {
      connect_to_logistic_network = true,
      logistic_condition = { first_signal = "construction-robot", comparator = "<", constant = 400 },
      enable_disable = true,
      circuit_condition = { first_signal = "iron-plate", comparator = "<", constant = 50 },
    },
  })
  check(ins_cb.connect_to_logistic_network and ins_cb.logistic_condition.constant == 400
    and ins_cb.circuit_enable_disable and ins_cb.circuit_condition.first_signal.name == "iron-plate",
    "configure: sets inserter logistic & circuit conditions")

  configure.configure_entity({
    position = { x = 10, y = 10 },
    circuit = { read_items_mode = "logistics", read_robot_stats = true },
  })
  check(rp_cb.read_items_mode == 1 and rp_cb.read_robot_stats == true,
    "configure: sets roboport logistics and robot stats read modes")

  configure.configure_entity({
    position = { x = 15, y = 10 },
    wagon_slot_counts = { ["repair-pack"] = 2, ["stone-wall"] = 4 },
  })
  check(wslots[1] == "repair-pack" and wslots[2] == "repair-pack" and wslots[3] == "stone-wall" and wslots[6] == "stone-wall" and wslots[7] == nil,
    "configure: assigns contiguous cargo-wagon slot filters via wagon_slot_counts")
end

print(failures == 0 and "\nALL TESTS PASSED" or ("\n" .. failures .. " FAILURES"))
os.exit(failures == 0 and 0 or 1)
