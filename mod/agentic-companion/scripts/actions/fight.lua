-- fight: anchored area combat for companions on foot or inside a vehicle
-- (car / tank). Supports range-holding / kiting against melee enemies and safe
-- retreat toward the force spawn point (never toward a Remote View camera).
local companion = require("scripts.companion")
local equipment = require("scripts.equipment")
local walk = require("scripts.actions.walk")

local M = {}

local ENEMY_TYPES = { "unit", "unit-spawner", "turret" }
local DEFAULT_RADIUS = 20
local MAX_RADIUS = 45
local DEFAULT_FLEE_BELOW = 0.3

local function stop_shooting(c)
  pcall(function()
    c.shooting_state = { state = defines.shooting.not_shooting }
  end)
end

local function stop_vehicle(c)
  pcall(function()
    c.riding_state = {
      acceleration = defines.riding.acceleration.nothing,
      direction = defines.riding.direction.straight,
    }
  end)
end

local function vehicle_gun_range(v)
  local range = 18
  pcall(function()
    local guns = v.prototype.guns
    local idx = v.selected_gun_index or 1
    if guns then
      local i = 0
      for _, g in pairs(guns) do
        i = i + 1
        if i == idx and g.attack_parameters and type(g.attack_parameters.range) == "number" then
          range = g.attack_parameters.range
          break
        end
      end
    end
  end)
  return range
end

local function vehicle_ammo(v)
  local n = 0
  pcall(function()
    local inv = v.get_inventory(defines.inventory.car_ammo)
    if inv then
      for i = 1, #inv do
        if inv[i].valid_for_read then n = n + inv[i].count end
      end
    end
  end)
  return n
end

local function gun_range(c)
  if c.vehicle and c.vehicle.valid then
    return vehicle_gun_range(c.vehicle)
  end
  local range = 15
  local name = equipment.current_gun(c)
  if name then
    pcall(function()
      local ap = prototypes.item[name].attack_parameters
      if ap and type(ap.range) == "number" then range = ap.range end
    end)
  end
  return range
end

local function total_ammo(c)
  if c.vehicle and c.vehicle.valid then
    return vehicle_ammo(c.vehicle)
  end
  local n = 0
  pcall(function()
    local inv = c.get_inventory(defines.inventory.character_ammo)
    if inv then
      for i = 1, #inv do
        if inv[i].valid_for_read then n = n + inv[i].count end
      end
    end
  end)
  return n
end

local function kills_phrase(n)
  return string.format("%d kill%s", n, n == 1 and "" or "s")
end

local function safe_retreat_point(c)
  local sp = c.force.get_spawn_position(c.surface)
  local p = game.connected_players[1]
  -- Never retreat toward a Remote View camera (it may hover over a biter nest);
  -- only use a connected player's physical character if they are controlling it.
  if p and p.character and p.character.valid and p.controller_type == defines.controllers.character then
    return { x = p.character.position.x, y = p.character.position.y }
  end
  return { x = sp.x, y = sp.y }
end

local function kite_direction(from, away_from)
  local dx, dy = from.x - away_from.x, from.y - away_from.y
  local angle = math.atan2(dy, dx)
  -- Convert screen angle (0=E, pi/2=S) into 8-way Factorio defines.direction.
  local oct = math.floor(((angle / math.pi) * 4) + 0.5) % 8
  local map = {
    [0] = defines.direction.east,
    [1] = defines.direction.southeast,
    [2] = defines.direction.south,
    [3] = defines.direction.southwest,
    [4] = defines.direction.west,
    [5] = defines.direction.northwest,
    [6] = defines.direction.north,
    [7] = defines.direction.northeast,
  }
  return map[oct] or defines.direction.north
end

local function desired_orientation(from, to)
  return (math.atan2(to.x - from.x, -(to.y - from.y)) / (2 * math.pi)) % 1
end

local function steer_vehicle(c, v, dest, reverse)
  local diff = (desired_orientation(v.position, dest) - v.orientation + 0.5) % 1 - 0.5
  local steer = defines.riding.direction.straight
  if diff > 0.02 then
    steer = defines.riding.direction.right
  elseif diff < -0.02 then
    steer = defines.riding.direction.left
  end
  c.riding_state = {
    acceleration = reverse and defines.riding.acceleration.reversing or defines.riding.acceleration.accelerating,
    direction = steer,
  }
end

function M.start(task)
  local c = companion.require_companion()
  local in_vehicle = c.vehicle and c.vehicle.valid
  if not in_vehicle then
    local gun = equipment.current_gun(c)
    if not gun then
      error("equip a gun first — I have none. Give me e.g. a pistol and use equip (or board a tank/car)")
    end
  end
  if total_ammo(c) == 0 then
    error("no ammo loaded for my " .. (in_vehicle and c.vehicle.name or equipment.current_gun(c)) .. " — load ammo first")
  end
  task.radius = math.min(tonumber(task.radius) or DEFAULT_RADIUS, MAX_RADIUS)
  task.flee_below = tonumber(task.flee_below) or DEFAULT_FLEE_BELOW
  local anchor = (task.target and type(task.target.x) == "number") and task.target or c.position
  task._fight = {
    anchor = { x = anchor.x, y = anchor.y },
    kills = 0,
    range = gun_range(c),
    engaged = false,
  }
end

local function pick_target(c, f, radius)
  local best, best_d
  for _, e in ipairs(c.surface.find_entities_filtered({
    type = ENEMY_TYPES,
    force = game.forces.enemy,
    position = f.anchor,
    radius = radius,
  })) do
    if e.valid then
      local dx, dy = e.position.x - c.position.x, e.position.y - c.position.y
      local d = dx * dx + dy * dy
      if not best or d < best_d then
        best, best_d = e, d
      end
    end
  end
  return best
end

function M.tick(task)
  local c = companion.get()
  if not c then
    return { status = "failed", detail = "the companion character is gone" }
  end
  local f = task._fight
  local v = (c.vehicle and c.vehicle.valid) and c.vehicle or nil
  local body = v or c

  local max_health = 250
  pcall(function() max_health = body.max_health end)
  if (body.health or 0) / max_health < task.flee_below then
    stop_shooting(c)
    local dest = safe_retreat_point(c)
    if v then
      local dx, dy = dest.x - v.position.x, dest.y - v.position.y
      if dx * dx + dy * dy < 100 then
        stop_vehicle(c)
        return {
          status = "done",
          detail = string.format("retreated in %s at low health after %s", v.name, kills_phrase(f.kills)),
        }
      end
      steer_vehicle(c, v, dest, false)
      return nil
    end
    if not f.retreat then
      f.retreat = {}
      walk.begin(f.retreat, c, dest, 3)
    end
    local r = walk.step(f.retreat, c, task.id)
    if r == "arrived" or type(r) == "table" then
      return {
        status = "done",
        detail = string.format("retreated at low health after %s — patch me up before the next fight",
          kills_phrase(f.kills)),
      }
    end
    return nil
  end

  local target = f.target
  if not (target and target.valid) then
    if f.engaged then
      f.kills = f.kills + 1
      f.engaged = false
    end
    target = pick_target(c, f, task.radius)
    f.target = target
    f.walk = nil
    if not target then
      stop_shooting(c)
      if v then stop_vehicle(c) end
      return { status = "done", detail = string.format("area cleared — %s", kills_phrase(f.kills)) }
    end
  end

  if total_ammo(c) == 0 then
    stop_shooting(c)
    if v then stop_vehicle(c) end
    return {
      status = "failed",
      detail = string.format("out of ammo after %s — enemies remain, bring me more ammo", kills_phrase(f.kills)),
    }
  end

  f.range = gun_range(c)
  local dx, dy = target.position.x - body.position.x, target.position.y - body.position.y
  local dist = math.sqrt(dx * dx + dy * dy)

  if dist > f.range - 1 then
    stop_shooting(c)
    if v then
      steer_vehicle(c, v, target.position, false)
      return nil
    end
    if not f.walk or not f.walk_goal
      or math.abs(f.walk_goal.x - target.position.x) + math.abs(f.walk_goal.y - target.position.y) > 3 then
      f.walk = {}
      f.walk_goal = { x = target.position.x, y = target.position.y }
      walk.begin(f.walk, c, f.walk_goal, math.max(f.range - 2, 2))
    end
    local r = walk.step(f.walk, c, task.id)
    if type(r) == "table" then
      f.target = nil
      f.walk = nil
    elseif r == "arrived" then
      f.walk = nil
    end
    return nil
  end

  -- Kiting: if a melee enemy closes too near while we have range, back off
  -- while continuing to fire!
  local kite_dist = math.min(f.range * 0.45, 7)
  if dist < kite_dist and target.type == "unit" then
    if v then
      steer_vehicle(c, v, target.position, true)
    else
      c.walking_state = { walking = true, direction = kite_direction(c.position, target.position) }
    end
  else
    if v then stop_vehicle(c) else c.walking_state = { walking = false } end
  end

  f.engaged = true
  c.shooting_state = {
    state = defines.shooting.shooting_enemies,
    position = { x = target.position.x, y = target.position.y },
  }
  return nil
end

return M
