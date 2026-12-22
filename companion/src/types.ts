// TypeScript mirror of docs/PROTOCOL.md (through v4). Keep in sync with the mod.

export interface Position {
  x: number;
  y: number;
}

export interface PingResult {
  protocol_version: number;
  mod_version: string;
  factorio_version: string;
  tick: number;
  companion_exists: boolean;
  companion_movement_speed?: number;
}

export interface SpawnResult {
  name?: string;
  position: Position;
  unit_number: number;
  already_existed: boolean;
}

export interface ChatMessage {
  id: number;
  tick: number;
  player: string;
  text: string;
}

export interface GameEvent {
  id: number;
  tick: number;
  kind: string;
  text: string;
  companion?: string;
}

export interface GetEventsResult {
  events: GameEvent[] | Record<string, never>;
  last_id: number;
}

export interface GetChatResult {
  messages: ChatMessage[] | Record<string, never>;
  last_id: number;
}

export interface ActiveTaskSummary {
  id: number;
  type: string;
  status: string;
}

/** One clustered ore field (grid flood-fill on the mod side). */
export interface ResourcePatch {
  name: string;
  entity_count: number;
  total_amount: number;
  center: Position;
  distance: number;
}

/** Player-force entities grouped by prototype name. */
export interface StructureGroup {
  name: string;
  count: number;
  /** Histogram of defines.entity_status names, e.g. {working: 4, no_ingredients: 2}. Omitted when no entity reports a status. */
  status?: Record<string, number>;
  nearest: Position;
}

export interface GetStateResult {
  tick: number;
  /** Summaries of the crew other than the one this snapshot centers on. */
  other_companions?: Array<{
    name: string;
    dead?: boolean;
    position?: Position;
    health?: number;
    active_task?: ActiveTaskSummary | null;
    queue_length?: number;
    vehicle?: string;
  }>;
  companion?: {
    name?: string;
    position: Position;
    health: number;
    inventory: Record<string, number> | Record<string, never>;
    active_task?: ActiveTaskSummary | null;
    queue_length: number;
    /** Vehicle name when the companion is at the wheel. */
    vehicle?: string;
    /** Gun/ammo/armor slots + optional armor grid summary. Lua may omit empty slots or send null. */
    equipment?: EquipResult;
  };
  players: Array<{ name: string; position: Position; distance: number }> | Record<string, never>;
  resource_patches: ResourcePatch[] | Record<string, never>;
  trees_nearby: number;
  structures: StructureGroup[] | Record<string, never>;
  /** Within radius; nearest_distance omitted when no enemy unit is in view. */
  enemies?: { nearest_distance?: number; spawners: number };
  /** Omitted when nothing is queued. */
  research?: { current: string; progress: number };
  /** Top 8 items by amount produced, all-time. */
  /** Electric network summary; omitted when no poles are in view. */
  power?: {
    networks: number;
    production_kw?: number;
    consumption_kw?: number;
    top_consumers_kw?: Record<string, number> | Record<string, never>;
    starving_machines?: number;
  };
  production_top?: Record<
    string,
    {
      produced_per_min: number;
      consumed_per_min: number;
      produced_total: number;
      consumed_total: number;
    }
  >;
}

/** Details of ONE entity, from the `inspect` method. */
export interface InspectResult {
  name: string;
  type: string;
  position: Position;
  direction?: number;
  health?: number;
  /** Status name from defines.entity_status; omitted when not applicable. */
  status?: string;
  recipe?: string;
  crafting_progress?: number;
  energy?: number;
  inventories?:
    | Record<string, Record<string, number> | Record<string, never>>
    | Record<string, never>;
  /** Resources only. */
  amount?: number;
  /** Belts/splitters/undergrounds/loaders: items on the transport lines, summed. */
  belt_contents?: Record<string, number> | Record<string, never>;
  /** Pipes/tanks/machines with fluid boxes: fluid name -> amount. */
  fluids?: Record<string, number> | Record<string, never>;
  /** Set when the entity has a fluid system but it's completely dry. */
  no_fluids?: boolean;
  inventory_slots_limit?: number;
  inventory_slots_total?: number;
  logistic_requests?: Array<{ name: string; min: number; max?: number }> | Record<string, never>;
  trash_not_requested?: boolean;
  splitter?: { input_priority?: string; output_priority?: string; filter?: string };
  inserter?: { filters?: string[] | Record<string, never>; filter_mode?: string; stack_size?: number };
  rocket_parts?: number;
  rocket_silo_status?: string;
  train_stop?: { name?: string; trains_limit?: number; priority?: number };
  wagon_filters?: Record<string, number> | Record<string, never>;
  wires?: Record<string, number> | Record<string, never>;
}

export interface ExportBlueprintResult {
  string: string;
  label?: string;
  entity_counts: Record<string, number> | Record<string, never>;
  total_entities: number;
  size: { w: number; h: number };
  area: { left_top: Position; right_bottom: Position };
}

export interface ConfigureEntityResult {
  entity: string;
  type: string;
  position: Position;
  applied: string[] | Record<string, never>;
}

export interface WireOpResult {
  action: "connect" | "disconnect";
  wire: "red" | "green" | "copper";
  changed: boolean;
  from: { name: string; x: number; y: number; side?: string };
  to: { name: string; x: number; y: number; side?: string };
  network_id?: number;
}

export interface ConnectWireResult {
  ok_count: number;
  failed_count: number;
  results: WireOpResult[] | Record<string, never>;
  errors?: Array<{ index: number; error: string }> | Record<string, never>;
}

export interface CircuitSignalEntry {
  type: string;
  name: string;
  count: number;
}

export interface ReadCircuitEntityResult {
  name: string;
  type: string;
  position: Position;
  connections: Record<
    string,
    { network_id?: number; neighbors: Array<{ name: string; x: number; y: number }> | Record<string, never> }
  >;
  signals: {
    red: CircuitSignalEntry[] | Record<string, never>;
    green: CircuitSignalEntry[] | Record<string, never>;
  };
  output_signals?: {
    red: CircuitSignalEntry[] | Record<string, never>;
    green: CircuitSignalEntry[] | Record<string, never>;
  };
  control_behavior?: Record<string, unknown>;
}

export interface TechnologyEntry {
  name: string;
  label: string;
  status: string;
  order: string;
  level: number;
  infinite: boolean;
  prereqs: string[] | Record<string, never>;
  missing: string[] | Record<string, never>;
  bill: Record<string, number> | Record<string, never>;
  unit_time_s: number;
}

export interface ListTechnologiesResult {
  filter: string;
  search?: string | null;
  current?: string | null;
  progress: number;
  queue: string[] | Record<string, never>;
  counts: Record<string, number>;
  techs: TechnologyEntry[] | Record<string, never>;
}

export interface CancelResearchResult {
  cancelled: string;
  dropped?: string[] | Record<string, never>;
  queue: string[] | Record<string, never>;
}

export interface MapOverviewResult {
  surface: string;
  center: Position;
  radius: number;
  known_chunks: number;
  total_chunks: number;
  groups:
    | Array<{
        kind: string;
        count: number;
        chunks: number;
        center: Position;
        at: Position;
        area: { x1: number; y1: number; x2: number; y2: number };
        distance: number;
      }>
    | Record<string, never>;
}

export interface MapWarningsResult {
  surface: string;
  entities_checked: number;
  with_problems: number;
  groups:
    | Array<{
        problem: string;
        count: number;
        idle?: boolean;
        more?: number;
        by_name: Record<string, number>;
        entities: Array<{ name: string; x: number; y: number }>;
      }>
    | Record<string, never>;
}

export interface AlertsResult {
  surface: string;
  tick: number;
  note?: string;
  groups:
    | Array<{
        type: string;
        count: number;
        alerts: Array<{ name: string; x?: number; y?: number; tick: number }>;
      }>
    | Record<string, never>;
}

export interface BattleReportResult {
  surface: string;
  tick: number;
  damaged?: Array<{ name: string; x: number; y: number; hp: number; max_hp: number; pct: number }> | Record<string, never>;
  turrets_no_ammo?: Array<{ name: string; x: number; y: number }> | Record<string, never>;
  enemy_clusters?:
    | Array<{
        count: number;
        center: Position;
        top_names: string[] | Record<string, never>;
        nearest?: { name: string; distance: number } | null;
      }>
    | Record<string, never>;
  recent?: Array<{ id: number; tick: number; kind: string; text: string }> | Record<string, never>;
}

export interface TraceBeltResult {
  tiles: number;
  belt_name: string;
  start: Position;
  finish: Position;
  legs: Array<{ from: Position; to: Position; direction: string; tiles: number }> | Record<string, never>;
  left: { items: Record<string, number> | Record<string, never>; count: number; fill_pct: number };
  right: { items: Record<string, number> | Record<string, never>; count: number; fill_pct: number };
  unpaired_undergrounds?:
    | Array<{ name: string; kind: string; position: Position; direction: string }>
    | Record<string, never>;
}

export interface RouteResult {
  kind: "belt" | "pipe";
  item: string;
  underground_item?: string | null;
  from: Position;
  to: Position;
  steps:
    | Array<{ item: string; position: Position; direction: number; type?: "input" | "output" | null }>
    | Record<string, never>;
  step_count: number;
  underground_pairs: number;
  item_bill: Record<string, number> | Record<string, never>;
  expansions: number;
  mode: "plan" | "ghost" | "build";
  execution?: PlanBuildResult | { task_id: number; companion: string } | null;
}

export interface StartResearchResult {
  queued: boolean;
  technology: string;
}

/** Result of the `scan_area` method — an ASCII map of the surroundings. */
export interface ScanAreaResult {
  /** Map coordinates of grid cell [row 0][col 0] (the north-west corner). */
  origin: Position;
  width: number;
  height: number;
  /** Rows north→south, cols west→east; 1 char = 1 tile; grid[row][col] = map (origin.x+col, origin.y+row). */
  grid: string[] | Record<string, never>;
  /** Symbol → meaning, e.g. {".": "buildable land", "@": "you"}. Assigned per scan. */
  legend: Record<string, string> | Record<string, never>;
  note: string;
}

/** One entry from `describe_prototype`. The mod includes only non-null keys. */
export interface PrototypeInfo {
  kind: "entity" | "recipe" | "unknown";
  // -- entity fields --
  entity?: string;
  placed_by_item?: string;
  tile_width?: number;
  tile_height?: number;
  /** vector_to_place_result at direction 0 (north); rotate with the entity. */
  drop_offset?: Position;
  /** Entity: "burner" | "electric" | ... — Recipe: craft time in seconds. */
  energy?: string | number;
  fuel_categories?: string[] | Record<string, never>;
  mining_speed?: number;
  crafting_categories?: string[] | Record<string, never>;
  range?: number;
  /** Inserters only; at direction 0 (north), rotate with the entity. */
  inserter_pickup_offset?: Position;
  inserter_drop_offset?: Position;
  /** Belts only. */
  belt_speed?: number;
  // -- recipe fields --
  ingredients?: Record<string, number> | Record<string, never>;
  products?: Record<string, number> | Record<string, never>;
  category?: string;
  enabled?: boolean;
}

/** Result of the `describe_prototype` method, keyed by the requested names. */
export type DescribePrototypesResult = Record<string, PrototypeInfo>;

/** Result of the `can_place` dry-run method. */
export interface CanPlaceResult {
  can_place: boolean;
  /** Best-effort blocker naming, e.g. "blocked by tree at (12,4)". */
  reason?: string;
}

/** Result of the `find_buildable_area` method. */
export interface BuildableArea {
  center: Position;
  top_left: Position;
  /** Trees are allowed inside the rectangle but counted so they can be cleared first. */
  trees_in_area: number;
}

export interface EquipmentGridEntry {
  name: string;
  position: Position;
  energy_kj?: number;
  max_energy_kj?: number;
  shield?: number;
  max_shield?: number;
}

export interface EquipmentGridSummary {
  width: number;
  height: number;
  counts: Record<string, number> | Record<string, never>;
  generator_kw: number;
  solar_kw: number;
  shield: number;
  max_shield: number;
  movement_bonus: number;
  inventory_bonus: number;
}

export interface EquipmentGridResult extends EquipmentGridSummary {
  equipment: EquipmentGridEntry[] | Record<string, never>;
  battery_kj: number;
  battery_capacity_kj: number;
}

export interface EquipEquipmentResult {
  name: string;
  placed: number;
  requested: number;
  grid: EquipmentGridResult;
}

export interface UnequipEquipmentResult {
  removed: Record<string, number> | Record<string, never>;
  grid: EquipmentGridResult;
}

/** Result of the `equip` method: the equipment slots after the call. */
export interface EquipResult {
  gun?: string | null;
  ammo?: Record<string, number> | Record<string, never> | null;
  armor?: string | null;
  grid?: EquipmentGridSummary | null;
}

export interface ProductionStatsRow {
  name: string;
  kind: "item" | "fluid";
  produced_per_min: number;
  consumed_per_min: number;
  net_per_min: number;
  produced_all_time: number;
  consumed_all_time: number;
}

export interface ProductionStatsResult {
  window: string;
  surface: string;
  rows: ProductionStatsRow[] | Record<string, never>;
  total_rows: number;
}

export interface PlanBuildResult {
  placed: number;
  failed: number;
  total: number;
  obstacles_marked: number;
  failures?: Array<{ index: number; reason: string }> | Record<string, never>;
  skipped?: string[] | Record<string, never>;
}

export interface PlanUpgradeResult {
  from: string;
  to: string;
  quality?: string | null;
  matched: number;
  ordered: number;
  rejected: number;
}

export interface PlanDeconstructResult {
  marked: number;
  already_marked: number;
  skipped: number;
}

export interface CancelPlanResult {
  ghosts_removed: number;
  upgrades_cancelled: number;
  deconstructions_cancelled: number;
}

export interface PlanCountGroup {
  name: string;
  count: number;
}

export interface LogisticNetworkSummary {
  index: number;
  cells: number;
  available_construction_robots: number;
  all_construction_robots: number;
  available_logistic_robots: number;
  all_logistic_robots: number;
  providers: number;
  requesters: number;
}

export interface PlanStatusResult {
  surface: string;
  area: { left_top: Position; right_bottom: Position };
  ghosts_total: number;
  ghosts: PlanCountGroup[] | Record<string, never>;
  ghost_bounds?: { min_x: number; min_y: number; max_x: number; max_y: number } | null;
  upgrades_total: number;
  upgrades: PlanCountGroup[] | Record<string, never>;
  deconstructions_total: number;
  deconstructions: PlanCountGroup[] | Record<string, never>;
  roboports_in_area: number;
  networks: LogisticNetworkSummary[] | Record<string, never>;
  personal_roboport?: {
    construction_radius: number;
    stationed_construction_robots: number;
    allow_dispatching_robots: boolean;
  } | null;
}

/** One entity of a decoded blueprint (`import_blueprint`). */
export interface BlueprintEntity {
  name: string;
  /** RELATIVE position — the blueprint's top-left entity sits at (0,0). */
  position: Position;
  direction?: number;
  recipe?: string | null;
}

/** Result of the `import_blueprint` method. Decodes only — never builds. */
export interface ImportedBlueprint {
  label?: string;
  /** Footprint of the WHOLE print, not just the returned window. */
  size: { w: number; h: number };
  /** Valid entities in the whole print (the window may be smaller). */
  total_entities: number;
  /** 0-based index of the first entity in `entities`. */
  offset: number;
  /** ONE window of entities — huge prints are read in offset/limit batches,
   *  all sharing the same origin (top-left entity of the whole print). */
  entities: BlueprintEntity[] | Record<string, never>;
  /** Present when more entities follow: pass it as the next call's offset. */
  next_offset?: number;
  /** Item bill for the WHOLE print, not just this window. */
  items_needed: Record<string, number> | Record<string, never>;
  /** Unknown/modded entity names that were dropped from the list. */
  skipped?: string[] | Record<string, never>;
  /** Flooring (concrete/landfill) in the print — there's no tile-placing tool. */
  tiles?: { count: number; kinds: string[] | Record<string, never> };
}

/** One step of a `build_plan` task. */
export interface BuildPlanStep {
  item: string;
  position: Position;
  direction?: number;
  /** Applied to the entity after placing (crafting machines). */
  recipe?: string;
  /** Items moved from the companion inventory into the placed entity. */
  insert?: Record<string, number>;
}

export interface AnalyzeFactoryResult {
  radius: number;
  machines_checked: number;
  working: number;
  problems?: Array<{
    name: string;
    problem: string;
    count: number;
    sample: Position;
    missing?: string;
  }>;
  power?: GetStateResult["power"];
}

export type Task =
  | { type: "walk_to"; target: Position; arrive_within?: number }
  // Persistent: runs until cancelled/replaced.
  | { type: "follow_player"; player?: string; distance?: number }
  // One mining op on the nearest minable within 2 tiles of target.
  | { type: "mine"; target: Position }
  // Composite: resource name | "tree" | "rock"; count = mining ops (default 1, max 200).
  | { type: "mine"; resource: string; count?: number }
  | { type: "place"; item: string; position: Position; direction?: number }
  | { type: "craft"; recipe: string; count?: number }
  | { type: "insert"; target: Position; items: Record<string, number> }
  | { type: "extract"; target: Position; items?: Record<string, number>; all?: boolean }
  | { type: "deliver"; items?: Record<string, number>; all?: boolean; player?: string }
  // Persistent caretaker: tops up burner machines around the anchor until cancelled.
  | { type: "keep_fueled"; center?: Position; radius?: number; fuel?: string }
  | { type: "drive_to"; target: Position; arrive_within?: number }
  // Persistent garrison: fights intruders, refills turrets, repairs damage.
  | { type: "defend_area"; center?: Position; radius?: number }
  | { type: "set_recipe"; target: Position; recipe: string }
  | { type: "rotate"; target: Position; direction?: number }
  // Sequential multi-entity build; max 100 steps, failed steps skipped unless stop_on_error.
  | { type: "build_plan"; steps: BuildPlanStep[]; stop_on_error?: boolean; auto_craft?: boolean }
  | {
      type: "build_ghosts";
      center?: Position;
      radius?: number;
      names?: string[];
      max_count?: number;
      auto_craft?: boolean;
    }
  // Build a whole reachable blueprint (starter books etc.) at an anchor; max 1000 entities.
  | { type: "build_blueprint"; label: string; book?: string; anchor: Position; stop_on_error?: boolean }
  // Consent-gated: the mod fails the task unless confirm is true.
  | {
      type: "deconstruct";
      confirm: boolean;
      target?: Position;
      area?: { center: Position; radius: number };
    }
  // Anchored area combat; flee_below = health fraction to retreat at.
  | { type: "fight"; target?: Position; radius?: number; flee_below?: number }
  // Throw combat/utility capsule or eat fish (use-on-self).
  | { type: "throw_capsule"; item: string; target?: Position; count?: number }
  // Multi-tick belt throughput measurement on a single tile.
  | { type: "measure_belt"; target: Position; seconds?: number };

export type TaskStatus = "queued" | "running" | "done" | "failed" | "cancelled";

export interface GetTaskResult {
  status: TaskStatus;
  detail: string;
}

/** Responses over ~3400 bytes arrive as part 1 plus a part count; the rest is
 *  fetched via `get_chunk` and the concatenation parsed as the real envelope. */
export interface ChunkedEnvelope {
  ok: true;
  chunked: true;
  id: number;
  parts: number;
  data: string;
}

// Lua's table_to_json serializes empty arrays as {} — normalize.
export function asArray<T>(value: T[] | Record<string, never> | undefined | null): T[] {
  return Array.isArray(value) ? value : [];
}
