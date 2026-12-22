-- Per-companion human-readable status line (shown under /follow-cam windows).
--
-- Adapted from linsyking/factorio-mcp (MIT, forked from Agentic-Factorio).
local companion = require("scripts.companion")

local M = {}

local MAX_LEN = 120

local function statuses()
  storage.statuses = storage.statuses or {}
  return storage.statuses
end

function M.set(params)
  local name = companion.context()
  local text = params.text
  if text ~= nil and type(text) ~= "string" then
    error("set_status text must be a string")
  end
  if text == nil or text:match("^%s*$") then
    statuses()[name] = nil
    return { cleared = true }
  end
  text = text:gsub("[%c]+", " ")
  if #text > MAX_LEN then text = text:sub(1, MAX_LEN - 3) .. "..." end
  statuses()[name] = { text = text, tick = game.tick }
  return { status = text }
end

function M.activity(name)
  local lanes = storage.tasks and storage.tasks.by_companion
  local l = lanes and lanes[name]
  local t = l and l.active
  local queued = l and #l.queue or 0
  if not t then
    return queued > 0 and string.format("starting next of %d queued jobs", queued) or "idle"
  end
  local s = t.type
  if t.type == "mine" and t.resource then
    s = string.format("mining %s %d/%d", t.resource, (t._mine and t._mine.ops) or 0, t.count or 1)
  elseif t.type == "build_plan" then
    s = string.format("building %d/%d", math.max((t._index or 1) - 1, 0), t.steps and #t.steps or 0)
  elseif t.type == "walk_to" and type(t.target) == "table" then
    s = string.format("walking to (%.0f, %.0f)", t.target.x or 0, t.target.y or 0)
  elseif t.type == "craft" then
    s = string.format("crafting %s x%d", tostring(t.recipe), t.count or 1)
  elseif t.type == "measure_belt" and type(t.target) == "table" then
    s = string.format("measuring belt at (%.0f, %.0f)", t.target.x or 0, t.target.y or 0)
  end
  if queued > 0 then s = s .. string.format(" (+%d queued)", queued) end
  return s
end

function M.line(name)
  local st = statuses()[name]
  local act = M.activity(name)
  if st then return st.text .. " — " .. act end
  return act
end

return M
