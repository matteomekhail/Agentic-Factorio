-- Fog of war and explored-chunk tracking for player-less companion characters.
--
-- Factorio's engine does not chart chunks for a character without an attached
-- player. This module tracks explored chunks per force/surface alongside the
-- force's native charted chunks (from connected players and radars), so
-- map_overview, map_warnings, battle_report, alerts, and routing operate on
-- real charted/explored ground.
--
-- Adapted from linsyking/factorio-mcp (MIT, forked from Agentic-Factorio).
local M = {}

M.UPDATE_TICKS = 30

local DEFAULT_CHART_RADIUS = 2    -- chunks around each companion
local DEFAULT_VIEW_RADIUS = 32    -- tiles for live enemy visibility
local DEFAULT_START_AREA = 200    -- tiles around spawn (matches freeplay)

local function root()
  storage.vision = storage.vision or { explored = {}, start_granted = {} }
  return storage.vision
end

local function explored_set(force, surface)
  local by_force = root().explored
  local f = by_force[force.index]
  if not f then
    f = {}
    by_force[force.index] = f
  end
  local s = f[surface.index]
  if not s then
    s = {}
    f[surface.index] = s
  end
  return s
end

local function chunk_of(pos)
  return math.floor(pos.x / 32), math.floor(pos.y / 32)
end

local function key(cx, cy)
  return cx .. "," .. cy
end

function M.chart_radius() return DEFAULT_CHART_RADIUS end
function M.view_radius() return DEFAULT_VIEW_RADIUS end
function M.start_area() return DEFAULT_START_AREA end

function M.mark(entity)
  if not (entity and entity.valid) then return end
  local set = explored_set(entity.force, entity.surface)
  local cx, cy = chunk_of(entity.position)
  local r = M.chart_radius()
  for dx = -r, r do
    for dy = -r, r do
      set[key(cx + dx, cy + dy)] = true
    end
  end
  pcall(function()
    entity.surface.request_to_generate_chunks(entity.position, r + 1)
  end)
end

function M.grant_start_area(surface, force, center)
  local r = M.start_area()
  if r <= 0 then return end
  local v = root()
  v.start_granted = v.start_granted or {}
  local k = force.index .. ":" .. surface.index
  if v.start_granted[k] then return end
  v.start_granted[k] = true
  local set = explored_set(force, surface)
  local x1, y1 = chunk_of({ x = center.x - r, y = center.y - r })
  local x2, y2 = chunk_of({ x = center.x + r, y = center.y + r })
  for cx = x1, x2 do
    for cy = y1, y2 do
      set[key(cx, cy)] = true
    end
  end
  pcall(function()
    surface.request_to_generate_chunks(center, math.ceil(r / 32))
  end)
end

function M.update(entities)
  for _, e in ipairs(entities or {}) do
    M.mark(e)
  end
end

function M.is_known(surface, force, pos)
  local cx, cy = chunk_of(pos)
  if explored_set(force, surface)[key(cx, cy)] then return true end
  local ok, charted = pcall(function() return force.is_chunk_charted(surface, { cx, cy }) end)
  return ok and charted or false
end

function M.known_chunks(surface, force, x1, y1, x2, y2)
  local set = explored_set(force, surface)
  local out = {}
  local ax, ay = chunk_of({ x = x1, y = y1 })
  local bx, by = chunk_of({ x = x2, y = y2 })
  for cx = ax, bx do
    for cy = ay, by do
      local known = set[key(cx, cy)]
      if not known then
        local ok, charted = pcall(function() return force.is_chunk_charted(surface, { cx, cy }) end)
        known = ok and charted
      end
      if known and surface.is_chunk_generated({ cx, cy }) then
        out[#out + 1] = { cx, cy }
      end
    end
  end
  return out
end

local function viewers(surface, force)
  local out = {}
  for _, rec in pairs(storage.companions or {}) do
    local e = rec.entity
    if e and e.valid and e.surface == surface and e.force == force then
      out[#out + 1] = e.position
    end
  end
  for _, p in ipairs(force.connected_players or {}) do
    if p.surface == surface then
      local pos = (p.character and p.character.valid) and p.character.position or p.position
      out[#out + 1] = pos
    end
  end
  return out
end

function M.is_visible(surface, force, pos, cache)
  local r = M.view_radius()
  local r2 = r * r
  local vs = cache and cache.viewers or viewers(surface, force)
  if cache then cache.viewers = vs end
  for _, v in ipairs(vs) do
    local dx, dy = v.x - pos.x, v.y - pos.y
    if dx * dx + dy * dy <= r2 then return true end
  end
  local cx, cy = chunk_of(pos)
  local ok, vis = pcall(function() return force.is_chunk_visible(surface, { cx, cy }) end)
  return ok and vis or false
end

function M.filter_known(entities, surface, force)
  local memo, out = {}, {}
  local set = explored_set(force, surface)
  for _, e in ipairs(entities) do
    if e.valid then
      local cx, cy = chunk_of(e.position)
      local k = key(cx, cy)
      local known = memo[k]
      if known == nil then
        known = set[k] == true
        if not known then
          local ok, charted = pcall(function() return force.is_chunk_charted(surface, { cx, cy }) end)
          known = ok and charted or false
        end
        memo[k] = known
      end
      if known then out[#out + 1] = e end
    end
  end
  return out
end

function M.filter_visible(entities, surface, force)
  local cache, out = {}, {}
  for _, e in ipairs(entities) do
    if e.valid and M.is_visible(surface, force, e.position, cache) then
      out[#out + 1] = e
    end
  end
  return out
end

return M
