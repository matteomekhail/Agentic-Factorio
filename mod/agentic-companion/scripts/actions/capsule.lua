-- throw_capsule: throw a combat or utility capsule from the companion's main
-- inventory (grenade, cluster-grenade, poison-capsule, slowdown-capsule,
-- defender/distractor/destroyer-capsule, cliff-explosives) or consume a
-- use-on-self capsule (raw-fish healing). Approaches within throw range first
-- and consumes 1 real item from inventory.
local companion = require("scripts.companion")
local approach = require("scripts.actions.approach")

local M = {}

local function capsule_info(name)
  local proto = prototypes.item[name]
  if not proto then
    error("no item called '" .. tostring(name) .. "'")
  end
  local ok, ca = pcall(function() return proto.capsule_action end)
  if not ok or not ca then
    error(name .. " is not a capsule item (try grenade, poison-capsule, defender-capsule, cliff-explosives, or raw-fish)")
  end
  local ap = ca.attack_parameters
  local range = (ap and type(ap.range) == "number") and ap.range or 15
  local cooldown = (ap and type(ap.cooldown) == "number") and ap.cooldown or 30
  local projectile = nil
  pcall(function()
    local act = ap and ap.ammo_type and ap.ammo_type.action
    local first = act and act[1]
    local del = first and first.action_delivery and first.action_delivery[1]
    if del and del.type == "projectile" then
      projectile = del.projectile
    end
  end)
  return {
    type = ca.type,
    range = range,
    cooldown = math.max(10, math.floor(cooldown)),
    projectile = projectile,
  }
end

function M.start(task)
  local c = companion.require_companion()
  if type(task.item) ~= "string" or task.item == "" then
    error('throw_capsule requires item = <capsule item name>, e.g. "grenade", "poison-capsule", "defender-capsule", "raw-fish"')
  end
  local info = capsule_info(task.item)
  if info.type ~= "use-on-self" then
    local t = task.target
    if type(t) ~= "table" or type(t.x) ~= "number" or type(t.y) ~= "number" then
      error("throw_capsule requires target = {x, y} for thrown capsules")
    end
    if not info.projectile then
      error(task.item .. " does not have a throwable projectile action")
    end
  end
  local count = math.max(1, math.min(math.floor(tonumber(task.count) or 1), 20))
  if c.get_item_count(task.item) == 0 then
    error("I don't have any " .. task.item .. " in my inventory — craft or collect some first")
  end
  task._cap = {
    info = info,
    count = count,
    thrown = 0,
    next_tick = game.tick,
  }
end

function M.tick(task)
  local c = companion.get()
  if not c then
    return { status = "failed", detail = "the companion character is gone" }
  end
  local s = task._cap
  if game.tick < s.next_tick then return nil end

  if s.info.type == "use-on-self" then
    if c.get_item_count(task.item) == 0 then
      if s.thrown == 0 then
        return { status = "failed", detail = "out of " .. task.item }
      end
      return { status = "done", detail = string.format("used %dx %s", s.thrown, task.item) }
    end
    local max_hp = 250
    pcall(function() max_hp = c.max_health end)
    c.remove_item({ name = task.item, count = 1 })
    c.health = math.min(max_hp, (c.health or max_hp) + 80)
    s.thrown = s.thrown + 1
    s.next_tick = game.tick + s.info.cooldown
    if s.thrown >= s.count or c.health >= max_hp then
      return {
        status = "done",
        detail = string.format("used %dx %s (health %d/%d)", s.thrown, task.item, math.floor(c.health), math.floor(max_hp)),
      }
    end
    return nil
  end

  local reached = approach.ensure(task, c, task.target, math.max(s.info.range - 1, 2))
  if type(reached) == "table" then return reached end
  if reached ~= "ok" then return nil end

  if c.get_item_count(task.item) == 0 then
    if s.thrown == 0 then
      return { status = "failed", detail = "out of " .. task.item }
    end
    return {
      status = "done",
      detail = string.format("threw %dx %s at (%.1f, %.1f)", s.thrown, task.item, task.target.x, task.target.y),
    }
  end

  local created = c.surface.create_entity({
    name = s.info.projectile,
    position = c.position,
    force = c.force,
    source = c,
    target = task.target,
    speed = 0.5,
  })
  if not created then
    return { status = "failed", detail = "failed to launch " .. task.item .. " projectile" }
  end
  c.remove_item({ name = task.item, count = 1 })
  s.thrown = s.thrown + 1
  s.next_tick = game.tick + s.info.cooldown
  if s.thrown >= s.count then
    return {
      status = "done",
      detail = string.format("threw %dx %s at (%.1f, %.1f)", s.thrown, task.item, task.target.x, task.target.y),
    }
  end
  return nil
end

return M
