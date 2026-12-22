-- Belt diagnostics: trace_belt (instant RPC) and measure_belt (multi-tick job).
--
-- Adapted from linsyking/factorio-mcp (MIT, forked from Agentic-Factorio).
local companion = require("scripts.companion")
local vision = require("scripts.vision")

local M = {}

local BELT_TYPES = { "transport-belt", "underground-belt", "splitter" }
local IS_BELT = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }
local DIR = { [0] = "north", [4] = "east", [8] = "south", [12] = "west" }
local SIDES = { [0] = { "west", "east" }, [4] = { "north", "south" }, [8] = { "east", "west" }, [12] = { "south", "north" } }
local MAX_TILES = 400

local function r1(v) return math.floor(v * 10 + 0.5) / 10 end
local function pos(e) return { x = r1(e.position.x), y = r1(e.position.y) } end

local function belt_at(c, p)
  local cands = c.surface.find_entities_filtered({ position = p, radius = 1.2, type = BELT_TYPES })
  local best, bd
  for _, e in ipairs(cands) do
    if e.valid then
      local dx, dy = e.position.x - p.x, e.position.y - p.y
      local d = dx * dx + dy * dy
      if not bd or d < bd then best, bd = e, d end
    end
  end
  return best
end

local function lanes(e)
  local out = { left = {}, right = {} }
  local counts = { left = 0, right = 0 }
  local names = { "left", "right" }
  for i = 1, 2 do
    local ok, line = pcall(e.get_transport_line, i)
    if ok and line then
      local ok2, items = pcall(line.get_contents)
      if ok2 and type(items) == "table" then
        for k, v in pairs(items) do
          local name, n
          if type(v) == "table" and v.name then
            name, n = v.name, v.count or 0
          elseif type(v) == "number" then
            name, n = k, v
          end
          if name and n > 0 then
            out[names[i]][name] = (out[names[i]][name] or 0) + n
            counts[names[i]] = counts[names[i]] + n
          end
        end
      end
    end
  end
  return out, counts
end

local function lane_capacity(e, force)
  local speed = 0
  pcall(function() speed = e.prototype.belt_speed or 0 end)
  local stack = 1
  pcall(function() stack = 1 + (force.belt_stack_size_bonus or 0) end)
  return speed * 240 * stack
end

local function next_down(e)
  if e.type == "underground-belt" and e.belt_to_ground_type == "input" then
    local n = e.neighbours
    if n and n.valid then return n end
    return nil
  end
  local outs = e.belt_neighbours and e.belt_neighbours.outputs or {}
  if #outs == 1 and outs[1].valid then return outs[1] end
  return nil
end

local function next_up(e)
  if e.type == "underground-belt" and e.belt_to_ground_type == "output" then
    local n = e.neighbours
    if n and n.valid then return n end
    return nil
  end
  local ins = e.belt_neighbours and e.belt_neighbours.inputs or {}
  if #ins == 1 and ins[1].valid then return ins[1] end
  return nil
end

local function walk_line(start, step, known)
  local chain, cur = {}, start
  while #chain < MAX_TILES do
    local nxt = step(cur)
    if not nxt or not nxt.valid or not IS_BELT[nxt.type] then break end
    if not vision.is_known(nxt.surface, nxt.force, nxt.position) then break end
    if known[nxt.unit_number] then break end
    known[nxt.unit_number] = true
    chain[#chain + 1] = nxt
    cur = nxt
  end
  return chain
end

function M.trace(params)
  local c = companion.require_companion()
  local p = params.position
  if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then
    error("trace_belt requires position = {x, y}")
  end
  local start = belt_at(c, p)
  if not start then
    error(string.format("no belt, underground belt or splitter near (%.1f, %.1f)", p.x, p.y))
  end

  local seen = { [start.unit_number] = true }
  local up = walk_line(start, next_up, seen)
  local down = walk_line(start, next_down, seen)
  local line = {}
  for i = #up, 1, -1 do line[#line + 1] = up[i] end
  line[#line + 1] = start
  for i = 1, #down do line[#line + 1] = down[i] end

  local legs = {}
  local totals = { left = {}, right = {} }
  local counts = { left = 0, right = 0 }
  local seen_lines = {}
  local unpaired = {}

  for _, e in ipairs(line) do
    local d = DIR[e.direction] or tostring(e.direction)
    local last = legs[#legs]
    if last and last.direction == d then
      last.to = pos(e)
      last.tiles = last.tiles + 1
    else
      legs[#legs + 1] = { from = pos(e), to = pos(e), direction = d, tiles = 1 }
    end
    if e.type == "underground-belt" and not (e.neighbours and e.neighbours.valid) then
      unpaired[#unpaired + 1] = {
        name = e.name,
        kind = e.belt_to_ground_type,
        position = pos(e),
        direction = d,
      }
    end
    -- Count each transport line once (in 2.0 a single line can span multiple tiles).
    for li = 1, 2 do
      local ok, tl = pcall(e.get_transport_line, li)
      if ok and tl and not seen_lines[tl] then
        seen_lines[tl] = true
        local lane_key = li == 1 and "left" or "right"
        local ok2, items = pcall(tl.get_contents)
        if ok2 and type(items) == "table" then
          for k, v in pairs(items) do
            local name, n
            if type(v) == "table" and v.name then name, n = v.name, v.count or 0
            elseif type(v) == "number" then name, n = k, v end
            if name and n > 0 then
              totals[lane_key][name] = (totals[lane_key][name] or 0) + n
              counts[lane_key] = counts[lane_key] + n
            end
          end
        end
      end
    end
  end

  local cap_items = math.max(#line * 4, 1)
  return {
    tiles = #line,
    belt_name = start.name,
    start = pos(line[1]),
    finish = pos(line[#line]),
    legs = legs,
    left = { items = totals.left, count = counts.left, fill_pct = math.min(100, math.floor(counts.left * 100 / cap_items + 0.5)) },
    right = { items = totals.right, count = counts.right, fill_pct = math.min(100, math.floor(counts.right * 100 / cap_items + 0.5)) },
    unpaired_undergrounds = (#unpaired > 0) and unpaired or nil,
  }
end

-- -------------------------------------------------------------- measure_belt

M.measure = {}

function M.measure.start(task)
  local c = companion.require_companion()
  local t = task.target
  if type(t) ~= "table" or type(t.x) ~= "number" or type(t.y) ~= "number" then
    error("measure_belt requires target = {x, y}")
  end
  local e = belt_at(c, t)
  if not e then
    error(string.format("no belt, underground belt or splitter near (%.1f, %.1f)", t.x, t.y))
  end
  local secs = math.max(1, math.min(tonumber(task.seconds) or 5, 30))
  task._m = {
    e = e,
    secs = secs,
    ends = game.tick + math.floor(secs * 60),
    count = { {}, {} },
    prev = { {}, {} },
    changed = false,
  }
end

local function sample(m)
  local e = m.e
  local sig = {}
  for li = 1, 2 do
    local ok, tl = pcall(e.get_transport_line, li)
    if ok and tl then
      local cur = {}
      local ok2, items = pcall(tl.get_contents)
      if ok2 and type(items) == "table" then
        for k, v in pairs(items) do
          local name, n
          if type(v) == "table" and v.name then name, n = v.name, v.count or 0
          elseif type(v) == "number" then name, n = k, v end
          if name and n > 0 then
            cur[name] = (cur[name] or 0) + n
            sig[#sig + 1] = li .. ":" .. name .. ":" .. n
          end
        end
      end
      local prev = m.prev[li]
      if m.sampled then
        for name, n in pairs(cur) do
          local delta = n - (prev[name] or 0)
          if delta > 0 then
            m.count[li][name] = (m.count[li][name] or 0) + delta
          end
        end
      end
      m.prev[li] = cur
    end
  end
  table.sort(sig)
  local s = table.concat(sig, ",")
  if m.last and s ~= m.last then m.changed = true end
  m.last = s
  m.sampled = true
end

function M.measure.tick(task)
  local c = companion.get()
  if not c then return { status = "failed", detail = "the companion character is gone" } end
  local m = task._m
  if not (m.e and m.e.valid) then
    return { status = "failed", detail = "the belt was removed while measuring" }
  end
  if game.tick % 2 == 0 then sample(m) end
  if game.tick < m.ends then return nil end

  local e = m.e
  local cap = lane_capacity(e, c.force) * 60
  local sides = SIDES[e.direction] or { "?", "?" }
  local parts, total = {}, 0
  for i = 1, 2 do
    local n, what = 0, {}
    for name, k in pairs(m.count[i]) do
      n = n + k
      what[#what + 1] = name
    end
    table.sort(what)
    local per_min = n * 60 / m.secs
    total = total + per_min
    parts[#parts + 1] = string.format("%s lane (%s side): %s%.0f/min (%d%% of %.0f)",
      i == 1 and "left" or "right", sides[i],
      #what > 0 and (table.concat(what, "+") .. " ") or "empty, ",
      per_min, cap > 0 and math.floor(100 * per_min / cap + 0.5) or 0, cap)
  end
  local _, now = lanes(e)
  local state
  if not m.changed and (now.left + now.right) > 0 then
    state = "backed up (items stayed stationary)"
  elseif total == 0 and (now.left + now.right) > 0 then
    state = "stalled (items sitting on line, nothing new entered)"
  elseif total == 0 then
    state = "empty"
  else
    state = "flowing"
  end
  return {
    status = "done",
    detail = string.format("belt at (%.1f, %.1f) moving %s, %gs: %s; total %.0f/min of %.0f (%d%%) — %s",
      e.position.x, e.position.y, DIR[e.direction] or "?", m.secs,
      table.concat(parts, "; "), total, 2 * cap,
      cap > 0 and math.floor(100 * total / (2 * cap) + 0.5) or 0, state),
  }
end

return M
