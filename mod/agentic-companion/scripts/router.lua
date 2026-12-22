-- Clean-room MIT weighted A* belt and pipe router with underground hops.
--
-- Plans a collision-free belt or pipe path between two map tiles on known
-- ground, optionally jumping obstacles via underground belts or pipes-to-ground.
-- Supports three execution modes:
--   "plan"  (default) — return the step list and item bill without building
--   "ghost"           — place entity-ghosts directly via plans.plan_build
--   "build"           — queue a normal build_plan task on the companion
local companion = require("scripts.companion")
local vision = require("scripts.vision")
local plans = require("scripts.plans")
local tasks = require("scripts.tasks")

local M = {}

local MAX_BOX_SIDE = 120
local MAX_EXPANSIONS = 30000
local PADDING = 12
local WEIGHT = 1.25

local DIRS = {
  { id = 0, dx = 0, dy = -1 },  -- north
  { id = 4, dx = 1, dy = 0 },   -- east
  { id = 8, dx = 0, dy = 1 },   -- south
  { id = 12, dx = -1, dy = 0 }, -- west
}

local UNDERGROUND_FOR = {
  ["transport-belt"] = "underground-belt",
  ["fast-transport-belt"] = "fast-underground-belt",
  ["express-transport-belt"] = "express-underground-belt",
  ["turbo-transport-belt"] = "turbo-underground-belt",
  ["pipe"] = "pipe-to-ground",
}

local function min_heap()
  local h = {}
  return {
    push = function(item)
      local i = #h + 1
      h[i] = item
      while i > 1 do
        local p = math.floor(i / 2)
        if h[p].f <= h[i].f then break end
        h[p], h[i] = h[i], h[p]
        i = p
      end
    end,
    pop = function()
      if #h == 0 then return nil end
      local top = h[1]
      h[1] = h[#h]
      h[#h] = nil
      local i, n = 1, #h
      while true do
        local l, r, s = i * 2, i * 2 + 1, i
        if l <= n and h[l].f < h[s].f then s = l end
        if r <= n and h[r].f < h[s].f then s = r end
        if s == i then break end
        h[i], h[s] = h[s], h[i]
        i = s
      end
      return top
    end,
    empty = function() return #h == 0 end,
  }
end

local function tile_of(p)
  if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
    error("route endpoints must be {x, y} with numeric coordinates")
  end
  return math.floor(p.x), math.floor(p.y)
end

local function max_ug_span(ug_name)
  if not ug_name then return 0 end
  local proto = prototypes.entity[ug_name]
  if not proto then return 0 end
  local span = 0
  pcall(function()
    if proto.max_underground_distance then
      span = proto.max_underground_distance
    elseif proto.fluidbox_prototypes and proto.fluidbox_prototypes[1] then
      for _, conn in ipairs(proto.fluidbox_prototypes[1].pipe_connections or {}) do
        if conn.max_underground_distance and conn.max_underground_distance > span then
          span = conn.max_underground_distance
        end
      end
    end
  end)
  return span
end

local function route_common(params, kind)
  local c = companion.require_companion()
  local surface, force = c.surface, c.force
  local sx, sy = tile_of(params.from)
  local gx, gy = tile_of(params.to)
  if sx == gx and sy == gy then
    error("from and to are the same tile")
  end

  local entity_name = params.item or (kind == "belt" and "transport-belt" or "pipe")
  if not prototypes.entity[entity_name] then
    error("unknown entity '" .. tostring(entity_name) .. "'")
  end
  local ug_name = params.underground_item or UNDERGROUND_FOR[entity_name]
  if params.allow_underground == false then ug_name = nil end
  local ug_span = max_ug_span(ug_name)

  local x1 = math.min(sx, gx) - PADDING
  local x2 = math.max(sx, gx) + PADDING
  local y1 = math.min(sy, gy) - PADDING
  local y2 = math.max(sy, gy) + PADDING
  if (x2 - x1 + 1) > MAX_BOX_SIDE or (y2 - y1 + 1) > MAX_BOX_SIDE then
    error("route endpoints are too far apart (max " .. (MAX_BOX_SIDE - 2 * PADDING) .. " tiles per axis)")
  end

  local clear_obs = params.clear_obstacles ~= false
  local tile_cache = {}
  local function tile_cost(tx, ty)
    local k = tx .. "," .. ty
    local cached = tile_cache[k]
    if cached ~= nil then return cached end
    if tx < x1 or tx > x2 or ty < y1 or ty > y2 then
      tile_cache[k] = -1
      return -1
    end
    local pos = { x = tx + 0.5, y = ty + 0.5 }
    if not vision.is_known(surface, force, pos) then
      tile_cache[k] = -1
      return -1
    end
    local ok = surface.can_place_entity({
      name = entity_name,
      position = pos,
      force = force,
      build_check_type = defines.build_check_type.blueprint_ghost,
      forced = clear_obs,
    })
    if not ok then
      tile_cache[k] = -1
      return -1
    end
    -- Slight penalty if a tree/rock sits here so the route goes around nature when easy.
    local extra = 0
    if clear_obs and surface.count_entities_filtered({
      area = { { tx, ty }, { tx + 1, ty + 1 } },
      type = { "tree", "simple-entity" },
      limit = 1,
    }) > 0 then
      extra = 2.5
    end
    tile_cache[k] = 1 + extra
    return tile_cache[k]
  end

  if tile_cost(sx, sy) < 0 then
    error(string.format("start tile (%d, %d) is blocked or unexplored", sx, sy))
  end
  if tile_cost(gx, gy) < 0 then
    error(string.format("goal tile (%d, %d) is blocked or unexplored", gx, gy))
  end

  local function h_est(x, y)
    return (math.abs(gx - x) + math.abs(gy - y)) * WEIGHT
  end

  local open = min_heap()
  local best_g = {}
  local came_from = {}

  local function state_key(x, y, dir_idx)
    return x .. "," .. y .. "," .. dir_idx
  end

  for di = 1, 4 do
    local k = state_key(sx, sy, di)
    best_g[k] = 0
    open.push({ x = sx, y = sy, di = di, g = 0, f = h_est(sx, sy) })
  end

  local goal_key = nil
  local expansions = 0
  while not open.empty() do
    local cur = open.pop()
    local ck = state_key(cur.x, cur.y, cur.di)
    if cur.g <= (best_g[ck] or math.huge) then
      if cur.x == gx and cur.y == gy then
        goal_key = ck
        break
      end
      expansions = expansions + 1
      if expansions > MAX_EXPANSIONS then break end

      -- 1. Single-tile orthogonal steps (no 180-degree immediate reversal).
      for ndi = 1, 4 do
        if math.abs(ndi - cur.di) ~= 2 then
          local d = DIRS[ndi]
          local nx, ny = cur.x + d.dx, cur.y + d.dy
          local tc = tile_cost(nx, ny)
          if tc > 0 then
            local turn_pen = (ndi == cur.di) and 0 or 0.5
            local ng = cur.g + tc + turn_pen
            local nk = state_key(nx, ny, ndi)
            if ng < (best_g[nk] or math.huge) then
              best_g[nk] = ng
              came_from[nk] = { prev = ck, x = nx, y = ny, di = ndi, kind = "step" }
              open.push({ x = nx, y = ny, di = ndi, g = ng, f = ng + h_est(nx, ny) })
            end
          end
        end
      end

      -- 2. Underground hops along current direction over blocked tiles.
      if ug_span >= 2 then
        local d = DIRS[cur.di]
        -- Only worth launching an underground if the very next tile is blocked or expensive.
        local next_tc = tile_cost(cur.x + d.dx, cur.y + d.dy)
        if next_tc < 0 or next_tc > 2 then
          for dist = 2, ug_span do
            local lx, ly = cur.x + d.dx * dist, cur.y + d.dy * dist
            local ltc = tile_cost(lx, ly)
            if ltc > 0 then
              local ng = cur.g + dist + 3.5 + (ltc - 1)
              local nk = state_key(lx, ly, cur.di)
              if ng < (best_g[nk] or math.huge) then
                best_g[nk] = ng
                came_from[nk] = {
                  prev = ck,
                  from_x = cur.x, from_y = cur.y,
                  x = lx, y = ly,
                  di = cur.di,
                  kind = "underground",
                }
                open.push({ x = lx, y = ly, di = cur.di, g = ng, f = ng + h_est(lx, ly) })
              end
            end
          end
        end
      end
    end
  end

  if not goal_key then
    error(string.format("no %s route found from (%d, %d) to (%d, %d) after %d expansions",
      kind, sx, sy, gx, gy, expansions))
  end

  -- Reconstruct edge chain from start -> goal.
  local edges = {}
  local k = goal_key
  while came_from[k] do
    edges[#edges + 1] = came_from[k]
    k = came_from[k].prev
  end
  for i = 1, math.floor(#edges / 2) do
    edges[i], edges[#edges - i + 1] = edges[#edges - i + 1], edges[i]
  end

  -- Convert edge chain into placement steps.
  local steps = {}
  local ug_pairs = 0
  local bill = {}
  local function add_step(item, tx, ty, dir_id, ug_type)
    local last = steps[#steps]
    -- An underground entrance replaces the plain tile placed at its launch tile.
    if last and math.floor(last.position.x) == tx and math.floor(last.position.y) == ty then
      bill[last.item] = (bill[last.item] or 1) - 1
      if bill[last.item] <= 0 then bill[last.item] = nil end
      steps[#steps] = nil
    end
    steps[#steps + 1] = {
      item = item,
      position = { x = tx + 0.5, y = ty + 0.5 },
      direction = dir_id,
      type = ug_type,
    }
    bill[item] = (bill[item] or 0) + 1
  end

  if #edges > 0 then
    local first_dir = DIRS[edges[1].di].id
    add_step(entity_name, sx, sy, first_dir, nil)
    for _, edge in ipairs(edges) do
      local dir_id = DIRS[edge.di].id
      if edge.kind == "underground" then
        ug_pairs = ug_pairs + 1
        if kind == "belt" then
          add_step(ug_name, edge.from_x, edge.from_y, dir_id, "input")
          add_step(ug_name, edge.x, edge.y, dir_id, "output")
        else
          -- Pipe-to-ground connects out the back of its facing direction:
          -- entrance faces opposite travel; exit faces travel.
          local opp = (dir_id + 8) % 16
          add_step(ug_name, edge.from_x, edge.from_y, opp, nil)
          add_step(ug_name, edge.x, edge.y, dir_id, nil)
        end
      else
        add_step(entity_name, edge.x, edge.y, dir_id, nil)
      end
    end
  end

  local mode = params.mode or "plan"
  local execution = nil
  if mode == "ghost" then
    execution = plans.plan_build({ steps = steps, force_build = clear_obs })
  elseif mode == "build" then
    if #steps > 100 then
      error("route has " .. #steps .. " steps (build_plan cap is 100) — use mode='ghost' for robots or split the route")
    end
    execution = tasks.enqueue({
      task = { type = "build_plan", steps = steps, auto_craft = params.auto_craft ~= false },
      background = params.background == true,
    })
  elseif mode ~= "plan" then
    error("mode must be 'plan', 'ghost', or 'build'")
  end

  return {
    kind = kind,
    item = entity_name,
    underground_item = ug_name,
    from = { x = sx + 0.5, y = sy + 0.5 },
    to = { x = gx + 0.5, y = gy + 0.5 },
    steps = steps,
    step_count = #steps,
    underground_pairs = ug_pairs,
    item_bill = bill,
    expansions = expansions,
    mode = mode,
    execution = execution,
  }
end

function M.route_belt(params)
  return route_common(params, "belt")
end

function M.route_pipe(params)
  return route_common(params, "pipe")
end

return M
