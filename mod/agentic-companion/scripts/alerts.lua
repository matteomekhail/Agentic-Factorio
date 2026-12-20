-- Ambient alerts: a one-line digest attached automatically by rpc.lua to tool
-- responses whenever alert/warning counts change (silent at steady state).
-- Combines Factorio's native alert bar (player.get_alerts when a player is
-- online: entity_destroyed, entity_under_attack, turret_out_of_ammo,
-- no_material_for_construction, train_no_path, ...) with force-wide machine
-- warning deltas on known ground (so headless servers get live warnings too).
--
-- Adapted from linsyking/factorio-mcp (MIT, forked from Agentic-Factorio).
local companion = require("scripts.companion")
local vision = require("scripts.vision")
local analyze = require("scripts.analyze")

local M = {}

local CACHE_TTL_TICKS = 30
local MAX_ITEMS = 6
local NEVER_TRIGGERS = { waiting_for_space_in_destination = true }

-- High-urgency native game alert types that always fire on any delta >= 1.
local GAME_ALERT_PRIORITY = {
  entity_destroyed = true,
  entity_under_attack = true,
  turret_out_of_ammo = true,
  turret_fire = true,
  train_no_path = true,
  train_out_of_fuel = true,
  not_enough_construction_robots = true,
  not_enough_repair_packs = true,
  no_material_for_construction = true,
  no_storage = true,
  fluid_mixing = true,
}

local function config()
  local c = storage.alerts_config
  if type(c) ~= "table" then
    c = { min_delta = 1, by_category = {} }
    storage.alerts_config = c
  end
  c.min_delta = c.min_delta or 1
  if type(c.by_category) ~= "table" then c.by_category = {} end
  return c
end

local function threshold(sname)
  local c = config()
  local over = c.by_category[sname]
  if type(over) == "number" then return over end
  return c.min_delta
end

local cache = {}

local function tally(surface, force)
  local status_names = analyze.status_names()
  local counts = {}

  -- 1. Force-wide machine warning statuses on known ground.
  for _, e in ipairs(vision.filter_known(surface.find_entities_filtered({ force = force }), surface, force)) do
    if e.valid and e.type ~= "character" then
      local ok, st = pcall(function() return e.status end)
      if ok and st ~= nil then
        local sname = status_names[st] or tostring(st)
        if analyze.PROBLEM_STATUSES[sname] and not analyze.WORKING[sname] then
          counts[sname] = (counts[sname] or 0) + 1
        end
      end
    end
  end

  -- 2. Native Factorio alert panel (when a player of this force is connected).
  local alert_names = {}
  for name, val in pairs(defines.alert_type or {}) do alert_names[val] = name end
  for _, p in ipairs(game.connected_players or {}) do
    if p.force == force then
      local ok, panel = pcall(function() return p.get_alerts({}) end)
      if ok and type(panel) == "table" and type(panel[surface.index]) == "table" then
        for type_id, list in pairs(panel[surface.index]) do
          local aname = alert_names[type_id]
          if aname and GAME_ALERT_PRIORITY[aname] and type(list) == "table" and #list > 0 then
            counts["alert:" .. aname] = #list
          end
        end
      end
      break
    end
  end

  return counts
end

local function current_counts(surface, force)
  local c = cache[surface.index]
  if not c or c.force ~= force.name or game.tick - c.tick > CACHE_TTL_TICKS then
    c = { tick = game.tick, force = force.name, counts = tally(surface, force) }
    cache[surface.index] = c
  end
  return c.counts
end

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

local function label(sname)
  return (sname:gsub("^alert:", ""):gsub("_", "-"))
end

-- Returns an "ALERTS: ..." digest line when anything changed since this
-- companion's last call, or nil when steady. Never raises.
function M.line(name)
  local ok, line = pcall(function()
    local who = name or companion.DEFAULT
    local c = companion.get(who)
    if not c then return nil end
    local counts = current_counts(c.surface, c.force)
    local seen = storage.alert_seen
    if not seen then
      seen = {}
      storage.alert_seen = seen
    end
    local mine = seen[who]
    if not mine then
      mine = {}
      seen[who] = mine
    end
    local surf = mine[c.surface.name]
    if not surf then
      -- First call establishes baseline silently, except active combat alerts
      -- which surface immediately so an agent hears an active raid on connect.
      mine[c.surface.name] = copy(counts)
      local urgent = {}
      for sname, n in pairs(counts) do
        if sname == "alert:entity_under_attack" or sname == "alert:entity_destroyed" or sname == "alert:turret_out_of_ammo" then
          urgent[#urgent + 1] = string.format("%s %d", label(sname), n)
        end
      end
      if #urgent > 0 then
        table.sort(urgent)
        return "ALERTS: " .. table.concat(urgent, ", ")
      end
      return nil
    end

    local items = {}
    for sname, n in pairs(counts) do
      local d = n - (surf[sname] or 0)
      local min_d = sname:sub(1, 6) == "alert:" and 1 or threshold(sname)
      if not NEVER_TRIGGERS[sname] and math.abs(d) >= min_d then
        items[#items + 1] = { sname = sname, n = n, d = d, urgent = sname:sub(1, 6) == "alert:" }
      end
    end
    for sname, n in pairs(surf) do
      local min_d = sname:sub(1, 6) == "alert:" and 1 or threshold(sname)
      if not NEVER_TRIGGERS[sname] and not counts[sname] and math.abs(n) >= min_d then
        items[#items + 1] = { sname = sname, n = 0, d = -n, urgent = sname:sub(1, 6) == "alert:" }
      end
    end
    mine[c.surface.name] = copy(counts)
    if #items == 0 then return nil end

    table.sort(items, function(a, b)
      if a.urgent ~= b.urgent then return a.urgent end
      if math.abs(a.d) ~= math.abs(b.d) then return math.abs(a.d) > math.abs(b.d) end
      return a.sname < b.sname
    end)

    local parts = {}
    for i, it in ipairs(items) do
      if i > MAX_ITEMS then
        parts[#parts + 1] = "+" .. (#items - MAX_ITEMS) .. " more"
        break
      end
      local d = string.format("%+d", it.d)
      if i == 1 then d = d .. " since last call" end
      parts[#parts + 1] = string.format("%s %d (%s)", label(it.sname), it.n, d)
    end
    local bp = counts["waiting_for_space_in_destination"]
    if bp and bp > 0 then
      parts[#parts + 1] = "waiting-for-space-in-destination " .. bp
    end
    return "ALERTS: " .. table.concat(parts, ", ")
  end)
  if ok then return line end
  return nil
end

function M.on_command(e)
  local args = {}
  for w in tostring((e and e.parameter) or ""):gmatch("%S+") do args[#args + 1] = w end
  local c = config()
  local usage = "usage: /alerts-threshold [category] <min |delta| 1-1000, or 'reset'>"
  local function number(s)
    local n = tonumber(s)
    if not n or n ~= math.floor(n) or n < 1 or n > 1000 then return nil end
    return n
  end
  if #args == 0 then
    local overs = {}
    for sname, n in pairs(c.by_category) do overs[#overs + 1] = label(sname) .. " " .. n end
    table.sort(overs)
    local extra = overs[1] and ("; overrides: " .. table.concat(overs, ", ")) or ""
    return "ALERTS thresholds: default |delta| >= " .. c.min_delta .. extra
  end
  if #args > 2 then return usage end
  if #args == 1 then
    local n = number(args[1])
    if not n then return usage end
    c.min_delta = n
    return "ALERTS: default threshold set to |delta| >= " .. n
  end
  local sname = args[1]:gsub("%-", "_")
  if not analyze.PROBLEM_STATUSES[sname] then
    return "unknown category '" .. args[1] .. "'"
  end
  if NEVER_TRIGGERS[sname] then
    return label(sname) .. " never triggers alerts (back-pressure summary only)"
  end
  if args[2] == "reset" or args[2] == "clear" then
    c.by_category[sname] = nil
    return "ALERTS: " .. label(sname) .. " override cleared"
  end
  local n = number(args[2])
  if not n then return usage end
  c.by_category[sname] = n
  return "ALERTS: " .. label(sname) .. " threshold set to |delta| >= " .. n
end

return M
