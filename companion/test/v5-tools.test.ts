import { describe, expect, it } from "vitest";
import type { Bridge } from "../src/bridge.js";
import { toolSpecs } from "../src/tools/definitions.js";

function findTool(name: string) {
  const spec = toolSpecs().find((t) => t.name === name);
  if (!spec) throw new Error(`missing tool: ${name}`);
  return spec;
}

function mockBridge(handler: (method: string, params: Record<string, unknown>) => unknown): Bridge {
  return {
    call: async (method: string, params: Record<string, unknown> = {}) => handler(method, params),
    scoped: () => mockBridge(handler),
  } as unknown as Bridge;
}

describe("v5 tools (production_stats, equipment grid, robot plans)", () => {
  it("formats production_stats rows and forwards parameters", async () => {
    let seen: Record<string, unknown> = {};
    const bridge = mockBridge((method, params) => {
      expect(method).toBe("production_stats");
      seen = params;
      return {
        window: "10m",
        surface: "nauvis",
        total_rows: 2,
        rows: [
          {
            name: "automation-science-pack",
            kind: "item",
            produced_per_min: 120,
            consumed_per_min: 118,
            net_per_min: 2,
            produced_all_time: 5000,
            consumed_all_time: 4900,
          },
          {
            name: "petroleum-gas",
            kind: "fluid",
            produced_per_min: 2400,
            consumed_per_min: 2300,
            net_per_min: 100,
            produced_all_time: 90000,
            consumed_all_time: 85000,
          },
        ],
      };
    });

    const out = await findTool("production_stats").execute(bridge, {
      window: "10m",
      names: ["automation-science-pack", "petroleum-gas"],
    });
    expect(seen).toMatchObject({ window: "10m", names: ["automation-science-pack", "petroleum-gas"] });
    expect(String(out)).toContain("automation-science-pack (item): +120/min, -118/min, net 2/min");
    expect(String(out)).toContain("petroleum-gas (fluid): +2,400/min");
  });

  it("validates coordinates and formats equipment grid tools", async () => {
    const grid = {
      width: 10,
      height: 10,
      counts: { "fission-reactor-equipment": 1 },
      equipment: [{ name: "fission-reactor-equipment", position: { x: 0, y: 0 } }],
      generator_kw: 750,
      solar_kw: 0,
      battery_kj: 0,
      battery_capacity_kj: 0,
      shield: 0,
      max_shield: 0,
      movement_bonus: 0,
      inventory_bonus: 30,
    };
    const bridge = mockBridge((method, params) => {
      if (method === "equipment_grid") return grid;
      if (method === "equip_equipment") {
        expect(params).toMatchObject({ name: "fission-reactor-equipment", count: 1 });
        return { name: "fission-reactor-equipment", placed: 1, requested: 1, grid };
      }
      if (method === "unequip_equipment") {
        return { removed: { "fission-reactor-equipment": 1 }, grid: { ...grid, equipment: [], counts: {} } };
      }
      throw new Error(`unexpected ${method}`);
    });

    const readOut = await findTool("equipment_grid").execute(bridge, {});
    expect(String(readOut)).toContain("10x10");
    expect(String(readOut)).toContain("generator 750 kW");

    const badPos = await findTool("equip_equipment").execute(bridge, { name: "fission-reactor-equipment", x: 0 });
    expect(String(badPos)).toContain("Error: give both x and y");

    const eqOut = await findTool("equip_equipment").execute(bridge, { name: "fission-reactor-equipment", count: 1 });
    expect(String(eqOut)).toContain("Installed 1x fission-reactor-equipment");

    const unOut = await findTool("unequip_equipment").execute(bridge, { name: "fission-reactor-equipment" });
    expect(String(unOut)).toContain("Removed fission-reactor-equipment x1");
  });

  it("wires plan_build, plan_upgrade, plan_deconstruct, cancel_plan and plan_status", async () => {
    const calls: Array<{ method: string; params: Record<string, unknown> }> = [];
    const bridge = mockBridge((method, params) => {
      calls.push({ method, params });
      if (method === "plan_build") {
        return { placed: 2, failed: 0, total: 2, obstacles_marked: 1 };
      }
      if (method === "plan_upgrade") {
        return { from: "fast-transport-belt", to: "transport-belt", matched: 8, ordered: 8, rejected: 0 };
      }
      if (method === "plan_deconstruct") {
        return { marked: 4, already_marked: 1, skipped: 0 };
      }
      if (method === "cancel_plan") {
        return { ghosts_removed: 2, upgrades_cancelled: 8, deconstructions_cancelled: 4 };
      }
      if (method === "plan_status") {
        return {
          surface: "nauvis",
          area: { left_top: { x: -30, y: -30 }, right_bottom: { x: 30, y: 30 } },
          ghosts_total: 2,
          ghosts: [{ name: "transport-belt", count: 2 }],
          upgrades_total: 1,
          upgrades: [{ name: "transport-belt -> fast-transport-belt", count: 1 }],
          deconstructions_total: 0,
          deconstructions: [],
          roboports_in_area: 1,
          networks: [{
            index: 1,
            cells: 3,
            available_construction_robots: 40,
            all_construction_robots: 50,
            available_logistic_robots: 15,
            all_logistic_robots: 25,
            providers: 4,
            requesters: 2,
          }],
          personal_roboport: {
            construction_radius: 15,
            stationed_construction_robots: 10,
            allow_dispatching_robots: true,
          },
        };
      }
      throw new Error(`unexpected ${method}`);
    });

    const b = await findTool("plan_build").execute(bridge, {
      steps: [
        { item: "transport-belt", x: 1, y: 2, direction: 4 },
        { item: "transport-belt", x: 2, y: 2, direction: 4 },
      ],
    });
    expect(String(b)).toContain("Placed 2/2 ghost(s) (1 obstacle(s) marked for robot deconstruction)");

    const u = await findTool("plan_upgrade").execute(bridge, {
      from: "fast-transport-belt",
      to: "transport-belt",
      x: 0,
      y: 0,
      radius: 20,
    });
    expect(String(u)).toContain("fast-transport-belt -> transport-belt: 8 ordered");

    const d = await findTool("plan_deconstruct").execute(bridge, {
      confirm: true,
      x: 0,
      y: 0,
      radius: 15,
      trees_and_rocks_only: true,
    });
    expect(String(d)).toContain("Marked 4 entity(ies) for robot deconstruction");

    const s = await findTool("plan_status").execute(bridge, { x: 0, y: 0, radius: 30 });
    expect(String(s)).toContain("Ghosts: 2 (transport-belt x2)");
    expect(String(s)).toContain("construction bots 40/50 free");
    expect(String(s)).toContain("Personal roboport: radius 15");

    const c = await findTool("cancel_plan").execute(bridge, { kind: "all", x: 0, y: 0, radius: 30 });
    expect(String(c)).toContain("ghosts removed: 2, upgrades cancelled: 8, deconstructions cancelled: 4");

    expect(calls.map((x) => x.method)).toEqual([
      "plan_build",
      "plan_upgrade",
      "plan_deconstruct",
      "plan_status",
      "cancel_plan",
    ]);
  });

  it("wires export_blueprint, configure_entity, list_technologies, cancel_research and inspect readback", async () => {
    const bridge = mockBridge((method) => {
      if (method === "export_blueprint") {
        return {
          string: "0eNqTestExportString",
          label: "Smelter Block",
          entity_counts: { "stone-furnace": 4 },
          total_entities: 4,
          size: { w: 8, h: 4 },
          area: { left_top: { x: 0, y: 0 }, right_bottom: { x: 8, y: 4 } },
        };
      }
      if (method === "configure_entity") {
        return {
          entity: "requester-chest",
          type: "logistic-container",
          position: { x: 5.5, y: 5.5 },
          applied: ["inventory limited to 2/48 slot(s)", "set 1 logistic request(s)"],
        };
      }
      if (method === "list_technologies") {
        return {
          filter: "available",
          current: "automation",
          progress: 50,
          queue: ["automation", "logistics"],
          counts: { available: 2, queued: 1, "in-progress": 1, researched: 5, trigger: 0, locked: 10 },
          techs: [
            {
              name: "steel-processing",
              label: "Steel processing",
              status: "available",
              order: "a",
              level: 1,
              infinite: false,
              prereqs: [],
              missing: [],
              bill: { "automation-science-pack": 50 },
              unit_time_s: 5,
            },
          ],
        };
      }
      if (method === "cancel_research") {
        return { cancelled: "logistics", queue: ["automation"] };
      }
      if (method === "inspect") {
        return {
          name: "requester-chest",
          type: "logistic-container",
          position: { x: 5.5, y: 5.5 },
          inventory_slots_limit: 2,
          inventory_slots_total: 48,
          logistic_requests: [{ name: "iron-plate", min: 100 }],
          trash_not_requested: true,
        };
      }
      throw new Error(`unexpected ${method}`);
    });

    const exp = await findTool("export_blueprint").execute(bridge, { x: 4, y: 2, radius: 4, label: "Smelter Block" });
    expect(String(exp)).toContain('Exported blueprint "Smelter Block": 4 entities');
    expect(String(exp)).toContain("0eNqTestExportString");

    const cfg = await findTool("configure_entity").execute(bridge, {
      x: 5.5,
      y: 5.5,
      inventory_slots: 2,
      logistic_requests: [{ name: "iron-plate", min: 100 }],
    });
    expect(String(cfg)).toContain("Configured requester-chest");
    expect(String(cfg)).toContain("set 1 logistic request(s)");

    const techs = await findTool("list_technologies").execute(bridge, { status: "available" });
    expect(String(techs)).toContain("Research: automation (50%)");
    expect(String(techs)).toContain("steel-processing [available]");

    const cancel = await findTool("cancel_research").execute(bridge, { technology: "logistics" });
    expect(String(cancel)).toContain("Cancelled queued research: logistics");

    const insp = await findTool("inspect_entity").execute(bridge, { x: 5.5, y: 5.5 });
    expect(String(insp)).toContain("Slot limit: 2/48 slots");
    expect(String(insp)).toContain("Logistic requests: iron-plate >=100");
    expect(String(insp)).toContain("Trash unrequested: on");
  });

  it("appends ambient ALERTS from bridge.drainAlerts and wires map/routing/combat/status tools", async () => {
    let pending: string | null = "ALERTS: entity-under-attack 2 (+2 since last call)";
    const bridge = {
      call: async (method: string) => {
        if (method === "map_overview") {
          return {
            surface: "nauvis", center: { x: 0, y: 0 }, radius: 320, known_chunks: 25, total_chunks: 400,
            groups: [{ kind: "iron-ore", count: 400, chunks: 2, center: { x: 40, y: -20 }, at: { x: 38, y: -19 }, area: { x1: 32, y1: -32, x2: 64, y2: 0 }, distance: 44 }],
          };
        }
        if (method === "map_warnings") {
          return {
            surface: "nauvis", entities_checked: 50, with_problems: 3,
            groups: [{ problem: "no_power", count: 3, by_name: { "assembling-machine-2": 3 }, entities: [{ name: "assembling-machine-2", x: 10, y: 10 }] }],
          };
        }
        if (method === "alerts") {
          return { surface: "nauvis", tick: 1000, groups: [{ type: "turret_out_of_ammo", count: 1, alerts: [{ name: "gun-turret", x: 20, y: -5, tick: 999 }] }] };
        }
        if (method === "battle_report") {
          return {
            surface: "nauvis", tick: 1000,
            damaged: [{ name: "stone-wall", x: 12, y: 14, hp: 200, max_hp: 350, pct: 57 }],
            turrets_no_ammo: [{ name: "gun-turret", x: 20, y: -5 }],
            enemy_clusters: [{ count: 5, center: { x: 100, y: 100 }, top_names: ["3x biter-spawner", "2x medium-worm-turret"], nearest: { name: "gun-turret", distance: 60 } }],
            recent: [{ id: 1, tick: 990, kind: "combat", text: "Base under attack" }],
          };
        }
        if (method === "trace_belt") {
          return {
            tiles: 12, belt_name: "transport-belt", start: { x: 0.5, y: 0.5 }, finish: { x: 11.5, y: 0.5 },
            legs: [{ from: { x: 0.5, y: 0.5 }, to: { x: 11.5, y: 0.5 }, direction: "east", tiles: 12 }],
            left: { items: { "iron-plate": 20 }, count: 20, fill_pct: 42 },
            right: { items: {}, count: 0, fill_pct: 0 },
          };
        }
        if (method === "route_belt" || method === "route_pipe") {
          return {
            kind: method === "route_belt" ? "belt" : "pipe",
            item: method === "route_belt" ? "transport-belt" : "pipe",
            from: { x: 0.5, y: 0.5 }, to: { x: 8.5, y: 0.5 },
            steps: [{ item: "transport-belt", position: { x: 0.5, y: 0.5 }, direction: 4 }],
            step_count: 6, underground_pairs: 1,
            item_bill: { "transport-belt": 4, "underground-belt": 2 },
            expansions: 35, mode: "plan",
          };
        }
        if (method === "set_status") return { status: "defending north wall" };
        throw new Error(`unexpected ${method}`);
      },
      enqueueAndWait: async (task: { type: string }) => `ran ${task.type}`,
      scoped: () => bridge,
      drainAlerts: () => {
        const out = pending;
        pending = null;
        return out;
      },
    } as unknown as Bridge;

    const ov = String(await findTool("map_overview").execute(bridge, {}));
    expect(ov).toContain("iron-ore: 400");
    expect(ov).toContain("ALERTS: entity-under-attack 2 (+2 since last call)");

    // Second call has no new alerts (steady state is silent).
    const mw = String(await findTool("map_warnings").execute(bridge, {}));
    expect(mw).toContain("no_power: 3");
    expect(mw).not.toContain("ALERTS:");

    expect(String(await findTool("alerts").execute(bridge, {}))).toContain("turret_out_of_ammo: 1");
    expect(String(await findTool("battle_report").execute(bridge, {}))).toContain("stone-wall@(12,14) 57%");
    expect(String(await findTool("trace_belt").execute(bridge, { x: 0.5, y: 0.5 }))).toContain("Left lane: 20 items (42%)");
    expect(String(await findTool("route_belt").execute(bridge, { from: { x: 0, y: 0 }, to: { x: 8, y: 0 } }))).toContain("1 underground pair(s)");
    expect(String(await findTool("route_pipe").execute(bridge, { from: { x: 0, y: 0 }, to: { x: 8, y: 0 } }))).toContain("1 underground pair(s)");
    expect(String(await findTool("measure_belt").execute(bridge, { x: 0.5, y: 0.5, seconds: 5 }))).toBe("ran measure_belt");
    expect(String(await findTool("throw_capsule").execute(bridge, { item: "grenade", x: 10, y: 10 }))).toBe("ran throw_capsule");
    expect(String(await findTool("set_status").execute(bridge, { text: "defending north wall" }))).toBe("Status set: defending north wall");
  });
});
