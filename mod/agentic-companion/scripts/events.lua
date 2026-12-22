-- Push events for the brain: things that happen while nobody asked (companion
-- under attack, deaths, research finished, duty supply warnings). Buffered
-- like chat; the companion app polls get_events and wakes the brain.
local companion = require("scripts.companion")

local M = {}

local MAX_EVENTS = 100
local ATTACK_THROTTLE_TICKS = 300 -- one "attacked" event per 5s

-- Lazy init guard: handlers can fire before a version-bump migration runs.
local function buffer()
  storage.events = storage.events or { list = {}, next_id = 1 }
  return storage.events
end

function M.push(kind, text, extra)
  local ev = buffer()
  local e = { id = ev.next_id, tick = game.tick, kind = kind, text = text }
  if extra then
    for k, v in pairs(extra) do e[k] = v end
  end
  ev.next_id = ev.next_id + 1
  ev.list[#ev.list + 1] = e
  if #ev.list > MAX_EVENTS then
    table.remove(ev.list, 1)
  end
end

function M.get(params)
  local since = tonumber(params.since_id) or 0
  local ev = buffer()
  local out = {}
  for _, e in ipairs(ev.list) do
    if e.id > since then
      out[#out + 1] = e
    end
  end
  return { events = out, last_id = ev.next_id - 1 }
end

-- Read-only slice of recent events within max_age_ticks (never consumes).
function M.recent(max_age_ticks)
  local ev = buffer()
  local cutoff = game.tick - (tonumber(max_age_ticks) or 3600)
  local out = {}
  for _, e in ipairs(ev.list) do
    if e.tick >= cutoff then
      out[#out + 1] = e
    end
  end
  return out
end

-- Which of our companions (if any) is this character entity?
local function companion_name_of(entity)
  for name, rec in pairs(storage.companions or {}) do
    if rec.entity and rec.entity.valid and rec.entity == entity then
      return name
    end
    if rec.unit_number and entity.unit_number == rec.unit_number then
      return name
    end
  end
  return nil
end

local COMBAT_FLUSH_THROTTLE_TICKS = 300 -- aggregate non-companion raid damage per 5s

local function combat_pending()
  local ev = buffer()
  ev.combat_pending = ev.combat_pending or { damaged = {}, destroyed = {}, last_flush = 0 }
  return ev.combat_pending
end

function M.flush_combat()
  local cp = combat_pending()
  local has_dmg = next(cp.damaged) ~= nil
  local has_des = next(cp.destroyed) ~= nil
  if not has_dmg and not has_des then return end
  if game.tick - (cp.last_flush or 0) < COMBAT_FLUSH_THROTTLE_TICKS and not has_des then
    return
  end
  local parts = {}
  for key, entry in pairs(cp.destroyed) do
    parts[#parts + 1] = string.format("%dx %s destroyed near (%.0f, %.0f)", entry.count, entry.name, entry.x, entry.y)
    cp.destroyed[key] = nil
  end
  for key, entry in pairs(cp.damaged) do
    parts[#parts + 1] = string.format("%dx %s damaged near (%.0f, %.0f)", entry.count, entry.name, entry.x, entry.y)
    cp.damaged[key] = nil
  end
  cp.last_flush = game.tick
  if #parts > 0 then
    table.sort(parts)
    M.push("combat", "Base under attack: " .. table.concat(parts, "; "))
  end
end

-- Unfiltered event handler: handles both companion characters (personal event)
-- and player-force buildings (aggregated combat feed).
function M.on_entity_damaged(event)
  local entity = event.entity
  if not (entity and entity.valid) then return end
  local name = companion_name_of(entity)
  if name then
    local now = game.tick
    local ev = buffer()
    ev.last_attack_tick_by = ev.last_attack_tick_by or {}
    local last = ev.last_attack_tick_by[name]
    if last and now - last < ATTACK_THROTTLE_TICKS then
      return
    end
    ev.last_attack_tick_by[name] = now
    M.push("attacked", string.format(
      "%s is being attacked! Health %d/%s at (%.1f, %.1f) — decide: fight back, flee, or send help.",
      name,
      math.floor(entity.health or 0),
      tostring(math.floor(entity.max_health or 250)),
      entity.position.x, entity.position.y), { companion = name })
    return
  end
  if entity.force == game.forces.player and event.force == game.forces.enemy then
    local cp = combat_pending()
    local cx, cy = math.floor(entity.position.x / 32), math.floor(entity.position.y / 32)
    local k = entity.name .. ":" .. cx .. "," .. cy
    local slot = cp.damaged[k]
    if not slot then
      cp.damaged[k] = { name = entity.name, count = 1, x = entity.position.x, y = entity.position.y }
    else
      slot.count = slot.count + 1
    end
  end
end

function M.on_entity_died(event)
  local entity = event.entity
  if not (entity and entity.valid) then return end
  local name = companion_name_of(entity)
  if name then
    M.push("died", string.format(
      '%s died at (%.1f, %.1f)! Their items dropped there. Respawn with {"name":"%s"}, then decide whether to recover them.',
      name, entity.position.x, entity.position.y, name), { companion = name })
    return
  end
  if entity.force == game.forces.player then
    local cp = combat_pending()
    local cx, cy = math.floor(entity.position.x / 32), math.floor(entity.position.y / 32)
    local k = entity.name .. ":" .. cx .. "," .. cy
    local slot = cp.destroyed[k]
    if not slot then
      cp.destroyed[k] = { name = entity.name, count = 1, x = entity.position.x, y = entity.position.y }
    else
      slot.count = slot.count + 1
    end
  end
end

function M.on_research_finished(event)
  local tech = event.research
  if not tech then return end
  local queue_len = 0
  pcall(function() queue_len = #tech.force.research_queue end)
  M.push("research_finished", string.format(
    "Research completed: %s. %s", tech.name,
    queue_len > 0 and "The queue continues." or "The research queue is now EMPTY — consider picking the next technology."))
end

return M
