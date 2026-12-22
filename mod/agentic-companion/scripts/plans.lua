-- Robot planning RPCs: ghost construction (explicit steps or blueprints),
-- upgrade/downgrade orders, consent-gated robot deconstruction, cancellation,
-- and pending order / logistic network inspection.
--
-- Fair-play invariant: plan_build ONLY places entity-ghost entities and never
-- calls revive() or mints items; construction robots supply real items from
-- the player's logistic network or personal roboport.
local companion = require("scripts.companion")
local blueprint = require("scripts.blueprint")

local M = {}

local MAX_PLAN_STEPS = 500
local MAX_BLUEPRINT_ENTITIES = 1000
local MAX_AREA_RADIUS = 100
local MAX_AREA_SIDE = 200
local MAX_FAILURES_REPORTED = 10
local MAX_GROUPS_REPORTED = 20

local function round1(v)
  return math.floor(v * 10 + 0.5) / 10
end

local function surface_and_force()
  local c = companion.get()
  if c then
    return c.surface, c.force, c
  end
  local player = game.connected_players[1]
  if not player then
    error("no companion and no connected players — call spawn_companion first")
  end
  return player.surface, player.force, nil
end

-- Resolve either {area={left_top={x,y}, right_bottom={x,y}}} or
-- {center={x,y}, radius=r} into a validated BoundingBox {{x1,y1},{x2,y2}}.
local function resolve_area(params, default_radius, max_radius)
  local limit_r = max_radius or MAX_AREA_RADIUS
  if type(params.area) == "table" then
    local lt, rb = params.area.left_top, params.area.right_bottom
    if type(lt) ~= "table" or type(rb) ~= "table"
      or type(lt.x) ~= "number" or type(lt.y) ~= "number"
      or type(rb.x) ~= "number" or type(rb.y) ~= "number"
    then
      error("area must be {left_top={x,y}, right_bottom={x,y}} with numeric coordinates")
    end
    local x1, x2 = math.min(lt.x, rb.x), math.max(lt.x, rb.x)
    local y1, y2 = math.min(lt.y, rb.y), math.max(lt.y, rb.y)
    if (x2 - x1) > MAX_AREA_SIDE or (y2 - y1) > MAX_AREA_SIDE then
      error("area width and height must each be at most " .. MAX_AREA_SIDE .. " tiles")
    end
    return { { x1, y1 }, { x2, y2 } }
  end

  local center = params.center
  if center == nil then
    local c = companion.get()
    if c then
      center = { x = c.position.x, y = c.position.y }
    end
  end
  if type(center) ~= "table" or type(center.x) ~= "number" or type(center.y) ~= "number" then
    error("provide either area={left_top={x,y}, right_bottom={x,y}} or center={x,y} + radius")
  end
  local r = tonumber(params.radius) or default_radius or 30
  if r < 1 or r > limit_r then
    error("radius must be between 1 and " .. limit_r .. " tiles")
  end
  return { { center.x - r, center.y - r }, { center.x + r, center.y + r } }
end

local function make_name_set(names)
  if names == nil then return nil end
  if type(names) ~= "table" then
    error("names must be an array of entity name strings")
  end
  if #names == 0 then return nil end
  local set = {}
  for _, n in ipairs(names) do
    if type(n) ~= "string" or n == "" then
      error("names must contain non-empty strings")
    end
    set[n] = true
  end
  return set
end

-- Rotate a relative blueprint offset (dx, dy) around (0, 0) by a 16-way
-- orthogonal direction (0=N, 4=E, 8=S, 12=W).
local function rotate_offset(dx, dy, dir)
  if dir == 4 then return -dy, dx end
  if dir == 8 then return -dx, -dy end
  if dir == 12 then return dy, -dx end
  return dx, dy
end

local function top_counts(map, limit)
  local list = {}
  for k, v in pairs(map) do
    list[#list + 1] = { name = k, count = v }
  end
  table.sort(list, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.name < b.name
  end)
  local out = {}
  for i = 1, math.min(#list, limit or MAX_GROUPS_REPORTED) do
    out[i] = list[i]
  end
  return out
end

-- Mark trees and minable rocks overlapping a ghost's approximate footprint
-- for robot deconstruction (matches Shift-clicking a blueprint).
local function mark_nature_obstacles(surface, force, proto, pos)
  local marked = 0
  local box = proto.collision_box
  local area
  if box and box.left_top and box.right_bottom then
    area = {
      { pos.x + box.left_top.x - 0.1, pos.y + box.left_top.y - 0.1 },
      { pos.x + box.right_bottom.x + 0.1, pos.y + box.right_bottom.y + 0.1 },
    }
  else
    area = { { pos.x - 1, pos.y - 1 }, { pos.x + 1, pos.y + 1 } }
  end
  for _, e in ipairs(surface.find_entities_filtered({ area = area, type = { "tree", "simple-entity" } })) do
    if e.valid and not e.to_be_deconstructed() then
      local minable = false
      pcall(function() minable = e.prototype.mineable_properties.minable end)
      if minable then
        local ok, res = pcall(e.order_deconstruction, force)
        if ok and res then marked = marked + 1 end
      end
    end
  end
  return marked
end

-- ----------------------------------------------------------------- plan_build

local function resolve_ghost_entity_name(step)
  if type(step.entity) == "string" and step.entity ~= "" then
    local proto = prototypes.entity[step.entity]
    if not proto then
      return nil, "unknown entity '" .. step.entity .. "'"
    end
    return step.entity, proto
  end
  if type(step.item) ~= "string" or step.item == "" then
    return nil, "each step requires item (or entity) name"
  end
  local item_proto = prototypes.item[step.item]
  if item_proto and item_proto.place_result then
    return item_proto.place_result.name, item_proto.place_result
  end
  local ent_proto = prototypes.entity[step.item]
  if ent_proto then
    return step.item, ent_proto
  end
  return nil, "'" .. step.item .. "' is not a placeable item or entity"
end

function M.plan_build(params)
  local surface, force = surface_and_force()
  local force_build = params.force_build ~= false
  local steps = {}
  local skipped_bp = nil

  if type(params.steps) == "table" and #params.steps > 0 then
    if #params.steps > MAX_PLAN_STEPS then
      error("plan_build takes at most " .. MAX_PLAN_STEPS .. " explicit steps (got " .. #params.steps .. ")")
    end
    for i, s in ipairs(params.steps) do
      if type(s) ~= "table" or type(s.position) ~= "table"
        or type(s.position.x) ~= "number" or type(s.position.y) ~= "number"
      then
        error(string.format("step %d must include position={x,y} with numeric coordinates", i))
      end
      steps[i] = {
        item = s.item,
        entity = s.entity,
        position = { x = s.position.x, y = s.position.y },
        direction = math.floor(tonumber(s.direction) or 0) % 16,
        recipe = s.recipe,
        type = s.type,
      }
    end
  elseif (type(params.blueprint_string) == "string" and params.blueprint_string ~= "")
    or (type(params.label) == "string" and params.label ~= "")
  then
    -- Use native build_blueprint when available (preserves 100% of blueprint
    -- metadata: modules, logistic chest requests, filters, bars, circuit wires).
    if type(blueprint.build_ghosts_native) == "function" then
      return blueprint.build_ghosts_native(params, surface, force)
    end
    local anchor = params.anchor
    if type(anchor) ~= "table" or type(anchor.x) ~= "number" or type(anchor.y) ~= "number" then
      error("blueprint plan_build requires anchor={x,y}")
    end
    local bp_dir = math.floor(tonumber(params.direction) or 0) % 16
    if bp_dir ~= 0 and bp_dir ~= 4 and bp_dir ~= 8 and bp_dir ~= 12 then
      error("blueprint direction must be 0 (N), 4 (E), 8 (S), or 12 (W)")
    end

    local resolved
    if type(params.blueprint_string) == "string" and params.blueprint_string ~= "" then
      resolved = blueprint.resolve_string_for_build(params.blueprint_string)
    else
      resolved = blueprint.resolve_for_build({
        label = params.label,
        book = params.book,
        player = params.player,
      })
    end
    if #resolved.entities > MAX_BLUEPRINT_ENTITIES then
      error(string.format("blueprint has %d entities (max %d per plan_build)",
        #resolved.entities, MAX_BLUEPRINT_ENTITIES))
    end
    if resolved.skipped and #resolved.skipped > 0 then
      skipped_bp = resolved.skipped
    end
    for i, e in ipairs(resolved.entities) do
      local dx, dy = rotate_offset(e.position.x, e.position.y, bp_dir)
      steps[i] = {
        item = e.item,
        entity = e.name,
        position = { x = anchor.x + dx, y = anchor.y + dy },
        direction = ((e.direction or 0) + bp_dir) % 16,
        recipe = e.recipe,
        type = e.type,
      }
    end
  else
    error("plan_build requires either steps=[...] or blueprint_string/label + anchor={x,y}")
  end

  local placed, failed, obstacles_marked = 0, 0, 0
  local failures = {}
  local function record_failure(idx, why)
    failed = failed + 1
    if #failures < MAX_FAILURES_REPORTED then
      failures[#failures + 1] = { index = idx, reason = why }
    end
  end

  for i, step in ipairs(steps) do
    local ent_name, proto_or_err = resolve_ghost_entity_name(step)
    if not ent_name then
      record_failure(i, proto_or_err)
    else
      local proto = proto_or_err
      if proto.type == "character" or proto.type == "unit" or proto.type == "unit-spawner" then
        record_failure(i, ent_name .. " cannot be placed as a construction ghost")
      else
        local check_ok = surface.can_place_entity({
          name = ent_name,
          position = step.position,
          direction = step.direction,
          force = force,
          build_check_type = defines.build_check_type.blueprint_ghost,
          forced = force_build,
        })
        if not check_ok then
          record_failure(i, string.format("cannot place %s ghost at (%.1f, %.1f)",
            ent_name, step.position.x, step.position.y))
        else
          if force_build then
            obstacles_marked = obstacles_marked + mark_nature_obstacles(surface, force, proto, step.position)
          end
          local spec = {
            name = "entity-ghost",
            inner_name = ent_name,
            position = step.position,
            direction = step.direction,
            force = force,
            raise_built = true,
          }
          if type(step.recipe) == "string" and step.recipe ~= "" then
            spec.recipe = step.recipe
          end
          if step.type == "input" or step.type == "output" then
            spec.type = step.type
          end
          local ghost = surface.create_entity(spec)
          if ghost then
            placed = placed + 1
          else
            record_failure(i, string.format("engine refused %s ghost at (%.1f, %.1f)",
              ent_name, step.position.x, step.position.y))
          end
        end
      end
    end
  end

  return {
    placed = placed,
    failed = failed,
    total = #steps,
    obstacles_marked = obstacles_marked,
    failures = (#failures > 0) and failures or nil,
    skipped = skipped_bp,
  }
end

-- ---------------------------------------------------------------- plan_upgrade

-- Marks matching entities in the area for robot upgrade OR downgrade using
-- Factorio's native fast-replace target validation.
function M.plan_upgrade(params)
  local surface, force = surface_and_force()
  if type(params.from) ~= "string" or params.from == "" then
    error("plan_upgrade requires from = <source entity name>")
  end
  if type(params.to) ~= "string" or params.to == "" then
    error("plan_upgrade requires to = <target entity name>")
  end
  if not prototypes.entity[params.from] then
    error("unknown source entity '" .. params.from .. "'")
  end
  if not prototypes.entity[params.to] then
    error("unknown target entity '" .. params.to .. "'")
  end
  if params.from == params.to and (params.quality == nil or params.quality == "") then
    error("from and to are identical ('" .. params.from .. "') with no quality change")
  end

  local area = resolve_area(params, 30)
  local target = params.to
  if type(params.quality) == "string" and params.quality ~= "" then
    target = { name = params.to, quality = params.quality }
  end

  local entities = surface.find_entities_filtered({
    area = area,
    force = force,
    name = params.from,
  })
  local matched, ordered, rejected = 0, 0, 0
  for _, e in ipairs(entities) do
    if e.valid and e.type ~= "character" and e.type ~= "entity-ghost" then
      matched = matched + 1
      local ok, res = pcall(e.order_upgrade, { target = target, force = force })
      if ok and res then
        ordered = ordered + 1
      else
        rejected = rejected + 1
      end
    end
  end

  return {
    from = params.from,
    to = params.to,
    quality = params.quality,
    matched = matched,
    ordered = ordered,
    rejected = rejected,
  }
end

-- ------------------------------------------------------------ plan_deconstruct

-- Marks entities in an area for robot deconstruction. Consent-gated like
-- manual deconstruct: confirm must be true.
function M.plan_deconstruct(params)
  local surface, force = surface_and_force()
  if params.confirm ~= true then
    error("robot deconstruction needs explicit player consent — ask the player first, then retry with confirm=true")
  end

  local area = resolve_area(params, 20)
  local name_set = make_name_set(params.names)
  local trees_and_rocks = params.trees_and_rocks_only == true

  local candidates
  if trees_and_rocks then
    candidates = surface.find_entities_filtered({ area = area, type = { "tree", "simple-entity" } })
  elseif name_set then
    candidates = surface.find_entities_filtered({ area = area })
  else
    candidates = surface.find_entities_filtered({ area = area, force = force })
  end

  local marked, already_marked, skipped = 0, 0, 0
  for _, e in ipairs(candidates) do
    if e.valid and e.type ~= "character" and e.type ~= "resource" then
      local allow = true
      if name_set then
        local match_name = (e.type == "entity-ghost") and e.ghost_name or e.name
        allow = name_set[match_name] == true
      end
      if allow and not trees_and_rocks then
        -- Only touch player-force entities or explicit neutral trees/rocks.
        if e.force ~= force and e.type ~= "tree" and e.type ~= "simple-entity" then
          allow = false
        end
      end
      if allow then
        local minable = false
        pcall(function()
          minable = (e.type == "entity-ghost") or (e.prototype.mineable_properties.minable == true)
        end)
        if not minable then
          skipped = skipped + 1
        elseif e.to_be_deconstructed() then
          already_marked = already_marked + 1
        else
          local ok, res = pcall(e.order_deconstruction, force)
          if ok and res then marked = marked + 1 else skipped = skipped + 1 end
        end
      end
    end
  end

  return {
    marked = marked,
    already_marked = already_marked,
    skipped = skipped,
  }
end

-- ----------------------------------------------------------------- cancel_plan

function M.cancel_plan(params)
  local surface, force = surface_and_force()
  local area = resolve_area(params, 30)
  local kind = params.kind or "all"
  if kind ~= "all" and kind ~= "ghosts" and kind ~= "upgrades" and kind ~= "deconstruction" then
    error("kind must be 'all', 'ghosts', 'upgrades', or 'deconstruction'")
  end
  local name_set = make_name_set(params.names)

  local ghosts_removed, upgrades_cancelled, deconstructions_cancelled = 0, 0, 0

  if kind == "all" or kind == "ghosts" then
    for _, g in ipairs(surface.find_entities_filtered({
      area = area,
      force = force,
      type = { "entity-ghost", "tile-ghost" },
    })) do
      if g.valid then
        local gname = g.ghost_name
        if not name_set or name_set[gname] then
          g.destroy()
          ghosts_removed = ghosts_removed + 1
        end
      end
    end
  end

  if kind == "all" or kind == "upgrades" then
    for _, e in ipairs(surface.find_entities_filtered({ area = area, force = force })) do
      if e.valid and e.to_be_upgraded() then
        if not name_set or name_set[e.name] then
          local ok, res = pcall(e.cancel_upgrade, force)
          if ok and res then upgrades_cancelled = upgrades_cancelled + 1 end
        end
      end
    end
  end

  if kind == "all" or kind == "deconstruction" then
    for _, e in ipairs(surface.find_entities_filtered({ area = area, to_be_deconstructed = true })) do
      if e.valid then
        if not name_set or name_set[e.name] then
          local ok = pcall(e.cancel_deconstruction, force)
          if ok and not e.to_be_deconstructed() then
            deconstructions_cancelled = deconstructions_cancelled + 1
          end
        end
      end
    end
  end

  return {
    ghosts_removed = ghosts_removed,
    upgrades_cancelled = upgrades_cancelled,
    deconstructions_cancelled = deconstructions_cancelled,
  }
end

-- ----------------------------------------------------------------- plan_status

function M.plan_status(params)
  local surface, force, c = surface_and_force()
  local area = resolve_area(params, 60, 200)

  local ghost_counts, upgrade_counts, decon_counts = {}, {}, {}
  local ghosts_total, upgrades_total, decons_total = 0, 0, 0
  local g_min_x, g_min_y, g_max_x, g_max_y = math.huge, math.huge, -math.huge, -math.huge

  for _, g in ipairs(surface.find_entities_filtered({
    area = area,
    force = force,
    type = { "entity-ghost", "tile-ghost" },
  })) do
    if g.valid then
      local gname = g.ghost_name or g.name
      ghost_counts[gname] = (ghost_counts[gname] or 0) + 1
      ghosts_total = ghosts_total + 1
      if g.position.x < g_min_x then g_min_x = g.position.x end
      if g.position.y < g_min_y then g_min_y = g.position.y end
      if g.position.x > g_max_x then g_max_x = g.position.x end
      if g.position.y > g_max_y then g_max_y = g.position.y end
    end
  end

  for _, e in ipairs(surface.find_entities_filtered({ area = area, force = force })) do
    if e.valid and e.to_be_upgraded() then
      local target_proto = nil
      pcall(function() target_proto = e.get_upgrade_target() end)
      local label = e.name .. " -> " .. ((target_proto and target_proto.name) or "?")
      upgrade_counts[label] = (upgrade_counts[label] or 0) + 1
      upgrades_total = upgrades_total + 1
    end
  end

  for _, e in ipairs(surface.find_entities_filtered({ area = area, to_be_deconstructed = true })) do
    if e.valid then
      decon_counts[e.name] = (decon_counts[e.name] or 0) + 1
      decons_total = decons_total + 1
    end
  end

  local roboports_in_area = surface.count_entities_filtered({
    area = area,
    force = force,
    type = "roboport",
  })

  local networks = {}
  pcall(function()
    local by_surface = force.logistic_networks and force.logistic_networks[surface.name]
    if type(by_surface) == "table" then
      for i, net in ipairs(by_surface) do
        if net and net.valid then
          networks[#networks + 1] = {
            index = i,
            cells = net.cells and #net.cells or 0,
            available_construction_robots = net.available_construction_robots or 0,
            all_construction_robots = net.all_construction_robots or 0,
            available_logistic_robots = net.available_logistic_robots or 0,
            all_logistic_robots = net.all_logistic_robots or 0,
            providers = net.providers and #net.providers or 0,
            requesters = net.requesters and #net.requesters or 0,
          }
        end
      end
    end
  end)

  local personal_roboport = nil
  if c then
    pcall(function()
      local cell = c.logistic_cell
      if cell and cell.valid then
        personal_roboport = {
          construction_radius = round1(cell.construction_radius or 0),
          stationed_construction_robots = cell.stationed_construction_robot_count or 0,
          allow_dispatching_robots = c.allow_dispatching_robots == true,
        }
      end
    end)
  end

  return {
    surface = surface.name,
    area = {
      left_top = { x = round1(area[1][1]), y = round1(area[1][2]) },
      right_bottom = { x = round1(area[2][1]), y = round1(area[2][2]) },
    },
    ghosts_total = ghosts_total,
    ghosts = top_counts(ghost_counts),
    ghost_bounds = ghosts_total > 0 and {
      min_x = round1(g_min_x),
      min_y = round1(g_min_y),
      max_x = round1(g_max_x),
      max_y = round1(g_max_y),
    } or nil,
    upgrades_total = upgrades_total,
    upgrades = top_counts(upgrade_counts),
    deconstructions_total = decons_total,
    deconstructions = top_counts(decon_counts),
    roboports_in_area = roboports_in_area,
    networks = networks,
    personal_roboport = personal_roboport,
  }
end

return M
