-- In-game spectating commands for humans watching AI companions:
--   /follow [name]      remote view centred on the companion (Esc or /unfollow stops)
--   /follow-cam [name]  draggable camera window following one companion
--   /follow-cams        auto-tiled grid of camera windows for every companion + player
--   /unfollow           stop all follow views/windows
--
-- Adapted from linsyking/factorio-mcp (MIT, forked from Agentic-Factorio).
local companion = require("scripts.companion")
local status = require("scripts.status")

local M = {}

M.CHECK_TICKS = 10
local WIN_PREFIX = "agentic_cam_"
local SINGLE = WIN_PREFIX .. "single"
local BTN = "agentic_cam_btn"
local ZOOMS = { 0.2, 0.3, 0.45, 0.6, 0.8, 1.0, 1.4, 2.0 }
local DEFAULT_ZOOM = 4
local ASPECT = 0.625
local DEFAULT_W = 600
local MIN_W, MAX_W = 240, 1600
local STEP = 1.25
local PAD_W, PAD_H, GAP = 24, 100, 6
local LEFT, TOP, BOTTOM = 10, 60, 10

local function state()
  storage.followers = storage.followers or {}
  return storage.followers
end

local function view(player, wname)
  storage.cam_views = storage.cam_views or {}
  local mine = storage.cam_views[player.index] or {}
  storage.cam_views[player.index] = mine
  local v = mine[wname] or { w = DEFAULT_W, h = math.floor(DEFAULT_W * ASPECT), zoom = DEFAULT_ZOOM }
  mine[wname] = v
  return v
end

local function screen_size(player)
  local scale, res = 1, { width = 1920, height = 1080 }
  pcall(function()
    scale = player.display_scale or 1
    res = player.display_resolution or res
  end)
  return res.width / scale, res.height / scale, scale
end

local function pick(player, name)
  local names = companion.names()
  if name == nil or name == "" then
    if #names == 1 then return names[1] end
    player.print(#names == 0 and "No AI companions right now."
      or ("Which companion? /follow <name> — companions: " .. table.concat(names, ", ")))
    return nil
  end
  if not companion.record(name) then
    player.print("No companion called '" .. name .. "'. Companions: "
      .. (#names > 0 and table.concat(names, ", ") or "none"))
    return nil
  end
  return name
end

local function targets(player)
  local list = {}
  for _, name in ipairs(companion.names()) do
    local b = companion.get(name)
    if b then
      list[#list + 1] = { key = "a_" .. name, title = name .. " (AI)", entity = b, agent = name }
    end
  end
  for _, p in pairs(game.connected_players or {}) do
    local ch = p.character
    if p.index ~= player.index and ch and ch.valid then
      list[#list + 1] = { key = "p_" .. p.name, title = p.name, entity = ch }
    end
  end
  return list
end

local function slot(player)
  local _, _, scale = screen_size(player)
  return { math.floor(LEFT * scale), math.floor(TOP * scale) }
end

local function apply_view(frame, v)
  if frame.cam then
    frame.cam.style.width, frame.cam.style.height = v.w, v.h
    frame.cam.zoom = ZOOMS[v.zoom]
  end
  if frame.status then frame.status.style.maximal_width = v.w end
end

local function layout(player, n)
  local W, H = screen_size(player)
  local usable_w, usable_h = W - LEFT - GAP, H - TOP - BOTTOM
  local function fits(w, cols)
    local rows = math.ceil(n / cols)
    return cols * (w + PAD_W + GAP) <= usable_w + 1e-6
      and rows * (math.floor(w * ASPECT) + PAD_H + GAP) <= usable_h + 1e-6
  end
  local cols0 = math.max(1, math.floor(usable_w / (DEFAULT_W + PAD_W + GAP)))
  if n <= 0 or fits(DEFAULT_W, math.min(cols0, math.max(n, 1))) then
    return DEFAULT_W, math.floor(DEFAULT_W * ASPECT), cols0,
      math.floor(usable_h / (math.floor(DEFAULT_W * ASPECT) + PAD_H + GAP))
  end
  local best_w, best_cols = 0, 1
  for cols = 1, n do
    local rows = math.ceil(n / cols)
    local w_by_width = usable_w / cols - PAD_W - GAP
    local w_by_height = (usable_h / rows - PAD_H - GAP) / ASPECT
    local w = math.floor(math.min(w_by_width, w_by_height, DEFAULT_W))
    if w > best_w then best_w, best_cols = w, cols end
  end
  local w = math.max(MIN_W, best_w)
  local cols = best_w >= MIN_W and best_cols or math.max(1, math.floor(usable_w / (MIN_W + PAD_W + GAP)))
  local rows_fit = math.max(1, math.floor(usable_h / (math.floor(w * ASPECT) + PAD_H + GAP)))
  return w, math.floor(w * ASPECT), cols, rows_fit
end

local function add_button(bar, wname, action, caption, tooltip)
  local spec = {
    type = "button", name = BTN .. "_" .. action, caption = caption, tooltip = tooltip,
    tags = { window = wname, action = action }, style = "frame_action_button",
  }
  if not pcall(function() bar.add(spec) end) then
    spec.style = nil
    bar.add(spec)
  end
end

local function open_window(player, wname, title, body, agent, location)
  local screen = player.gui.screen
  if screen[wname] then screen[wname].destroy() end
  local frame = screen.add({ type = "frame", name = wname, direction = "vertical" })
  frame.location = location
  local bar = frame.add({ type = "flow", name = "bar", direction = "horizontal" })
  bar.add({ type = "label", caption = title, style = "frame_title" })
  local drag = bar.add({ type = "empty-widget", style = "draggable_space_header" })
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.drag_target = frame
  add_button(bar, wname, "smaller", "-", "Smaller window")
  add_button(bar, wname, "larger", "+", "Larger window")
  add_button(bar, wname, "zoom_out", "z-", "Zoom out")
  add_button(bar, wname, "zoom_in", "z+", "Zoom in")
  if wname ~= SINGLE then add_button(bar, wname, "tile", "#", "Tile all camera windows") end
  add_button(bar, wname, "close", "x", "Close")
  local cam = frame.add({
    type = "camera", name = "cam", position = body.position,
    surface_index = body.surface.index, zoom = ZOOMS[DEFAULT_ZOOM],
  })
  cam.entity = body
  if agent then
    local st = frame.add({ type = "label", name = "status", caption = status.line(agent) })
    st.style.single_line = false
  end
  apply_view(frame, view(player, wname))
  return frame
end

local function close_windows(player, only_multi)
  local names = {}
  for _, child in pairs(player.gui.screen.children) do
    local n = child.name
    if n and n:sub(1, #WIN_PREFIX) == WIN_PREFIX and not (only_multi and n == SINGLE) then
      names[#names + 1] = n
    end
  end
  for _, n in ipairs(names) do player.gui.screen[n].destroy() end
end

local function tile(player, order)
  local screen = player.gui.screen
  local list = {}
  for _, wname in ipairs(order) do
    if screen[wname] then list[#list + 1] = wname end
  end
  local n = #list
  if n == 0 then return end
  local w, h, cols, rows_fit = layout(player, n)
  local W, H, scale = screen_size(player)
  local cell_w, cell_h = w + PAD_W + GAP, h + PAD_H + GAP
  local capacity = cols * rows_fit
  for i, wname in ipairs(list) do
    local frame = screen[wname]
    local v = view(player, wname)
    v.w, v.h = w, h
    apply_view(frame, v)
    local x, y
    if i <= capacity then
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      x, y = LEFT + col * cell_w, TOP + row * cell_h
    else
      local k = i - capacity
      x = math.min(LEFT + 30 * k, W - cell_w)
      y = math.min(TOP + 30 * k, H - cell_h)
    end
    frame.location = { math.floor(math.max(0, x) * scale), math.floor(math.max(0, y) * scale) }
  end
end

local function sync_cams(player, entry)
  local screen = player.gui.screen
  local want, order, changed = {}, {}, false
  entry.closed = entry.closed or {}
  entry.windows = entry.windows or {}
  for _, t in ipairs(targets(player)) do
    if not entry.closed[t.key] then
      local wname = WIN_PREFIX .. t.key
      want[wname] = true
      order[#order + 1] = wname
      local frame = screen[wname]
      if not frame then
        open_window(player, wname, t.title, t.entity, t.agent, slot(player))
        changed = true
      else
        if frame.cam and frame.cam.entity ~= t.entity then frame.cam.entity = t.entity end
        if t.agent and frame.status then frame.status.caption = status.line(t.agent) end
      end
      entry.windows[wname] = true
    end
  end
  for wname in pairs(entry.windows) do
    if not want[wname] then
      if screen[wname] then screen[wname].destroy() end
      entry.windows[wname] = nil
      changed = true
    end
  end
  entry.order = order
  if changed then tile(player, order) end
end

local function follow_remote(player, body)
  pcall(function()
    player.set_controller({ type = defines.controllers.remote, surface = body.surface, position = body.position })
    player.centered_on = body
  end)
end

local function tidy(s, index)
  local e = s[index]
  if e and not e.remote and not e.cam and not e.cams then s[index] = nil end
end

function M.start(player, name, mode)
  local s = state()
  local entry = s[player.index] or {}
  s[player.index] = entry
  if mode == "cams" then
    if entry.cams then
      close_windows(player, true)
      entry.cams, entry.windows, entry.closed, entry.order = nil, nil, nil, nil
    else
      entry.cams, entry.windows, entry.closed = true, {}, {}
      sync_cams(player, entry)
    end
    tidy(s, player.index)
    return
  end
  name = pick(player, name)
  if not name then tidy(s, player.index) return end
  local body = companion.get(name)
  entry[mode] = name
  if not body then
    player.print(name .. " has no body right now (dead?) — view will jump when it respawns.")
    return
  end
  if mode == "remote" then
    follow_remote(player, body)
    player.print("Following " .. name .. ". Press Esc or type /unfollow to stop.")
  else
    open_window(player, SINGLE, "Following " .. name, body, name, slot(player))
  end
end

function M.stop(player)
  local s = state()
  local entry = s[player.index]
  s[player.index] = nil
  close_windows(player, false)
  if entry and entry.remote and player.controller_type == defines.controllers.remote then
    pcall(function() player.exit_remote_view() end)
  end
  player.print("Stopped following.")
end

function M.on_gui_click(event)
  local el = event.element
  if not (el and el.valid and el.name and el.name:sub(1, #BTN) == BTN) then return end
  local player = game.get_player(event.player_index)
  local tags = el.tags or {}
  local wname, action = tags.window, tags.action
  if not (player and wname and action) then return end
  local frame = player.gui.screen[wname]
  if not frame then return end
  if action == "close" then
    frame.destroy()
    local entry = state()[player.index]
    if entry then
      if wname == SINGLE then
        entry.cam = nil
      elseif entry.windows then
        entry.windows[wname] = nil
        entry.closed = entry.closed or {}
        entry.closed[wname:sub(#WIN_PREFIX + 1)] = true
        tile(player, entry.order or {})
      end
      tidy(state(), player.index)
    end
    return
  end
  if action == "tile" then
    local entry = state()[player.index]
    if entry and entry.cams then tile(player, entry.order or {}) end
    return
  end
  local v = view(player, wname)
  if action == "smaller" then
    v.w = math.max(MIN_W, math.floor(v.w / STEP)); v.h = math.floor(v.w * ASPECT)
  elseif action == "larger" then
    v.w = math.min(MAX_W, math.floor(v.w * STEP)); v.h = math.floor(v.w * ASPECT)
  elseif action == "zoom_out" then
    v.zoom = math.max(1, v.zoom - 1)
  elseif action == "zoom_in" then
    v.zoom = math.min(#ZOOMS, v.zoom + 1)
  end
  apply_view(frame, v)
end

function M.on_check()
  local s = state()
  for index, entry in pairs(s) do
    local player = game.get_player(index)
    if not (player and player.valid and player.connected) then
      s[index] = nil
    else
      if entry.remote then
        local body = companion.get(entry.remote)
        if player.controller_type ~= defines.controllers.remote then
          if entry._entered then
            entry.remote = nil
            player.print("Stopped following (you left remote view). /follow to resume.")
          elseif body then
            follow_remote(player, body)
          end
        elseif body then
          entry._entered = true
          local c = player.centered_on
          if not (c and c.valid and c == body) then
            pcall(function() player.centered_on = body end)
          end
        end
      end
      if entry.cam then
        local frame = player.gui.screen[SINGLE]
        local body = companion.get(entry.cam)
        if not frame then
          entry.cam = nil
        else
          if body and frame.cam and frame.cam.entity ~= body then frame.cam.entity = body end
          if frame.status then frame.status.caption = status.line(entry.cam) end
        end
      end
      if entry.cams then sync_cams(player, entry) end
      tidy(s, index)
    end
  end
end

function M.on_display_changed(event)
  local player = game.get_player(event.player_index)
  local entry = state()[event.player_index]
  if player and entry and entry.cams then tile(player, entry.order or {}) end
end

local function command_player(cmd)
  if cmd.player_index then return game.get_player(cmd.player_index) end
  for _, p in pairs(game.connected_players or {}) do
    if p.valid and p.connected then return p end
  end
  return nil
end

function M.register_commands()
  commands.add_command("follow", "Keep your view on an AI companion: /follow [name] (Esc or /unfollow stops).",
    function(cmd)
      local p = command_player(cmd)
      if p then M.start(p, cmd.parameter, "remote") end
    end)
  commands.add_command("follow-cam", "Open a camera window that follows an AI companion: /follow-cam [name].",
    function(cmd)
      local p = command_player(cmd)
      if p then M.start(p, cmd.parameter, "cam") end
    end)
  commands.add_command("follow-cams", "Toggle one camera window per AI companion and connected player.",
    function(cmd)
      local p = command_player(cmd)
      if p then M.start(p, nil, "cams") end
    end)
  commands.add_command("unfollow", "Stop following companions (/follow, /follow-cam, /follow-cams).",
    function(cmd)
      local p = command_player(cmd)
      if p then M.stop(p) end
    end)
end

return M
