-- build_ghosts: walk to existing player-force entity-ghosts in an area (e.g.
-- blueprints stamped by the human player before construction bots unlock),
-- optionally hand-craft missing items, and revive each ghost using real items
-- from the companion's inventory (preserving blueprint recipes, filters, bars,
-- circuit wires, and train-stop settings).
local companion = require("scripts.companion")
local approach = require("scripts.actions.approach")

local M = {}

local DEFAULT_RADIUS = 40
local MAX_RADIUS = 120
local DEFAULT_MAX = 100
local MAX_LIMIT = 200

local function placing_item(ghost)
  local proto = nil
  pcall(function() proto = ghost.ghost_prototype end)
  if not proto and ghost.ghost_name then
    proto = prototypes.entity[ghost.ghost_name]
  end
  if proto and proto.items_to_place_this then
    local first = proto.items_to_place_this[1]
    if first and first.name then return first.name end
  end
  if ghost.ghost_name and prototypes.item[ghost.ghost_name] then
    return ghost.ghost_name
  end
  return nil
end

local function format_counts(tbl)
  local keys = {}
  for k, v in pairs(tbl) do
    if v > 0 then keys[#keys + 1] = k end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = string.format("%s x%d", k, tbl[k])
  end
  return table.concat(parts, ", ")
end

local function summary(task)
  local bits = { string.format("built %d/%d ghost(s)", task._built, task._total) }
  if task._auto_crafted > 0 then
    bits[#bits + 1] = string.format("prepared %d item(s)", task._auto_crafted)
  end
  if task._already_built > 0 then
    bits[#bits + 1] = string.format("%d already built", task._already_built)
  end
  local miss = format_counts(task._missing)
  if miss ~= "" then
    bits[#bits + 1] = "missing items: " .. miss
  end
  if task._blocked > 0 then
    bits[#bits + 1] = string.format("%d blocked", task._blocked)
  end
  return table.concat(bits, "; ")
end

local function finish_task(task)
  if task._built == 0 and task._already_built == 0 then
    return { status = "failed", detail = summary(task) }
  end
  return { status = "done", detail = summary(task) }
end

function M.start(task)
  local c = companion.require_companion()
  local center = task.center or c.position
  if type(center) ~= "table" or tonumber(center.x) == nil or tonumber(center.y) == nil then
    error("build_ghosts center must be {x, y}")
  end
  center = { x = tonumber(center.x), y = tonumber(center.y) }
  local radius = math.max(1, math.min(tonumber(task.radius) or DEFAULT_RADIUS, MAX_RADIUS))
  local limit = math.max(1, math.min(math.floor(tonumber(task.max_count) or DEFAULT_MAX), MAX_LIMIT))

  local filter_set = nil
  if type(task.names) == "table" and #task.names > 0 then
    filter_set = {}
    for _, n in ipairs(task.names) do filter_set[tostring(n)] = true end
  end

  local raw = c.surface.find_entities_filtered({
    position = center,
    radius = radius,
    type = "entity-ghost",
    force = c.force,
  })

  local candidates = {}
  for _, g in ipairs(raw) do
    if g.valid then
      local gname = g.ghost_name
      local item = placing_item(g)
      if item and (not filter_set or filter_set[gname] or filter_set[item]) then
        candidates[#candidates + 1] = {
          entity = g,
          item = item,
          ghost_name = gname,
          position = { x = g.position.x, y = g.position.y },
        }
      end
    end
  end

  if #candidates == 0 then
    error(string.format("no matching player-force ghosts within %.0f tiles of (%.1f, %.1f)",
      radius, center.x, center.y))
  end

  -- Greedy nearest-neighbor ordering starting at companion position to minimize walking.
  local ordered = {}
  local cur_x, cur_y = c.position.x, c.position.y
  while #ordered < limit and #candidates > 0 do
    local best_i, best_d2 = 1, math.huge
    for i, cand in ipairs(candidates) do
      local dx, dy = cand.position.x - cur_x, cand.position.y - cur_y
      local d2 = dx * dx + dy * dy
      if d2 < best_d2 then best_i, best_d2 = i, d2 end
    end
    local pick = table.remove(candidates, best_i)
    ordered[#ordered + 1] = pick
    cur_x, cur_y = pick.position.x, pick.position.y
  end

  task.auto_craft = task.auto_craft ~= false
  task._auto_crafted = 0
  if task.auto_craft then
    local needed = {}
    for _, entry in ipairs(ordered) do
      needed[entry.item] = (needed[entry.item] or 0) + 1
    end
    local names = {}
    for name in pairs(needed) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      local missing = needed[name] - c.get_item_count(name)
      local recipe = c.force.recipes[name]
      if missing > 0 and recipe and recipe.enabled then
        local started = c.begin_crafting({ count = missing, recipe = recipe.name or name })
        task._auto_crafted = task._auto_crafted + started
      end
    end
  end
  task._waiting_for_crafts = task._auto_crafted > 0

  task._targets = ordered
  task._total = #ordered
  task._index = 1
  task._built = 0
  task._already_built = 0
  task._blocked = 0
  task._missing = {}
end

local function advance(task)
  task._index = task._index + 1
  if task._index > task._total then
    return finish_task(task)
  end
  return nil
end

function M.tick(task)
  local c = companion.get()
  if not c then
    return { status = "failed", detail = summary(task) .. " — companion character is gone" }
  end

  if task._waiting_for_crafts then
    if c.crafting_queue_size > 0 then return nil end
    task._waiting_for_crafts = false
  end

  -- Fast-skip already-revived ghosts or items we don't have without walking.
  while task._index <= task._total do
    local entry = task._targets[task._index]
    local g = entry.entity
    if not (g and g.valid) then
      task._already_built = task._already_built + 1
      task._index = task._index + 1
    elseif c.get_item_count(entry.item) == 0 then
      task._missing[entry.item] = (task._missing[entry.item] or 0) + 1
      task._index = task._index + 1
    else
      break
    end
  end
  if task._index > task._total then
    return finish_task(task)
  end

  local entry = task._targets[task._index]
  local g = entry.entity
  local reached = approach.ensure(task, c, entry.position, c.build_distance)
  if type(reached) == "table" then
    task._blocked = task._blocked + 1
    return advance(task)
  end
  if reached ~= "ok" then return nil end

  if not (g and g.valid) then
    task._already_built = task._already_built + 1
    return advance(task)
  end
  if c.get_item_count(entry.item) == 0 then
    task._missing[entry.item] = (task._missing[entry.item] or 0) + 1
    return advance(task)
  end

  local _, revived = g.revive({ raise_revive = true })
  if revived then
    c.remove_item({ name = entry.item, count = 1 })
    task._built = task._built + 1
  else
    task._blocked = task._blocked + 1
  end
  return advance(task)
end

return M
