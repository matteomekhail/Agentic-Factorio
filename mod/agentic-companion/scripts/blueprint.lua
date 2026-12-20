-- Blueprint access. Three ways in, one normalized format out:
--   import_blueprint  — decode a pasted export string
--   list_blueprints   — enumerate what the player holds/carries (cursor, main
--                       inventory, blueprint books — nested books included)
--                       or what a companion carries (the default companion
--                       spawns with the starter books, see scripts/starter.lua)
--   read_blueprint    — decode one of those by label (or the held one)
-- Huge prints are read in windows (offset/limit) sized for build_plan batches;
-- the item bill and footprint always cover the whole print.
-- The game's blueprint LIBRARY window is client-side and invisible to mods:
-- prints must be in hand, in an inventory, in a book, or pasted as a string.
local companion = require("scripts.companion")

local M = {}

local DEFAULT_WINDOW = 100 -- one build_plan batch
local MAX_WINDOW = 200
local MAX_LISTED = 200
local MAX_BOOK_DEPTH = 4
local MAX_LABELS_IN_ERROR = 40

local function try(fn)
  local ok, v = pcall(fn)
  if ok then return v end
  return nil
end

local function round1(v)
  return math.floor(v * 10 + 0.5) / 10
end

-- Normalize any holder exposing get_blueprint_entities() (LuaItemStack or
-- LuaRecord): every valid entity with its position RELATIVE to the print's
-- top-left entity, the item each one consumes (rails: the rail ITEM places
-- curved segments too, so the entity name travels separately), the whole
-- print's item bill, footprint and skipped (unknown) names.
local function normalize(holder)
  local ents = holder.get_blueprint_entities()
  if not ents or #ents == 0 then
    error("the blueprint is empty — no entities to build")
  end

  local min_x, min_y = math.huge, math.huge
  for _, e in ipairs(ents) do
    if prototypes.entity[e.name] then
      min_x = math.min(min_x, e.position.x)
      min_y = math.min(min_y, e.position.y)
    end
  end
  if min_x == math.huge then
    error("none of the blueprint's entities exist in this game (modded blueprint?)")
  end

  local list, needed, skipped_set = {}, {}, {}
  local max_x, max_y = 0, 0
  for _, e in ipairs(ents) do
    local proto = prototypes.entity[e.name]
    if not proto then
      skipped_set[e.name] = true
    else
      local pos = { x = round1(e.position.x - min_x), y = round1(e.position.y - min_y) }
      max_x = math.max(max_x, pos.x)
      max_y = math.max(max_y, pos.y)
      local place_items = try(function() return proto.items_to_place_this end)
      local item_name = (place_items and place_items[1] and place_items[1].name) or e.name
      needed[item_name] = (needed[item_name] or 0) + 1
      list[#list + 1] = {
        name = e.name,
        item = item_name,
        position = pos,
        direction = e.direction or 0,
        recipe = e.recipe,
        type = e.type,
      }
    end
  end

  local skipped = {}
  for name in pairs(skipped_set) do
    skipped[#skipped + 1] = name
  end

  return {
    list = list,
    items_needed = needed,
    skipped = skipped,
    size = { w = math.ceil(max_x) + 1, h = math.ceil(max_y) + 1 },
  }
end

-- One WINDOW of entities (offset/limit) so huge prints are read in batches;
-- the origin never moves with the window, so every batch shares one anchor.
local function decode(holder, label, offset, limit)
  local norm = normalize(holder)
  local total = #norm.list

  offset = math.max(math.floor(tonumber(offset) or 0), 0)
  limit = math.floor(tonumber(limit) or DEFAULT_WINDOW)
  limit = math.max(1, math.min(limit, MAX_WINDOW))

  if offset >= total then
    error(string.format("offset %d is past the end — the blueprint has %d entities", offset, total))
  end

  local window = {}
  for i = offset + 1, math.min(offset + limit, total) do
    local e = norm.list[i]
    window[#window + 1] = {
      name = e.name,
      position = e.position,
      direction = e.direction,
      recipe = e.recipe,
    }
  end
  local needed, skipped = norm.items_needed, norm.skipped

  -- Flooring (concrete/landfill) the companion has no tool to place — report
  -- it so the brain knows the print expects prepared ground.
  local tiles
  local bp_tiles = try(function() return holder.get_blueprint_tiles() end)
  if bp_tiles and #bp_tiles > 0 then
    local kinds_set, kinds = {}, {}
    for _, t in ipairs(bp_tiles) do kinds_set[t.name] = true end
    for name in pairs(kinds_set) do kinds[#kinds + 1] = name end
    table.sort(kinds)
    tiles = { count = #bp_tiles, kinds = kinds }
  end

  local next_offset = offset + #window
  return {
    label = label,
    size = norm.size,
    total_entities = total,
    offset = offset,
    entities = window,
    next_offset = (next_offset < total) and next_offset or nil,
    items_needed = needed, -- whole print, not just this window
    skipped = (#skipped > 0) and skipped or nil,
    tiles = tiles,
  }
end

function M.import(params)
  if type(params.string) ~= "string" or #params.string < 10 then
    error("import_blueprint needs string = <blueprint export string> (starts with 0eNq...)")
  end

  local inv = game.create_inventory(1)
  local ok, result = pcall(function()
    local stack = inv[1]
    -- import_stack: 0 = ok, -1 = ok with errors (modded content missing
    -- here — it still imports), 1 = failed outright.
    if stack.import_stack(params.string) == 1 or not stack.valid_for_read then
      error("that string isn't a valid blueprint export — copy it again from the blueprint's Export button")
    end
    if stack.is_blueprint_book then
      error("that's a blueprint BOOK — open it and send me a single blueprint from inside")
    end
    if not stack.is_blueprint then
      error("that string decodes to '" .. (try(function() return stack.name end) or "?")
        .. "', not a blueprint")
    end
    return decode(stack, try(function() return stack.label end), params.offset, params.limit)
  end)

  pcall(function() inv.destroy() end)
  if not ok then
    error(result, 0)
  end
  return result
end

-- ------------------------------------------------------------ enumeration

-- Every blueprint holder reachable for a player (or a companion): cursor
-- first, then main inventories, recursing into blueprint books (books nest —
-- a page can be another book, so track the full path).
local function collect_holders(params)
  local holders = {}
  local function add(holder, where, book, label)
    holders[#holders + 1] = { holder = holder, where = where, book = book, label = label }
  end

  local function scan_book(stack, where_prefix, path, depth)
    if depth > MAX_BOOK_DEPTH then return end
    local book_label = try(function() return stack.label end) or "unnamed book"
    local book_path = path and (path .. ' > "' .. book_label .. '"') or ('"' .. book_label .. '"')
    local book_inv = try(function() return stack.get_inventory(defines.inventory.item_main) end)
    if not book_inv then return end
    for j = 1, #book_inv do
      local page = book_inv[j]
      if page and page.valid_for_read then
        if page.is_blueprint then
          add(page, where_prefix .. " > book " .. book_path, book_path,
            try(function() return page.label end))
        elseif page.is_blueprint_book then
          scan_book(page, where_prefix, book_path, depth + 1)
        end
      end
    end
  end

  local function scan_inventory(inv, where_prefix)
    if not inv then return end
    for i = 1, #inv do
      local stack = inv[i]
      if stack and stack.valid_for_read then
        if stack.is_blueprint then
          add(stack, where_prefix, nil, try(function() return stack.label end))
        elseif stack.is_blueprint_book then
          scan_book(stack, where_prefix, nil, 1)
        end
      end
    end
  end

  local player
  if type(params.player) == "string" and params.player ~= "" then
    player = game.get_player(params.player)
    if not (player and player.connected) then
      error("player " .. params.player .. " isn't online")
    end
  else
    player = game.connected_players[1]
  end

  if player then
    -- Held blueprint: a real item on the cursor, or a library record (2.0).
    local cur = try(function() return player.cursor_stack end)
    if cur and try(function() return cur.valid_for_read and cur.is_blueprint end) then
      add(cur, "in " .. player.name .. "'s hand", nil, try(function() return cur.label end))
    elseif cur and try(function() return cur.valid_for_read and cur.is_blueprint_book end) then
      scan_book(cur, "in " .. player.name .. "'s hand", nil, 1)
    end
    local rec = try(function() return player.cursor_record end)
    if rec and try(function() return rec.valid and rec.type == "blueprint" end) then
      add(rec, "in " .. player.name .. "'s hand (library)", nil, try(function() return rec.label end))
    end
    scan_inventory(try(function() return player.get_main_inventory() end),
      player.name .. "'s inventory")
  end

  -- Every companion's inventory (the default one carries the starter books).
  for _, name in ipairs(companion.names()) do
    local c = companion.get(name)
    if c then
      scan_inventory(c.get_main_inventory(), name .. "'s inventory")
    end
  end

  return holders
end

-- Cheap entity count: prefer the dedicated counter over decoding the print.
local function entity_count_of(holder)
  local n = try(function() return holder.get_blueprint_entity_count() end)
  if n then return n end
  return try(function()
    local ents = holder.get_blueprint_entities()
    return ents and #ents or 0
  end) or 0
end

-- Bounded label list for error messages.
local function label_list(holders)
  local names = {}
  for i, h in ipairs(holders) do
    if i > MAX_LABELS_IN_ERROR then
      names[#names + 1] = string.format("… and %d more", #holders - MAX_LABELS_IN_ERROR)
      break
    end
    names[#names + 1] = h.label or "(unnamed)"
  end
  return table.concat(names, ", ")
end

function M.list(params)
  local holders = collect_holders(params)
  local out = {}
  for i, h in ipairs(holders) do
    if i > MAX_LISTED then break end
    out[#out + 1] = {
      label = h.label,
      where = h.where,
      book = h.book,
      entity_count = entity_count_of(h.holder),
    }
  end
  return {
    blueprints = out,
    total = #holders,
    note = "the game's blueprint LIBRARY window is invisible to mods — "
      .. "prints must be held on the cursor, in an inventory or in a book",
  }
end

-- Collect + filter (book) + match (label): the shared selection used by both
-- read_blueprint and the build_blueprint task.
local function choose_holder(params)
  local holders = collect_holders(params)
  if #holders == 0 then
    error("no blueprints found — hold one on the cursor, or keep them in an inventory/book "
      .. "(the library window itself is invisible to mods); a pasted string works too (import_blueprint)")
  end

  -- Optional book filter first: disambiguates duplicate labels across books.
  if type(params.book) == "string" and params.book ~= "" then
    local wanted_book = params.book:lower()
    local filtered = {}
    for _, h in ipairs(holders) do
      if h.book and h.book:lower():find(wanted_book, 1, true) then
        filtered[#filtered + 1] = h
      end
    end
    if #filtered == 0 then
      local seen, books = {}, {}
      for _, h in ipairs(holders) do
        if h.book and not seen[h.book] then
          seen[h.book] = true
          books[#books + 1] = h.book
        end
      end
      error('no book matching "' .. params.book .. '" — available books: '
        .. (#books > 0 and table.concat(books, ", ") or "(none)"))
    end
    holders = filtered
  end

  local wanted = type(params.label) == "string" and params.label:lower() or nil
  if wanted then
    for _, h in ipairs(holders) do
      if h.label and h.label:lower() == wanted then return h end
    end
    for _, h in ipairs(holders) do
      if h.label and h.label:lower():find(wanted, 1, true) then return h end
    end
    error('no blueprint matching "' .. params.label .. '" — available: ' .. label_list(holders))
  end
  return holders[1] -- cursor first, by collection order
end

function M.read(params)
  local chosen = choose_holder(params)
  local result = decode(chosen.holder, chosen.label, params.offset, params.limit)
  result.where = chosen.where
  result.book = chosen.book
  return result
end

-- Everything the build_blueprint task needs: the FULL print (no window),
-- positions still relative to the top-left entity, item + entity name per
-- step. See scripts/actions/build_blueprint.lua.
function M.resolve_for_build(params)
  local chosen = choose_holder(params)
  local norm = normalize(chosen.holder)
  return {
    label = chosen.label,
    where = chosen.where,
    book = chosen.book,
    entities = norm.list,
    items_needed = norm.items_needed,
    skipped = norm.skipped,
    size = norm.size,
  }
end

-- Same shape as resolve_for_build, decoded directly from an export string.
function M.resolve_string_for_build(bp_string)
  if type(bp_string) ~= "string" or #bp_string < 10 then
    error("blueprint_string must be a valid Factorio blueprint export string (starts with 0eNq...)")
  end
  local inv = game.create_inventory(1)
  local ok, result = pcall(function()
    local stack = inv[1]
    if stack.import_stack(bp_string) == 1 or not stack.valid_for_read then
      error("that string isn't a valid blueprint export — copy it again from the blueprint's Export button")
    end
    if stack.is_blueprint_book then
      error("that's a blueprint BOOK — open it and pass a single blueprint export string")
    end
    if not stack.is_blueprint then
      error("that string decodes to '" .. (try(function() return stack.name end) or "?")
        .. "', not a blueprint")
    end
    local norm = normalize(stack)
    return {
      label = try(function() return stack.label end),
      entities = norm.list,
      items_needed = norm.items_needed,
      skipped = norm.skipped,
      size = norm.size,
    }
  end)
  pcall(function() inv.destroy() end)
  if not ok then error(result, 0) end
  return result
end

local EXPORT_MAX_SIDE = 200

-- Capture player-force buildings in an area as a Factorio blueprint export
-- string (0eNq...) so agents can replicate working subfactories via plan_build.
function M.export(params)
  local c = companion.get()
  local surface, force
  if c then
    surface, force = c.surface, c.force
  else
    local player = game.connected_players[1]
    if not player then
      error("no companion and no connected players — call spawn_companion first")
    end
    surface, force = player.surface, player.force
  end

  local x1, y1, x2, y2
  if type(params.area) == "table" and type(params.area.left_top) == "table" and type(params.area.right_bottom) == "table" then
    x1, y1 = tonumber(params.area.left_top.x), tonumber(params.area.left_top.y)
    x2, y2 = tonumber(params.area.right_bottom.x), tonumber(params.area.right_bottom.y)
  elseif type(params.center) == "table" and tonumber(params.center.x) and tonumber(params.center.y) then
    local r = tonumber(params.radius) or 16
    if r < 1 or r > EXPORT_MAX_SIDE / 2 then
      error("radius must be between 1 and " .. (EXPORT_MAX_SIDE / 2))
    end
    x1, y1 = params.center.x - r, params.center.y - r
    x2, y2 = params.center.x + r, params.center.y + r
  end
  if not (x1 and y1 and x2 and y2) then
    error("export_blueprint needs area={left_top={x,y}, right_bottom={x,y}} or center={x,y} + radius")
  end
  if x1 > x2 then x1, x2 = x2, x1 end
  if y1 > y2 then y1, y2 = y2, y1 end
  if (x2 - x1) > EXPORT_MAX_SIDE or (y2 - y1) > EXPORT_MAX_SIDE then
    error("export area is limited to " .. EXPORT_MAX_SIDE .. "x" .. EXPORT_MAX_SIDE .. " tiles")
  end

  local inv = game.create_inventory(1)
  local ok, result = pcall(function()
    local stack = inv[1]
    stack.set_stack({ name = "blueprint" })
    stack.create_blueprint({
      surface = surface,
      force = force,
      area = { { x1, y1 }, { x2, y2 } },
      always_include_tiles = false,
      include_entities = true,
      include_modules = params.include_modules ~= false,
      include_station_names = params.include_station_names ~= false,
      include_trains = false,
      include_fuel = false,
    })
    if (try(function() return stack.get_blueprint_entity_count() end) or 0) == 0 then
      error(string.format("no buildings of your force in (%.0f, %.0f)-(%.0f, %.0f)", x1, y1, x2, y2))
    end
    if type(params.label) == "string" and params.label ~= "" then
      stack.label = params.label
    end
    local norm = normalize(stack)
    local counts = {}
    for _, e in ipairs(norm.list) do
      counts[e.name] = (counts[e.name] or 0) + 1
    end
    return {
      string = stack.export_stack(),
      label = try(function() return stack.label end),
      entity_counts = counts,
      total_entities = #norm.list,
      size = norm.size,
      area = { left_top = { x = x1, y = y1 }, right_bottom = { x = x2, y = y2 } },
    }
  end)
  pcall(function() inv.destroy() end)
  if not ok then error(result, 0) end
  return result
end

-- Stamp a reachable blueprint (by label/book/player) or export string using
-- Factorio's native LuaItemCommon/LuaRecord.build_blueprint so ghosts keep 100%
-- of blueprint metadata (module requests, logistic chest requests, chest bars,
-- splitter/inserter filters, circuit wires, train stops). Anchors top-left of
-- the blueprint bounding box at `anchor`.
function M.build_ghosts_native(params, surface, force)
  local anchor = params.anchor
  if type(anchor) ~= "table" or type(anchor.x) ~= "number" or type(anchor.y) ~= "number" then
    error("blueprint plan_build requires anchor={x,y}")
  end
  local bp_dir = math.floor(tonumber(params.direction) or 0) % 16
  if bp_dir ~= 0 and bp_dir ~= 4 and bp_dir ~= 8 and bp_dir ~= 12 then
    error("blueprint direction must be 0 (N), 4 (E), 8 (S), or 12 (W)")
  end
  local mode = (params.force_build ~= false)
    and defines.build_mode.forced
    or defines.build_mode.normal

  local function stamp_holder(holder)
    local ents = holder.get_blueprint_entities()
    if not ents or #ents == 0 then
      error("the blueprint is empty — no entities to build")
    end
    local min_x, min_y, max_x, max_y = math.huge, math.huge, -math.huge, -math.huge
    for _, e in ipairs(ents) do
      if e.position then
        min_x = math.min(min_x, e.position.x)
        min_y = math.min(min_y, e.position.y)
        max_x = math.max(max_x, e.position.x)
        max_y = math.max(max_y, e.position.y)
      end
    end
    local w = max_x - min_x
    local h = max_y - min_y
    local rot_w, rot_h = w, h
    if bp_dir == 4 or bp_dir == 12 then rot_w, rot_h = h, w end
    local center = {
      x = anchor.x + rot_w / 2,
      y = anchor.y + rot_h / 2,
    }
    local ghosts = holder.build_blueprint({
      surface = surface,
      force = force,
      position = center,
      direction = bp_dir,
      build_mode = mode,
      skip_fog_of_war = false,
      raise_built = true,
    }) or {}
    local placed = 0
    for _, g in ipairs(ghosts) do
      if g and g.valid then placed = placed + 1 end
    end
    return {
      placed = placed,
      failed = math.max(0, #ents - placed),
      total = #ents,
      obstacles_marked = 0,
    }
  end

  if type(params.blueprint_string) == "string" and params.blueprint_string ~= "" then
    if #params.blueprint_string < 10 then
      error("blueprint_string must be a valid Factorio blueprint export string (starts with 0eNq...)")
    end
    local inv = game.create_inventory(1)
    local ok, res = pcall(function()
      local stack = inv[1]
      if stack.import_stack(params.blueprint_string) == 1 or not stack.valid_for_read then
        error("that string isn't a valid blueprint export — copy it again from the blueprint's Export button")
      end
      if stack.is_blueprint_book then
        error("that's a blueprint BOOK — open it and pass a single blueprint export string")
      end
      if not stack.is_blueprint then
        error("that string does not decode to a blueprint")
      end
      return stamp_holder(stack)
    end)
    pcall(function() inv.destroy() end)
    if not ok then error(res, 0) end
    return res
  end

  local chosen = choose_holder({
    label = params.label,
    book = params.book,
    player = params.player,
  })
  return stamp_holder(chosen.holder)
end

return M
