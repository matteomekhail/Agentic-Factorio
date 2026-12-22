// The single tool registry, shared by the built-in agent loop and the MCP
// server. Tool results are short natural-language strings; errors are returned
// as "Error: ..." strings too, so the model can react instead of crashing.
import { z } from "zod";
import {
  type AlertsResult,
  type AnalyzeFactoryResult,
  asArray,
  type BattleReportResult,
  type BuildableArea,
  type CancelPlanResult,
  type CancelResearchResult,
  type CanPlaceResult,
  type ConfigureEntityResult,
  type ConnectWireResult,
  type DescribePrototypesResult,
  type EquipEquipmentResult,
  type EquipmentGridResult,
  type EquipmentGridSummary,
  type EquipResult,
  type ExportBlueprintResult,
  type GetStateResult,
  type ImportedBlueprint,
  type InspectResult,
  type ListTechnologiesResult,
  type MapOverviewResult,
  type MapWarningsResult,
  type PlanBuildResult,
  type PlanDeconstructResult,
  type PlanStatusResult,
  type PlanUpgradeResult,
  type ProductionStatsResult,
  type PrototypeInfo,
  type ReadCircuitEntityResult,
  type RouteResult,
  type ScanAreaResult,
  type SpawnResult,
  type StartResearchResult,
  type Task,
  type TraceBeltResult,
  type UnequipEquipmentResult,
} from "../types.js";
import { captureView } from "../vision.js";
import type { ToolSpec } from "./adapter.js";
import { defineTool as spec, directionField, itemsField } from "./core.js";

const num = (n: number): string => n.toLocaleString("en-US");

const DIR_NAMES: Record<number, string> = {
  0: "north",
  2: "northeast",
  4: "east",
  6: "southeast",
  8: "south",
  10: "southwest",
  12: "west",
  14: "northwest",
};
const dirName = (d: number): string => DIR_NAMES[d] ?? `direction ${d}`;

function formatGridBrief(grid: EquipmentGridSummary): string {
  const counts = Object.entries(grid.counts ?? {});
  const items = counts.length > 0
    ? counts.map(([n, q]) => `${n} x${q}`).join(", ")
    : "empty";
  const extras: string[] = [];
  if (grid.generator_kw > 0) extras.push(`gen ${num(grid.generator_kw)} kW`);
  if (grid.solar_kw > 0) extras.push(`solar ${num(grid.solar_kw)} kW`);
  if (grid.max_shield > 0) extras.push(`shield ${grid.shield}/${grid.max_shield}`);
  if (grid.movement_bonus > 0) extras.push(`+${Math.round(grid.movement_bonus * 100)}% speed`);
  if (grid.inventory_bonus > 0) extras.push(`+${grid.inventory_bonus} slots`);
  const statStr = extras.length > 0 ? ` (${extras.join(", ")})` : "";
  return `grid ${grid.width}x${grid.height}: ${items}${statStr}`;
}

function formatGridDetail(grid: EquipmentGridResult): string {
  const lines = [`Armor equipment grid (${grid.width}x${grid.height}):`];
  const entries = asArray(grid.equipment);
  if (entries.length === 0) {
    lines.push("Empty.");
  } else {
    for (const eq of entries) {
      const extras: string[] = [];
      if (eq.max_energy_kj) extras.push(`energy ${num(eq.energy_kj ?? 0)}/${num(eq.max_energy_kj)} kJ`);
      if (eq.max_shield) extras.push(`shield ${eq.shield ?? 0}/${eq.max_shield}`);
      const suffix = extras.length > 0 ? ` (${extras.join(", ")})` : "";
      lines.push(`- ${eq.name} at (${eq.position.x}, ${eq.position.y})${suffix}`);
    }
  }
  const stats = [
    `generator ${num(grid.generator_kw)} kW`,
    `solar ${num(grid.solar_kw)} kW`,
    `battery ${num(grid.battery_kj)}/${num(grid.battery_capacity_kj)} kJ`,
    `shield ${grid.shield}/${grid.max_shield}`,
  ];
  if (grid.movement_bonus > 0) stats.push(`movement +${Math.round(grid.movement_bonus * 100)}%`);
  if (grid.inventory_bonus > 0) stats.push(`inventory +${grid.inventory_bonus} slots`);
  lines.push(`Stats: ${stats.join("; ")}.`);
  return lines.join("\n");
}

export function formatState(state: GetStateResult): string {
  const lines: string[] = [];

  if (state.companion) {
    const c = state.companion;
    lines.push(
      `You are ${c.name ?? "AI"} at (${c.position.x}, ${c.position.y}), health ${c.health}${c.vehicle ? `, driving a ${c.vehicle}` : ""}.`,
    );
    const inv = Object.entries(c.inventory ?? {});
    lines.push(
      inv.length === 0
        ? "Your inventory is empty."
        : `Inventory: ${inv.map(([n, q]) => `${n} x${q}`).join(", ")}.`,
    );
    if (c.equipment) {
      const eq = c.equipment;
      const ammo = Object.entries(eq.ammo ?? {});
      const gridNote = eq.grid ? `; ${formatGridBrief(eq.grid)}` : "";
      lines.push(
        `Equipment — gun: ${eq.gun ?? "none"}; ammo: ${
          ammo.length > 0 ? ammo.map(([n, q]) => `${n} x${q}`).join(", ") : "none"
        }; armor: ${eq.armor ?? "none"}${gridNote}.`,
      );
    }
    if (c.active_task) {
      const queued = c.queue_length > 0 ? `, ${c.queue_length} more task(s) queued` : "";
      lines.push(`Currently busy with task #${c.active_task.id} (${c.active_task.type})${queued}.`);
    } else if (c.queue_length > 0) {
      lines.push(`${c.queue_length} task(s) queued.`);
    }
  } else {
    lines.push("You have no body yet (companion character missing — use respawn).");
  }

  const crew = asArray(state.other_companions);
  if (crew.length > 0) {
    lines.push(
      "Your crew: " +
        crew
          .map((m) => {
            if (m.dead) return `${m.name} is DEAD (respawn with name "${m.name}")`;
            const task = m.active_task ? `doing ${m.active_task.type}` : "IDLE";
            return `${m.name} at (${m.position?.x}, ${m.position?.y}), hp ${m.health}, ${task}${m.vehicle ? `, in a ${m.vehicle}` : ""}`;
          })
          .join("; ") +
        ".",
    );
  } else if (state.companion) {
    lines.push(
      'Crew: just you — up to 3 more companions can work in parallel (respawn {name:"Anna"} to add one, then pass companion:"Anna" + background:true on action tools).',
    );
  }

  const players = asArray(state.players);
  if (players.length > 0) {
    lines.push(
      "Players: " +
        players
          .map((p) => `${p.name} at (${p.position.x}, ${p.position.y}), ${p.distance} tiles away`)
          .join("; ") +
        ".",
    );
  }

  const patches = asArray(state.resource_patches);
  lines.push(
    patches.length === 0
      ? "No ore patches visible nearby."
      : "Resource patches: " +
          patches
            .map(
              (p) =>
                `${p.name} — ${num(p.total_amount)} total in ${p.entity_count} tiles, ` +
                `center (${p.center.x}, ${p.center.y}), ${Math.round(p.distance)} tiles away`,
            )
            .join("; ") +
          ".",
  );

  lines.push(`Trees within view: ${state.trees_nearby}.`);

  const structures = asArray(state.structures);
  if (structures.length > 0) {
    lines.push(
      "Structures: " +
        structures
          .map((s) => {
            const status = s.status
              ? " — " +
                Object.entries(s.status)
                  .map(([name, n]) => `${n} ${name.replace(/_/g, " ")}`)
                  .join(", ")
              : "";
            return `${s.name} x${s.count} (nearest at (${s.nearest.x}, ${s.nearest.y})${status})`;
          })
          .join("; ") +
        ".",
    );
  }

  if (state.enemies) {
    const e = state.enemies;
    if (e.nearest_distance === undefined && e.spawners === 0) {
      lines.push("No enemies in view.");
    } else {
      const bits: string[] = [];
      if (e.nearest_distance !== undefined) {
        bits.push(`nearest ${Math.round(e.nearest_distance)} tiles away`);
      }
      bits.push(`${e.spawners} spawner(s) in view`);
      lines.push(`Enemies: ${bits.join(", ")}.`);
    }
  }

  if (state.research) {
    lines.push(
      `Researching ${state.research.current} (${Math.round(state.research.progress * 100)}%).`,
    );
  }

  if (state.power) {
    const p = state.power;
    const bits: string[] = [];
    if (p.production_kw !== undefined) {
      bits.push(`producing ${num(p.production_kw)} kW, using ${num(p.consumption_kw ?? 0)} kW`);
    }
    const top = Object.entries(p.top_consumers_kw ?? {});
    if (top.length > 0) {
      bits.push(`top consumers: ${top.map(([n, kw]) => `${n} ${num(kw)} kW`).join(", ")}`);
    }
    if (p.starving_machines) {
      bits.push(`${p.starving_machines} machine(s) starving for power`);
    }
    lines.push(
      `Power (${p.networks} network${p.networks === 1 ? "" : "s"}): ${bits.join("; ") || "no flow data"}.`,
    );
  }

  if (state.production_top) {
    const prod = Object.entries(state.production_top);
    if (prod.length > 0) {
      lines.push(
        "Top production (last minute): " +
          prod
            .map(([n, p]) =>
              `${n} ${num(p.produced_per_min)}/min made, ${num(p.consumed_per_min)}/min used` +
              ` (${num(p.produced_total)} all-time)`)
            .join("; ") +
          ".",
      );
    }
  }

  return lines.join("\n");
}

function formatInspect(e: InspectResult): string {
  const parts: string[] = [];
  const facing = e.direction !== undefined ? `, facing ${dirName(e.direction)}` : "";
  parts.push(`${e.name} (${e.type}) at (${e.position.x}, ${e.position.y})${facing}.`);
  if (e.health !== undefined) parts.push(`Health ${e.health}.`);
  if (e.status) parts.push(`Status: ${e.status.replace(/_/g, " ")}.`);
  if (e.recipe) {
    const progress =
      e.crafting_progress !== undefined ? ` (${Math.round(e.crafting_progress * 100)}% done)` : "";
    parts.push(`Recipe: ${e.recipe}${progress}.`);
  }
  if (e.energy) parts.push(`Energy: ${num(Math.round(e.energy))}.`);
  if (e.amount !== undefined) parts.push(`Resource amount left: ${num(e.amount)}.`);
  if (e.belt_contents) {
    const items = Object.entries(e.belt_contents);
    parts.push(
      items.length === 0
        ? "Nothing on the belt."
        : `On the belt: ${items.map(([n, q]) => `${n} x${q}`).join(", ")}.`,
    );
  }
  if (e.fluids) {
    const fluids = Object.entries(e.fluids);
    if (fluids.length > 0) {
      parts.push(`Fluids: ${fluids.map(([n, q]) => `${n} ${num(q)}`).join(", ")}.`);
    }
  }
  if (e.no_fluids) parts.push("Fluid system: completely empty.");
  if (e.inventories) {
    for (const [invName, contents] of Object.entries(e.inventories)) {
      const items = Object.entries(contents);
      parts.push(
        items.length === 0
          ? `${invName} inventory: empty.`
          : `${invName} inventory: ${items.map(([n, q]) => `${n} x${q}`).join(", ")}.`,
      );
    }
  }
  if (e.inventory_slots_limit !== undefined) {
    parts.push(`Slot limit: ${e.inventory_slots_limit}/${e.inventory_slots_total ?? "?"} slots.`);
  }
  const reqs = asArray(e.logistic_requests);
  if (reqs.length > 0) {
    parts.push(
      `Logistic requests: ${reqs.map((r) => `${r.name} >=${r.min}${r.max !== undefined ? `..${r.max}` : ""}`).join(", ")}.`,
    );
  }
  if (e.trash_not_requested) parts.push("Trash unrequested: on.");
  if (e.splitter) {
    const spBits: string[] = [];
    if (e.splitter.input_priority) spBits.push(`in=${e.splitter.input_priority}`);
    if (e.splitter.output_priority) spBits.push(`out=${e.splitter.output_priority}`);
    if (e.splitter.filter) spBits.push(`filter=${e.splitter.filter}`);
    if (spBits.length > 0) parts.push(`Splitter: ${spBits.join(", ")}.`);
  }
  if (e.inserter) {
    const insBits: string[] = [];
    const filters = asArray(e.inserter.filters);
    if (filters.length > 0) {
      insBits.push(`${e.inserter.filter_mode ?? "whitelist"} [${filters.join(", ")}]`);
    }
    if (e.inserter.stack_size) insBits.push(`stack_size=${e.inserter.stack_size}`);
    if (insBits.length > 0) parts.push(`Inserter: ${insBits.join(", ")}.`);
  }
  if (e.rocket_parts !== undefined) {
    const st = e.rocket_silo_status ? ` (${e.rocket_silo_status.replace(/_/g, " ")})` : "";
    parts.push(`Rocket parts: ${e.rocket_parts}${st}.`);
  }
  if (e.train_stop) {
    const lim = e.train_stop.trains_limit !== undefined ? `limit=${e.train_stop.trains_limit}` : "limit=unlimited";
    const prio = e.train_stop.priority !== undefined ? `, priority=${e.train_stop.priority}` : "";
    parts.push(`Train stop "${e.train_stop.name ?? "?"}" (${lim}${prio}).`);
  }
  if (e.wagon_filters) {
    const wf = Object.entries(e.wagon_filters).map(([n, q]) => `${n} x${q}`).join(", ");
    if (wf) parts.push(`Wagon filters: ${wf}.`);
  }
  if (e.wires) {
    const ws = Object.entries(e.wires).map(([k, q]) => `${k}(${q})`).join(", ");
    if (ws) parts.push(`Wires: ${ws}.`);
  }
  return parts.join(" ");
}

function formatReadCircuit(e: ReadCircuitEntityResult): string {
  const parts: string[] = [`${e.name} (${e.type}) at (${e.position.x}, ${e.position.y}):`];
  const conns = Object.entries(e.connections ?? {});
  if (conns.length === 0) {
    parts.push("Wires: none.");
  } else {
    const desc = conns.map(([k, info]) => {
      const nb = asArray(info.neighbors).map((n) => `${n.name}@(${n.x},${n.y})`).join(", ");
      return `${k}[net ${info.network_id ?? "?"}] -> ${nb}`;
    });
    parts.push(`Wires: ${desc.join("; ")}.`);
  }
  const fmtSigs = (list: unknown) => {
    const arr = asArray(list as Array<{ name: string; count: number }>);
    return arr.length === 0 ? "none" : arr.slice(0, 20).map((s) => `${s.name}=${s.count}`).join(", ");
  };
  parts.push(`Signals red: ${fmtSigs(e.signals?.red)}; green: ${fmtSigs(e.signals?.green)}.`);
  if (e.output_signals) {
    parts.push(
      `Output signals red: ${fmtSigs(e.output_signals.red)}; green: ${fmtSigs(e.output_signals.green)}.`,
    );
  }
  if (e.control_behavior && Object.keys(e.control_behavior).length > 0) {
    parts.push(`Behavior: ${JSON.stringify(e.control_behavior)}.`);
  }
  return parts.join(" ");
}

function formatScan(res: ScanAreaResult): string {
  const lines: string[] = [];
  lines.push(
    `Scanned ${res.width}x${res.height} tiles. Grid origin (top-left corner) is map ` +
      `(${res.origin.x}, ${res.origin.y}); the tile at grid[row][col] is map ` +
      `(${res.origin.x} + col, ${res.origin.y} + row). Rows run north to south, columns west to east.`,
  );
  lines.push("```");
  lines.push(...asArray(res.grid));
  lines.push("```");
  const legend = Object.entries(res.legend ?? {});
  if (legend.length > 0) {
    lines.push("Legend:");
    for (const [symbol, meaning] of legend) lines.push(`${symbol} = ${meaning}`);
  }
  if (res.note) lines.push(res.note);
  return lines.join("\n");
}

const offsetStr = (o: { x: number; y: number }): string => `(${o.x}, ${o.y})`;

function formatPrototype(name: string, p: PrototypeInfo): string {
  if (p.kind === "recipe") {
    const fmt = (r: Record<string, number> | Record<string, never> | undefined): string =>
      Object.entries(r ?? {})
        .map(([n, q]) => `${q}x ${n}`)
        .join(" + ") || "nothing";
    const bits = [`recipe ${fmt(p.ingredients)} -> ${fmt(p.products)}`];
    if (typeof p.energy === "number") bits.push(`${p.energy}s craft time`);
    if (p.category) bits.push(`category ${p.category}`);
    if (p.enabled === false) bits.push("NOT unlocked yet (needs research)");
    return `${name}: ${bits.join(", ")}`;
  }
  if (p.kind !== "entity") {
    return `${name}: unknown — no item, entity or recipe by this name; check the exact internal name (lowercase-with-dashes)`;
  }
  const bits: string[] = [`entity ${p.tile_width ?? "?"}x${p.tile_height ?? "?"}`];
  if (p.entity && p.entity !== name) bits.push(`places entity "${p.entity}"`);
  if (p.placed_by_item && p.placed_by_item !== name) {
    bits.push(`place with item "${p.placed_by_item}"`);
  }
  if (p.energy === "burner") {
    const fuels = asArray(p.fuel_categories);
    bits.push(`burner (${fuels.length > 0 ? fuels.join("/") : "chemical"} fuel)`);
  } else if (typeof p.energy === "string") {
    bits.push(`${p.energy} powered`);
  }
  if (p.mining_speed !== undefined) bits.push(`mining speed ${p.mining_speed}`);
  if (p.drop_offset) {
    bits.push(
      `drops output at offset ${offsetStr(p.drop_offset)} when facing north — rotate the offset with the direction`,
    );
  }
  if (p.inserter_pickup_offset && p.inserter_drop_offset) {
    bits.push(
      `picks up at offset ${offsetStr(p.inserter_pickup_offset)} and drops at ` +
        `${offsetStr(p.inserter_drop_offset)} when facing north — both rotate with the direction`,
    );
  }
  const crafts = asArray(p.crafting_categories);
  if (crafts.length > 0) bits.push(`crafts categories: ${crafts.join(", ")}`);
  if (p.range !== undefined) bits.push(`range ${p.range}`);
  if (p.belt_speed !== undefined) bits.push(`belt speed ${p.belt_speed}`);
  return `${name}: ${bits.join(", ")}`;
}


/** Wraps a typed run function into a ToolSpec: re-validates args with the
 *  schema and converts any failure into an "Error: ..." string. */
function formatImported(bp: ImportedBlueprint): string {
  const entities = asArray(bp.entities);
  // Print the WHOLE window: build_plan needs every position, and the window
  // size is already capped mod-side (default 100, max 200).
  const lines = entities.map(
    (e) =>
      `  ${e.name} at +(${e.position.x}, ${e.position.y})${e.direction ? ` dir ${e.direction}` : ""}${e.recipe ? ` recipe ${e.recipe}` : ""}`,
  );
  const needed = Object.entries(bp.items_needed ?? {})
    .map(([n, c]) => `${n} x${c}`)
    .join(", ");
  const skipped = asArray((bp.skipped as string[] | undefined) ?? []);
  const total = bp.total_entities ?? entities.length;
  const offset = bp.offset ?? 0;
  const windowNote =
    total > entities.length
      ? ` Showing entities ${offset + 1}–${offset + entities.length} of ${total}.`
      : "";
  return [
    `Blueprint${bp.label ? ` "${bp.label}"` : ""}: ${total} entities, ${bp.size.w}x${bp.size.h} tiles footprint. Positions are RELATIVE — add your anchor before building.${windowNote}`,
    ...lines,
    bp.next_offset !== undefined
      ? `… more entities follow — build this batch, then read again with offset=${bp.next_offset} and the SAME anchor.`
      : "",
    `Items needed (whole print): ${needed || "none"}.`,
    skipped.length > 0 ? `Skipped (unknown here): ${skipped.join(", ")}.` : "",
    bp.tiles
      ? `Also ${bp.tiles.count} floor tiles (${asArray(bp.tiles.kinds).join(", ")}) — no tool places tiles, so the ground must already be walkable/buildable.`
      : "",
  ]
    .filter(Boolean)
    .join("\n");
}

/** Agent-facing tools, pure data — consumed by both the ai-sdk loop
 *  (buildTools) and the MCP server. */
export function toolSpecs(): ToolSpec[] {
  return [
    spec(
      "say",
      "Say something in the game chat. This is the ONLY way players can hear you — your normal text output is never shown to them. Keep it to one or two short, friendly sentences.",
      z.object({ text: z.string().min(1).max(400) }),
      async (bridge, { text }) => {
        await bridge.call("say", { text });
        return "Said it.";
      },
    ),

    spec(
      "look_around",
      "Look at your surroundings: your position, inventory, current task, nearby players, ore patches (with total amounts), trees, built structures (with working/blocked status), enemies, current research and top production. Returns a plain-text report. Use this before acting on stale information.",
      z.object({
        radius: z.number().min(5).max(80).optional().describe("view radius in tiles, default 40"),
      }),
      async (bridge, { radius }) =>
        formatState(await bridge.call<GetStateResult>("get_state", { radius })),
    ),

    spec(
      "view_area",
      "See a fresh rendered screenshot of the actual base. Use it when visual layout materially affects the decision: when the player explicitly asks you to look, before changing a complex multi-machine area, to understand congestion/orientation that structured reports leave ambiguous, or to visually verify a substantial build. Do NOT use it for routine checks, inventories, recipes, counts, exact coordinates or hidden machine state; look_around, scan_area and inspect_entity are authoritative for those. Defaults to your companion's position.",
      z.object({
        center: z
          .object({ x: z.number(), y: z.number() })
          .optional()
          .describe("map position to center on; defaults to the addressed companion"),
        radius: z
          .number()
          .min(10)
          .max(100)
          .optional()
          .describe("approximate tiles visible from center in every direction, default 45"),
      }),
      async (bridge, args) => captureView(bridge, args),
    ),

    spec(
      "check_inventory",
      'Quick inventory peek, much lighter than look_around: your own by default, another companion\'s via companion:"Anna", or A PLAYER\'s via player:"name" — use the player option to see what the player already carries before crafting or delivering for them.',
      z.object({
        player: z
          .string()
          .optional()
          .describe("player name — read THEIR inventory instead of a companion's"),
      }),
      async (bridge, { player }) => {
        const res = await bridge.call<{
          owner: string;
          inventory: Record<string, number> | Record<string, never>;
          equipment?: EquipResult;
        }>("check_inventory", { player });
        const inv = Object.entries(res.inventory ?? {});
        const parts = [
          `${res.owner}: ${inv.length > 0 ? inv.map(([n, q]) => `${n} x${q}`).join(", ") : "empty inventory"}.`,
        ];
        if (res.equipment) {
          const ammo = Object.entries(res.equipment.ammo ?? {});
          const gridNote = res.equipment.grid ? `; ${formatGridBrief(res.equipment.grid)}` : "";
          parts.push(
            `Equipped — gun: ${res.equipment.gun ?? "none"}; ammo: ${
              ammo.length > 0 ? ammo.map(([n, q]) => `${n} x${q}`).join(", ") : "none"
            }; armor: ${res.equipment.armor ?? "none"}${gridNote}.`,
          );
        }
        return parts.join(" ");
      },
    ),

    spec(
      "inspect_entity",
      "Inspect entities near map positions (each searched within 1.5 tiles): type, status, recipe, crafting progress, inventory contents, items sitting ON a belt (transport lines), and fluids inside pipes/tanks/machines (or that the fluid system is dry). Checking a whole production line? Pass targets and read up to 16 machines in ONE call instead of one call per machine. Never run raw console commands for this. Returns a plain-text report.",
      z.object({
        x: z.number().optional().describe("single entity: position x"),
        y: z.number().optional().describe("single entity: position y"),
        targets: z
          .array(z.object({ x: z.number(), y: z.number() }))
          .min(1)
          .max(16)
          .optional()
          .describe("batch: inspect up to 16 entities in one call (preferred over repeated singles)"),
      }),
      async (bridge, { x, y, targets }) => {
        if (targets && targets.length > 0) {
          const res = await bridge.call<{ entities: Array<(InspectResult & { error?: undefined }) | { error: string }> }>(
            "inspect",
            { targets },
          );
          return asArray(res.entities)
            .map((e, i) =>
              "error" in e && e.error
                ? `(${targets[i]?.x}, ${targets[i]?.y}): ${e.error}`
                : formatInspect(e as InspectResult),
            )
            .join("\n");
        }
        if (x === undefined || y === undefined) {
          return "Error: give x and y for one entity, or targets for a batch.";
        }
        return formatInspect(await bridge.call<InspectResult>("inspect", { position: { x, y } }));
      },
    ),

    spec(
      "scan_area",
      "Scan a square of the map into a tile-by-tile ASCII grid — this is your main spatial sense. Use it BEFORE building (to find free ground, water, trees, ore, existing machines) and AFTER building (to verify what actually got placed). One character = one tile; rows run north to south, columns west to east; the tile at grid[row][col] is map coordinate (origin.x + col, origin.y + row), with the origin given in the result. The legend explains every symbol (uppercase letters = resources, lowercase = buildings, @ = you). Defaults to a 15-tile radius around you.",
      z.object({
        x: z.number().optional().describe("scan center x; defaults to your position"),
        y: z.number().optional().describe("scan center y; defaults to your position"),
        radius: z
          .number()
          .int()
          .min(5)
          .max(30)
          .optional()
          .describe("half-width of the scan square in tiles, default 15"),
      }),
      async (bridge, { x, y, radius }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for the scan center, or neither to scan around yourself.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        return formatScan(await bridge.call<ScanAreaResult>("scan_area", { center, radius }));
      },
    ),

    spec(
      "describe_prototype",
      "Look up the exact geometry and stats of up to 10 item/entity/recipe names: footprint in tiles, where a mining drill drops its output (offset given for facing north — rotate it with the direction), inserter pickup/drop arm offsets, power/fuel type, and recipe ingredients/products/craft time. ALWAYS check every entity type before placing it — guessed sizes and offsets produce misaligned builds. Returns one compact line per name.",
      z.object({
        names: z
          .array(z.string().min(1))
          .min(1)
          .max(10)
          .describe('internal names, e.g. ["burner-mining-drill", "inserter", "iron-gear-wheel"]'),
      }),
      async (bridge, { names }) => {
        const res = await bridge.call<DescribePrototypesResult>("describe_prototype", { names });
        return names
          .map((n) => {
            const info = res[n];
            return info
              ? formatPrototype(n, info)
              : `${n}: unknown — no item, entity or recipe by this name; check the exact internal name (lowercase-with-dashes)`;
          })
          .join("\n");
      },
    ),

    spec(
      "analyze_factory",
      "Diagnose everything that's stuck in an area in ONE call: machines grouped by problem (no power, low power, no fuel, missing ingredients — with WHICH ingredient when detectable, output full, drill on depleted ore, idle labs) plus a power-grid summary. ALWAYS prefer this over inspecting machines one by one when the player asks what's wrong with the factory.",
      z.object({
        radius: z.number().min(5).max(80).optional().describe("area radius in tiles, default 40"),
      }),
      async (bridge, { radius }) => {
        const r = await bridge.call<AnalyzeFactoryResult>("analyze_factory", { radius });
        const lines: string[] = [];
        lines.push(
          `Checked ${r.machines_checked} machine(s) within ${r.radius} tiles: ${r.working} working.`,
        );
        for (const p of asArray(r.problems)) {
          const missing = p.missing ? ` — missing: ${p.missing}` : "";
          lines.push(
            `${p.count}x ${p.name}: ${p.problem.replace(/_/g, " ")}${missing} (e.g. at (${p.sample.x}, ${p.sample.y}))`,
          );
        }
        if (asArray(r.problems).length === 0) lines.push("No stuck machines found.");
        if (r.power) {
          const pw = r.power;
          lines.push(
            `Power: ${num(pw.production_kw ?? 0)} kW produced, ${num(pw.consumption_kw ?? 0)} kW consumed across ${pw.networks} network(s).`,
          );
        }
        return lines.join("\n");
      },
    ),

    spec(
      "can_place",
      "Dry-run check whether items could be placed at positions, with no side effects. Answers yes, or no with the blocker when it can be identified. Spot-check ALL of a build's tricky positions (next to water, trees, ore borders, existing machines) in ONE call with placements before committing a build_plan — not one call per tile.",
      z.object({
        item: z.string().optional().describe('item name, e.g. "stone-furnace" (also the default for placements)'),
        x: z.number().optional().describe("single check: position x"),
        y: z.number().optional().describe("single check: position y"),
        direction: directionField,
        placements: z
          .array(
            z.object({
              item: z.string().optional().describe("defaults to the top-level item"),
              x: z.number(),
              y: z.number(),
              direction: directionField,
            }),
          )
          .min(1)
          .max(24)
          .optional()
          .describe("batch: check up to 24 spots in one call (preferred over repeated singles)"),
      }),
      async (bridge, { item, x, y, direction, placements }) => {
        if (placements && placements.length > 0) {
          const res = await bridge.call<{
            results: Array<{ can_place: boolean; reason?: string }>;
          }>("can_place", {
            item,
            placements: placements.map((p) => ({
              item: p.item,
              position: { x: p.x, y: p.y },
              direction: p.direction,
            })),
          });
          return asArray(res.results)
            .map((r, i) => {
              const p = placements[i];
              const label = p?.item ?? item ?? "item";
              return r.can_place
                ? `(${p?.x}, ${p?.y}) ${label}: yes`
                : `(${p?.x}, ${p?.y}) ${label}: NO — ${r.reason ?? "blocked"}`;
            })
            .join("\n");
        }
        if (item === undefined || x === undefined || y === undefined) {
          return "Error: give item + x + y for one check, or a placements array for a batch.";
        }
        const res = await bridge.call<CanPlaceResult>("can_place", {
          item,
          position: { x, y },
          direction,
        });
        if (res.can_place) return `Yes — ${item} can be placed at (${x}, ${y}).`;
        const reason = res.reason ?? "the spot is blocked";
        return `No — ${reason}. Try a nearby tile, or clear the blocker first.`;
      },
    ),

    spec(
      "find_buildable_area",
      "Find the nearest width x height rectangle of open buildable land (no water, cliffs or entities) near a point. Trees are allowed inside but counted, so you can mine them before building. Returns the rectangle's center and top-left map coordinates. Errors when no such rectangle exists within max_distance.",
      z.object({
        width: z.number().int().min(1).max(50),
        height: z.number().int().min(1).max(50),
        x: z.number().describe("search around this x"),
        y: z.number().describe("search around this y"),
        max_distance: z
          .number()
          .min(5)
          .max(100)
          .optional()
          .describe("how far from (x, y) to search, in tiles (default 50)"),
      }),
      async (bridge, { width, height, x, y, max_distance }) => {
        const res = await bridge.call<BuildableArea>("find_buildable_area", {
          width,
          height,
          near: { x, y },
          max_distance,
        });
        const trees =
          res.trees_in_area > 0
            ? ` ${res.trees_in_area} tree(s) stand inside — mine them before building there.`
            : " No trees inside.";
        return (
          `Found a ${width}x${height} buildable area: top-left (${res.top_left.x}, ${res.top_left.y}), ` +
          `center (${res.center.x}, ${res.center.y}).${trees}`
        );
      },
    ),

    spec(
      "walk_to",
      "Walk to a map position using the game pathfinder (goes around water, cliffs and buildings). Takes real time and replaces whatever you were doing, including following a player. Rarely needed before other actions — every action tool auto-walks to its target first. Returns a plain sentence saying where you ended up, or an error explaining what blocked you.",
      z.object({
        x: z.number(),
        y: z.number(),
        arrive_within: z
          .number()
          .min(0.5)
          .max(10)
          .optional()
          .describe("how close is close enough, in tiles (default 1)"),
      }),
      async (bridge, { x, y, arrive_within }) =>
        bridge.enqueueAndWait(
          { type: "walk_to", target: { x, y }, arrive_within },
          { replace: true, timeoutMs: 180_000 },
        ),
    ),

    spec(
      "drive_to",
      "Drive a car to a map position — MUCH faster than walking for long distances. Boards the nearest free car first (fueling it from your inventory if needed). Cars can't cross water and don't path around big obstacles: on a stuck report, walk instead or pick a clearer route. You stay in the car on arrival.",
      z.object({
        x: z.number(),
        y: z.number(),
        arrive_within: z.number().min(2).max(15).optional().describe("parking tolerance in tiles, default 3"),
      }),
      async (bridge, { x, y, arrive_within }) =>
        bridge.enqueueAndWait(
          { type: "drive_to", target: { x, y }, arrive_within },
          { replace: true, timeoutMs: 240_000 },
        ),
    ),

    spec(
      "exit_vehicle",
      "Get out of the vehicle you're currently driving. (Walking tasks also hop out automatically.)",
      z.object({}),
      async (bridge) => {
        const res = await bridge.call<{ exited: string; position: { x: number; y: number } }>(
          "exit_vehicle", {});
        return `Out of the ${res.exited} at (${res.position.x.toFixed(1)}, ${res.position.y.toFixed(1)}).`;
      },
    ),

    spec(
      "follow_player",
      "Start following a player, keeping a small distance. Replaces whatever you were doing and keeps running UNTIL you call stop or start a new walk — so remember to stop before doing other work. Returns immediately; you stay responsive while following.",
      z.object({
        player: z.string().optional().describe("player name; defaults to the nearest player"),
        distance: z.number().min(1).max(10).optional().describe("tiles to keep behind, default 3"),
      }),
      async (bridge, { player, distance }) => {
        // Persistent task: never awaited, always replaces the queue.
        await bridge.call<{ task_id: number }>("enqueue", {
          task: { type: "follow_player", player, distance } satisfies Task,
          replace: true,
        });
        return `Now following ${player ?? "the nearest player"}. Call stop (or walk somewhere) to break off.`;
      },
    ),

    spec(
      "mine",
      'Mine resources, trees or rocks. Two modes: give x+y to mine whatever sits at that exact spot, OR give a resource name ("iron-ore", "coal", "stone", "tree", "rock", ...) with an optional count to mine that many, auto-finding the nearest matches within 80 tiles. Either way you auto-walk within reach first. Takes real time; the result is a plain sentence like "mined iron-ore (+10 items, carrying 17 total)".',
      z.object({
        x: z.number().optional(),
        y: z.number().optional(),
        resource: z
          .string()
          .optional()
          .describe('resource name like "iron-ore", or "tree" or "rock"'),
        count: z
          .number()
          .int()
          .min(1)
          .max(200)
          .optional()
          .describe("mining operations to perform (default 1) — only used with resource"),
      }),
      async (bridge, { x, y, resource, count }) => {
        const hasPos = x !== undefined && y !== undefined;
        if (resource !== undefined && hasPos) {
          return "Error: give either a position (x and y) or a resource name, not both.";
        }
        if (resource === undefined && !hasPos) {
          return "Error: tell me what to mine — either a position (x and y) or a resource name like \"iron-ore\".";
        }
        const task: Task = resource !== undefined
          ? { type: "mine", resource, count }
          : { type: "mine", target: { x: x as number, y: y as number } };
        return bridge.enqueueAndWait(task, { timeoutMs: 60_000 + (count ?? 1) * 15_000 });
      },
    ),

    spec(
      "place_entity",
      'Place an item from your inventory as a building on the map (e.g. "burner-mining-drill", "stone-furnace", "transport-belt"). You auto-walk within build range first. Fails with a clear reason if you lack the item or the spot is blocked.',
      z.object({
        item: z.string().describe('item name, e.g. "stone-furnace"'),
        x: z.number(),
        y: z.number(),
        direction: directionField,
      }),
      async (bridge, { item, x, y, direction }) =>
        bridge.enqueueAndWait(
          { type: "place", item, position: { x, y }, direction },
          { timeoutMs: 60_000 },
        ),
    ),

    spec(
      "craft_items",
      'Hand-craft items using your character crafting queue (e.g. recipe "iron-gear-wheel"). FOR BOOTSTRAP AND ONE-OFFS ONLY: anything you need repeatedly should come from an assembling machine with set_recipe plus inserters — build the line instead of crafting the same thing again. Missing intermediates are crafted automatically when possible; otherwise the error lists exactly which ingredients you are short of. Takes real time.',
      z.object({
        recipe: z.string().describe('recipe name, usually the item name, e.g. "iron-gear-wheel"'),
        count: z.number().int().min(1).max(100).optional().describe("how many to craft, default 1"),
      }),
      async (bridge, { recipe, count }) =>
        bridge.enqueueAndWait(
          { type: "craft", recipe, count },
          { timeoutMs: 60_000 + (count ?? 1) * 10_000 },
        ),
    ),

    spec(
      "insert_items",
      "Move items from your inventory INTO a machine, chest or furnace at the given position (fuel lands in the fuel slot, ingredients in the input). You auto-walk within reach first. Partial inserts are reported. NOTE: hand-feeding the same machine repeatedly is a treadmill — build a drill/inserter/belt to feed it automatically (or keep_fueled duty for fuel) after the first top-up.",
      z.object({ x: z.number(), y: z.number(), items: itemsField }),
      async (bridge, { x, y, items }) =>
        bridge.enqueueAndWait(
          { type: "insert", target: { x, y }, items },
          { timeoutMs: 60_000 },
        ),
    ),

    spec(
      "extract_items",
      "Take items OUT of a machine, chest or furnace at the given position into your inventory. Pass items for specific counts, or all: true to empty it. You auto-walk within reach first.",
      z.object({
        x: z.number(),
        y: z.number(),
        items: itemsField.optional(),
        all: z.boolean().optional().describe("take everything the entity holds"),
      }),
      async (bridge, { x, y, items, all }) => {
        if (items === undefined && !all) {
          return "Error: say what to take — pass items with counts, or all: true to empty the entity.";
        }
        return bridge.enqueueAndWait(
          { type: "extract", target: { x, y }, items, all },
          { timeoutMs: 60_000 },
        );
      },
    ),

    spec(
      "keep_fueled",
      "Start a PERSISTENT caretaker duty: watch the burner machines (furnaces, drills, boilers...) around a point and top them up with fuel from your inventory whenever they run low. Keeps running until stop — like follow_player, it replaces what you were doing, and you should carry plenty of coal first. You'll announce in chat if you run out of fuel to hand out.",
      z.object({
        x: z.number().optional().describe("anchor x (default: where you stand now)"),
        y: z.number().optional().describe("anchor y (default: where you stand now)"),
        radius: z.number().min(5).max(40).optional().describe("area radius, default 24"),
        fuel: z.string().optional().describe('only hand out this fuel item, e.g. "coal"'),
      }),
      async (bridge, { x, y, radius, fuel }) => {
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        await bridge.call<{ task_id: number }>("enqueue", {
          task: { type: "keep_fueled", center, radius, fuel } satisfies Task,
          replace: true,
        });
        return `On fuel duty${center ? ` around (${x}, ${y})` : " here"} (radius ${radius ?? 24}). Call stop to end it.`;
      },
    ),

    spec(
      "deliver_items",
      'Bring items from your inventory TO A PLAYER and hand them over (e.g. after mining or crafting for them). You chase the player even if they move. Pass items for specific counts, or all: true to hand over everything you carry. This is how "portami X / bring me X" requests end.',
      z.object({
        items: itemsField.optional(),
        all: z.boolean().optional().describe("hand over your entire inventory"),
        player: z.string().optional().describe("player name; defaults to the first connected player"),
      }),
      async (bridge, { items, all, player }) => {
        if (!items && !all) {
          return "Error: say what to deliver — items with counts, or all: true.";
        }
        return bridge.enqueueAndWait(
          { type: "deliver", items, all, player },
          { timeoutMs: 240_000 },
        );
      },
    ),

    spec(
      "set_recipe",
      'Set the recipe of an assembling machine at the given position (e.g. "copper-cable"). You auto-walk within reach first.',
      z.object({
        x: z.number(),
        y: z.number(),
        recipe: z.string().describe('recipe name, e.g. "iron-gear-wheel"'),
      }),
      async (bridge, { x, y, recipe }) =>
        bridge.enqueueAndWait(
          { type: "set_recipe", target: { x, y }, recipe },
          { timeoutMs: 60_000 },
        ),
    ),

    spec(
      "rotate_entity",
      "Rotate an entity at the given position. Omit direction to rotate one step, or give a 16-way direction (0=north, 4=east, 8=south, 12=west). You auto-walk within reach first.",
      z.object({ x: z.number(), y: z.number(), direction: directionField }),
      async (bridge, { x, y, direction }) =>
        bridge.enqueueAndWait(
          { type: "rotate", target: { x, y }, direction },
          { timeoutMs: 60_000 },
        ),
    ),

    spec(
      "build_plan",
      "Build MANY entities in one go — the main way to construct anything multi-entity (mining setups, smelting rows, belt runs...). YOU compute the coordinates: scan_area for the ground truth, describe_prototype for every entity type's footprint and offsets, then list the steps in a compact walking/build order. By default the companion automatically hand-crafts missing placeable items it can make before construction, including normal craftable intermediates; set auto_craft=false only to preserve materials. Steps run sequentially with auto-walking; a failed step is reported and skipped (set stop_on_error to abort instead). Each step can also set a recipe and insert starter items. One build_plan should produce a complete closed-loop automation, not a single machine.",
      z.object({
        steps: z
          .array(
            z.object({
              item: z.string().describe('item to place, e.g. "burner-mining-drill"'),
              x: z.number(),
              y: z.number(),
              direction: directionField,
              recipe: z.string().optional().describe("recipe to set on the placed machine"),
              insert: itemsField.optional().describe("items to load into the placed entity (fuel, ingredients)"),
            }),
          )
          .min(1)
          .max(100),
        stop_on_error: z.boolean().optional().describe("abort at the first failed step (default: skip and continue)"),
        auto_craft: z.boolean().optional().describe("prepare missing placeable items by hand first (default true)"),
      }),
      async (bridge, { steps, stop_on_error, auto_craft }) => {
        const task: Task = {
          type: "build_plan",
          stop_on_error,
          auto_craft,
          steps: steps.map((s) => ({
            item: s.item,
            position: { x: s.x, y: s.y },
            direction: s.direction,
            recipe: s.recipe,
            insert: s.insert,
          })),
        };
        return bridge.enqueueAndWait(task, { timeoutMs: 60_000 + steps.length * 20_000 });
      },
    ),

    spec(
      "build_ghosts",
      "Hand-build existing player-force blueprint ghosts in an area (great when the human player stamps blueprints before construction bots unlock): walks nearest-first to matching entity-ghosts, optionally hand-crafts missing placeable items first (auto_craft default true), and revives each ghost using real items from the companion's inventory (preserving recipes, filters, bars, circuit wires, and train-stop settings). Skips already-built ghosts and reports exact missing items if inventory runs short.",
      z.object({
        x: z.number().optional().describe("search center x (default: companion position)"),
        y: z.number().optional().describe("search center y (default: companion position)"),
        radius: z.number().min(1).max(120).optional().describe("search radius in tiles, default 40, max 120"),
        names: z
          .array(z.string().min(1))
          .optional()
          .describe("optional filter of entity/item names to build (omit for all ghosts in range)"),
        max_count: z.number().int().min(1).max(200).optional().describe("max ghosts to build in one task, default 100"),
        auto_craft: z.boolean().optional().describe("hand-craft missing enabled items first (default true)"),
      }),
      async (bridge, { x, y, radius, names, max_count, auto_craft }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: provide both x and y for center, or omit both to search around the companion.";
        }
        const task: Task = {
          type: "build_ghosts",
          center: x !== undefined && y !== undefined ? { x, y } : undefined,
          radius,
          names,
          max_count,
          auto_craft,
        };
        const limit = max_count ?? 100;
        return bridge.enqueueAndWait(task, { timeoutMs: 60_000 + limit * 10_000 });
      },
    ),

    spec(
      "build_blueprint",
      "Build a WHOLE blueprint from the reachable library (see list_blueprints — your starter books count) in ONE call: give the label and the anchor where the print's top-left entity goes, and the companion walks and places every entity itself, recipes included — you never read or copy the entity list. Prepare first: read_blueprint {label, limit:1} returns the full item bill and footprint; find_buildable_area picks a clear anchor; steps missing items or blocked ground fail individually and are listed in the outcome. Up to 1000 entities. Prefer background:true — big prints take minutes.",
      z.object({
        label: z.string().min(1).describe("blueprint label (case-insensitive, partial ok)"),
        book: z.string().optional().describe("only look inside books whose name matches this"),
        anchor_x: z.number().describe("map x where the print's top-left entity goes"),
        anchor_y: z.number().describe("map y where the print's top-left entity goes"),
        stop_on_error: z.boolean().optional().describe("abort at the first failed step (default: skip and continue)"),
      }),
      async (bridge, { label, book, anchor_x, anchor_y, stop_on_error }) => {
        const task: Task = {
          type: "build_blueprint",
          label,
          book,
          anchor: { x: anchor_x, y: anchor_y },
          stop_on_error,
        };
        return bridge.enqueueAndWait(task, { timeoutMs: 1_800_000 });
      },
    ),

    spec(
      "run_plan",
      "Queue a whole SEQUENCE of actions on one companion in a single call — the FAST way to play. Steps run in order on that companion's lane (auto-walking included) while you move on immediately; ONE [event] arrives when the last step finishes. If a step fails you get one failure event and the rest of the plan is cancelled (dependent steps would fail anyway). Think a few moves ahead and issue one run_plan per companion instead of many single tool calls: craft a batch, then insert it somewhere, then extract the product, then mine — all in one call. For PLACING multiple entities use build_plan (per-step placement validation); everything else chains here.",
      z.object({
        steps: z
          .array(
            z.discriminatedUnion("type", [
              z.object({
                type: z.literal("craft"),
                recipe: z.string(),
                count: z.number().int().min(1).max(100).optional(),
              }),
              z.object({
                type: z.literal("insert"),
                x: z.number(),
                y: z.number(),
                items: itemsField,
              }),
              z.object({
                type: z.literal("extract"),
                x: z.number(),
                y: z.number(),
                items: itemsField.optional(),
                all: z.boolean().optional().describe("take everything instead of specific items"),
              }),
              z.object({
                type: z.literal("mine"),
                resource: z.string().optional().describe('resource name, "tree" or "rock"'),
                count: z.number().int().min(1).max(200).optional(),
                x: z.number().optional().describe("mine the entity at x,y instead of by resource name"),
                y: z.number().optional(),
              }),
              z.object({
                type: z.literal("place"),
                item: z.string(),
                x: z.number(),
                y: z.number(),
                direction: directionField,
              }),
              z.object({
                type: z.literal("set_recipe"),
                x: z.number(),
                y: z.number(),
                recipe: z.string(),
              }),
              z.object({
                type: z.literal("rotate"),
                x: z.number(),
                y: z.number(),
                direction: directionField,
              }),
              z.object({
                type: z.literal("walk_to"),
                x: z.number(),
                y: z.number(),
              }),
              z.object({
                type: z.literal("deliver"),
                items: itemsField.optional().describe("what to hand to the player (default: reasonable extras)"),
              }),
            ]),
          )
          .min(1)
          .max(25),
      }),
      async (bridge, { steps }) => {
        const chain = crypto.randomUUID();
        const queued: number[] = [];
        for (let i = 0; i < steps.length; i++) {
          const s = steps[i]!;
          const { x, y, ...rest } = s as { x?: number; y?: number } & Record<string, unknown>;
          const task =
            typeof x === "number" && typeof y === "number" && s.type !== "place"
              ? { ...rest, target: { x, y } }
              : { ...rest, ...(s.type === "place" ? { position: { x, y } } : {}) };
          try {
            const res = await bridge.call<{ task_id: number; cancelled?: boolean }>("enqueue", {
              task,
              background: true,
              quiet: i < steps.length - 1, // one completion event for the whole plan
              chain,
            });
            if (res.cancelled) {
              // An earlier step already ran AND failed while we were still
              // queueing — the mod cancels the rest of the chain.
              return `Queued ${queued.length} step(s), but an earlier step of this plan already failed — the remaining steps were skipped. The failure [event] explains why.`;
            }
            queued.push(res.task_id);
          } catch (e) {
            const msg = e instanceof Error ? e.message : String(e);
            return (
              (queued.length > 0
                ? `Queued steps 1–${queued.length} (tasks #${queued[0]}–#${queued[queued.length - 1]}); they will still run. `
                : "") + `Step ${i + 1} (${s.type}) was rejected: ${msg}`
            );
          }
        }
        return `Plan queued: ${steps.length} steps as tasks #${queued[0]}–#${queued[queued.length - 1]}. One [event] reports completion; a failed step reports immediately and cancels the rest.`;
      },
    ),

    spec(
      "deconstruct",
      "Demolish OUR OWN buildings, recovering them (and their contents) into your inventory. CONSENT RULE: only set confirm=true when the player explicitly asked for demolition in their recent messages — never demolish on your own initiative; if in doubt, ask via say first. Give x+y for the single nearest building, or area_radius to clear everything around that point (max 50 buildings). Trees/rocks/ore are mined with the mine tool instead.",
      z.object({
        x: z.number(),
        y: z.number(),
        area_radius: z
          .number()
          .min(1)
          .max(10)
          .optional()
          .describe("demolish every building within this radius instead of just the nearest one"),
        confirm: z
          .boolean()
          .describe("must be true, and only after the player explicitly asked for demolition"),
      }),
      async (bridge, { x, y, area_radius, confirm }) => {
        const task: Task =
          area_radius !== undefined
            ? { type: "deconstruct", confirm, area: { center: { x, y }, radius: area_radius } }
            : { type: "deconstruct", confirm, target: { x, y } };
        return bridge.enqueueAndWait(task, { timeoutMs: 90_000 + (area_radius !== undefined ? 500_000 : 0) });
      },
    ),

    spec(
      "equip",
      'Equip a gun, ammo and/or armor from your main inventory into your equipment slots (e.g. gun "pistol", ammo "firearm-magazine", armor "modular-armor"). Armor swaps preserve installed equipment grids. Required before fight. Returns what you now have equipped.',
      z.object({
        gun: z.string().optional(),
        ammo: z.string().optional(),
        armor: z.string().optional(),
      }),
      async (bridge, { gun, ammo, armor }) => {
        const res = await bridge.call<EquipResult>("equip", { gun, ammo, armor });
        const ammoText = res.ammo && Object.keys(res.ammo).length > 0
          ? Object.entries(res.ammo).map(([n, c]) => `${n} x${c}`).join(", ")
          : "no ammo";
        const gridNote = res.grid ? `; ${formatGridBrief(res.grid)}` : "";
        return `Equipped — gun: ${res.gun ?? "none"}, ammo: ${ammoText}, armor: ${res.armor ?? "none"}${gridNote}.`;
      },
    ),

    spec(
      "equipment_grid",
      "Inspect the equipped armor's equipment grid: grid dimensions, every installed module with coordinates (reactors, solar panels, batteries, shields, personal laser defense, personal roboports, exoskeletons), and total power/shield/movement/inventory bonuses.",
      z.object({}),
      async (bridge) => {
        const grid = await bridge.call<EquipmentGridResult>("equipment_grid", {});
        return formatGridDetail(grid);
      },
    ),

    spec(
      "equip_equipment",
      'Insert equipment from your main inventory into your equipped armor\'s equipment grid (e.g. "fission-reactor-equipment", "personal-laser-defense-equipment", "personal-roboport-equipment", "battery-equipment", "energy-shield-equipment", "exoskeleton-equipment"). Consumes real item(s) from inventory; omit position to auto-place in the first free slot.',
      z.object({
        name: z.string().min(1).describe('equipment item name, e.g. "fission-reactor-equipment"'),
        count: z.number().int().min(1).max(20).optional().describe("how many to insert (default 1; omit position when count > 1)"),
        x: z.number().int().min(0).optional().describe("optional grid column (0-based)"),
        y: z.number().int().min(0).optional().describe("optional grid row (0-based)"),
      }),
      async (bridge, { name, count, x, y }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for a grid position, or neither to auto-place.";
        }
        const position = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<EquipEquipmentResult>("equip_equipment", { name, count, position });
        const partial = res.placed < res.requested ? ` (requested ${res.requested})` : "";
        return `Installed ${res.placed}x ${res.name}${partial}.\n${formatGridDetail(res.grid)}`;
      },
    ),

    spec(
      "unequip_equipment",
      "Remove equipment from your equipped armor's grid and return it to your main inventory (overflow spills safely). Remove by item/equipment name (optional count), by grid coordinates x+y, or pass all=true to strip the grid.",
      z.object({
        name: z.string().min(1).optional().describe('equipment name to remove, e.g. "solar-panel-equipment"'),
        count: z.number().int().min(1).max(50).optional().describe("how many matching items to remove (default 1)"),
        x: z.number().int().min(0).optional().describe("grid column of a specific module to remove"),
        y: z.number().int().min(0).optional().describe("grid row of a specific module to remove"),
        all: z.boolean().optional().describe("true = remove every module from the grid"),
      }),
      async (bridge, { name, count, x, y, all }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for a grid position, or omit both.";
        }
        const position = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<UnequipEquipmentResult>("unequip_equipment", { name, count, position, all });
        const removed = Object.entries(res.removed ?? {}).map(([n, q]) => `${n} x${q}`).join(", ");
        return `Removed ${removed || "nothing"} into inventory.\n${formatGridDetail(res.grid)}`;
      },
    ),

    spec(
      "production_stats",
      'Read the force\'s item and fluid production/consumption statistics on your surface over any production-window timeframe ("5s", "1m", "10m", "1h", "10h", "50h", "250h", "1000h"), with per-minute rates and all-time totals. Pass names (e.g. science packs or fluids) to measure specific items even when they are outside the top-produced list.',
      z.object({
        window: z
          .enum(["5s", "1m", "10m", "1h", "10h", "50h", "250h", "1000h"])
          .optional()
          .describe('statistics time window, default "1m"'),
        names: z
          .array(z.string().min(1))
          .max(200)
          .optional()
          .describe('specific item or fluid names to measure, e.g. ["automation-science-pack", "logistic-science-pack"]'),
        kind: z
          .enum(["both", "item", "fluid"])
          .optional()
          .describe('filter by "item", "fluid", or "both" (default "both")'),
        top: z
          .number()
          .int()
          .min(1)
          .max(200)
          .optional()
          .describe("maximum rows returned, default 20"),
      }),
      async (bridge, { window, names, kind, top }) => {
        const res = await bridge.call<ProductionStatsResult>("production_stats", {
          window,
          names,
          kind,
          top,
        });
        const rows = asArray(res.rows);
        if (rows.length === 0) {
          return `No production or consumption recorded on ${res.surface} (window ${res.window}).`;
        }
        const lines = [
          `Production on ${res.surface}, window ${res.window} (per minute; ${res.total_rows} entries, showing ${rows.length}):`,
        ];
        for (const r of rows) {
          lines.push(
            `${r.name} (${r.kind}): +${num(r.produced_per_min)}/min, -${num(r.consumed_per_min)}/min, ` +
              `net ${num(r.net_per_min)}/min; all-time +${num(r.produced_all_time)} / -${num(r.consumed_all_time)}`,
          );
        }
        return lines.join("\n");
      },
    ),

    spec(
      "plan_build",
      "Place entity GHOSTS for construction robots (stationary roboport network or personal roboport) without consuming your inventory or walking. Pass EITHER explicit steps (up to 500) OR a blueprint (label from list_blueprints or exported blueprint_string) plus anchor={x,y} (top-left entity at anchor, same convention as build_blueprint). With force_build=true (default), obstructing trees/rocks are marked for robot deconstruction. Never spawns real entities — construction robots must deliver real items.",
      z.object({
        steps: z
          .array(
            z.object({
              item: z.string().min(1).optional().describe('item name, e.g. "transport-belt"'),
              entity: z.string().min(1).optional().describe("optional entity prototype name when it differs from item"),
              x: z.number(),
              y: z.number(),
              direction: directionField,
              recipe: z.string().min(1).optional().describe("recipe for crafting machine ghosts"),
              type: z.enum(["input", "output"]).optional().describe("underground-belt ghost direction type"),
            }),
          )
          .min(1)
          .max(500)
          .optional()
          .describe("explicit ghost placements (max 500)"),
        label: z.string().min(1).optional().describe("reachable blueprint label from list_blueprints"),
        book: z.string().min(1).optional().describe("optional blueprint book filter when using label"),
        player: z.string().min(1).optional().describe("optional player name when searching blueprints"),
        blueprint_string: z.string().min(10).optional().describe("exported blueprint string (starts with 0eNq...)"),
        anchor: z.object({ x: z.number(), y: z.number() }).optional().describe("top-left map coordinate for blueprint placement"),
        direction: z
          .union([z.literal(0), z.literal(4), z.literal(8), z.literal(12)])
          .optional()
          .describe("blueprint rotation: 0=N, 4=E, 8=S, 12=W (default 0)"),
        force_build: z.boolean().optional().describe("true (default) = mark obstructing trees/rocks for robot deconstruction"),
      }),
      async (bridge, args) => {
        const payload: Record<string, unknown> = { force_build: args.force_build };
        if (args.steps && args.steps.length > 0) {
          payload.steps = args.steps.map((s) => ({
            item: s.item,
            entity: s.entity,
            position: { x: s.x, y: s.y },
            direction: s.direction,
            recipe: s.recipe,
            type: s.type,
          }));
        } else {
          payload.label = args.label;
          payload.book = args.book;
          payload.player = args.player;
          payload.blueprint_string = args.blueprint_string;
          payload.anchor = args.anchor;
          payload.direction = args.direction;
        }
        const res = await bridge.call<PlanBuildResult>("plan_build", payload);
        const lines = [
          `Placed ${res.placed}/${res.total} ghost(s)` +
            (res.obstacles_marked > 0 ? ` (${res.obstacles_marked} obstacle(s) marked for robot deconstruction)` : "") +
            (res.failed > 0 ? `; ${res.failed} failed` : "") +
            ".",
        ];
        for (const f of asArray(res.failures)) {
          lines.push(`- step ${f.index}: ${f.reason}`);
        }
        const skipped = asArray(res.skipped);
        if (skipped.length > 0) {
          lines.push(`Skipped unknown blueprint entities: ${skipped.join(", ")}.`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "plan_upgrade",
      'Mark existing buildings in an area for construction robots to UPGRADE or DOWNGRADE (e.g. from="transport-belt" to="fast-transport-belt", or downgrade from="fast-transport-belt" to="transport-belt", or change tier/quality on assemblers/inserters/furnaces). Provide either center x+y + radius (max 100) or area left_top/right_bottom (max 200x200).',
      z.object({
        from: z.string().min(1).describe('current entity name, e.g. "transport-belt"'),
        to: z.string().min(1).describe('target entity name (higher or lower tier), e.g. "fast-transport-belt"'),
        quality: z.string().min(1).optional().describe("optional target quality name"),
        x: z.number().optional().describe("center x (default: companion position)"),
        y: z.number().optional().describe("center y (default: companion position)"),
        radius: z.number().min(1).max(100).optional().describe("square half-width around center, default 30"),
        area: z
          .object({
            left_top: z.object({ x: z.number(), y: z.number() }),
            right_bottom: z.object({ x: z.number(), y: z.number() }),
          })
          .optional()
          .describe("explicit bounding box instead of center+radius (max 200x200)"),
      }),
      async (bridge, { from, to, quality, x, y, radius, area }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or use area.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<PlanUpgradeResult>("plan_upgrade", {
          from,
          to,
          quality,
          center,
          radius,
          area,
        });
        const qNote = res.quality ? ` (${res.quality})` : "";
        return (
          `Upgrade/downgrade plan ${res.from} -> ${res.to}${qNote}: ` +
          `${res.ordered} ordered, ${res.rejected} rejected (${res.matched} matched).`
        );
      },
    ),

    spec(
      "plan_deconstruct",
      "Mark entities in an area for construction robots to DECONSTRUCT (removes items into logistic storage rather than companion inventory). CONSENT RULE: only set confirm=true when the player explicitly asked for demolition or clearing. Optionally filter by entity names or set trees_and_rocks_only=true to clear nature.",
      z.object({
        confirm: z.boolean().describe("must be true, and only with explicit player consent"),
        x: z.number().optional().describe("center x (default: companion position)"),
        y: z.number().optional().describe("center y (default: companion position)"),
        radius: z.number().min(1).max(100).optional().describe("square half-width around center, default 20"),
        area: z
          .object({
            left_top: z.object({ x: z.number(), y: z.number() }),
            right_bottom: z.object({ x: z.number(), y: z.number() }),
          })
          .optional()
          .describe("explicit bounding box instead of center+radius (max 200x200)"),
        names: z.array(z.string().min(1)).max(50).optional().describe("only mark entities with these prototype names"),
        trees_and_rocks_only: z.boolean().optional().describe("true = only mark trees and minable rocks"),
      }),
      async (bridge, { confirm, x, y, radius, area, names, trees_and_rocks_only }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or use area.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<PlanDeconstructResult>("plan_deconstruct", {
          confirm,
          center,
          radius,
          area,
          names,
          trees_and_rocks_only,
        });
        return `Marked ${res.marked} entity(ies) for robot deconstruction (${res.already_marked} already marked, ${res.skipped} skipped).`;
      },
    ),

    spec(
      "cancel_plan",
      'Cancel pending robot orders in an area: remove entity/tile ghosts, cancel upgrade/downgrade orders, and/or cancel deconstruction marks. Filter by kind ("all", "ghosts", "upgrades", "deconstruction") and optionally by entity names.',
      z.object({
        kind: z
          .enum(["all", "ghosts", "upgrades", "deconstruction"])
          .optional()
          .describe('which order types to cancel, default "all"'),
        x: z.number().optional().describe("center x (default: companion position)"),
        y: z.number().optional().describe("center y (default: companion position)"),
        radius: z.number().min(1).max(100).optional().describe("square half-width around center, default 30"),
        area: z
          .object({
            left_top: z.object({ x: z.number(), y: z.number() }),
            right_bottom: z.object({ x: z.number(), y: z.number() }),
          })
          .optional()
          .describe("explicit bounding box instead of center+radius (max 200x200)"),
        names: z.array(z.string().min(1)).max(50).optional().describe("only cancel orders matching these entity names"),
      }),
      async (bridge, { kind, x, y, radius, area, names }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or use area.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<CancelPlanResult>("cancel_plan", {
          kind,
          center,
          radius,
          area,
          names,
        });
        return (
          `Cancelled orders — ghosts removed: ${res.ghosts_removed}, ` +
          `upgrades cancelled: ${res.upgrades_cancelled}, ` +
          `deconstructions cancelled: ${res.deconstructions_cancelled}.`
        );
      },
    ),

    spec(
      "plan_status",
      "Inspect pending robot orders (ghosts, upgrades/downgrades, deconstruction marks) in an area plus construction/logistic robot availability across surface logistic networks and the companion's personal roboport.",
      z.object({
        x: z.number().optional().describe("center x (default: companion position)"),
        y: z.number().optional().describe("center y (default: companion position)"),
        radius: z.number().min(1).max(200).optional().describe("square half-width around center, default 60"),
        area: z
          .object({
            left_top: z.object({ x: z.number(), y: z.number() }),
            right_bottom: z.object({ x: z.number(), y: z.number() }),
          })
          .optional()
          .describe("explicit bounding box instead of center+radius (max 200x200)"),
      }),
      async (bridge, { x, y, radius, area }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or use area.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<PlanStatusResult>("plan_status", { center, radius, area });
        const fmtGroups = (groups: PlanStatusResult["ghosts"]) =>
          asArray(groups).map((g) => `${g.name} x${g.count}`).join(", ");
        const lines = [
          `Plan status on ${res.surface} [(${res.area.left_top.x}, ${res.area.left_top.y})..(${res.area.right_bottom.x}, ${res.area.right_bottom.y})]:`,
          `Ghosts: ${res.ghosts_total}${res.ghosts_total > 0 ? ` (${fmtGroups(res.ghosts)})` : ""}${res.ghost_bounds ? ` bounds=(${res.ghost_bounds.min_x},${res.ghost_bounds.min_y})..(${res.ghost_bounds.max_x},${res.ghost_bounds.max_y})` : ""}.`,
          `Upgrades/downgrades: ${res.upgrades_total}${res.upgrades_total > 0 ? ` (${fmtGroups(res.upgrades)})` : ""}.`,
          `Deconstructions: ${res.deconstructions_total}${res.deconstructions_total > 0 ? ` (${fmtGroups(res.deconstructions)})` : ""}.`,
          `Roboports in area: ${res.roboports_in_area}.`,
        ];
        const nets = asArray(res.networks);
        if (nets.length === 0) {
          lines.push("Surface logistic networks: none.");
        } else {
          for (const net of nets) {
            lines.push(
              `Network #${net.index}: ${net.cells} cell(s), ` +
                `construction bots ${net.available_construction_robots}/${net.all_construction_robots} free, ` +
                `logistic bots ${net.available_logistic_robots}/${net.all_logistic_robots} free, ` +
                `${net.providers} provider(s), ${net.requesters} requester(s).`,
            );
          }
        }
        if (res.personal_roboport) {
          const pr = res.personal_roboport;
          lines.push(
            `Personal roboport: radius ${pr.construction_radius}, ` +
              `${pr.stationed_construction_robots} stationed construction bot(s), ` +
              `dispatching ${pr.allow_dispatching_robots ? "enabled" : "disabled"}.`,
          );
        }
        return lines.join("\n");
      },
    ),

    spec(
      "fight",
      "Fight enemies (biters, spawners, worms) around a point: you walk into gun range, shoot, and move target to target until the area is clear. Anchored — you won't chase beyond the radius. You retreat automatically toward the player when badly hurt. Requires a gun and ammo equipped (use equip first). Only fight when the player asks or enemies threaten the factory. Takes real time; !stop aborts.",
      z.object({
        x: z.number().optional().describe("anchor x (default: your position)"),
        y: z.number().optional().describe("anchor y (default: your position)"),
        radius: z.number().min(5).max(40).optional().describe("how far around the anchor to clear, default 20"),
        flee_below: z
          .number()
          .min(0.05)
          .max(0.9)
          .optional()
          .describe("retreat when health fraction drops below this (default 0.3)"),
      }),
      async (bridge, { x, y, radius, flee_below }) => {
        const target = x !== undefined && y !== undefined ? { x, y } : undefined;
        return bridge.enqueueAndWait(
          { type: "fight", target, radius, flee_below },
          { timeoutMs: 300_000 },
        );
      },
    ),

    spec(
      "defend_area",
      "Start PERSISTENT garrison duty around a point: shoot enemies that come near, refill ammo turrets from your main inventory, and repair damaged structures (consumes repair packs). Needs a gun equipped. Runs until stop; replaces what you were doing. Stock up on magazines and repair packs first — you'll announce in chat when supplies run out.",
      z.object({
        x: z.number().optional().describe("anchor x (default: where you stand now)"),
        y: z.number().optional().describe("anchor y (default: where you stand now)"),
        radius: z.number().min(8).max(32).optional().describe("area radius, default 16"),
      }),
      async (bridge, { x, y, radius }) => {
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        await bridge.call<{ task_id: number }>("enqueue", {
          task: { type: "defend_area", center, radius } satisfies Task,
          replace: true,
        });
        return `On guard duty${center ? ` around (${x}, ${y})` : " here"} (radius ${radius ?? 16}). Call stop to end it.`;
      },
    ),

    spec(
      "import_blueprint",
      "Decode a Factorio blueprint export string (the 0eNq… text) into its entity list: names, RELATIVE positions (top-left entity at 0,0), directions, recipes, plus the total items needed. It does NOT build — pick an anchor spot (find_buildable_area helps), ADD the anchor coordinates to every relative position, and feed the result to build_plan once you have the items. Big prints come in windows: repeat with the returned next offset and the SAME anchor.",
      z.object({
        string: z.string().min(10).describe("the blueprint export string"),
        offset: z.number().int().min(0).optional().describe("skip this many entities (0-based; default 0)"),
        limit: z.number().int().min(1).max(200).optional().describe("window size (default 100 — one build_plan batch)"),
      }),
      async (bridge, { string, offset, limit }) =>
        formatImported(
          await bridge.call<ImportedBlueprint>("import_blueprint", { string, offset, limit }),
        ),
    ),

    spec(
      "list_blueprints",
      "List every blueprint the AI can reach WITHOUT the player pasting anything: the STARTER BOOKS in the default companion's inventory (a curated library of power/smelting/bus/rail designs — check here before designing from scratch), whatever the player holds on the cursor or carries, and every blueprint book (nested books included). Returns labels + where each print lives. The library WINDOW itself is invisible to mods — the player shares prints by holding or carrying them.",
      z.object({
        player: z.string().optional().describe("player name; defaults to the first connected player"),
      }),
      async (bridge, { player }) => {
        const res = await bridge.call<{
          blueprints:
            | Array<{ label?: string; where: string; book?: string; entity_count: number }>
            | Record<string, never>;
          total?: number;
          note: string;
        }>("list_blueprints", { player });
        const bps = asArray(res.blueprints);
        if (bps.length === 0) {
          return "No blueprints reachable. Ask the player to hold one on the cursor (from the library) or keep some in their inventory/a book — or paste an export string (import_blueprint).";
        }
        // Group by container (inventory/book path) so 100+ prints stay readable.
        const groups = new Map<string, typeof bps>();
        for (const b of bps) {
          const group = groups.get(b.where);
          if (group) group.push(b);
          else groups.set(b.where, [b]);
        }
        const lines: string[] = [];
        for (const [where, group] of groups) {
          const only = group.length === 1 ? group[0] : undefined;
          if (only) {
            lines.push(`"${only.label ?? "(unnamed)"}" (${only.entity_count} entities) — ${where}`);
          } else {
            lines.push(`${where} — ${group.length} prints:`);
            lines.push(
              "  " + group.map((b) => `"${b.label ?? "(unnamed)"}" (${b.entity_count})`).join(", "),
            );
          }
        }
        const total = res.total ?? bps.length;
        if (total > bps.length) lines.push(`… and ${total - bps.length} more not shown.`);
        lines.push("Read one with read_blueprint {label} (add book to disambiguate duplicates).");
        return lines.join("\n");
      },
    ),

    spec(
      "read_blueprint",
      'Decode one reachable blueprint by label (see list_blueprints — the starter books count), or whatever the player is HOLDING on the cursor when label is omitted — the natural flow for "costruisci questa qui". Same output as import_blueprint: RELATIVE positions to anchor and feed to build_plan, plus the whole print\'s item bill. Big prints come in windows of 100: build the batch, then call again with the returned next offset and the SAME anchor.',
      z.object({
        label: z.string().optional().describe("blueprint label (case-insensitive, partial ok); omit = the held one"),
        book: z
          .string()
          .optional()
          .describe("only look inside books whose name matches this (case-insensitive, partial ok)"),
        offset: z.number().int().min(0).optional().describe("skip this many entities (0-based; default 0)"),
        limit: z.number().int().min(1).max(200).optional().describe("window size (default 100 — one build_plan batch)"),
        player: z.string().optional().describe("player name; defaults to the first connected player"),
      }),
      async (bridge, { label, book, offset, limit, player }) => {
        const bp = await bridge.call<ImportedBlueprint & { where?: string }>("read_blueprint", {
          label,
          book,
          offset,
          limit,
          player,
        });
        return (bp.where ? `Source: ${bp.where}.\n` : "") + formatImported(bp);
      },
    ),

    spec(
      "list_trains",
      "Overview of every train on the surface (id, state, manual/automatic, locomotives+wagons, position, current station, schedule, cargo) plus the list of existing train stop names. Use it before set_train_schedule. Rails, stops and locomotives are BUILT with the normal build tools (build_plan/place_entity); this manages what's on the rails.",
      z.object({}),
      async (bridge) => {
        const res = await bridge.call<{
          trains: Array<Record<string, unknown>>;
          stations: string[] | Record<string, never>;
        }>("list_trains", {});
        const trains = asArray(res.trains as never[]) as Array<any>;
        const stations = asArray(res.stations);
        const lines: string[] = [];
        if (trains.length === 0) lines.push("No trains on this surface.");
        for (const t of trains) {
          const bits = [
            `train #${t.id}: ${t.locomotives ?? "?"} loco + ${t.wagons ?? 0} wagon(s)`,
            t.manual ? "MANUAL mode" : "automatic",
            `state ${String(t.state).replace(/_/g, " ")}`,
          ];
          if (t.position) bits.push(`at (${t.position.x}, ${t.position.y})`);
          if (t.at_station) bits.push(`stopped at "${t.at_station}"`);
          if (t.schedule) bits.push(`route: ${(t.schedule as string[]).join(" → ")}`);
          if (t.cargo) {
            bits.push(
              `cargo: ${Object.entries(t.cargo as Record<string, number>)
                .map(([n, c]) => `${n} x${c}`)
                .join(", ")}`,
            );
          }
          lines.push(bits.join("; "));
        }
        lines.push(
          stations.length > 0
            ? `Train stops: ${stations.map((s) => `"${s}"`).join(", ")}.`
            : "No train stops built yet.",
        );
        return lines.join("\n");
      },
    ),

    spec(
      "set_train_schedule",
      'Set a train\'s route and switch it to automatic. Each stop is an existing train-stop NAME (see list_trains) with a wait condition: "full" (until loaded), "empty" (until unloaded), or a number of seconds (default 5). Locomotives need fuel — the result warns when the train has none.',
      z.object({
        train_id: z.number().int().describe("train id from list_trains"),
        stops: z
          .array(
            z.object({
              station: z.string().describe("exact train stop name (case matters)"),
              wait: z
                .union([z.literal("full"), z.literal("empty"), z.number().positive()])
                .optional()
                .describe('"full" | "empty" | seconds (default 5s)'),
            }),
          )
          .min(1)
          .max(10),
      }),
      async (bridge, { train_id, stops }) => {
        const res = await bridge.call<{
          train_id: number;
          stops: number;
          running: boolean;
          fueled: boolean;
        }>("set_train_schedule", { train_id, stops });
        const fuel = res.fueled ? "" : " WARNING: no fuel in its locomotives — load some or it won't move.";
        return `Train #${res.train_id} set to automatic with ${res.stops} stop(s).${fuel}`;
      },
    ),

    spec(
      "export_blueprint",
      "Capture your force's existing buildings in a map area as a Factorio blueprint export string (0eNq...), including recipes, modules and station names. Pair with plan_build {blueprint_string, anchor} to stamp copies of a verified subfactory for construction robots.",
      z.object({
        x: z.number().optional().describe("center x (when using center+radius)"),
        y: z.number().optional().describe("center y (when using center+radius)"),
        radius: z.number().min(1).max(100).optional().describe("half-width around center, default 16"),
        area: z
          .object({
            left_top: z.object({ x: z.number(), y: z.number() }),
            right_bottom: z.object({ x: z.number(), y: z.number() }),
          })
          .optional()
          .describe("explicit bounding box instead of center+radius (max 200x200)"),
        label: z.string().min(1).max(80).optional().describe("optional blueprint label"),
        include_modules: z.boolean().optional().describe("include installed modules (default true)"),
        include_station_names: z.boolean().optional().describe("include train stop names (default true)"),
      }),
      async (bridge, { x, y, radius, area, label, include_modules, include_station_names }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or use area.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<ExportBlueprintResult>("export_blueprint", {
          center,
          radius,
          area,
          label,
          include_modules,
          include_station_names,
        });
        const counts = Object.entries(res.entity_counts ?? {})
          .map(([n, q]) => `${n} x${q}`)
          .join(", ");
        return [
          `Exported blueprint${res.label ? ` "${res.label}"` : ""}: ${res.total_entities} entities (${res.size.w}x${res.size.h}).`,
          `Contents: ${counts}.`,
          `String: ${res.string}`,
        ].join("\n");
      },
    ),

    spec(
      "configure_entity",
      'Configure an existing player-force building in place OR the companion\'s own personal logistics (pass self=true): chest/wagon red-bar slot limits (inventory_slots/clear_bar), cargo-wagon slot filters (wagon_slot_counts/wagon_filters/clear_wagon_filters), logistic_requests & trash_not_requested & personal_logistics_enabled, splitter priorities/filters, inserter filters/stack_size, train_stop (name, trains_limit, priority, circuit train-limit/enable/read), combinator (constant, arithmetic, decider, selector), and circuit/logistic control behavior on any circuit-capable machine (inserters, pumps, belts, roboports, chests, lamps, power-switches, assemblers, drills, accumulators, rail signals, reactors, silos).',
      (() => {
        const signalSchema = z.union([
          z.string().min(1),
          z.object({
            type: z.enum(["item", "fluid", "virtual", "entity", "recipe", "quality"]).optional(),
            name: z.string().min(1),
            quality: z.string().min(1).optional(),
          }),
        ]);
        const conditionSchema = z.object({
          first_signal: signalSchema,
          comparator: z.enum(["<", ">", "=", "==", ">=", "≥", "<=", "≤", "!=", "~=", "≠"]),
          constant: z.number().int().optional(),
          second_signal: signalSchema.optional(),
        });
        const wireFilterSchema = z.enum(["red", "green", "both"]);
        return z.object({
          self: z.boolean().optional().describe("true = configure the companion character's own personal logistic requests"),
          x: z.number().optional().describe("entity map x (omit when self=true)"),
          y: z.number().optional().describe("entity map y (omit when self=true)"),
          unit_number: z.number().int().optional().describe("optional unit_number instead of x+y"),
          inventory_slots: z.number().int().min(0).optional().describe("usable container slots (0 = fully barred, N = first N slots open)"),
          clear_bar: z.boolean().optional().describe("true = remove the red inventory bar limit"),
          wagon_slot_counts: z
            .record(z.string(), z.number().int().min(0))
            .optional()
            .describe('cargo-wagon slot filter allocation, e.g. {"repair-pack":2,"stone-wall":4,"laser-turret":2} (clears and assigns contiguous slots from 1)'),
          wagon_filters: z
            .array(z.object({ slot: z.number().int().min(1), item: z.string().nullable() }))
            .optional()
            .describe("explicit 1-based cargo-wagon slot filters (item=null clears that slot)"),
          clear_wagon_filters: z.boolean().optional().describe("true = clear all slot filters on a cargo wagon"),
          logistic_requests: z
            .array(
              z.object({
                name: z.string().min(1),
                min: z.number().int().min(0),
                max: z.number().int().min(0).optional(),
                quality: z.string().min(1).optional(),
              }),
            )
            .max(50)
            .optional()
            .describe("requester/buffer chest or personal logistic requests (replaces section 1; pass [] to clear)"),
          trash_not_requested: z.boolean().optional().describe("auto-trash unrequested items"),
          personal_logistics_enabled: z.boolean().optional().describe("when self=true: enable/disable personal logistic requests"),
          splitter: z
            .object({
              input_priority: z.enum(["left", "right", "none"]).optional(),
              output_priority: z.enum(["left", "right", "none"]).optional(),
              filter: z.string().min(1).optional(),
              clear_filter: z.boolean().optional(),
            })
            .optional()
            .describe("splitter input/output priority and item filter"),
          inserter: z
            .object({
              filters: z.array(z.string().min(1)).max(5).optional(),
              clear_filters: z.boolean().optional(),
              filter_mode: z.enum(["whitelist", "blacklist"]).optional(),
              stack_size: z.number().int().min(0).optional().describe("0 = reset to default"),
            })
            .optional()
            .describe("inserter item filters, whitelist/blacklist mode, and stack size override"),
          train_stop: z
            .object({
              name: z.string().min(1).optional().describe("rename station backer_name"),
              trains_limit: z.number().int().min(0).optional().describe("static train limit (0 = disable)"),
              clear_limit: z.boolean().optional().describe("true = reset trains_limit to unlimited"),
              priority: z.number().int().min(0).max(255).optional().describe("station priority 0..255 (default 50)"),
              enable_disable: z.boolean().optional(),
              circuit_condition: conditionSchema.optional(),
              connect_to_logistic_network: z.boolean().optional(),
              logistic_condition: conditionSchema.optional(),
              set_trains_limit: z.boolean().optional(),
              trains_limit_signal: signalSchema.optional(),
              set_priority: z.boolean().optional(),
              priority_signal: signalSchema.optional(),
              send_to_train: z.boolean().optional(),
              read_from_train: z.boolean().optional(),
              read_stopped_train: z.boolean().optional(),
              stopped_train_signal: signalSchema.optional(),
              read_trains_count: z.boolean().optional(),
              trains_count_signal: signalSchema.optional(),
            })
            .optional()
            .describe("train-stop name, train limit, priority, and circuit controls"),
          combinator: z
            .object({
              enabled: z.boolean().optional().describe("constant-combinator on/off"),
              clear: z.boolean().optional().describe("constant-combinator clear signals"),
              signals: z
                .array(z.object({ signal: signalSchema, count: z.number().int(), index: z.number().int().min(1).optional() }))
                .optional()
                .describe("constant-combinator output signals"),
              operation: z.string().optional().describe("arithmetic op (+,-,*,/,%,^,<<,>>,AND,OR,XOR) or selector op (select,count,random,stack-size,rocket-capacity,quality-filter,quality-transfer)"),
              first_signal: signalSchema.optional(),
              first_constant: z.number().int().optional(),
              first_wire: wireFilterSchema.optional(),
              second_signal: signalSchema.optional(),
              second_constant: z.number().int().optional(),
              second_wire: wireFilterSchema.optional(),
              comparator: z.enum(["<", ">", "=", "==", ">=", "≥", "<=", "≤", "!=", "~=", "≠"]).optional(),
              constant: z.number().int().optional(),
              output_signal: signalSchema.optional(),
              copy_count_from_input: z.boolean().optional(),
              output_constant: z.number().int().optional(),
              output_wire: wireFilterSchema.optional(),
              conditions: z
                .array(
                  conditionSchema.extend({
                    compare_type: z.enum(["and", "or"]).optional(),
                    first_wire: wireFilterSchema.optional(),
                    second_wire: wireFilterSchema.optional(),
                  }),
                )
                .optional()
                .describe("decider-combinator conditions (Factorio 2.0/2.1 multi-condition)"),
              outputs: z
                .array(
                  z.object({
                    signal: signalSchema,
                    copy_count_from_input: z.boolean().optional(),
                    constant: z.number().int().optional(),
                    networks: wireFilterSchema.optional(),
                  }),
                )
                .optional()
                .describe("decider-combinator outputs"),
              select_max: z.boolean().optional(),
              index_constant: z.number().int().optional(),
              index_signal: signalSchema.optional(),
              count_signal: signalSchema.optional(),
              random_update_interval: z.number().int().min(1).optional(),
            })
            .optional()
            .describe("configure constant-, arithmetic-, decider-, or selector-combinator"),
          circuit: z
            .object({
              enable_disable: z.boolean().optional(),
              circuit_condition: conditionSchema.optional(),
              connect_to_logistic_network: z.boolean().optional(),
              logistic_condition: conditionSchema.optional(),
              read_contents: z.boolean().optional(),
              read_contents_mode: z.enum(["pulse", "hold", "entire_belt_hold"]).optional(),
              set_filters: z.boolean().optional(),
              read_hand_contents: z.boolean().optional(),
              hand_read_mode: z.enum(["pulse", "hold"]).optional(),
              set_stack_size: z.boolean().optional(),
              stack_control_signal: signalSchema.optional(),
              read_items_mode: z.enum(["none", "logistics", "missing_requests"]).optional(),
              read_robot_stats: z.boolean().optional(),
              available_logistic_signal: signalSchema.optional(),
              total_logistic_signal: signalSchema.optional(),
              available_construction_signal: signalSchema.optional(),
              total_construction_signal: signalSchema.optional(),
              set_recipe: z.boolean().optional(),
              read_ingredients: z.boolean().optional(),
              read_working: z.boolean().optional(),
              working_signal: signalSchema.optional(),
              read_recipe_finished: z.boolean().optional(),
              recipe_finished_signal: signalSchema.optional(),
              read_resources: z.boolean().optional(),
              resource_read_mode: z.enum(["this_miner", "entire_patch"]).optional(),
              read_charge: z.boolean().optional(),
              output_signal: signalSchema.optional(),
              read_temperature: z.boolean().optional(),
              temperature_signal: signalSchema.optional(),
              read_fuel: z.boolean().optional(),
              use_colors: z.boolean().optional(),
              always_on: z.boolean().optional(),
              close_signal: z.boolean().optional(),
              read_signal: z.boolean().optional(),
              silo_read_mode: z.enum(["none", "logistic_inventory", "orbital_requests"]).optional(),
            })
            .optional()
            .describe("circuit & logistic network control behavior on inserters, pumps, belts, roboports, chests, lamps, power-switches, assemblers, drills, accumulators, rail signals, reactors, silos"),
        });
      })(),
      async (bridge, args) => {
        if (!args.self && args.unit_number === undefined && (args.x === undefined || args.y === undefined)) {
          return "Error: provide x and y (or unit_number) of the entity to configure, or pass self=true for personal logistics.";
        }
        const position = args.x !== undefined && args.y !== undefined ? { x: args.x, y: args.y } : undefined;
        const res = await bridge.call<ConfigureEntityResult>("configure_entity", {
          self: args.self,
          position,
          unit_number: args.unit_number,
          inventory_slots: args.inventory_slots,
          clear_bar: args.clear_bar,
          wagon_slot_counts: args.wagon_slot_counts,
          wagon_filters: args.wagon_filters,
          clear_wagon_filters: args.clear_wagon_filters,
          logistic_requests: args.logistic_requests,
          trash_not_requested: args.trash_not_requested,
          personal_logistics_enabled: args.personal_logistics_enabled,
          splitter: args.splitter,
          inserter: args.inserter,
          train_stop: args.train_stop,
          combinator: args.combinator,
          circuit: args.circuit,
        });
        const applied = asArray(res.applied).join("; ");
        return `Configured ${res.entity} at (${res.position.x}, ${res.position.y}): ${applied}.`;
      },
    ),

    spec(
      "connect_wire",
      "Connect or disconnect red, green, or copper wires between player-force entities (respects Factorio wire reach; use electric poles as relays). Supports a single pair OR batch connections (up to 64). For arithmetic/decider/selector combinators, specify from_side/to_side as 'input' (default) or 'output'. For power-switch copper, use 'left' or 'right'.",
      (() => {
        const refSchema = z.object({
          x: z.number().optional(),
          y: z.number().optional(),
          unit_number: z.number().int().optional(),
        });
        const sideSchema = z.enum(["input", "output", "left", "right"]);
        const opSchema = z.object({
          from: refSchema,
          to: refSchema,
          wire: z.enum(["red", "green", "copper"]),
          from_side: sideSchema.optional(),
          to_side: sideSchema.optional(),
          action: z.enum(["connect", "disconnect"]).optional().describe("default: connect"),
        });
        return z.object({
          from: refSchema.optional(),
          to: refSchema.optional(),
          wire: z.enum(["red", "green", "copper"]).optional(),
          from_side: sideSchema.optional(),
          to_side: sideSchema.optional(),
          action: z.enum(["connect", "disconnect"]).optional(),
          connections: z.array(opSchema).min(1).max(64).optional().describe("batch wire operations"),
        });
      })(),
      async (bridge, args) => {
        if (!args.connections && (!args.from || !args.to || !args.wire)) {
          return "Error: provide from, to, and wire ('red'|'green'|'copper'), or a connections array.";
        }
        const res = await bridge.call<ConnectWireResult>("connect_wire", args);
        const lines: string[] = [];
        for (const r of asArray(res.results)) {
          const fs = r.from.side ? `[${r.from.side}]` : "";
          const ts = r.to.side ? `[${r.to.side}]` : "";
          const status = r.changed ? (r.action === "connect" ? "connected" : "disconnected") : "already " + (r.action === "connect" ? "connected" : "disconnected");
          lines.push(
            `${status} ${r.wire} wire: ${r.from.name}${fs}@(${r.from.x},${r.from.y}) <-> ${r.to.name}${ts}@(${r.to.x},${r.to.y})` +
              (r.network_id ? ` [net ${r.network_id}]` : ""),
          );
        }
        for (const e of asArray(res.errors)) {
          lines.push(`Error [#${e.index}]: ${e.error}`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "read_circuit",
      "Read circuit wire connections, live red/green network signals, and current circuit/combinator/train-stop control behavior for one entity or up to 16 targets in one call. Read-only.",
      z.object({
        x: z.number().optional(),
        y: z.number().optional(),
        unit_number: z.number().int().optional(),
        targets: z
          .array(z.object({ x: z.number(), y: z.number() }))
          .min(1)
          .max(16)
          .optional()
          .describe("batch: read up to 16 entities in one call"),
      }),
      async (bridge, { x, y, unit_number, targets }) => {
        if (targets && targets.length > 0) {
          const res = await bridge.call<{
            entities: Array<(ReadCircuitEntityResult & { error?: undefined }) | { error: string }>;
          }>("read_circuit", { targets });
          return asArray(res.entities)
            .map((e, i) =>
              "error" in e && e.error
                ? `(${targets[i]?.x}, ${targets[i]?.y}): ${e.error}`
                : formatReadCircuit(e as ReadCircuitEntityResult),
            )
            .join("\n");
        }
        if (unit_number === undefined && (x === undefined || y === undefined)) {
          return "Error: provide x and y (or unit_number), or targets.";
        }
        const position = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<ReadCircuitEntityResult>("read_circuit", { position, unit_number });
        return formatReadCircuit(res);
      },
    ),

    spec(
      "map_overview",
      "Chunk-resolution overview of all charted/explored ground (up to 640-tile radius): ore patches, water bodies, trees, rocks, and enemy bases with centers, exact sample coordinates, bounding boxes, and distances. Use this like pressing M in Factorio to scout and plan expansions.",
      z.object({
        x: z.number().optional().describe("center x (default: companion position)"),
        y: z.number().optional().describe("center y (default: companion position)"),
        radius: z.number().min(32).max(640).optional().describe("radius in tiles, default 320, max 640"),
      }),
      async (bridge, { x, y, radius }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for center, or omit both.";
        }
        const center = x !== undefined && y !== undefined ? { x, y } : undefined;
        const res = await bridge.call<MapOverviewResult>("map_overview", { center, radius });
        const groups = asArray(res.groups);
        const lines = [
          `Map overview on ${res.surface} around (${res.center.x}, ${res.center.y}) r=${res.radius}: ` +
            `${res.known_chunks}/${res.total_chunks} chunks charted.`,
        ];
        if (groups.length === 0) {
          lines.push("No features on charted ground in range.");
        } else {
          for (const g of groups) {
            lines.push(
              `- ${g.kind}: ${num(g.count)} across ${g.chunks} chunk(s), sample (${g.at.x}, ${g.at.y}), ` +
                `${g.distance} tiles away`,
            );
          }
        }
        return lines.join("\n");
      },
    ),

    spec(
      "map_warnings",
      "Force-wide punch list of every machine warning on charted ground (no power, low power, no fuel, missing ingredients, output full, depleted drills, etc.), grouped by problem with nearest sample coordinates.",
      z.object({}),
      async (bridge) => {
        const res = await bridge.call<MapWarningsResult>("map_warnings", {});
        const groups = asArray(res.groups);
        const lines = [
          `Map warnings on ${res.surface}: ${res.with_problems} machine(s) with problems out of ${res.entities_checked} checked.`,
        ];
        for (const g of groups) {
          const tag = g.idle ? " [idle]" : "";
          const byName = Object.entries(g.by_name ?? {}).map(([n, q]) => `${q}x ${n}`).join(", ");
          const samples = asArray(g.entities).slice(0, 6).map((e) => `${e.name}@(${e.x},${e.y})`).join(", ");
          lines.push(`- ${g.problem}${tag}: ${g.count} (${byName}) — e.g. ${samples}${g.more ? ` (+${g.more} more)` : ""}`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "alerts",
      "Read Factorio's live alert panel (entity under attack, destroyed, turret out of ammo, missing construction material, train no path, etc.) with coordinates. Note: ambient ALERTS deltas also ride automatically on every tool result when counts change.",
      z.object({}),
      async (bridge) => {
        const res = await bridge.call<AlertsResult>("alerts", {});
        if (res.note) return res.note;
        const groups = asArray(res.groups);
        if (groups.length === 0) return `No active alerts on ${res.surface} (tick ${res.tick}).`;
        const lines = [`Active alerts on ${res.surface} (tick ${res.tick}):`];
        for (const g of groups) {
          const samples = asArray(g.alerts).slice(0, 8)
            .map((a) => `${a.name}${a.x !== undefined ? `@(${a.x},${a.y})` : ""}`)
            .join(", ");
          lines.push(`- ${g.type}: ${g.count} (${samples})`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "battle_report",
      "Force-wide battlefield snapshot: damaged buildings (lowest HP% first), turrets out of ammo, enemy clusters on charted ground with distance to our nearest entity, and recent combat events. Works both headless and with connected players.",
      z.object({
        recent_s: z.number().min(5).max(600).optional().describe("include combat events from the last N seconds (default 60)"),
      }),
      async (bridge, { recent_s }) => {
        const res = await bridge.call<BattleReportResult>("battle_report", { recent_s });
        const lines = [`Battle report on ${res.surface} (tick ${res.tick}):`];
        const damaged = asArray(res.damaged);
        lines.push(
          damaged.length === 0
            ? "Damaged entities: none."
            : `Damaged (${damaged.length}): ${damaged.slice(0, 12).map((d) => `${d.name}@(${d.x},${d.y}) ${d.pct}%`).join(", ")}.`,
        );
        const dry = asArray(res.turrets_no_ammo);
        if (dry.length > 0) {
          lines.push(`Turrets out of ammo (${dry.length}): ${dry.slice(0, 12).map((t) => `${t.name}@(${t.x},${t.y})`).join(", ")}.`);
        }
        const clusters = asArray(res.enemy_clusters);
        if (clusters.length === 0) {
          lines.push("Enemy clusters on charted ground: none.");
        } else {
          lines.push("Enemy clusters:");
          for (const cl of clusters) {
            const near = cl.nearest ? `, ${cl.nearest.distance} tiles from ${cl.nearest.name}` : "";
            lines.push(`- (${cl.center.x}, ${cl.center.y}): ${asArray(cl.top_names).join(", ")}${near}`);
          }
        }
        const recent = asArray(res.recent);
        if (recent.length > 0) {
          lines.push("Recent events:");
          for (const ev of recent) lines.push(`- [tick ${ev.tick}] ${ev.text}`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "trace_belt",
      "Trace a belt line upstream and downstream from a tile: legs (runs by direction), start/end coordinates, left/right lane contents and fill %, and any unpaired underground belts.",
      z.object({ x: z.number(), y: z.number() }),
      async (bridge, { x, y }) => {
        const res = await bridge.call<TraceBeltResult>("trace_belt", { position: { x, y } });
        const fmtLane = (l: TraceBeltResult["left"]) => {
          const items = Object.entries(l.items ?? {}).map(([n, q]) => `${n} x${q}`).join(", ");
          return `${l.count} items (${l.fill_pct}%)${items ? `: ${items}` : ""}`;
        };
        const legs = asArray(res.legs)
          .map((l) => `${l.direction} x${l.tiles} (${l.from.x},${l.from.y})->(${l.to.x},${l.to.y})`)
          .join(" ; ");
        const lines = [
          `Belt trace (${res.belt_name}, ${res.tiles} tiles): (${res.start.x}, ${res.start.y}) -> (${res.finish.x}, ${res.finish.y}).`,
          `Left lane: ${fmtLane(res.left)}. Right lane: ${fmtLane(res.right)}.`,
          `Legs: ${legs}.`,
        ];
        const unpaired = asArray(res.unpaired_undergrounds);
        if (unpaired.length > 0) {
          lines.push(
            `WARNING unpaired undergrounds: ${unpaired.map((u) => `${u.name} (${u.kind}) at (${u.position.x}, ${u.position.y}) facing ${u.direction}`).join(", ")}.`,
          );
        }
        return lines.join("\n");
      },
    ),

    spec(
      "measure_belt",
      "Watch a single belt tile for N seconds (default 5s) and measure actual throughput in items/min per lane against capacity, reporting whether the belt is flowing, backed up, stalled, or empty.",
      z.object({
        x: z.number(),
        y: z.number(),
        seconds: z.number().min(1).max(30).optional().describe("measurement window in seconds (default 5, max 30)"),
      }),
      async (bridge, { x, y, seconds }) =>
        bridge.enqueueAndWait(
          { type: "measure_belt", target: { x, y }, seconds },
          { timeoutMs: ((seconds ?? 5) + 20) * 1000 },
        ),
    ),

    spec(
      "route_belt",
      'Plan (or immediately ghost/build) a collision-free belt route between two tiles using weighted A* with automatic underground belt hops over obstacles. mode="plan" returns the coordinates & bill; mode="ghost" stamps ghosts for construction robots; mode="build" queues a build_plan job on the companion (up to 100 steps).',
      z.object({
        from: z.object({ x: z.number(), y: z.number() }),
        to: z.object({ x: z.number(), y: z.number() }),
        item: z.string().min(1).optional().describe('belt item name, default "transport-belt"'),
        allow_underground: z.boolean().optional().describe("allow underground-belt hops over obstacles (default true)"),
        clear_obstacles: z.boolean().optional().describe("allow routing through trees/rocks (default true)"),
        mode: z.enum(["plan", "ghost", "build"]).optional().describe('default "plan"'),
      }),
      async (bridge, args) => {
        const res = await bridge.call<RouteResult>("route_belt", args);
        const bill = Object.entries(res.item_bill ?? {}).map(([n, q]) => `${n} x${q}`).join(", ");
        const lines = [
          `Belt route (${res.item}) from (${res.from.x}, ${res.from.y}) to (${res.to.x}, ${res.to.y}): ` +
            `${res.step_count} steps, ${res.underground_pairs} underground pair(s); bill: ${bill}.`,
        ];
        if (res.mode === "ghost" && res.execution && "placed" in res.execution) {
          lines.push(`Stamped ${res.execution.placed}/${res.execution.total} ghost(s) (${res.execution.obstacles_marked} obstacle(s) marked).`);
        } else if (res.mode === "build" && res.execution && "task_id" in res.execution) {
          lines.push(`Queued build_plan task #${res.execution.task_id} on ${res.execution.companion}.`);
        } else {
          lines.push(`Steps: ${JSON.stringify(asArray(res.steps))}`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "route_pipe",
      'Plan (or immediately ghost/build) a collision-free pipe route between two tiles using weighted A* with automatic pipe-to-ground hops over obstacles. mode="plan" returns coordinates & bill; mode="ghost" stamps ghosts for robots; mode="build" queues a build_plan job.',
      z.object({
        from: z.object({ x: z.number(), y: z.number() }),
        to: z.object({ x: z.number(), y: z.number() }),
        item: z.string().min(1).optional().describe('pipe item name, default "pipe"'),
        allow_underground: z.boolean().optional().describe("allow pipe-to-ground hops (default true)"),
        clear_obstacles: z.boolean().optional().describe("allow routing through trees/rocks (default true)"),
        mode: z.enum(["plan", "ghost", "build"]).optional().describe('default "plan"'),
      }),
      async (bridge, args) => {
        const res = await bridge.call<RouteResult>("route_pipe", args);
        const bill = Object.entries(res.item_bill ?? {}).map(([n, q]) => `${n} x${q}`).join(", ");
        const lines = [
          `Pipe route (${res.item}) from (${res.from.x}, ${res.from.y}) to (${res.to.x}, ${res.to.y}): ` +
            `${res.step_count} steps, ${res.underground_pairs} underground pair(s); bill: ${bill}.`,
        ];
        if (res.mode === "ghost" && res.execution && "placed" in res.execution) {
          lines.push(`Stamped ${res.execution.placed}/${res.execution.total} ghost(s) (${res.execution.obstacles_marked} obstacle(s) marked).`);
        } else if (res.mode === "build" && res.execution && "task_id" in res.execution) {
          lines.push(`Queued build_plan task #${res.execution.task_id} on ${res.execution.companion}.`);
        } else {
          lines.push(`Steps: ${JSON.stringify(asArray(res.steps))}`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "throw_capsule",
      'Throw a combat or utility capsule from your main inventory at a target (e.g. "grenade", "cluster-grenade", "poison-capsule", "slowdown-capsule", "defender-capsule", "distractor-capsule", "destroyer-capsule", "cliff-explosives"), or eat "raw-fish" to heal (target optional for use-on-self items). Approaches within throw range and consumes real items.',
      z.object({
        item: z.string().min(1).describe('capsule item name, e.g. "grenade", "poison-capsule", "defender-capsule", "cliff-explosives", "raw-fish"'),
        x: z.number().optional().describe("target x (required for thrown capsules)"),
        y: z.number().optional().describe("target y (required for thrown capsules)"),
        count: z.number().int().min(1).max(20).optional().describe("number to throw/use (default 1)"),
      }),
      async (bridge, { item, x, y, count }) => {
        if ((x === undefined) !== (y === undefined)) {
          return "Error: give both x and y for target, or omit both for use-on-self capsules.";
        }
        const target = x !== undefined && y !== undefined ? { x, y } : undefined;
        return bridge.enqueueAndWait(
          { type: "throw_capsule", item, target, count },
          { timeoutMs: 120_000 },
        );
      },
    ),

    spec(
      "set_status",
      "Set a short status line (max 120 chars) displayed under this companion's in-game /follow-cam window for human spectators (omit text or pass empty string to clear).",
      z.object({
        text: z.string().max(120).optional().describe("short human-readable status, e.g. \"expanding iron smelting\""),
      }),
      async (bridge, { text }) => {
        const res = await bridge.call<{ status?: string; cleared?: boolean }>("set_status", { text });
        return res.cleared ? "Status cleared." : `Status set: ${res.status}`;
      },
    ),

    spec(
      "list_technologies",
      'Inspect the force\'s technology tree and live research queue: status ("available", "researched", "in-progress", "queued", "trigger", "locked", or "all"), optional substring search, prerequisites, science pack bill, and research time. Use the returned internal names with start_research or cancel_research.',
      z.object({
        status: z
          .enum(["available", "researched", "in-progress", "queued", "trigger", "locked", "all"])
          .optional()
          .describe('filter by status, default "available"'),
        search: z.string().min(1).optional().describe("optional case-insensitive substring filter on technology name"),
      }),
      async (bridge, { status, search }) => {
        const res = await bridge.call<ListTechnologiesResult>("list_technologies", { status, search });
        const queue = asArray(res.queue);
        const techs = asArray(res.techs);
        const lines = [
          `Research: ${res.current ? `${res.current} (${res.progress}%)` : "idle"}; ` +
            `queue: ${queue.length > 0 ? queue.join(" -> ") : "empty"}.`,
          `Counts: available ${res.counts.available ?? 0}, queued ${res.counts.queued ?? 0}, ` +
            `in-progress ${res.counts["in-progress"] ?? 0}, researched ${res.counts.researched ?? 0}, ` +
            `trigger ${res.counts.trigger ?? 0}, locked ${res.counts.locked ?? 0}.`,
        ];
        if (techs.length === 0) {
          lines.push(`No technologies matching status="${res.filter}"${res.search ? ` search="${res.search}"` : ""}.`);
        } else {
          for (const t of techs.slice(0, 60)) {
            const bill = Object.entries(t.bill ?? {}).map(([n, q]) => `${n} x${q}`).join(", ");
            const miss = asArray(t.missing);
            const missStr = miss.length > 0 ? ` | missing: ${miss.join(", ")}` : "";
            lines.push(`- ${t.name} [${t.status}]${bill ? ` (${bill}, ${t.unit_time_s}s/unit)` : ""}${missStr}`);
          }
          if (techs.length > 60) lines.push(`... and ${techs.length - 60} more (narrow with search).`);
        }
        return lines.join("\n");
      },
    ),

    spec(
      "cancel_research",
      "Remove a QUEUED, not-yet-started technology from the research queue (refuses the currently active research so progress is never discarded). Returns the updated research queue.",
      z.object({ technology: z.string().min(1).describe('queued technology name, e.g. "lubricant"') }),
      async (bridge, { technology }) => {
        const res = await bridge.call<CancelResearchResult>("cancel_research", { technology });
        const dropped = asArray(res.dropped);
        const queue = asArray(res.queue);
        return (
          `Cancelled queued research: ${res.cancelled}` +
          (dropped.length > 0 ? ` (dependent techs also dropped: ${dropped.join(", ")})` : "") +
          `. Queue: ${queue.length > 0 ? queue.join(" -> ") : "empty"}.`
        );
      },
    ),

    spec(
      "start_research",
      'Queue a technology for research (e.g. "automation", "logistics"). Instant to queue — the labs still need science packs to make progress. Errors if the technology is unknown or already researched.',
      z.object({ technology: z.string().describe('technology name, e.g. "automation"') }),
      async (bridge, { technology }) => {
        const res = await bridge.call<StartResearchResult>("start_research", { technology });
        return `Research queued: ${res.technology}.`;
      },
    ),

    spec(
      "respawn",
      'Spawn a companion character (or locate an existing one). Use after dying, AND to create ADDITIONAL companions: pass a new name (e.g. "Anna") to add one to the crew — up to 4, each with its own color, label and task queue. Every action tool then takes companion:"Anna" to direct that body. Spawns near a connected player.',
      z.object({
        name: z
          .string()
          .max(20)
          .optional()
          .describe('companion name; default "AI". A NEW name creates a NEW companion'),
      }),
      async (bridge, { name }) => {
        const res = await bridge.call<SpawnResult>("spawn_companion", { name });
        const at = `(${res.position.x}, ${res.position.y})`;
        const who = res.name ?? name ?? "AI";
        return res.already_existed
          ? `${who} already has a body — it is at ${at}.`
          : `${who} spawned at ${at}.`;
      },
    ),

    spec(
      "stop",
      "Immediately cancel everything you are doing: walking, following, mining, and the whole task queue.",
      z.object({}),
      async (bridge) => {
        const res = await bridge.call<{ cancelled: number }>("cancel", { all: true });
        return `Stopped. ${res.cancelled} task(s) cancelled.`;
      },
    ),
  ];
}
