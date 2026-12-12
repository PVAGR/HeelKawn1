extends Node

## Derived per-pawn development intelligence.
##
## This layer reads the pawn, memory, knowledge, progression, and civilization
## state, then returns deterministic profile + Matrix AI job biases that pawns
## can use while choosing work. It nudges behavior; it does not override facts,
## player designations, job legality, or the simulation ledger.

const MAX_MEMORY_EVENTS: int = 8
const MATRIX_LOG_MIN_BIAS: int = 5
const MATRIX_LOG_COOLDOWN_TICKS: int = 240
const MATRIX_AMBITION_SETTLEMENT_COOLDOWN_TICKS: int = 30
const MATRIX_AMBITION_PAWN_COOLDOWN_TICKS: int = 30
const MATRIX_AFFILIATION_COOLDOWN_TICKS: int = 240
const MATRIX_HOUSEHOLD_PLAN_COOLDOWN_TICKS: int = 600
const MATRIX_PLAN_SPOKE_COOLDOWN_TICKS: int = 120
const NEED_SATISFACTION_INTERVAL_TICKS: int = 30
const CHAIN_STEP_STALL_STRIKES_MAX: int = 3

const HOUSEHOLD_GOALS = {
	"Settle Hearth": [Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_BED, Job.Type.BUILD_BED],
	"Fortify Home": [Job.Type.BUILD_WALL, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR],
	"Expand Storage": [Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_STORAGE_HUT],
	"Preserve Legacy": [Job.Type.BUILD_MARKER_STONE, Job.Type.BUILD_LIBRARY],
	"Sustain Family": [Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_GRANARY],
}

## Pressure event bias tuning
const PRESSURE_FLEE_BIAS: int = 5
const PRESSURE_FIGHT_BIAS: int = 5
const PRESSURE_HOARD_BIAS: int = 4

static var _identity_by_soul: Dictionary = {}
static var _last_matrix_log_tick_by_soul: Dictionary = {}
static var _last_ambition_tick_by_settlement: Dictionary = {}
static var _last_ambition_tick_by_pawn: Dictionary = {}
static var _last_affiliation_tick_by_pawn: Dictionary = {}
static var _active_household_plans: Dictionary = {}
static var _last_plan_tick_by_household: Dictionary = {}
static var _learning_weight_cache: Dictionary = {}
static var _learning_weight_cache_tick: int = -1000000

## Pressure biases: pawn_id -> { "bias_type": String, "intensity": float, "tick": int }
## Applied to intent selection for pawns in pressurized regions
static var _pressure_bias_by_pawn: Dictionary = {}

## Recovery phase tracking: settlement_id -> { "phase": int, "tick": int }
static var _recovery_phase_by_settlement: Dictionary = {}

## Active ambition chains: settlement_id -> { "chain_name": String, "steps": Array[String], "current_step": int, "tick": int }
static var _active_ambition_chains: Dictionary = {}
## Per-settlement recovery scan caches to reduce repeated world scans in hot
## ambition/recovery paths. Cache entries are deterministic and keyed by tick.
static var _recovery_feature_cache: Dictionary = {} # settlement_id -> {"tick": int, "features": Dictionary}
static var _recovery_population_cache: Dictionary = {} # settlement_id -> {"tick": int, "population": int}

## Matrix decision cache: pawn_id -> { "tick": int, "hunger": float, "rest": float, "health": float, "decision": Dictionary }
## Keyed by pawn_id so each pawn gets one cached entry per tick. The cached entry
## is only valid if the tick matches and urgent needs (hunger, rest, health) haven't
## changed by more than 5 points since the cached tick.
static var _matrix_decision_cache: Dictionary = {}


func _ready() -> void:
	if GameManager != null and not GameManager.game_tick.is_connected(_on_need_satisfaction_tick):
		GameManager.game_tick.connect(_on_need_satisfaction_tick)
	# Subscribe to pressure_event from EventBus
	if EventBus != null:
		EventBus.subscribe(EventBus.EVENT_PRESSURE_EVENT, self, "_on_pressure_event")


static func clear_matrix_decision_cache() -> void:
	_matrix_decision_cache.clear()


func _exit_tree() -> void:
	if GameManager != null and GameManager.game_tick.is_connected(_on_need_satisfaction_tick):
		GameManager.game_tick.disconnect(_on_need_satisfaction_tick)
	# Unsubscribe from EventBus
	if EventBus != null:
		EventBus.unsubscribe(EventBus.EVENT_PRESSURE_EVENT, self, "_on_pressure_event")


func _on_need_satisfaction_tick(tick: int) -> void:
	if tick % NEED_SATISFACTION_INTERVAL_TICKS != 0:
		return
	for pawn in PawnAccess.find_alive_pawns():
		if pawn == null or not is_instance_valid(pawn):
			continue
		var data: HeelKawnianData = _pawn_data(pawn)
		if data == null:
			continue
		data.update_need_satisfaction()


## EventBus handler: apply personality-based biases when pressure fires
func _on_pressure_event(payload: Dictionary) -> void:
	var event_tick: int = int(payload.get("tick", 0))
	# Tick gate: only process pressure events every 8 ticks to reduce scan cost.
	if posmod(event_tick, 8) != posmod(int(payload.get("region_id", -1)), 8):
		return
	var region_id: int = int(payload.get("region_id", -1))
	var pressure_type: String = str(payload.get("pressure_type", ""))
	var intensity: float = float(payload.get("intensity", 0.0))

	if region_id < 0 or intensity <= 0.0:
		return

	# Metaphysics amplification (VeilSystem + AshaDrujSystem integration)
	var amplified_intensity: float = intensity
	var VeilSystem: Node = Engine.get_main_loop().root.get_node_or_null("VeilSystem") if Engine.get_main_loop() != null else null
	if VeilSystem != null:
		var veil_int: float = VeilSystem.get_veil_integrity() if VeilSystem.has_method("get_veil_integrity") else 1.0
		# Thinner veil = amplified emotional response (max 2x when veil is very thin)
		if veil_int < 0.8:
			amplified_intensity *= 1.0 + (1.0 - veil_int) * 1.5
	var AshaDrujSystem: Node = Engine.get_main_loop().root.get_node_or_null("AshaDrujSystem") if Engine.get_main_loop() != null else null
	if AshaDrujSystem != null:
		var balance: Dictionary = AshaDrujSystem.get_balance() if AshaDrujSystem.has_method("get_balance") else {}
		var asha: float = float(balance.get("asha", 50.0))
		var druj: float = float(balance.get("druj", 50.0))
		if druj > asha:
			# Druj dominance amplifies negative pressures
			amplified_intensity *= 1.0 + (druj - asha) / 100.0
		elif asha > druj:
			# Asha dominance dampens negative pressures
			amplified_intensity *= 1.0 - (asha - druj) / 200.0

	# Find pawns in the affected region and apply bias based on personality
	var pawns_in_region: Array = _get_pawns_in_region(region_id)
	for pawn_data in pawns_in_region:
		var pawn_id: int = int(pawn_data.get("id", -1))
		if pawn_id < 0:
			continue

		# Determine bias type from personality traits
		var bias_type: String = _determine_pressure_bias(pawn_data, pressure_type)

		# Store pressure bias for this pawn (with metaphysical amplification)
		_pressure_bias_by_pawn[pawn_id] = {
			"bias_type": bias_type,
			"intensity": amplified_intensity,
			"tick": event_tick,
			"pressure_type": pressure_type,
			"region_id": region_id,
		}


## Get pawns currently in a region (tile-based lookup)
static func _get_pawns_in_region(region_id: int) -> Array:
	var result: Array = []
	var ps: Node = _root_node("Main/WorldViewport/PawnSpawner")
	if ps == null:
		return result
	var pawns_v: Variant = ps.get("pawns")
	if not (pawns_v is Array):
		return result
	var pawns: Array = pawns_v as Array

	for pawn in pawns:
		if pawn == null or not is_instance_valid(pawn):
			continue
		var data: HeelKawnianData = _pawn_data(pawn)
		if data == null:
			continue

		# Check if pawn is in this region
		var pawn_region: int = _fallback_region_key(data.tile_pos)
		if pawn_region == region_id:
			# Collect personality info for bias determination
			var soul_id: String = ensure_identity_for_pawn(pawn)
			var identity: HeelKawnianIdentity = get_identity_for_pawn(pawn)
			var traits: Dictionary = identity.traits if identity != null else {}

			result.append({
				"id": int(data.id),
				"caution": float(traits.get("caution", 0.0)),
				"aggression": float(traits.get("aggression", 0.0)),
				"greed": float(traits.get("greed", 0.0)),
				"survival_instinct": float(traits.get("survival_instinct", 0.0)),
				"data": data,
			})
	return result


## Determine what behavioral bias a pawn should have under pressure
static func _determine_pressure_bias(pawn_data: Dictionary, pressure_type: String) -> String:
	var caution: float = float(pawn_data.get("caution", 0.0))
	var aggression: float = float(pawn_data.get("aggression", 0.0))
	var greed: float = float(pawn_data.get("greed", 0.0))
	var survival_instinct: float = float(pawn_data.get("survival_instinct", 0.0))

	# Personality-driven bias selection
	# Cautious/fearful pawns → flee (exodus)
	if caution > 0.5 and caution > aggression:
		return "flee"

	# Aggressive pawns → fight (conflict)
	if aggression > 0.5 and aggression > caution:
		return "fight"

	# Greedy/survival pawns → hoard (resource hoarding)
	if greed > 0.3 or survival_instinct > 0.6:
		return "hoard"

	# Default: pressure type determines response
	match pressure_type:
		"famine":
			return "hoard"
		"conflict":
			return "fight"
		"exodus":
			return "flee"

	return "hoard"


## Get the current pressure bias for a pawn (returns {} if none)
static func get_pressure_bias_for_pawn(pawn_id: int) -> Dictionary:
	if not _pressure_bias_by_pawn.has(pawn_id):
		return {}
	var bias: Dictionary = _pressure_bias_by_pawn[pawn_id]

	# Expire stale biases (older than 1000 ticks)
	var tick: int = _tick()
	if tick - int(bias.get("tick", 0)) > 1000:
		_pressure_bias_by_pawn.erase(pawn_id)
		return {}

	return bias


## Apply pressure bias to job biases
static func _apply_pressure_bias_to_biases(biases: Dictionary, pawn_id: int) -> void:
	var pressure: Dictionary = get_pressure_bias_for_pawn(pawn_id)
	if pressure.is_empty():
		return

	var bias_type: String = str(pressure.get("bias_type", ""))
	var intensity: float = float(pressure.get("intensity", 0.0))
	var pressure_type: String = str(pressure.get("pressure_type", ""))

	# Scale bias amount by pressure intensity
	var flee_amount: int = int(round(PRESSURE_FLEE_BIAS * intensity))
	var fight_amount: int = int(round(PRESSURE_FIGHT_BIAS * intensity))
	var hoard_amount: int = int(round(PRESSURE_HOARD_BIAS * intensity))

	match bias_type:
		"flee":
			# Exodus: prefer migration, exploration, foraging far away
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.GROW_FOOD, Job.Type.HARVEST_CROPS], flee_amount)
			_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.HUNT], -flee_amount)
		"fight":
			# Conflict: prefer combat, defense, aggression
			_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.HUNT, Job.Type.CRAFT_SPEAR], fight_amount)
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.GROW_FOOD], -fight_amount)
		"hoard":
			# Resource hoarding: prefer gathering, storage, food production
			_add_bias(biases, [Job.Type.CHOP, Job.Type.MINE, Job.Type.FORAGE, Job.Type.HUNT, Job.Type.GROW_FOOD], hoard_amount)
			_add_bias(biases, [Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_GRANARY, Job.Type.BUILD_CELLAR], hoard_amount)
			_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], -hoard_amount)


## INNER FIRE / HEARTH SPARK: environmental drives shaping job preferences.
## This makes pawns' decisions feel organic and responsive to their situation:
## - Hearth drive: builds fires when cold/at night
## - Storage drive: builds storage when carrying items with no stockpile
## - Shelter drive: builds beds when tired
## - Survival drive: seeks food when hungry
static func _apply_inner_fire_bias_to_biases(biases: Dictionary, data: HeelKawnianData, pawn: Variant) -> void:
	if HearthMemory == null or data == null:
		return
	
	# Get inner fire drives from HearthMemory
	# This includes: hearth_drive, storage_drive, shelter_drive, survival_drive
	var inner_fire: Dictionary = HearthMemory.get_inner_fire_for_pawn(data.tile_pos, data)
	if inner_fire.is_empty():
		return
	
	var hearth_drive: float = float(inner_fire.get("hearth_drive", 0.0))
	var storage_drive: float = float(inner_fire.get("storage_drive", 0.0))
	var shelter_drive: float = float(inner_fire.get("shelter_drive", 0.0))
	var survival_drive: float = float(inner_fire.get("survival_drive", 0.0))
	
	# Convert drives to bias amounts (0-8 range)
	var hearth_bias: int = int(round(hearth_drive * 8.0))
	var storage_bias: int = int(round(storage_drive * 8.0))
	var shelter_bias: int = int(round(shelter_drive * 8.0))
	var survival_bias: int = int(round(survival_drive * 6.0))
	
	# HEARTH DRIVE: prioritize warmth when cold/at night
	# Fire pits, hearths, fuel gathering
	if hearth_bias > 0:
		_add_bias(biases, [Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_HEARTH], hearth_bias)
		_add_bias(biases, [Job.Type.CHOP, Job.Type.GATHER_STICK], maxi(1, hearth_bias / 2))
	
	# STORAGE DRIVE: prioritize storage when carrying items with no stockpile
	# Storage huts, granaries, cellars
	if storage_bias > 0:
		_add_bias(biases, [Job.Type.BUILD_STORAGE_HUT], storage_bias)
		_add_bias(biases, [Job.Type.BUILD_GRANARY, Job.Type.BUILD_CELLAR], maxi(1, storage_bias / 2))
	
	# SHELTER DRIVE: prioritize beds/shelter when tired
	# Beds, shelters, walls (for safety)
	if shelter_bias > 0:
		_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_SHELTER], shelter_bias)
		_add_bias(biases, [Job.Type.BUILD_WALL], maxi(1, shelter_bias / 2))
	
	# SURVIVAL DRIVE: prioritize food when hungry/hurt
	# Forage, hunt, fish, grow food
	if survival_bias > 0:
		_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.GROW_FOOD], survival_bias)
		# Deprioritize non-survival jobs during crisis
		_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.CARVE_KNOWLEDGE_STONE], -survival_bias)


static func ensure_identity_for_pawn(pawn: Variant) -> String:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return ""
	data.ensure_soul_identity()
	var soul_id: String = data.unique_id
	if soul_id.is_empty():
		soul_id = "soul_%d" % int(data.id)
	if not _identity_by_soul.has(soul_id):
		_identity_by_soul[soul_id] = HeelKawnianIdentity.new(soul_id, _world_seed())
	return soul_id


static func get_identity_for_pawn(pawn: Variant) -> HeelKawnianIdentity:
	var soul_id: String = ensure_identity_for_pawn(pawn)
	if soul_id.is_empty():
		return null
	return _identity_by_soul.get(soul_id, null) as HeelKawnianIdentity


static func get_development_profile_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}
	var soul_id: String = ensure_identity_for_pawn(pawn)
	var known: Array[int] = _known_knowledge_for_pawn(int(data.id))
	var settlement_id: int = _settlement_key_for_pawn(data)
	var civ: Dictionary = _civilization_snapshot(settlement_id)
	var recent_events: Array[Dictionary] = _recent_events_for_pawn(int(data.id), MAX_MEMORY_EVENTS)
	var skill_summary: Dictionary = _skill_summary(data)
	var axes: Dictionary = _development_axes(data, known, civ, recent_events, skill_summary)
	var drive: String = _development_drive(data, axes, known, civ)
	var next_need: String = _next_need_for_drive(drive, data, axes, known, civ)
	var development_score: int = _development_score(axes, known, data)
	var human_scale: Dictionary = _human_scale_levels(data)
	var profile: Dictionary = {
		"tick": _tick(),
		"pawn_id": int(data.id),
		"soul_id": soul_id,
		"name": data.display_name,
		"age": data.age,
		"profession": _profession_name(int(data.current_profession)),
		"life_path": _life_path_name(int(data.life_path)),
		"settlement_id": settlement_id,
		"era": str(civ.get("stage_name", "Primitive")),
		"era_score": int(civ.get("score", 0)),
		"development_score": development_score,
		"development_phase": _development_phase(development_score, civ),
		"development_drive": drive,
		"next_need": next_need,
		"known_knowledge_count": known.size(),
		"known_knowledge": _knowledge_names(known),
		"skills": skill_summary,
		"axes": axes,
		"human_scale": human_scale,
		"human_next_level": str(human_scale.get("next_level", "world")),
		"recent_event_count": recent_events.size(),
		"identity_traits": _identity_traits(soul_id),
	}
	var identity: HeelKawnianIdentity = get_identity_for_pawn(pawn)
	if identity != null:
		identity.absorb_profile(profile)
	return profile


static func get_profiles_for_pawns(pawns: Array, max_items: int = 16) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for pawn in pawns:
		if out.size() >= max_items:
			break
		var profile: Dictionary = get_development_profile_for_pawn(pawn)
		if not profile.is_empty():
			out.append(profile)
	return out


## Matrix-decision cache lifetime in ticks. Was strictly per-tick: every new
## tick's first fetch recomputed the full profile stack (~2.5-4ms), which
## surfaced as claim-path stalls. Needs that move fast still recompute via the
## drift exception below, so urgent states stay fresh.
const MATRIX_DECISION_CACHE_TTL_TICKS: int = 90

static func get_matrix_decision_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}
	var current_tick: int = _tick()
	var pawn_id: int = int(data.id)
	# CACHE: per-pawn short-TTL cache with a need-drift exception
	var cache_key: int = pawn_id
	var cached: Dictionary = _matrix_decision_cache.get(cache_key, {})
	if cached.has("tick") and current_tick - int(cached["tick"]) < MATRIX_DECISION_CACHE_TTL_TICKS:
		# Exception: if hunger, rest, or health changed by more than 5 since cached,
		# skip cache and recompute (urgent needs must be fresh)
		if abs(float(cached.get("hunger", 0.0)) - data.hunger) <= 5.0 \
			and abs(float(cached.get("rest", 0.0)) - data.rest) <= 5.0 \
			and abs(float(cached.get("health", 0.0)) - data.health) <= 5.0:
			return cached.get("decision", {})
	# Not cached or stale — compute fresh
	var _cmd_t0: int = Time.get_ticks_usec() if OS.is_debug_build() else 0
	var result: Dictionary = _compute_matrix_decision(pawn, data, current_tick)
	if OS.is_debug_build():
		var _cmd_dt: int = Time.get_ticks_usec() - _cmd_t0
		_cmd_dbg_calls += 1
		_cmd_dbg_us += _cmd_dt
		_cmd_dbg_worst_us = maxi(_cmd_dbg_worst_us, _cmd_dt)
	_matrix_decision_cache[cache_key] = {
		"tick": current_tick,
		"hunger": data.hunger,
		"rest": data.rest,
		"health": data.health,
		"decision": result,
	}
	return result


## Debug-only claim-perf counters (printed + reset in JobManager's JOB_DIAG window).
static var _cmd_dbg_calls: int = 0
static var _cmd_dbg_us: int = 0
static var _cmd_dbg_worst_us: int = 0


## Internal: the actual matrix decision computation (extracted from get_matrix_decision_for_pawn).
static func _compute_matrix_decision(pawn: Variant, data: HeelKawnianData, current_tick: int) -> Dictionary:
	data.update_need_satisfaction()
	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	if profile.is_empty():
		return {}
	var identity: HeelKawnianIdentity = get_identity_for_pawn(pawn)
	var biases: Dictionary = _matrix_job_biases(profile, data, identity, pawn)
	
	# Household Coordination: read-only check so decision scans do not consume
	# household cooldowns or mutate plan state.
	var hh_ambition: Dictionary = get_household_ambition_for_pawn(pawn, false)
	if not hh_ambition.is_empty():
		var jtype: int = int(hh_ambition.get("job_type", -1))
		if jtype >= 0:
			# Strong bias for coordinated goals (12 is high priority)
			biases[jtype] = 12
			# Log the rationale in the decision for debugging/F10
			var current_rationale: String = _matrix_rationale(profile, _top_matrix_jobs(biases, 8))
			var hh_reason: String = str(hh_ambition.get("reason", "coordinated goal"))
			# We'll update the rationale later in the function's return block, 
			# but let's ensure it's tracked.
	
	# INNER FIRE / HEARTH SPARK: drives from HearthMemory
	# This makes pawns' job choices responsive to their immediate environment:
	# - Cold at night? Build a fire pit.
	# - Carrying items with no stockpile? Build storage.
	# - Tired with no bed? Build shelter.
	# - Hungry/hurt? Prioritize food/safety.
	_apply_inner_fire_bias_to_biases(biases, data, pawn)
	
	# Matrix deepening: let unlocked skill-tree/work-speed influence job biases.
	# This is deterministic and only nudges priorities; it does not override
	# survival gates or legality checks in Pawn._tick_idle.
	#
	# We scale the bias amount (integer) by a small factor derived from
	# work_speed_for(skill).
	if biases is Dictionary:
		for job_type_any in biases.keys():
			var job_type: int = int(job_type_any)
			var bias: int = int(biases.get(job_type_any, 0))
			if bias == 0:
				continue
			var skill: int = HeelKawnianData.skill_for_job(job_type)
			if skill < 0:
				continue
			var ws: float = data.work_speed_for(skill)
			# ws ~ [1.0 .. ~2.0]; keep within a mild multiplier range.
			var ws_mult: float = clampf(ws / 1.0, 0.85, 1.35)
			# Apply only to positive biases (negative biases already mean avoid).
			if bias > 0:
				var scaled: int = int(round(float(bias) * ws_mult))
				biases[job_type] = scaled
			# (negative biases left unchanged to avoid changing avoid behavior)

	
	var top_jobs: Array[Dictionary] = _top_matrix_jobs(biases, 8)
	var rationale: String = _matrix_rationale(profile, top_jobs)
	return {
		"tick": _tick(),
		"pawn_id": int(data.id),
		"soul_id": str(profile.get("soul_id", "")),
		"name": str(profile.get("name", data.display_name)),
		"drive": str(profile.get("development_drive", "serve_settlement")),
		"phase": str(profile.get("development_phase", "")),
		"next_need": str(profile.get("next_need", "")),
		"era": str(profile.get("era", "")),
		"development_score": int(profile.get("development_score", 0)),
		"job_biases": biases,
		"top_jobs": top_jobs,
		"rationale": rationale,
		"inputs_snapshot": _matrix_inputs_snapshot(profile),
	}



static func get_job_priority_bias_for_pawn(pawn: Variant, job_type: int) -> int:
	var decision: Dictionary = get_matrix_decision_for_pawn(pawn)
	if decision.is_empty():
		return 0
	var biases: Dictionary = decision.get("job_biases", {})
	return clampi(int(biases.get(int(job_type), 0)), -8, 16)


static func note_matrix_job_choice(pawn: Variant, job: Job) -> void:
	if job == null:
		return
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return
	var decision: Dictionary = get_matrix_decision_for_pawn(pawn)
	if decision.is_empty():
		return
	var biases: Dictionary = decision.get("job_biases", {})
	var bias: int = int(biases.get(int(job.type), 0))
	if abs(bias) < MATRIX_LOG_MIN_BIAS:
		return
	var tick: int = _tick()
	var soul_id: String = str(decision.get("soul_id", ""))
	if soul_id.is_empty():
		return
	var last_tick: int = int(_last_matrix_log_tick_by_soul.get(soul_id, -1000000))
	if tick - last_tick < MATRIX_LOG_COOLDOWN_TICKS:
		return
	_last_matrix_log_tick_by_soul[soul_id] = tick
	var payload: Dictionary = {
		"pawn_id": int(data.id),
		"pawn_name": data.display_name,
		"job_type": int(job.type),
		"job_name": Job.describe_type(int(job.type)),
		"matrix_bias": bias,
		"drive": str(decision.get("drive", "")),
		"phase": str(decision.get("phase", "")),
		"next_need": str(decision.get("next_need", "")),
	}
	log_heelkawn_event(
		soul_id,
		"matrix_decision",
		payload,
		str(decision.get("rationale", "")),
		decision.get("inputs_snapshot", {}),
		tick
	)


static func get_ai_integration_health() -> Dictionary:
	var root: Window = null
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		root = tree.root
	var job_manager: Node = root.get_node_or_null("JobManager") if root != null else null
	var knowledge_system: Node = root.get_node_or_null("KnowledgeSystem") if root != null else null
	var building_usage: Node = root.get_node_or_null("BuildingUsageTracker") if root != null else null
	var pending: Dictionary = job_manager.call("get_pending_counts") if job_manager != null and job_manager.has_method("get_pending_counts") else {}
	var at_risk: Array = knowledge_system.call("get_at_risk_knowledge_types") if knowledge_system != null and knowledge_system.has_method("get_at_risk_knowledge_types") else []
	var maintenance_due: Array = building_usage.call("get_due_maintenance_jobs", 12) if building_usage != null and building_usage.has_method("get_due_maintenance_jobs") else []
	return {
		"matrix_to_job": "live: priority_cb + note_matrix_job_choice",
		"survival_jobs": int(pending.get(Job.Type.FORAGE, 0)) + int(pending.get(Job.Type.HUNT, 0)) + int(pending.get(Job.Type.COOK_MEAT, 0)) + int(pending.get(Job.Type.COOK_BERRIES, 0)),
		"construction_jobs": int(pending.get(Job.Type.BUILD_BED, 0)) + int(pending.get(Job.Type.BUILD_WALL, 0)) + int(pending.get(Job.Type.BUILD_FIRE_PIT, 0)) + int(pending.get(Job.Type.BUILD_STORAGE_HUT, 0)),
		"maintenance_jobs": int(pending.get(Job.Type.MAINTAIN_STRUCTURE, 0)),
		"maintenance_due": maintenance_due.size(),
		"teaching_jobs": int(pending.get(Job.Type.TEACH_SKILL, 0)) + int(pending.get(Job.Type.APPRENTICESHIP, 0)),
		"knowledge_at_risk": at_risk.size(),
		"world_to_memory": "live: job_completed/structure_built/teaching_success/structure_maintained",
		"memory_to_planner": "live: region meaning + local feature scans + settlement scheduler",
	}


static func get_social_action_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}
	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	if profile.is_empty():
		return {}
	var drive: String = str(profile.get("development_drive", "serve_settlement"))
	var candidates: Array = _nearby_pawn_candidates(pawn, 28, 26)
	var action: String = "none"
	var target_id: int = -1
	var target_tile: Vector2i = Vector2i(-1, -1)
	var best_score: float = -99999.0
	var teach_knowledge_type: int = -1
	var learned_bonding: float = _learning_weight_for_key("social_bonding")
	var learned_teaching: float = _learning_weight_for_key("knowledge_exchange")
	var learned_trade: float = _learning_weight_for_key("trade_exchange")

	# Check for pressure bias influence on social actions
	var pressure: Dictionary = get_pressure_bias_for_pawn(int(data.id))
	var pressure_bias_type: String = str(pressure.get("bias_type", ""))
	var pressure_intensity: float = float(pressure.get("intensity", 0.0))

	for c in candidates:
		var other_id: int = int(c.get("id", -1))
		if other_id < 0:
			continue
		var other_tile: Vector2i = c.get("tile", Vector2i(-1, -1))
		var d2: float = float(c.get("d2", 999999.0))
		var rapport: float = float(c.get("rapport", 0.0))
		var trust: float = float(c.get("trust", 50.0))
		var grudge: float = _grudge_intensity(int(data.id), other_id)
		var reputation: float = _reputation_for(other_id)
		var same_settlement: bool = int(c.get("settlement_id", -2)) == int(data.settlement_id)
		var ally_score: float = rapport / 900.0 + trust / 75.0 - grudge * 2.2 + reputation * 0.4 - d2 / 4500.0
		var rival_score: float = grudge * 2.6 + (1.0 - trust / 100.0) + (-reputation) * 0.25 - d2 / 6000.0
		var teach_score: float = ally_score + 0.65 + (0.2 if same_settlement else 0.0)

		if learned_bonding != 1.0:
			var bond_delta: float = clampf((learned_bonding - 1.0) * 0.18, -0.20, 0.35)
			ally_score += bond_delta
			rival_score -= bond_delta * 0.55
			teach_score += bond_delta * 0.35
		if learned_teaching != 1.0:
			var teach_delta: float = clampf((learned_teaching - 1.0) * 0.20, -0.18, 0.40)
			teach_score += teach_delta
			ally_score += teach_delta * 0.35
		if learned_trade != 1.0:
			var trade_delta: float = clampf((learned_trade - 1.0) * 0.12, -0.12, 0.24)
			ally_score += trade_delta * 0.30
			teach_score += trade_delta * 0.18

		# Pressure bias influences social action scores
		if pressure_bias_type == "fight" and pressure_intensity > 0.0:
			rival_score += pressure_intensity * 1.5  # Aggressive pressure amplifies rival scores
		elif pressure_bias_type == "flee" and pressure_intensity > 0.0:
			ally_score += pressure_intensity * 0.5  # Fear pressure amplifies ally-seeking (safety in numbers)
			rival_score -= pressure_intensity * 0.8  # Cautious pawns avoid confrontation under pressure
		elif pressure_bias_type == "hoard" and pressure_intensity > 0.0:
			ally_score -= pressure_intensity * 0.3  # Hoarders are less social under pressure

		match drive:
			"bond", "serve_settlement", "recover":
				if ally_score > best_score:
					best_score = ally_score
					action = "social_seek"
					target_id = other_id
					target_tile = other_tile
			"teach", "learn", "preserve":
				if teach_score > best_score:
					best_score = teach_score
					action = "teach_seek"
					target_id = other_id
					target_tile = other_tile
			_:
				if rival_score > 0.92 and rival_score > best_score:
					best_score = rival_score
					action = "grudge_confront"
					target_id = other_id
					target_tile = other_tile
				elif ally_score > best_score:
					best_score = ally_score
					action = "social_seek"
					target_id = other_id
					target_tile = other_tile
	if target_id < 0:
		return {
			"action": "none",
			"target_id": -1,
			"target_tile": Vector2i(-1, -1),
			"score": 0.0,
			"rationale": "no nearby social candidate",
			"drive": drive,
		}
	# If teach_seek was selected, attempt knowledge transfer immediately
	if action == "teach_seek" and target_id >= 0:
		teach_knowledge_type = execute_teach_seek(int(data.id), target_id)
	return {
		"action": action,
		"target_id": target_id,
		"target_tile": target_tile,
		"score": best_score,
		"rationale": "drive=%s target=%d score=%.2f action=%s" % [drive, target_id, best_score, action],
		"drive": drive,
		"knowledge_type": teach_knowledge_type,
	}


## Execute teach_seek: find a knowledge type the teacher knows but the student doesn't,
## then call KnowledgeSystem.teach_knowledge() to transfer it.
## Returns the knowledge_type that was taught, or -1 if nothing to teach.
static func execute_teach_seek(teacher_id: int, student_id: int) -> int:
	var ks: Node = _root_node("KnowledgeSystem")
	if ks == null or not ks.has_method("teach_knowledge"):
		return -1
	var teacher_known: Array = ks.call("get_pawn_knowledge", teacher_id) if ks.has_method("get_pawn_knowledge") else []
	var student_known: Array = ks.call("get_pawn_knowledge", student_id) if ks.has_method("get_pawn_knowledge") else []
	if teacher_known.is_empty():
		return -1
	# Find the first knowledge type the teacher knows but the student doesn't
	for kt in teacher_known:
		if not (kt in student_known):
			ks.call("teach_knowledge", teacher_id, student_id, int(kt))
			return int(kt)
	return -1


static func get_settlement_ambition_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}
	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	if profile.is_empty():
		return {}
	var tick: int = _tick()
	var pawn_id: int = int(data.id)
	var settlement_id: int = int(profile.get("settlement_id", -1))
	var last_pawn_tick: int = int(_last_ambition_tick_by_pawn.get(pawn_id, -1000000))
	if tick - last_pawn_tick < MATRIX_AMBITION_PAWN_COOLDOWN_TICKS:
		return {}
	var settlement_key: int = settlement_id if settlement_id >= 0 else _fallback_region_key(data.tile_pos)
	var last_settlement_tick: int = int(_last_ambition_tick_by_settlement.get(settlement_key, -1000000))
	if tick - last_settlement_tick < MATRIX_AMBITION_SETTLEMENT_COOLDOWN_TICKS:
		return {}
	var local_features: Dictionary = _scan_local_features(data.tile_pos, 12)
	var local_pop: int = _estimate_local_population(pawn)
	var beds: int = int(local_features.get("bed", 0))
	var hearths: int = int(local_features.get("hearth", 0))
	var storage_huts: int = int(local_features.get("storage_hut", 0))
	var walls: int = int(local_features.get("wall", 0))
	var doors: int = int(local_features.get("door", 0))
	var markers: int = int(local_features.get("marker", 0))
	var center_rk: int = SettlementMemory.get_center_region_for_region(
			WorldMemory._region_key(data.tile_pos.x, data.tile_pos.y))
	var warmth_press: float = ColonySimServices.get_warmth_pressure(center_rk) if ColonySimServices != null else 0.0
	var cooking_press: float = ColonySimServices.get_cooking_pressure(center_rk) if ColonySimServices != null else 0.0
	var storage_press: float = ColonySimServices.get_storage_pressure(center_rk) if ColonySimServices != null else 0.0
	var food_press: float = ColonySimServices.get_food_pressure() if ColonySimServices != null else 0.0
	var housing_press: float = ColonySimServices.get_housing_pressure() if ColonySimServices != null else 0.0
	var cold_uncovered: int = ColonySimServices.count_cold_uncovered_pawns(center_rk) if ColonySimServices != null else 0
	# Phase 6: new building counts
	var farms: int = int(local_features.get("farm", 0))
	var workshops: int = int(local_features.get("workshop", 0))
	var granaries: int = int(local_features.get("granary", 0))
	var apothecaries: int = int(local_features.get("apothecary", 0))
	var libraries: int = int(local_features.get("library", 0))
	var markets: int = int(local_features.get("market", 0))
	var barracks: int = int(local_features.get("barracks", 0))
	var boatyards: int = int(local_features.get("boatyard", 0))
	var cellars: int = int(local_features.get("cellar", 0))
	var shrines: int = int(local_features.get("shrine", 0))
	var drive: String = str(profile.get("development_drive", "serve_settlement"))
	var next_need: String = str(profile.get("next_need", "serve local needs"))

	var ambition: Dictionary = {}
	var hearths_needed: int = 0
	if hearths <= 0 and local_pop > 0:
		hearths_needed = 1
	elif cold_uncovered > 0:
		hearths_needed = hearths + int(ceil(float(cold_uncovered) / 4.0))
	var warmth_satisfied: bool = hearths > 0 and cold_uncovered <= 0 and warmth_press < 0.12
	if not warmth_satisfied and warmth_press > 0.15:
		ambition = _ambition_result(Job.Type.BUILD_FIRE_PIT, 7, "warmth coverage gap in settlement core")
	elif cooking_press > 0.25 and hearths > 0:
		ambition = _ambition_result(Job.Type.COOK_MEAT, 6, "raw food backlog at hearths")
	elif storage_press > 0.35:
		var storage_target: int = maxi(1, int(ceil(float(local_pop) * storage_press * 0.35)))
		if granaries <= 0 and farms >= 1 and food_press <= 0.55:
			ambition = _ambition_result(Job.Type.BUILD_GRANARY, 7, "food spill needs granary capacity")
		elif storage_huts < storage_target:
			ambition = _ambition_result(Job.Type.BUILD_STORAGE_HUT, 8, "wood spill needs wood-pile capacity")
	elif housing_press > 0.45:
		var bed_target: int = maxi(2, int(ceil(float(local_pop) * maxf(housing_press, 0.5))))
		if beds < bed_target:
			ambition = _ambition_result(Job.Type.BUILD_BED, 7, "housing pressure requires more beds")
	elif (walls < 2 or doors <= 0) and local_pop >= 6 and food_press <= 0.55 and housing_press <= 0.55:
		ambition = _ambition_result(Job.Type.BUILD_WALL if walls < 2 else Job.Type.BUILD_DOOR, 6, "settlement perimeter is underdeveloped")
	# Farms only when colony is stable (forage/hunt/fish first during shortages).
	elif food_press <= 0.45 and housing_press <= 0.70 and warmth_press <= 0.40:
		var farm_cap: int = ColonySimServices.estimate_farm_cap(local_pop, food_press, farms) if ColonySimServices != null else maxi(1, int(ceil(float(local_pop) / 5.0)))
		if farms < farm_cap and ColonySimServices != null and ColonySimServices.colony_contentment_period():
			ambition = _ambition_result(Job.Type.BUILD_FARM_WHEAT, 5, "stable colony — expand cultivation")
	# Phase 6: granary — food storage for settlements with farms
	elif granaries <= 0 and farms >= 1 and local_pop >= 4:
		ambition = _ambition_result(Job.Type.BUILD_GRANARY, 6, "farms exist but no granary — food spoilage risk")
	# Phase 6: workshop — production for settlements with enough population
	elif workshops <= 0 and local_pop >= 5:
		ambition = _ambition_result(Job.Type.BUILD_WORKSHOP, 6, "no workshop — settlement needs crafting capacity")
	# Phase 6: apothecary — medicine for settlements with injuries
	elif apothecaries <= 0 and local_pop >= 5:
		ambition = _ambition_result(Job.Type.BUILD_APOTHECARY, 6, "no apothecary — settlement needs healing capacity")
	# Phase 6: market — trade for settlements with surplus
	elif markets <= 0 and local_pop >= 6 and farms >= 1:
		ambition = _ambition_result(Job.Type.BUILD_MARKET, 5, "surplus production but no market — trade needed")
	# Phase 6: library — knowledge for advanced settlements
	elif libraries <= 0 and local_pop >= 8:
		ambition = _ambition_result(Job.Type.BUILD_LIBRARY, 5, "advanced settlement needs knowledge infrastructure")
	# Phase 6: barracks — military for large settlements
	elif barracks <= 0 and local_pop >= 6 and walls >= 2:
		ambition = _ambition_result(Job.Type.BUILD_BARRACKS, 5, "walled settlement needs military capacity")
	# Phase 6: cellar — advanced storage for mature settlements
	elif cellars <= 0 and local_pop >= 7 and granaries >= 1:
		ambition = _ambition_result(Job.Type.BUILD_CELLAR, 5, "mature settlement needs deep storage")
	# Era-aware ambitions (TechnologyEras integration)
	if ambition.is_empty() and settlement_id >= 0:
		var TechnologyEras: Node = Engine.get_main_loop().root.get_node_or_null("TechnologyEras") if Engine.get_main_loop() != null else null
		if TechnologyEras != null and TechnologyEras.has_method("get_settlement_era"):
			var era: int = TechnologyEras.get_settlement_era(settlement_id)
			if era >= 3:  # Iron Age+
				if shrines <= 0 and local_pop >= 4:
					ambition = _ambition_result(Job.Type.BUILD_SHRINE, 5, "era %d: establish spiritual foundation" % era)
				elif libraries <= 0 and local_pop >= 5:
					ambition = _ambition_result(Job.Type.BUILD_LIBRARY, 5, "era %d: knowledge hub needed" % era)
			if ambition.is_empty() and era >= 2:  # Bronze Age+
				if workshops <= 0 and local_pop >= 4:
					ambition = _ambition_result(Job.Type.BUILD_WORKSHOP, 5, "era %d: crafting workshop needed" % era)
				elif markets <= 0 and local_pop >= 5:
					ambition = _ambition_result(Job.Type.BUILD_MARKET, 4, "era %d: trade market needed" % era)
				elif barracks <= 0 and local_pop >= 5 and walls >= 1:
					ambition = _ambition_result(Job.Type.BUILD_BARRACKS, 4, "era %d: military capacity needed" % era)
			if ambition.is_empty() and era >= 1:  # Copper Age+
				if granaries <= 0 and farms >= 1:
					ambition = _ambition_result(Job.Type.BUILD_GRANARY, 4, "era %d: food storage needed" % era)

	elif drive in ["preserve", "teach"] and markers <= 0:
		ambition = _ambition_result(Job.Type.BUILD_MARKER_STONE, 6, "memory anchor missing for preservation-focused population")
	elif drive == "survive":
		ambition = _ambition_result(Job.Type.GROW_FOOD, 7, "survival drive requests stronger food loop")
	elif drive == "recover":
		# Deep recovery chain: phases gate ambition choices
		var recovery_ph: int = _recovery_phase(settlement_key)
		match recovery_ph:
			1:  # Phase 1: Emergency shelter (beds, hearths)
				if beds < maxi(1, int(ceil(float(local_pop) * 0.5))):
					ambition = _ambition_result(Job.Type.BUILD_BED, 8, "recovery phase 1: restore shelter capacity")
				elif hearths <= 0 and (warmth_press > 0.1 or cold_uncovered > 0):
					ambition = _ambition_result(Job.Type.BUILD_FIRE_PIT, 8, "recovery phase 1: restore hearth warmth")
				else:
					ambition = _ambition_result(Job.Type.BUILD_SHELTER, 7, "recovery phase 1: build emergency shelter")
			2:  # Phase 2: Food security (farms, granaries)
				if farms <= 0 and food_press <= 0.55:
					ambition = _ambition_result(Job.Type.BUILD_FARM_WHEAT, 7, "recovery phase 2: establish food production")
				elif granaries <= 0 and farms >= 1:
					ambition = _ambition_result(Job.Type.BUILD_GRANARY, 7, "recovery phase 2: secure food storage")
				elif storage_huts <= 0 and storage_press > 0.15:
					ambition = _ambition_result(Job.Type.BUILD_STORAGE_HUT, 7, "recovery phase 2: restore general storage")
				else:
					ambition = _ambition_result(Job.Type.HARVEST_CROPS, 6, "recovery phase 2: gather food reserves")
			3:  # Phase 3: Knowledge recovery (find dormant knowledge, re-establish teaching)
				if libraries <= 0 and local_pop >= 4:
					ambition = _ambition_result(Job.Type.BUILD_LIBRARY, 6, "recovery phase 3: rebuild knowledge infrastructure")
				elif workshops <= 0 and local_pop >= 3:
					ambition = _ambition_result(Job.Type.BUILD_WORKSHOP, 6, "recovery phase 3: restore crafting capacity")
				else:
					ambition = _ambition_result(Job.Type.TEACH_SKILL, 6, "recovery phase 3: re-establish teaching chain")
			4:  # Phase 4: Social recovery (rebuild trust, re-establish bonds)
				if markers <= 0:
					ambition = _ambition_result(Job.Type.BUILD_MARKER_STONE, 6, "recovery phase 4: rebuild territorial marker")
				elif shrines <= 0 and local_pop >= 5:
					ambition = _ambition_result(Job.Type.BUILD_SHRINE, 5, "recovery phase 4: rebuild shrine for morale")
				else:
					ambition = _ambition_result(Job.Type.BUILD_HEARTH, 5, "recovery phase 4: rebuild gathering space")
			5:  # Phase 5: Cultural recovery (rebuild markers, shrines, traditions)
				if markers <= 0:
					ambition = _ambition_result(Job.Type.BUILD_MARKER_STONE, 5, "recovery phase 5: restore cultural marker")
				elif shrines <= 0:
					ambition = _ambition_result(Job.Type.BUILD_SHRINE, 5, "recovery phase 5: restore shrine")
				elif libraries <= 0 and local_pop >= 6:
					ambition = _ambition_result(Job.Type.BUILD_LIBRARY, 5, "recovery phase 5: restore knowledge hall")
				else:
					ambition = _ambition_result(Job.Type.CARVE_KNOWLEDGE_STONE, 5, "recovery phase 5: carve cultural memory")
		# Check ambition chains for recovery settlements
		if ambition.is_empty():
			ambition = _ambition_chain_for_settlement(settlement_key)
	elif drive == "preserve":
		# Check unified preservation pressure for the settlement's actual knowledge at risk
		var preservation_data: Dictionary = _get_preservation_pressure_for_settlement(settlement_id, data)
		var urgent: Array = preservation_data.get("urgent", [])
		var recommended: Array = preservation_data.get("recommended", [])
		var has_literate: bool = data != null and KnowledgeSystem != null and KnowledgeSystem.has_method("has_knowledge") and KnowledgeSystem.call("has_knowledge", int(data.id), KnowledgeSystem.KnowledgeType.WRITING)
		
		if not urgent.is_empty():
			# Most urgent preservation action: carve knowledge stone for critical knowledge
			ambition = _ambition_result(Job.Type.CARVE_KNOWLEDGE_STONE, 8, "preservation drive: %d knowledge types at urgent risk" % urgent.size())
		elif not recommended.is_empty():
			# Recommended preservation: inscribe ledger or write books
			if has_literate and markers > 0:
				ambition = _ambition_result(Job.Type.PAPER_MAKING, 7, "preservation drive: transcribe %d at-risk knowledge types to paper" % recommended.size())
			else:
				ambition = _ambition_result(Job.Type.CARVE_LEDGER_STONE, 7, "preservation drive: record %d at-risk knowledge types on stone" % recommended.size())
		elif markers <= 0:
			ambition = _ambition_result(Job.Type.CARVE_KNOWLEDGE_STONE, 6, "preservation drive: no knowledge markers in settlement")
		else:
			ambition = _ambition_result(Job.Type.PAPER_MAKING, 6, "preservation drive: upgrade from stone to paper")
	elif drive == "innovate":
		ambition = _ambition_result(Job.Type.TOOL_MAKING, 6, "innovation drive requests production throughput")
	elif drive == "bond":
		# BUILD_HEARTH completes as FIRE_PIT; regional cap matches BUILD_FIRE_PIT (not a bypass).
		if ColonySimServices != null and not ColonySimServices.colony_contentment_period() \
				and ColonySimServices.can_seed_fire_pit(center_rk, data.tile_pos, hearths, hearths_needed):
			ambition = _ambition_result(Job.Type.BUILD_FIRE_PIT, 5, "bond drive — hearth gathering space (fire pit)")
	elif next_need.find("teach") >= 0:
		ambition = _ambition_result(Job.Type.TEACH_SKILL, 5, "development need requests teaching continuity")

	if ambition.is_empty():
		# Check ambition chains for any settlement (not just recovery)
		ambition = _ambition_chain_for_settlement(settlement_key)
	if ambition.is_empty():
		# No build needed — gather resources naturally based on local need
		var gather_job: int = _natural_gather_job(data, local_features, tick)
		if gather_job >= 0:
			ambition = _ambition_result(gather_job, 4, "natural gathering cycle")
	if not ambition.is_empty():
		var eg_bonus: int = _egregore_settlement_priority_bonus(settlement_id, int(ambition.get("job_type", -1)))
		if eg_bonus != 0:
			ambition["priority"] = clampi(int(ambition.get("priority", 5)) + eg_bonus, 1, 10)
			ambition["reason"] = "%s [egregore %+d]" % [str(ambition.get("reason", "")), eg_bonus]
		# FactionPolitics influence (FactionPolitics integration)
		var FactionPolitics: Node = Engine.get_main_loop().root.get_node_or_null("FactionPolitics") if Engine.get_main_loop() != null else null
		if FactionPolitics != null and FactionPolitics.has_method("get_dominant_faction") and settlement_id >= 0:
			var dom_faction: int = FactionPolitics.get_dominant_faction(settlement_id)
			if dom_faction >= 0:
				var faction_bonus: int = 0
				var jt: int = int(ambition.get("job_type", -1))
				match dom_faction:
					0:  # Royalists — favor markers, walls, shrines
						if jt in [Job.Type.BUILD_MARKER_STONE, Job.Type.BUILD_SHRINE, Job.Type.BUILD_WALL, Job.Type.CARVE_KNOWLEDGE_STONE]:
							faction_bonus = 2
					1:  # Merchants — favor markets, storage, roads
						if jt in [Job.Type.BUILD_MARKET, Job.Type.BUILD_STORAGE_HUT, Job.Type.TRADE_HAUL, Job.Type.BUILD_ROAD]:
							faction_bonus = 2
					2:  # Military — favor barracks, walls, watchtowers
						if jt in [Job.Type.BUILD_BARRACKS, Job.Type.BUILD_WALL, Job.Type.BUILD_WATCHTOWER, Job.Type.BUILD_DOOR]:
							faction_bonus = 2
					3:  # Clergy — favor shrines, libraries, carving
						if jt in [Job.Type.BUILD_SHRINE, Job.Type.BUILD_LIBRARY, Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE]:
							faction_bonus = 2
					4:  # Commoners — favor beds, hearths, farms, granaries
						if jt in [Job.Type.BUILD_BED, Job.Type.BUILD_HEARTH, Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_GRANARY, Job.Type.BUILD_FIRE_PIT]:
							faction_bonus = 2
				if faction_bonus != 0:
					ambition["priority"] = clampi(int(ambition.get("priority", 5)) + faction_bonus, 1, 10)
					ambition["reason"] = "%s [faction %+d]" % [str(ambition.get("reason", "")), faction_bonus]
	var learned_bonus: int = _learning_priority_bonus_for_job(int(ambition.get("job_type", -1)))
	if learned_bonus != 0:
		ambition["priority"] = clampi(int(ambition.get("priority", 5)) + learned_bonus, 1, 10)
	ambition["settlement_id"] = settlement_id
	ambition["settlement_key"] = settlement_key
	ambition["soul_id"] = str(profile.get("soul_id", ""))
	ambition["local_population"] = local_pop
	ambition["drive"] = drive
	ambition["next_need"] = next_need
	ambition["features"] = local_features

	return ambition

static func get_household_ambition_for_pawn(pawn: Variant, consume_cooldown: bool = true) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null or int(data.household_id) < 0:
		return {}
	
	var hid: int = int(data.household_id)
	var tick: int = _tick()
	
	# 1. Check if there's an active plan
	if _active_household_plans.has(hid):
		var plan: Dictionary = _active_household_plans[hid]
		var tasks: Array = plan.get("tasks", [])
		var index: int = plan.get("current_task_index", 0)
		
		if index < tasks.size():
			var job_type: int = tasks[index]
			# Check for plan-specific cooldown (don't spam jobs)
			var last_tick: int = int(_last_plan_tick_by_household.get(hid, -1000000))
			if tick - last_tick < MATRIX_PLAN_SPOKE_COOLDOWN_TICKS:
				return {}
			if consume_cooldown:
				_last_plan_tick_by_household[hid] = tick
			return _ambition_result(job_type, 8, "coordinated household goal: %s (task %d/%d)" % [plan.goal, index + 1, tasks.size()])
		else:
			# Plan completed
			_active_household_plans.erase(hid)

	# Read-only callers should never create/refresh plans.
	if not consume_cooldown:
		return {}
	
	# 2. Determine if we should start a new plan
	var last_plan_tick: int = int(_last_plan_tick_by_household.get(hid, -1000000))
	if tick - last_plan_tick < MATRIX_HOUSEHOLD_PLAN_COOLDOWN_TICKS:
		return {}
	
	# Deterministically pick a goal based on settlement and stability
	var goal_name: String = _determine_household_goal(hid, pawn)
	if goal_name == "":
		return {}
	
	var tasks: Array = HOUSEHOLD_GOALS.get(goal_name, [])
	if tasks.is_empty():
		return {}
	
	_active_household_plans[hid] = {
		"goal": goal_name,
		"tasks": tasks,
		"current_task_index": 0,
		"tick_started": tick
	}
	_last_plan_tick_by_household[hid] = tick
	
	return _ambition_result(tasks[0], 8, "starting new household goal: %s" % goal_name)

static func _determine_household_goal(hid: int, pawn: Variant) -> String:
	var data: HeelKawnianData = _pawn_data(pawn)
	var local_features: Dictionary = _scan_local_features(data.tile_pos, 12)
	var center_rk: int = -1
	if SettlementMemory != null:
		center_rk = SettlementMemory.get_center_region_for_region(
				WorldMemory._region_key(data.tile_pos.x, data.tile_pos.y))
	var warmth_press: float = ColonySimServices.get_warmth_pressure(center_rk) if ColonySimServices != null else 0.0
	var cooking_press: float = ColonySimServices.get_cooking_pressure(center_rk) if ColonySimServices != null else 0.0
	var housing_press: float = ColonySimServices.get_housing_pressure() if ColonySimServices != null else 0.0
	var storage_press: float = ColonySimServices.get_storage_pressure(center_rk) if ColonySimServices != null else 0.0
	
	# Social dynamics influence on household goals (SocialDynamics integration)
	var social_mod: int = 0
	var SocialDynamics: Node = Engine.get_main_loop().root.get_node_or_null("SocialDynamics") if Engine.get_main_loop() != null else null
	if SocialDynamics != null:
		var pawn_id: int = int(data.id)
		var friends: int = SocialDynamics.count_friends(pawn_id) if SocialDynamics.has_method("count_friends") else 0
		var rivals: int = SocialDynamics.count_rivals(pawn_id) if SocialDynamics.has_method("count_rivals") else 0
		# Friends increase social goal chances; rivals increase defensive goal chances
		if friends > rivals:
			social_mod = clampi(friends * 3, 0, 20)
		elif rivals > friends:
			social_mod = clampi(-rivals * 3, -20, 0)

	# Use a deterministic stream name and salt based on pawn id and position
	var stream_name: StringName = StringName("pawn:%d:household_goal" % [int(data.id)])
	var salt: int = _tick() + int(data.id) * 1009 + data.tile_pos.x * 131 + data.tile_pos.y * 17 + 99
	var rng_val: int = WorldRNG.stream_seed(stream_name, salt) % 100
	
	# Priority needs — pressure-driven, not blind hearth/bed counts
	# social_mod > 0 shifts thresholds higher (more likely), < 0 shifts lower (less likely)
	if int(local_features.get("hearth", 0)) <= 0 and (warmth_press > 0.12 or cooking_press > 0.1):
		return "Settle Hearth" if (rng_val + social_mod) < 60 else ""
	if housing_press > 0.35 and int(local_features.get("bed", 0)) < 2:
		return "Settle Hearth" if (rng_val + social_mod) < 40 else ""
	if int(local_features.get("wall", 0)) < 4:
		return "Fortify Home" if (rng_val - social_mod) < 50 else ""
	if storage_press > 0.25 and int(local_features.get("storage_hut", 0)) <= 0:
		return "Expand Storage" if (rng_val - social_mod) < 50 else ""
	if int(local_features.get("farm", 0)) <= 0:
		return "Sustain Family" if (rng_val + social_mod) < 40 else ""
		
	# Fallback to legacy/preservation goals
	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	var drive: String = str(profile.get("development_drive", ""))
	if drive == "preserve":
		return "Preserve Legacy"
		
	return ""


## Recovery phase tracker: returns the current recovery phase (1-5) for a settlement.
## Phase 1: Emergency shelter (beds, hearths)
## Phase 2: Food security (farms, granaries)
## Phase 3: Knowledge recovery (dormant knowledge, re-establish teaching)
## Phase 4: Social recovery (rebuild grudges, re-establish trust)
## Phase 5: Cultural recovery (rebuild markers, shrines, traditions)
static func _recovery_phase(settlement_id: int) -> int:
	var tick: int = _tick()
	var entry: Dictionary = _recovery_phase_by_settlement.get(settlement_id, {})
	var current_phase: int = int(entry.get("phase", 1))
	var last_tick: int = int(entry.get("tick", 0))

	# Metaphysics influence on recovery speed (VeilSystem + AshaDrujSystem integration)
	var recovery_tick_threshold: int = 2000
	var AshaDrujSystem: Node = Engine.get_main_loop().root.get_node_or_null("AshaDrujSystem") if Engine.get_main_loop() != null else null
	if AshaDrujSystem != null and AshaDrujSystem.has_method("get_balance"):
		var balance: Dictionary = AshaDrujSystem.get_balance()
		var asha: float = float(balance.get("asha", 50.0))
		var druj: float = float(balance.get("druj", 50.0))
		if asha > druj:
			# Asha dominance: recovery speeds up (min 1200 ticks)
			recovery_tick_threshold = maxi(1200, recovery_tick_threshold - int((asha - druj) * 8))
		elif druj > asha:
			# Druj dominance: recovery slows down (max 4000 ticks)
			recovery_tick_threshold = mini(4000, recovery_tick_threshold + int((druj - asha) * 8))

	# Advance phase every recovery_tick_threshold ticks if conditions are met
	if tick - last_tick < recovery_tick_threshold:
		return current_phase

	var features: Dictionary = _scan_recovery_features(settlement_id)
	var local_pop: int = _recovery_population(settlement_id)

	var advanced: bool = false
	match current_phase:
		1:  # Emergency shelter → advance if beds >= 2 and hearths >= 1
			if int(features.get("bed", 0)) >= 2 and int(features.get("hearth", 0)) >= 1:
				current_phase = 2
				advanced = true
		2:  # Food security → advance if farms >= 1 or granary >= 1
			if int(features.get("farm", 0)) >= 1 or int(features.get("granary", 0)) >= 1:
				current_phase = 3
				advanced = true
		3:  # Knowledge recovery → advance if library >= 1 or school >= 1
			if int(features.get("library", 0)) >= 1 or int(features.get("school", 0)) >= 1:
				current_phase = 4
				advanced = true
		4:  # Social recovery → advance if population >= 6 and marker >= 1
			if local_pop >= 6 and int(features.get("marker", 0)) >= 1:
				current_phase = 5
				advanced = true
		5:  # Cultural recovery — terminal phase, no advancement
			pass

	if advanced:
		_recovery_phase_by_settlement[settlement_id] = {"phase": current_phase, "tick": tick}
	elif not entry.is_empty():
		entry["tick"] = tick
		_recovery_phase_by_settlement[settlement_id] = entry
	else:
		_recovery_phase_by_settlement[settlement_id] = {"phase": current_phase, "tick": tick}

	return current_phase


## Scan features relevant to recovery phase assessment at a settlement center.
static func _scan_recovery_features(settlement_id: int) -> Dictionary:
	var tick: int = _tick()
	var ttl: int = _recovery_cache_ttl_ticks_for_speed()
	var cached: Dictionary = _recovery_feature_cache.get(settlement_id, {})
	if not cached.is_empty() and tick - int(cached.get("tick", -1000000)) <= ttl:
		var cached_features: Variant = cached.get("features", {})
		if cached_features is Dictionary:
			return (cached_features as Dictionary).duplicate(true)
	var center: Vector2i = SettlementPlanner._center_tile_of_region_key(settlement_id) if SettlementPlanner != null else Vector2i(0, 0)
	var features: Dictionary = _scan_local_features(center, 16)
	_recovery_feature_cache[settlement_id] = {
		"tick": tick,
		"features": features.duplicate(true),
	}
	return features


## Estimate population at a settlement for recovery gating.
static func _recovery_population(settlement_id: int) -> int:
	var tick: int = _tick()
	var ttl: int = _recovery_cache_ttl_ticks_for_speed()
	var cached: Dictionary = _recovery_population_cache.get(settlement_id, {})
	if not cached.is_empty() and tick - int(cached.get("tick", -1000000)) <= ttl:
		return int(cached.get("population", 0))
	if SettlementMemory == null:
		return 0
	for st_v in SettlementMemory.settlements:
		if st_v is Dictionary and int((st_v as Dictionary).get("center_region", -1)) == settlement_id:
			var pop: int = int((st_v as Dictionary).get("population", 0))
			_recovery_population_cache[settlement_id] = {
				"tick": tick,
				"population": pop,
			}
			return pop
	_recovery_population_cache[settlement_id] = {
		"tick": tick,
		"population": 0,
	}
	return 0


## Settlement ambition chains: returns a sequence of related ambitions for a settlement.
## Chains progress step-by-step; only one chain is active per settlement at a time.
## Returns the current step's ambition Dictionary, or {} if no chain is active/needed.
static func _ambition_chain_for_settlement(settlement_id: int) -> Dictionary:
	var tick: int = _tick()
	var active: Dictionary = _active_ambition_chains.get(settlement_id, {})

	# If there's an active chain, try to progress it
	if not active.is_empty():
		var chain_name: String = str(active.get("chain_name", ""))
		var steps: Array = active.get("steps", [])
		var current_step: int = int(active.get("current_step", 0))
		var step_started_tick: int = int(active.get("step_started_tick", int(active.get("tick", tick))))
		var stall_strikes: int = int(active.get("stall_strikes", 0))
		if steps.is_empty():
			_log_settlement_chain_event(
				settlement_id,
				"chain_cleared_invalid",
				{
					"chain_name": chain_name,
					"reason": "empty_steps",
				},
				tick
			)
			_active_ambition_chains.erase(settlement_id)
			return {}
		current_step = clampi(current_step, 0, maxi(steps.size() - 1, 0))

		# Check if the current step has been completed (by scanning features)
		var features: Dictionary = _scan_recovery_features(settlement_id)
		var step_completed: bool = _chain_step_completed(chain_name, current_step, features, settlement_id)
		if step_completed:
			var completed_step_name: String = str(steps[current_step]) if current_step < steps.size() else "unknown_step"
			current_step += 1
			var next_step_name: String = str(steps[current_step]) if current_step < steps.size() else "chain_complete"
			active["current_step"] = current_step
			active["tick"] = tick
			active["step_started_tick"] = tick
			active["stall_strikes"] = 0
			_active_ambition_chains[settlement_id] = active
			_log_settlement_chain_event(
				settlement_id,
				"step_complete",
				{
					"chain_name": chain_name,
					"completed_step": completed_step_name,
					"completed_step_index": current_step - 1,
					"next_step": next_step_name,
					"next_step_index": current_step,
					"steps_total": steps.size(),
				},
				tick
			)
		else:
			var stalled_ticks: int = tick - step_started_tick
			var stall_window: int = _chain_step_stall_ticks_for_speed()
			if stalled_ticks >= stall_window:
				var stalled_step_name: String = str(steps[current_step]) if current_step < steps.size() else "unknown_step"
				stall_strikes += 1
				active["stall_strikes"] = stall_strikes
				active["step_started_tick"] = tick
				active["tick"] = tick
				_log_settlement_chain_event(
					settlement_id,
					"step_retry",
					{
						"chain_name": chain_name,
						"step": stalled_step_name,
						"step_index": current_step,
						"stall_strikes": stall_strikes,
						"stall_window_ticks": stall_window,
						"stalled_ticks": stalled_ticks,
					},
					tick
				)
				if stall_strikes >= CHAIN_STEP_STALL_STRIKES_MAX:
					# Anti-stall recovery: advance to next step if this one has been
					# blocked for too long. This keeps the chain from locking forever.
					var skipped_step_name: String = stalled_step_name
					current_step += 1
					active["current_step"] = current_step
					active["stall_strikes"] = 0
					active["step_started_tick"] = tick
					var resumed_step_name: String = str(steps[current_step]) if current_step < steps.size() else "chain_complete"
					_log_settlement_chain_event(
						settlement_id,
						"step_skip_after_stall",
						{
							"chain_name": chain_name,
							"skipped_step": skipped_step_name,
							"skipped_step_index": current_step - 1,
							"resumed_step": resumed_step_name,
							"resumed_step_index": current_step,
							"stall_strikes_required": CHAIN_STEP_STALL_STRIKES_MAX,
						},
						tick
					)
				_active_ambition_chains[settlement_id] = active

		# If we've completed all steps, clear the chain
		if current_step >= steps.size():
			_log_settlement_chain_event(
				settlement_id,
				"chain_complete",
				{
					"chain_name": chain_name,
					"steps_total": steps.size(),
				},
				tick
			)
			_active_ambition_chains.erase(settlement_id)
			return {}

		# Return the current step's ambition
		if current_step < steps.size():
			var ambition: Dictionary = _ambition_from_chain_step(str(steps[current_step]), settlement_id, features)
			if ambition.is_empty():
				return {}
			var retry_strikes: int = int(active.get("stall_strikes", 0))
			if retry_strikes > 0:
				var boosted: int = clampi(int(ambition.get("priority", 5)) + mini(retry_strikes, 3), 1, 10)
				ambition["priority"] = boosted
				ambition["reason"] = "%s [stall_retry:%d]" % [str(ambition.get("reason", "")), retry_strikes]
			return ambition

	# No active chain — try to seed a new one based on settlement state
	var features: Dictionary = _scan_recovery_features(settlement_id)
	var local_pop: int = _recovery_population(settlement_id)
	var new_chain: Array = _select_new_chain(settlement_id, features, local_pop)

	if not new_chain.is_empty():
		var chain_name: String = _chain_name_for_steps(new_chain)
		_active_ambition_chains[settlement_id] = {
			"chain_name": chain_name,
			"steps": new_chain,
			"current_step": 0,
			"tick": tick,
			"step_started_tick": tick,
			"stall_strikes": 0,
		}
		_log_settlement_chain_event(
			settlement_id,
			"chain_start",
			{
				"chain_name": chain_name,
				"steps_total": new_chain.size(),
				"first_step": str(new_chain[0]) if not new_chain.is_empty() else "",
			},
			tick
		)
		return _ambition_from_chain_step(str(new_chain[0]), settlement_id, features)

	return {}


## Check if a chain step has been completed.
static func _chain_step_completed(chain_name: String, step_index: int, features: Dictionary, settlement_id: int) -> bool:
	var hearths: int = int(features.get("hearth", 0))
	var beds: int = int(features.get("bed", 0))
	var storage_huts: int = int(features.get("storage_hut", 0))
	var farms: int = int(features.get("farm", 0))
	var walls: int = int(features.get("wall", 0))
	var doors: int = int(features.get("door", 0))
	var watchtowers: int = int(features.get("watchtower", 0))
	var libraries: int = int(features.get("library", 0))
	var schools: int = int(features.get("school", 0))
	var markers: int = int(features.get("marker", 0))
	var granaries: int = int(features.get("granary", 0))
	var cellars: int = int(features.get("cellar", 0))
	match chain_name:
		"Found Settlement", "Rebuild from Ruin":
			match step_index:
				0:  # build_hearth
					return hearths >= 1
				1:  # build_beds_x3
					return hearths >= 1 and beds >= 3
				2:  # build_storage
					return hearths >= 1 and beds >= 2 and storage_huts >= 1
				3:  # build_farm
					return hearths >= 1 and (storage_huts >= 1 or granaries >= 1) and farms >= 1
		"Fortify":
			match step_index:
				0:  # build_walls
					return walls >= 4
				1:  # build_door
					return walls >= 2 and doors >= 1
				2:  # build_watchtower
					return walls >= 4 and doors >= 1 and watchtowers >= 1
		"Defense Network":
			match step_index:
				0:  # build_watchtower
					return watchtowers >= 1
				1:  # build_barracks
					return watchtowers >= 1 and int(features.get("barracks", 0)) >= 1
		"Knowledge Hub":
			match step_index:
				0:  # build_library
					return libraries >= 1
				1:  # build_school
					return libraries >= 1 and schools >= 1
				2:  # build_marker
					return libraries >= 1 and schools >= 1 and markers >= 1
		"Food Security":
			match step_index:
				0:  # build_farm
					return farms >= 1
				1:  # build_granary
					return farms >= 1 and granaries >= 1
				2:  # build_cellar
					return farms >= 1 and granaries >= 1 and cellars >= 1
		"Healing & Care":
			match step_index:
				0:  # build_apothecary
					return int(features.get("apothecary", 0)) >= 1
				1:  # build_shrine
					return int(features.get("shrine", 0)) >= 1
		"Trade Route":
			match step_index:
				0:  # build_market
					return int(features.get("market", 0)) >= 1
				1:  # build_road
					return int(features.get("road", 0)) >= 2
		"Cultural Renaissance":
			match step_index:
				0:  # build_marker
					return int(features.get("marker", 0)) >= 1
				1:  # build_shrine
					return int(features.get("shrine", 0)) >= 1
	return false


## Convert a chain step name to an ambition Dictionary.
static func _ambition_from_chain_step(step: String, settlement_id: int, features: Dictionary) -> Dictionary:
	match step:
		"build_hearth":
			return _ambition_result(Job.Type.BUILD_FIRE_PIT, 8, "ambition chain: Found Settlement — establish hearth")
		"build_beds_x3":
			return _ambition_result(Job.Type.BUILD_BED, 7, "ambition chain: Found Settlement — build beds (target 3)")
		"build_shelter":
			return _ambition_result(Job.Type.BUILD_SHELTER, 7, "ambition chain: Rebuild from Ruin — construct shelter")
		"build_storage":
			return _ambition_result(Job.Type.BUILD_STORAGE_HUT, 7, "ambition chain: Found Settlement — build storage")
		"build_farm":
			return _ambition_result(Job.Type.BUILD_FARM_WHEAT, 6, "ambition chain: Found Settlement — establish farm")
		"build_walls":
			return _ambition_result(Job.Type.BUILD_WALL, 7, "ambition chain: Fortify — build walls")
		"build_door":
			return _ambition_result(Job.Type.BUILD_DOOR, 6, "ambition chain: Fortify — build door")
		"build_watchtower":
			return _ambition_result(Job.Type.BUILD_WATCHTOWER, 6, "ambition chain: Fortify — build watchtower")
		"build_library":
			return _ambition_result(Job.Type.BUILD_LIBRARY, 6, "ambition chain: Knowledge Hub — build library")
		"build_school":
			return _ambition_result(Job.Type.BUILD_SCHOOL, 6, "ambition chain: Knowledge Hub — build school")
		"build_marker":
			return _ambition_result(Job.Type.BUILD_MARKER_STONE, 5, "ambition chain: Knowledge Hub — carve marker")
		"build_granary":
			return _ambition_result(Job.Type.BUILD_GRANARY, 6, "ambition chain: Food Security — build granary")
		"build_cellar":
			return _ambition_result(Job.Type.BUILD_CELLAR, 5, "ambition chain: Food Security — build cellar")
		"build_apothecary":
			return _ambition_result(Job.Type.BUILD_APOTHECARY, 6, "ambition chain: Healing & Care — build apothecary")
		"build_shrine":
			return _ambition_result(Job.Type.BUILD_SHRINE, 5, "ambition chain: Healing & Care — build shrine for morale")
		"build_market":
			return _ambition_result(Job.Type.BUILD_MARKET, 6, "ambition chain: Trade Route — establish market")
		"build_road":
			return _ambition_result(Job.Type.BUILD_ROAD, 5, "ambition chain: Trade Route — build roads")
	return {}


## Generate a human-readable name for a chain from its steps.
static func _chain_name_for_steps(steps: Array) -> String:
	if steps.is_empty():
		return ""
	var first: String = str(steps[0])
	if first.begins_with("build_hearth"):
		if steps.size() >= 4 and "build_shelter" in steps:
			return "Rebuild from Ruin"
		return "Found Settlement"
	if first.begins_with("build_walls"):
		return "Fortify"
	if first.begins_with("build_watchtower"):
		return "Defense Network"
	if first.begins_with("build_library"):
		return "Knowledge Hub"
	if first.begins_with("build_farm"):
		return "Food Security"
	if first.begins_with("build_granary"):
		return "Food Security"
	if first.begins_with("build_apothecary"):
		return "Healing & Care"
	if first.begins_with("build_market"):
		return "Trade Route"
	if first.begins_with("build_marker"):
		return "Cultural Renaissance"
	return "Custom Chain"


## Select a new ambition chain based on settlement state.
static func _select_new_chain(settlement_id: int, features: Dictionary, local_pop: int) -> Array:
	var hearths: int = int(features.get("hearth", 0))
	var beds: int = int(features.get("bed", 0))
	var walls: int = int(features.get("wall", 0))
	var farms: int = int(features.get("farm", 0))
	var libraries: int = int(features.get("library", 0))
	var workshops: int = int(features.get("workshop", 0))
	var apothecaries: int = int(features.get("apothecary", 0))
	var markets: int = int(features.get("market", 0))
	var watchtowers: int = int(features.get("watchtower", 0))
	var barracks: int = int(features.get("barracks", 0))
	var markers: int = int(features.get("marker", 0))
	var shrines: int = int(features.get("shrine", 0))
	var granaries: int = int(features.get("granary", 0))

	# No hearth yet → Found Settlement chain
	if hearths <= 0 and local_pop >= 1:
		return ["build_hearth", "build_beds_x3", "build_storage", "build_farm"]

	# Ruin recovery: settlement exists but has serious scar/rebuild pressure
	if hearths <= 0 and local_pop >= 1:
		return ["build_hearth", "build_beds_x3", "build_shelter", "build_storage"]

	# Hearth exists but no walls → Fortify chain
	if walls < 2 and local_pop >= 4:
		return ["build_walls", "build_door", "build_watchtower"]

	# Farms exist but no granary → Food Security chain
	if farms >= 1 and granaries <= 0:
		return ["build_granary", "build_cellar"]

	# Medical need → Healing & Care chain
	if apothecaries <= 0 and local_pop >= 4:
		return ["build_apothecary", "build_shrine"]

	# Walls >= 4 but no watchtower/barracks → Defense Network chain
	if walls >= 4 and watchtowers <= 0 and local_pop >= 5:
		return ["build_watchtower", "build_barracks"]

	# Advanced settlement with no library → Knowledge Hub chain
	if local_pop >= 8 and libraries <= 0:
		return ["build_library", "build_school", "build_marker"]

	# Workshop exists but no market → Trade Route chain
	if workshops >= 1 and markets <= 0 and local_pop >= 6:
		return ["build_market", "build_road"]

	# Markers and shrines for cultural settlements
	if libraries >= 1 and shrines <= 0 and local_pop >= 6:
		return ["build_shrine", "build_marker"]

	# Mature settlement → Cultural Renaissance chain
	if local_pop >= 10 and markers <= 0:
		return ["build_marker", "build_shrine"]

	return []


static func _chain_step_stall_ticks_for_speed() -> int:
	var gm: Node = _root_node("GameManager")
	if gm == null:
		return 2600
	var gs: float = float(gm.get("game_speed"))
	if gs >= 100.0:
		return 6200
	if gs >= 50.0:
		return 5200
	if gs >= 26.0:
		return 4200
	if gs >= 12.0:
		return 3400
	return 2600


static func _recovery_cache_ttl_ticks_for_speed() -> int:
	var gm: Node = _root_node("GameManager")
	if gm == null:
		return 10
	var gs: float = float(gm.get("game_speed"))
	if gs >= 100.0:
		return 80
	if gs >= 50.0:
		return 50
	if gs >= 26.0:
		return 30
	if gs >= 12.0:
		return 18
	if gs >= 6.0:
		return 12
	return 10


## Learning target selection: determines what knowledge/skill a pawn should prioritize learning next.
## Returns: {target_knowledge_type: int, target_skill: int, reason: String, priority: float}
static func get_learning_target_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}

	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	if profile.is_empty():
		return {}

	var pawn_id: int = int(data.id)
	var settlement_id: int = int(profile.get("settlement_id", -1))
	var known: Array[int] = _known_knowledge_for_pawn(pawn_id)
	var drive: String = str(profile.get("development_drive", "serve_settlement"))
	var axes: Dictionary = profile.get("axes", {})
	var skills: Dictionary = profile.get("skills", {})
	var skill_levels: Dictionary = skills.get("levels", {})

	var target_knowledge_type: int = -1
	var target_skill: int = -1
	var reason: String = ""
	var priority: float = 0.0

	# 1. Check for at-risk knowledge in settlement (few carriers)
	if KnowledgeSystem != null and settlement_id >= 0:
		var security: Dictionary = KnowledgeSystem.get_knowledge_security_for_settlement(settlement_id)
		var at_risk: Array = security.get("at_risk", [])
		for kt_any in at_risk:
			var kt: int = int(kt_any)
			if not (kt in known):
				var carrier_count: int = KnowledgeSystem.get_carrier_count(kt)
				if carrier_count <= 2:
					if target_knowledge_type < 0 or carrier_count < priority:
						target_knowledge_type = kt
						priority = float(carrier_count)
						reason = "knowledge at risk: %s (%d carriers)" % [_knowledge_name(kt), carrier_count]

	# 2. Check skill gaps relative to profession
	var profession: int = int(data.current_profession)
	var profession_skills: Dictionary = _skills_for_profession(profession)
	for skill_name in profession_skills.keys():
		var required_level: int = int(profession_skills[skill_name])
		var current_level: int = int(skill_levels.get(skill_name, 0))
		if current_level < required_level:
			var skill_enum: int = _skill_enum_for_name(skill_name)
			if target_skill < 0 or (required_level - current_level) > (required_level - int(skill_levels.get(_skill_name_for_enum(target_skill), 0))):
				target_skill = skill_enum
				if reason.is_empty():
					reason = "skill gap: %s (level %d/%d)" % [skill_name, current_level, required_level]

	# 3. Drive-based learning targets
	if target_knowledge_type < 0:
		match drive:
			"preserve":
				if not known.has(KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION
					reason = "preserve drive: learn memory preservation"
					priority = 3.0
				elif not known.has(KnowledgeSystem.KnowledgeType.WRITING):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.WRITING
					reason = "preserve drive: learn writing for records"
					priority = 2.5
			"innovate":
				if not known.has(KnowledgeSystem.KnowledgeType.CRAFTING):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.CRAFTING
					reason = "innovate drive: learn crafting for tool making"
					priority = 2.0
				elif not known.has(KnowledgeSystem.KnowledgeType.ENGINEERING):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.ENGINEERING
					reason = "innovate drive: learn engineering"
					priority = 1.5
			"learn":
				if int(axes.get("knowledge", 0)) < 30:
					if not known.has(KnowledgeSystem.KnowledgeType.TEACHING):
						target_knowledge_type = KnowledgeSystem.KnowledgeType.TEACHING
						reason = "learn drive: learn teaching to accelerate growth"
						priority = 2.0
			"bond":
				if not known.has(KnowledgeSystem.KnowledgeType.HOSPITALITY):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.HOSPITALITY
					reason = "bond drive: learn hospitality for social cohesion"
					priority = 1.5
			"recover":
				if not known.has(KnowledgeSystem.KnowledgeType.SHELTER_BUILDING):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.SHELTER_BUILDING
					reason = "recover drive: learn shelter building"
					priority = 2.5
				elif not known.has(KnowledgeSystem.KnowledgeType.FOOD_STORAGE):
					target_knowledge_type = KnowledgeSystem.KnowledgeType.FOOD_STORAGE
					reason = "recover drive: learn food storage"
					priority = 2.0

	# 4. Era-appropriate learning targets (TechnologyEras integration)
	if target_knowledge_type < 0:
		var TechnologyEras: Node = Engine.get_main_loop().root.get_node_or_null("TechnologyEras") if Engine.get_main_loop() != null else null
		if TechnologyEras != null and TechnologyEras.has_method("get_settlement_era"):
			var era: int = TechnologyEras.get_settlement_era(settlement_id)
			var era_name: String = TechnologyEras.get_era_name(settlement_id) if TechnologyEras.has_method("get_era_name") else ""
			if era >= 0:
				# Era-appropriate knowledge targets
				match era:
					0:  # Stone Age
						if not known.has(KnowledgeSystem.KnowledgeType.FIRE):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.FIRE
							reason = "era %s: learn fire making" % era_name
							priority = 2.8
						elif not known.has(KnowledgeSystem.KnowledgeType.SHELTER_BUILDING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.SHELTER_BUILDING
							reason = "era %s: learn shelter building" % era_name
							priority = 2.7
						elif not known.has(KnowledgeSystem.KnowledgeType.CRAFTING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.CRAFTING
							reason = "era %s: learn basic crafting" % era_name
							priority = 2.5
					1:  # Copper Age
						if not known.has(KnowledgeSystem.KnowledgeType.METALLURGY) and known.has(KnowledgeSystem.KnowledgeType.CRAFTING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.METALLURGY
							reason = "era %s: learn metallurgy" % era_name
							priority = 2.8
						elif not known.has(KnowledgeSystem.KnowledgeType.FOOD_STORAGE):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.FOOD_STORAGE
							reason = "era %s: learn food storage" % era_name
							priority = 2.5
					2:  # Bronze Age
						if not known.has(KnowledgeSystem.KnowledgeType.WEAPON_CRAFTING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.WEAPON_CRAFTING
							reason = "era %s: learn weapon crafting" % era_name
							priority = 2.8
						elif not known.has(KnowledgeSystem.KnowledgeType.HOSPITALITY):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.HOSPITALITY
							reason = "era %s: learn hospitality" % era_name
							priority = 2.5
					3:  # Iron Age
						if not known.has(KnowledgeSystem.KnowledgeType.WRITING) and known.has(KnowledgeSystem.KnowledgeType.CRAFTING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.WRITING
							reason = "era %s: learn writing" % era_name
							priority = 2.8
						elif not known.has(KnowledgeSystem.KnowledgeType.LEADERSHIP):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.LEADERSHIP
							reason = "era %s: learn leadership" % era_name
							priority = 2.5
					4:  # Classical Age
						if not known.has(KnowledgeSystem.KnowledgeType.MEDICINE):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.MEDICINE
							reason = "era %s: learn medicine" % era_name
							priority = 2.8
						elif not known.has(KnowledgeSystem.KnowledgeType.ENGINEERING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.ENGINEERING
							reason = "era %s: learn engineering" % era_name
							priority = 2.5
					5:  # Medieval Age
						if not known.has(KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION
							reason = "era %s: learn memory preservation" % era_name
							priority = 2.8
					6:  # Renaissance
						if not known.has(KnowledgeSystem.KnowledgeType.TEACHING):
							target_knowledge_type = KnowledgeSystem.KnowledgeType.TEACHING
							reason = "era %s: learn teaching" % era_name
							priority = 2.8

	# 5. Research-driven learning targets (ResearchSystem integration)
	if target_knowledge_type < 0:
		var ResearchSystem: Node = Engine.get_main_loop().root.get_node_or_null("ResearchSystem") if Engine.get_main_loop() != null else null
		# Research projects are keyed by the settlement's CENTER REGION key,
		# not the settlement id. The old call passed settlement_id with one
		# argument (crashed every idle tick: "Expected 2 argument(s)"), and
		# would have looked up the wrong key even with two.
		if ResearchSystem != null and ResearchSystem.has_method("get_all_active_projects") and settlement_id >= 0:
			var sm: Node = Engine.get_main_loop().root.get_node_or_null("SettlementMemory") if Engine.get_main_loop() != null else null
			var research_center: int = -1
			if sm != null and sm.get("settlements") is Array:
				for st_v in (sm.get("settlements") as Array):
					if st_v is Dictionary and int(st_v.get("id", -1)) == settlement_id:
						research_center = int(st_v.get("center_region", -1))
						break
			if research_center >= 0:
				var active_list: Array = ResearchSystem.get_all_active_projects(research_center)
				if not active_list.is_empty():
					var active: Variant = active_list[0]
					var proj_name: String = "?"
					if active is Dictionary:
						proj_name = str(active.get("name", "?"))
					elif "name" in active:
						proj_name = str(active.name)
					# Research is active — bias toward general knowledge development
					# Pawn should learn teaching to support research, or pick any knowledge gap
					if not known.has(KnowledgeSystem.KnowledgeType.TEACHING):
						target_knowledge_type = KnowledgeSystem.KnowledgeType.TEACHING
						reason = "active research: learn teaching to accelerate project %s" % proj_name
						priority = 3.5
					elif not known.has(KnowledgeSystem.KnowledgeType.WRITING):
						target_knowledge_type = KnowledgeSystem.KnowledgeType.WRITING
						reason = "active research: learn writing to document findings"
						priority = 3.0

	# 6. Default: pick a skill the pawn is weakest at
	if target_skill < 0 and target_knowledge_type < 0:
		var weakest_skill: String = ""
		var weakest_level: int = 999
		for s_name in skill_levels.keys():
			var s_level: int = int(skill_levels[s_name])
			if s_level < weakest_level:
				weakest_level = s_level
				weakest_skill = s_name
		if not weakest_skill.is_empty():
			target_skill = _skill_enum_for_name(weakest_skill)
			reason = "weakest skill: %s (level %d)" % [weakest_skill, weakest_level]
			priority = 1.0

	if target_knowledge_type < 0 and target_skill < 0:
		return {}

	return {
		"target_knowledge_type": target_knowledge_type,
		"target_skill": target_skill,
		"reason": reason if not reason.is_empty() else "no specific learning target",
		"priority": priority,
	}


## Get skills required for a profession as {skill_name: required_level}.
static func _skills_for_profession(profession: int) -> Dictionary:
	match profession:
		HeelKawnianData.Profession.FARMER:
			return {"foraging": 5, "building": 2}
		HeelKawnianData.Profession.BUILDER:
			return {"building": 6, "mining": 3, "chopping": 3}
		HeelKawnianData.Profession.GATHERER:
			return {"foraging": 5, "mining": 2, "chopping": 3}
		HeelKawnianData.Profession.WARRIOR:
			return {"hunting": 6, "building": 2}
		HeelKawnianData.Profession.SCHOLAR:
			return {"building": 3, "foraging": 2}
		HeelKawnianData.Profession.TRADER:
			return {"foraging": 3, "building": 2}
		HeelKawnianData.Profession.SMITH:
			return {"mining": 5, "building": 4}
		HeelKawnianData.Profession.HEALER:
			return {"foraging": 4, "building": 2}
	return {}


## Convert skill name string to Skill enum value.
static func _skill_enum_for_name(name: String) -> int:
	match name.to_lower():
		"foraging":
			return HeelKawnianData.Skill.FORAGING
		"mining":
			return HeelKawnianData.Skill.MINING
		"chopping":
			return HeelKawnianData.Skill.CHOPPING
		"building":
			return HeelKawnianData.Skill.BUILDING
		"hunting":
			return HeelKawnianData.Skill.HUNTING
	return -1


## Convert Skill enum value to name string.
static func _skill_name_for_enum(skill: int) -> String:
	match skill:
		HeelKawnianData.Skill.FORAGING:
			return "foraging"
		HeelKawnianData.Skill.MINING:
			return "mining"
		HeelKawnianData.Skill.CHOPPING:
			return "chopping"
		HeelKawnianData.Skill.BUILDING:
			return "building"
		HeelKawnianData.Skill.HUNTING:
			return "hunting"
	return "unknown"


## Preservation choices: when a pawn knows knowledge that is at risk (≤2 carriers),
## determine whether they should inscribe, teach, or write it.
## Returns: {action: String, knowledge_type: int, target_tile: Vector2i, target_pawn_id: int, reason: String}
static func get_preservation_choice_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}

	var pawn_id: int = int(data.id)
	var settlement_id: int = int(data.settlement_id)

	if KnowledgeSystem == null:
		return {}

	var my_knowledge: Array[int] = _known_knowledge_for_pawn(pawn_id)
	if my_knowledge.is_empty():
		return {}

	var security: Dictionary = KnowledgeSystem.get_knowledge_security_for_settlement(settlement_id)
	var at_risk: Array = security.get("at_risk", [])

	# Find at-risk knowledge this pawn knows
	var critical_knowledge: Array[int] = []
	for kt_any in my_knowledge:
		var kt: int = int(kt_any)
		if kt in at_risk:
			var carrier_count: int = KnowledgeSystem.get_carrier_count(kt)
			if carrier_count <= 2:
				critical_knowledge.append(kt)

	if critical_knowledge.is_empty():
		return {}

	# Pick the most critical (fewest carriers)
	var best_kt: int = critical_knowledge[0]
	var best_count: int = KnowledgeSystem.get_carrier_count(best_kt)
	for kt in critical_knowledge:
		var count: int = KnowledgeSystem.get_carrier_count(kt)
		if count < best_count:
			best_kt = kt
			best_count = count

	# Option 1: Teach it to someone nearby
	var teach_target: int = _find_teach_target(pawn, best_kt)
	if teach_target >= 0:
		return {
			"action": "teach",
			"knowledge_type": best_kt,
			"target_tile": Vector2i(-1, -1),
			"target_pawn_id": teach_target,
			"reason": "teach %s to pawn %d (only %d carriers)" % [_knowledge_name(best_kt), teach_target, best_count],
		}

	# Option 2: Inscribe on stone (if near suitable tile)
	var stone_tile: Vector2i = _find_stone_tile_near_pawn(data)
	if stone_tile.x >= 0:
		return {
			"action": "inscribe_stone",
			"knowledge_type": best_kt,
			"target_tile": stone_tile,
			"target_pawn_id": -1,
			"reason": "inscribe %s on stone at %s (only %d carriers)" % [_knowledge_name(best_kt), str(stone_tile), best_count],
		}

	# Option 3: Write in a book (if pawn has writing knowledge)
	if my_knowledge.has(KnowledgeSystem.KnowledgeType.WRITING):
		# Check LibrarySystem for organized library zone (higher preservation factor)
		var LibrarySystem: Node = Engine.get_main_loop().root.get_node_or_null("LibrarySystem") if Engine.get_main_loop() != null else null
		if LibrarySystem != null and LibrarySystem.has_method("has_any_library_at") and LibrarySystem.has_any_library_at(settlement_id) and LibrarySystem.has_method("add_book"):
			var stats: Dictionary = LibrarySystem.get_settlement_library_stats(settlement_id) if LibrarySystem.has_method("get_settlement_library_stats") else {}
			var active_library_id: String = ""
			var pres_factor: float = 0.5
			var lib_summaries: Array = stats.get("libraries", [])
			for ls in lib_summaries:
				if not ls.get("destroyed", false):
					active_library_id = str(ls.get("library_id", ""))
					pres_factor = float(ls.get("preservation", 0.5))
					break
			if active_library_id.is_empty():
				return {
					"action": "write_book",
					"knowledge_type": best_kt,
					"target_tile": data.tile_pos,
					"target_pawn_id": -1,
					"reason": "write %s in book (library exists but no active branch, only %d carriers)" % [_knowledge_name(best_kt), best_count],
				}
			LibrarySystem.add_book(active_library_id, best_kt, pawn_id, _tick())
			return {
				"action": "deposit_library",
				"knowledge_type": best_kt,
				"target_tile": Vector2i(-1, -1),
				"target_pawn_id": -1,
				"reason": "deposit %s in settlement library (preservation factor %.1f, only %d carriers)" % [_knowledge_name(best_kt), pres_factor, best_count],
			}
		var library_tile: Vector2i = _find_library_tile_near_pawn(data)
		if library_tile.x >= 0:
			return {
				"action": "write_book",
				"knowledge_type": best_kt,
				"target_tile": library_tile,
				"target_pawn_id": -1,
				"reason": "write %s in book at library %s (only %d carriers)" % [_knowledge_name(best_kt), str(library_tile), best_count],
			}
		return {
			"action": "write_book",
			"knowledge_type": best_kt,
			"target_tile": data.tile_pos,
			"target_pawn_id": -1,
			"reason": "write %s in book (only %d carriers, no library nearby)" % [_knowledge_name(best_kt), best_count],
		}

	return {}


## Find a nearby pawn who doesn't know a specific knowledge type.
static func _find_teach_target(pawn: Variant, knowledge_type: int) -> int:
	var candidates: Array = _nearby_pawn_candidates(pawn, 12, 20)
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return -1
	var pawn_id: int = int(data.id)
	# Pre-check TeachingSystem for active lessons involving this pawn (TeachingSystem integration)
	var lesson_student_ids: Array[int] = []
	var TeachingSystem: Node = Engine.get_main_loop().root.get_node_or_null("TeachingSystem") if Engine.get_main_loop() != null else null
	if TeachingSystem != null and TeachingSystem.has_method("get_active_lessons"):
		for lesson in TeachingSystem.get_active_lessons():
			if int(lesson.get("teacher_id", -1)) == pawn_id and not (int(lesson.get("student_id", -1)) in lesson_student_ids):
				lesson_student_ids.append(int(lesson.get("student_id", -1)))
	var best_id: int = -1
	var best_score: float = -1.0e9
	var pawn_hid: int = int(data.household_id)
	var pawn_sid: int = int(data.settlement_id)
	for c in candidates:
		var other_id: int = int(c.get("id", -1))
		if other_id < 0:
			continue
		var other_known: Array[int] = _known_knowledge_for_pawn(other_id)
		if not (knowledge_type in other_known):
			var score: float = 100.0 - float(int(c.get("d2", 9999)))
			if int(c.get("household_id", -1)) >= 0 and int(c.get("household_id", -1)) == pawn_hid:
				score += 30.0
			if int(c.get("settlement_id", -1)) >= 0 and int(c.get("settlement_id", -1)) == pawn_sid:
				score += 20.0
			if other_id in lesson_student_ids:
				score += 40.0  # Already in formal lesson with this teacher
			if score > best_score:
				best_score = score
				best_id = other_id
	return best_id


## Find a suitable tile near the pawn for stone inscription (ore vein or mountain).
static func _find_stone_tile_near_pawn(data: HeelKawnianData) -> Vector2i:
	var main_node: Node = _root_node("Main")
	if main_node == null:
		return Vector2i(-1, -1)
	var world_v: Variant = main_node.get("_world")
	if world_v == null:
		return Vector2i(-1, -1)
	var world: World = world_v as World
	if world == null or world.data == null:
		return Vector2i(-1, -1)
	var world_data: WorldData = world.data
	var center: Vector2i = data.tile_pos
	var radius: int = 8

	for r in range(1, radius + 1):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if abs(dx) != r and abs(dy) != r:
					continue
				var tx: int = center.x + dx
				var ty: int = center.y + dy
				if not world_data.in_bounds(tx, ty):
					continue
				var feat: int = int(world_data.get_feature(tx, ty))
				if feat == TileFeature.Type.ORE_VEIN:
					return Vector2i(tx, ty)
				if world_data.has_method("is_mountain_edge") and world_data.call("is_mountain_edge", tx, ty):
					return Vector2i(tx, ty)
	return Vector2i(-1, -1)


## Find a library tile near the pawn.
static func _find_library_tile_near_pawn(data: HeelKawnianData) -> Vector2i:
	var main_node: Node = _root_node("Main")
	if main_node == null:
		return Vector2i(-1, -1)
	var world_v: Variant = main_node.get("_world")
	if world_v == null:
		return Vector2i(-1, -1)
	var world: World = world_v as World
	if world == null or world.data == null:
		return Vector2i(-1, -1)
	var world_data: WorldData = world.data
	var center: Vector2i = data.tile_pos
	var radius: int = 12

	for y in range(center.y - radius, center.y + radius + 1):
		for x in range(center.x - radius, center.x + radius + 1):
			if not world_data.in_bounds(x, y):
				continue
			var feat: int = int(world_data.get_feature(x, y))
			if feat == TileFeature.Type.LIBRARY:
				return Vector2i(x, y)
	return Vector2i(-1, -1)



static func _refresh_learning_weight_cache() -> void:
	var tick: int = _tick()
	if tick - _learning_weight_cache_tick < 60 and not _learning_weight_cache.is_empty():
		return
	_learning_weight_cache_tick = tick
	_learning_weight_cache.clear()
	var ai_manager: Node = _root_node("AIManager")
	if ai_manager == null or not ai_manager.has_method("get_learning"):
		return
	var learning: Node = ai_manager.call("get_learning")
	if learning == null or not learning.has_method("get_weight"):
		return
	_learning_weight_cache["food_production"] = float(learning.call("get_weight", "food_production"))
	_learning_weight_cache["resource_gathering"] = float(learning.call("get_weight", "resource_gathering"))
	_learning_weight_cache["military_training"] = float(learning.call("get_weight", "military_training"))
	_learning_weight_cache["defense_building"] = float(learning.call("get_weight", "defense_building"))
	_learning_weight_cache["construction"] = float(learning.call("get_weight", "construction"))
	_learning_weight_cache["trade_exchange"] = float(learning.call("get_weight", "trade_exchange"))
	_learning_weight_cache["social_bonding"] = float(learning.call("get_weight", "social_bonding"))
	_learning_weight_cache["knowledge_exchange"] = float(learning.call("get_weight", "knowledge_exchange"))


static func _learning_weight_for_job(job_type: int, pawn: Variant = null) -> float:
	_refresh_learning_weight_cache()
	var base_weight: float = 1.0
	match job_type:
		Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, \
		Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH, \
		Job.Type.DRY_MEAT, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS, \
		Job.Type.GROW_FOOD:
			base_weight = float(_learning_weight_cache.get("food_production", 1.0))
		Job.Type.CHOP, Job.Type.MINE, Job.Type.MINE_WALL, \
		Job.Type.GATHER_FLINT, Job.Type.GATHER_STICK:
			base_weight = float(_learning_weight_cache.get("resource_gathering", 1.0))
		Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_WATCHTOWER, \
		Job.Type.BUILD_BARRACKS, Job.Type.BUILD_FORD:
			base_weight = float(_learning_weight_cache.get("defense_building", 1.0))
		Job.Type.DEFEND, Job.Type.PROTECT, Job.Type.GUARD:
			base_weight = float(_learning_weight_cache.get("military_training", 1.0))
		_:
			if _is_structure_build_job(job_type):
				base_weight = float(_learning_weight_cache.get("construction", 1.0))
	
	# Apply identity-based modifiers if pawn is provided
	if pawn != null:
		var identity: HeelKawnianIdentity = get_identity_for_pawn(pawn)
		if identity != null and identity.traits.has("curiosity") and identity.traits.has("knowledge_drive"):
			var curiosity: float = float(identity.traits.get("curiosity", 0.3))
			var knowledge_drive: float = float(identity.traits.get("knowledge_drive", 0.3))
			var preservation_drive: float = float(identity.traits.get("preservation_drive", 0.2))
			var labor_pride: float = float(identity.traits.get("labor_pride", 0.3))
			
			# Knowledge-related jobs get boost from curiosity and knowledge_drive
			if job_type in [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.CARVE_KNOWLEDGE_STONE]:
				base_weight *= (1.0 + (curiosity + knowledge_drive) * 0.5)
			
			# Preservation-related jobs get boost from preservation_drive
			if job_type in [Job.Type.CARVE_GRAVE_MARKER, Job.Type.CARVE_LEDGER_STONE, Job.Type.BUILD_LIBRARY]:
				base_weight *= (1.0 + preservation_drive * 0.6)
			
			# Building jobs get boost from labor_pride
			if _is_structure_build_job(job_type):
				base_weight *= (1.0 + labor_pride * 0.4)
	
	return base_weight


static func _learning_priority_bonus_for_job(job_type: int, pawn: Variant = null) -> int:
	var learned_weight: float = _learning_weight_for_job(job_type, pawn)
	if learned_weight <= 0.0:
		return 0
	return clampi(int(round((learned_weight - 1.0) * 3.0)), -2, 3)


static func _learning_weight_for_key(key: String) -> float:
	_refresh_learning_weight_cache()
	return float(_learning_weight_cache.get(key, 1.0))


static func _is_structure_build_job(jtype: int) -> bool:
	match jtype:
		Job.Type.BUILD_BED, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, \
		Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_MARKER_STONE, \
		Job.Type.BUILD_SHRINE, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, \
		Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_FARM_CORN, Job.Type.BUILD_FARM_VEGETABLES, Job.Type.BUILD_HERB_GARDEN, \
		Job.Type.BUILD_WORKSHOP, Job.Type.BUILD_LOOM, Job.Type.BUILD_KILN, Job.Type.BUILD_SMELTER, \
		Job.Type.BUILD_BOATYARD, Job.Type.BUILD_DOCK, Job.Type.BUILD_FISHERMAN_HUT, \
		Job.Type.BUILD_APOTHECARY, \
		Job.Type.BUILD_LIBRARY, Job.Type.BUILD_SCHOOL, \
		Job.Type.BUILD_BARRACKS, Job.Type.BUILD_WATCHTOWER, \
		Job.Type.BUILD_MARKET, Job.Type.BUILD_TRADING_POST, \
		Job.Type.BUILD_ROAD, \
		Job.Type.BUILD_GRANARY, Job.Type.BUILD_CELLAR, \
		Job.Type.BUILD_FORD, Job.Type.BUILD_WATER_MILL:
			return true
		_:
			return false
	return false


## Settlement leader directs construction by posting build jobs directly.
## Called every 50 ticks for the ruler of each settlement.
## The leader scans settlement needs and posts up to 3 build jobs per cycle.
static func leader_direct_construction(settlement_id: int) -> int:
	if SettlementMemory == null:
		return 0
	var chief_id: int = SettlementMemory.get_construction_chief_pawn_id(settlement_id)
	if chief_id < 0:
		return 0
	# Authority validity: the chief must be a REAL LIVING pawn and a MEMBER of
	# this settlement. A dead chief, a stranger, or a ruler of elsewhere
	# confers no authority — without this the routine acts as a global mayor,
	# spraying jobs into settlements it has no standing in.
	var chief_valid: bool = false
	if PawnAccess != null and PawnAccess.has_method("find_pawn_by_id"):
		var chief = PawnAccess.find_pawn_by_id(chief_id)
		if chief != null and is_instance_valid(chief) and chief.data != null \
				and not bool(chief.data.is_dead) and int(chief.data.settlement_id) == settlement_id:
			chief_valid = true
	if not chief_valid:
		return 0
	var center: Vector2i = SettlementPlanner._center_tile_of_region_key(settlement_id)
	var local_pop: int = 0
	var settlement: Dictionary = {}
	for st_v in SettlementMemory.settlements:
		if st_v is Dictionary and int((st_v as Dictionary).get("center_region", -1)) == settlement_id:
			settlement = st_v as Dictionary
			local_pop = int(settlement.get("population", 0))
			break
	if settlement.is_empty():
		return 0
	# No formal settlement and no maturing community -> no recognized authority
	# to build for. Protos below the maturation line get Blueprints from need,
	# not decrees from a self-appointed chief.
	if not bool(settlement.get("is_formal_settlement", false)):
		if local_pop < 3 or str(settlement.get("lifecycle", "")) not in ["maturing", "camp", "formal"]:
			return 0
	# Scan local features at settlement center (not wherever the chief is standing).
	var features: Dictionary = _scan_local_features(center, 12)
	if local_pop < 1:
		local_pop = int(features.get("population", 0))
	if local_pop < 1:
		return 0
	var beds: int = int(features.get("bed", 0))
	var hearths: int = int(features.get("hearth", 0))
	var storage_huts: int = int(features.get("storage_hut", 0))
	var walls: int = int(features.get("wall", 0))
	var doors: int = int(features.get("door", 0))
	var farms: int = int(features.get("farm", 0))
	var workshops: int = int(features.get("workshop", 0))
	var granaries: int = int(features.get("granary", 0))
	var apothecaries: int = int(features.get("apothecary", 0))
	var markets: int = int(features.get("market", 0))
	var libraries: int = int(features.get("library", 0))
	var barracks: int = int(features.get("barracks", 0))
	var cellars: int = int(features.get("cellar", 0))
	var center_rk: int = SettlementMemory.get_center_region_for_region(
			WorldMemory._region_key(center.x, center.y))
	var warmth_press: float = ColonySimServices.get_warmth_pressure(center_rk) if ColonySimServices != null else 0.0
	var cooking_press: float = ColonySimServices.get_cooking_pressure(center_rk) if ColonySimServices != null else 0.0
	var storage_press: float = ColonySimServices.get_storage_pressure(center_rk) if ColonySimServices != null else 0.0
	var food_press: float = ColonySimServices.get_food_pressure() if ColonySimServices != null else 0.0
	var housing_press: float = ColonySimServices.get_housing_pressure() if ColonySimServices != null else 0.0
	var cold_uncovered: int = ColonySimServices.count_cold_uncovered_pawns(center_rk) if ColonySimServices != null else 0
	# Shared hearth-need truth: the regional capped target (never more than
	# 1 per ~4 residents), identical to the seeder/planner's. The old local
	# formula (hearths + ceil(cold/4)) ratcheted upward every pass while cold
	# never resolved — the hearth-spam engine behind 76 pits for 0 beds.
	var hearths_needed: int = 0
	if ColonySimServices != null and center_rk >= 0 and ColonySimServices.has_method("regional_hearths_needed"):
		hearths_needed = ColonySimServices.regional_hearths_needed(center_rk)
	elif hearths <= 0 and local_pop > 0:
		hearths_needed = 1
	elif cold_uncovered > 0:
		hearths_needed = hearths + int(ceil(float(cold_uncovered) / 4.0))
	if warmth_press >= 0.12 and ColonySimServices == null:
		hearths_needed = maxi(
				hearths_needed,
				maxi(1, int(ceil(float(local_pop) / 4.0))))
	var warmth_satisfied: bool = hearths > 0 and cold_uncovered <= 0 and warmth_press < 0.12
	var survival_met: bool = food_press <= 0.60 and housing_press <= 0.70 and warmth_press <= 0.40
	var need_beds: int = 0
	if housing_press > 0.35:
		need_beds = maxi(2, int(ceil(float(local_pop) * maxf(housing_press, 0.5))))
	var storage_target: int = 0
	if storage_press > 0.25:
		storage_target = maxi(1, int(ceil(float(local_pop) * storage_press * 0.4)))
	elif storage_huts <= 0 and local_pop >= 2:
		storage_target = 1
	var farm_cap: int = ColonySimServices.estimate_farm_cap(local_pop, food_press, farms) if ColonySimServices != null else maxi(1, int(ceil(float(local_pop) / 5.0)))
	if ColonySimServices != null:
		ColonySimServices.begin_settlement_construction_pass()
	var posted: int = 0
	var pending_near_cache: Dictionary = {}
	var build_priorities: Dictionary = {}
	if ColonySimServices != null:
		build_priorities = ColonySimServices.compute_settlement_build_priorities(
				center_rk, local_pop, features, false)
	if ColonyBayesTree != null and ColonyBayesTree.has_method("get_build_priority_bonus"):
		storage_target = maxi(0, storage_target + int(ColonyBayesTree.get_build_priority_bonus(Job.Type.BUILD_STORAGE_HUT, center_rk, features, local_pop, build_priorities)))
	var max_posts: int = int(build_priorities.get("job_cap", 3))
	if ColonySimServices != null and ColonySimServices.should_block_ambition_tier_build():
		max_posts = mini(max_posts, 2)
	# Priority order: beds > fire pit > storage > walls > farms > granary > workshop > apothecary > market > library > barracks > cellar
	var build_queue: Array[Dictionary] = []
	if beds < need_beds:
		build_queue.append({"type": Job.Type.BUILD_BED, "priority": 8, "work": 10, "reason": "housing_pressure"})
	if not warmth_satisfied and hearths < hearths_needed:
		build_queue.append({"type": Job.Type.BUILD_FIRE_PIT, "priority": 9, "work": 12, "reason": "warmth_coverage"})
	if cooking_press > 0.22 and hearths > 0:
		if StockpileManager != null and StockpileManager.total_count_of(Item.Type.MEAT) > 0:
			build_queue.append({"type": Job.Type.COOK_MEAT, "priority": 7, "work": 8, "reason": "cooking_pressure"})
		elif StockpileManager != null and StockpileManager.total_count_of(Item.Type.BERRY) >= 2:
			build_queue.append({"type": Job.Type.COOK_BERRIES, "priority": 6, "work": 5, "reason": "cooking_pressure"})
	if storage_huts < storage_target:
		build_queue.append({"type": Job.Type.BUILD_STORAGE_HUT, "priority": 6, "work": 20, "reason": "storage_pressure"})
	var defense_press: float = float(build_priorities.get("defense_press", 0.0))
	var workshop_press: float = float(build_priorities.get("workshop_press", 0.0))
	var granary_press: float = float(build_priorities.get("granary_press", 0.0))
	var apothecary_press: float = float(build_priorities.get("apothecary_press", 0.0))
	var library_press: float = float(build_priorities.get("library_press", 0.0))
	var market_press: float = float(build_priorities.get("market_press", 0.0))
	var barracks_press: float = float(build_priorities.get("barracks_press", 0.0))
	var cellar_press: float = float(build_priorities.get("cellar_press", 0.0))
	var target_walls: int = 6 + local_pop
	var pending_walls_leader: int = 0
	if JobManager != null and JobManager.has_method("count_pending_jobs_near"):
		pending_walls_leader = JobManager.count_pending_jobs_near(center, Job.Type.BUILD_WALL, 12)
	var culture_type: int = SettlementPlanner.get_culture_type_for_settlement(settlement) if SettlementPlanner != null else 0
	if culture_type == SettlementPlanner.CULTURE_DEFENSIVE:
		target_walls = 10 + local_pop * 2
	# Purpose-driven walls only: defense pressure, defensive culture, or a real
	# threat boost. Survival-alone no longer sprays perimeter jobs here — the
	# construction seeder owns the survival wall ring, and the leader only adds
	# segments when a boundary actually needs defending. Diminishing: stop at
	# target instead of re-posting every cycle.
	var wall_post_pri: int = 5 + int(defense_press * 3)
	var wall_purpose: bool = defense_press > 0.3 or culture_type == SettlementPlanner.CULTURE_DEFENSIVE
	if wall_purpose and walls + pending_walls_leader < target_walls and local_pop >= 3:
		build_queue.append({"type": Job.Type.BUILD_WALL, "priority": wall_post_pri, "work": 25, "reason": "perimeter_defense"})
	if wall_purpose and doors <= 0 and walls >= 2:
		build_queue.append({"type": Job.Type.BUILD_DOOR, "priority": 5, "work": 15, "reason": "perimeter"})
	if food_press > 0.35 and farms < farm_cap and local_pop >= 3:
		build_queue.append({"type": Job.Type.BUILD_FARM_WHEAT, "priority": 5, "work": 40, "reason": "food_pressure"})
	if survival_met and granary_press > 0.2 and farms >= 1:
		build_queue.append({"type": Job.Type.BUILD_GRANARY, "priority": 5, "work": 35, "reason": "food_storage"})
	if survival_met and workshop_press > 0.2:
		build_queue.append({"type": Job.Type.BUILD_WORKSHOP, "priority": 5, "work": 40, "reason": "crafting"})
	if survival_met and apothecary_press > 0.15:
		build_queue.append({"type": Job.Type.BUILD_APOTHECARY, "priority": 4, "work": 40, "reason": "healing"})
	if survival_met and market_press > 0.15:
		build_queue.append({"type": Job.Type.BUILD_MARKET, "priority": 4, "work": 40, "reason": "trade"})
	if survival_met and library_press > 0.15:
		build_queue.append({"type": Job.Type.BUILD_LIBRARY, "priority": 4, "work": 45, "reason": "knowledge"})
	if survival_met and barracks_press > 0.2:
		build_queue.append({"type": Job.Type.BUILD_BARRACKS, "priority": 4, "work": 45, "reason": "defense"})
	if survival_met and cellar_press > 0.15:
		build_queue.append({"type": Job.Type.BUILD_CELLAR, "priority": 4, "work": 35, "reason": "storage"})
	for entry in build_queue:
		if posted >= max_posts:
			break
		var job_manager: Node = _root_node("JobManager")
		if job_manager == null:
			break
		var job_type: int = int(entry.get("type", -1))
		var priority: int = int(entry.get("priority", 5))
		var work: int = int(entry.get("work", 20))
		priority = clampi(priority + _egregore_settlement_priority_bonus(settlement_id, job_type), 1, 10)
		if ColonySimServices != null and ColonySimServices.is_hearth_build_job(job_type):
			if not ColonySimServices.can_seed_fire_pit(center_rk, center, hearths, hearths_needed):
				continue
			job_type = ColonySimServices.resolve_hearth_post_job_type(job_type)
		if ColonyBayesTree != null and ColonyBayesTree.has_method("get_build_priority_bonus"):
			priority = clampi(priority + int(ColonyBayesTree.get_build_priority_bonus(job_type, center_rk, features, local_pop, build_priorities)), 1, 10)
		if ColonySimServices != null and ColonySimServices.should_block_ambition_tier_build():
			if job_type not in [Job.Type.BUILD_BED, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, \
					Job.Type.BUILD_FARM_WHEAT, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH]:
				continue
		if ColonySimServices != null and not ColonySimServices.try_consume_settlement_build_slot(center_rk, max_posts):
			break
		elif job_type in [Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH]:
			if JobManager != null and JobManager.count_open_by_type(job_type) > 0:
				continue
		elif JobManager != null and JobManager.has_method("count_pending_jobs_near"):
			var pending_key: String = "%d:%d:%d:%d" % [center.x, center.y, job_type, 10]
			var pending_local: int = int(pending_near_cache.get(pending_key, -1))
			if pending_local < 0:
				pending_local = JobManager.count_pending_jobs_near(center, job_type, 10)
				pending_near_cache[pending_key] = pending_local
			if pending_local > 0:
				continue
		else:
			var pending: int = int(job_manager.call("count_pending_by_type", job_type)) if job_manager.has_method("count_pending_by_type") else 0
			if pending > 0:
				continue
		var main_node: Node = _root_node("Main")
		if main_node == null:
			continue
		var t: Vector2i = Vector2i(-1, -1)
		if job_type in [Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH]:
			if main_node.has_method("_find_hearth_tile_near"):
				t = main_node.call("_find_hearth_tile_near", center, 8)
		elif main_node.has_method("_find_build_tile_near"):
			t = main_node.call("_find_build_tile_near", center, 6)
		if t.x < 0:
			continue
		if job_manager.has_method("has_job_at") and bool(job_manager.call("has_job_at", t)):
			continue
		var j: Job = job_manager.call("post", job_type, t, priority, work) as Job if job_manager.has_method("post") else null
		if j != null:
			if job_manager.has_method("stamp_seeder_metadata"):
				job_manager.call(
						"stamp_seeder_metadata",
						j,
						str(entry.get("reason", "leader_direct")),
						"settlement",
						chief_id)
			else:
				j.issuer_pawn_id = chief_id
				j.issuer_role = "leader"
			posted += 1
	return posted


static func get_affiliation_action_for_pawn(pawn: Variant) -> Dictionary:
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return {}
	var tick: int = _tick()
	var pawn_id: int = int(data.id)
	var last_tick: int = int(_last_affiliation_tick_by_pawn.get(pawn_id, -1000000))
	if tick - last_tick < MATRIX_AFFILIATION_COOLDOWN_TICKS:
		return {}
	var profile: Dictionary = get_development_profile_for_pawn(pawn)
	if profile.is_empty():
		return {}
	var hs: Dictionary = profile.get("human_scale", {})
	var next_level: String = str(hs.get("next_level", "world"))
	var candidates: Array = _nearby_pawn_candidates(pawn, 40, 24)
	if candidates.is_empty():
		return {}
	var learned_bonding: float = _learning_weight_for_key("social_bonding")
	var learned_trade: float = _learning_weight_for_key("trade_exchange")

	if next_level == "family":
		if int(data.household_id) >= 0:
			return {}
		var kin: Node = _root_node("KinshipSystem")
		var family_ids: Dictionary = {}
		if kin != null:
			if kin.has_method("get_lineage_parents"):
				for rel_id in kin.call("get_lineage_parents", pawn_id):
					family_ids[int(rel_id)] = true
			if kin.has_method("get_lineage_children"):
				for rel_id in kin.call("get_lineage_children", pawn_id):
					family_ids[int(rel_id)] = true
			if kin.has_method("get_lineage_siblings"):
				for rel_id in kin.call("get_lineage_siblings", pawn_id):
					family_ids[int(rel_id)] = true
		var ordered_candidates: Array = []
		for c in candidates:
			if family_ids.has(int(c.get("id", -1))):
				ordered_candidates.append(c)
		for c in candidates:
			if not ordered_candidates.has(c):
				ordered_candidates.append(c)
		for c in ordered_candidates:
			var pid: int = int(c.get("id", -1))
			if pid < 0:
				continue
			var trust: float = float(c.get("trust", 50.0))
			var rapport: float = float(c.get("rapport", 0.0))
			var is_family: bool = family_ids.has(pid)
			if is_family:
				if trust < 50.0 and rapport < 250.0:
					continue
			elif trust < 60.0 and rapport < 450.0:
				continue
			if learned_bonding > 1.0 and trust < 55.0:
				continue
			var other_hid: int = int(c.get("household_id", -1))
			var chosen_hid: int = other_hid
			if chosen_hid < 0:
				chosen_hid = _deterministic_household_id(pawn_id, pid)
			_last_affiliation_tick_by_pawn[pawn_id] = tick
			return {
				"action": "join_household",
				"household_id": chosen_hid,
				"target_id": pid,
				"rationale": "family-level need; trust=%.1f rapport=%.1f" % [trust, rapport],
			}
	elif next_level == "clan":
		var clan_id: int = _deterministic_clan_id(data.settlement_id, data.household_id, pawn_id)
		if learned_bonding > 1.0:
			clan_id = _deterministic_clan_id(data.settlement_id, data.household_id + int(round(learned_bonding)), pawn_id)
		_last_affiliation_tick_by_pawn[pawn_id] = tick
		return {
			"action": "join_clan",
			"clan_id": clan_id,
			"rationale": "clan-level need; household=%d settlement=%d" % [data.household_id, data.settlement_id],
		}
	elif next_level == "nation":
		var nation_id: int = _deterministic_nation_id(data.settlement_id, data.clan_id)
		if learned_trade > 1.0:
			nation_id = _deterministic_nation_id(data.settlement_id + int(round(learned_trade)), data.clan_id)
		_last_affiliation_tick_by_pawn[pawn_id] = tick
		return {
			"action": "join_nation",
			"nation_id": nation_id,
			"rationale": "nation-level need; clan=%d settlement=%d" % [data.clan_id, data.settlement_id],
		}
	return {}


## Natural gathering — when no build is needed, pawns gather what's most useful
static func _natural_gather_job(data: HeelKawnianData, local_features: Dictionary, tick: int) -> int:
	var _sm: Node = _root_node("StockpileManager")
	var stock_wood: int = 0
	var stock_stone: int = 0
	var stock_food: int = 0
	if _sm != null and _sm.has_method("total_count_of"):
		stock_wood = int(_sm.call("total_count_of", 3))  # Item.Type.WOOD
		stock_stone = int(_sm.call("total_count_of", 2))  # Item.Type.STONE
	if _sm != null and _sm.has_method("total_food"):
		stock_food = int(_sm.call("total_food"))
	var pawn_id: int = int(data.id)
	# Check what's most needed and gather that
	if stock_wood < 20:
		return Job.Type.CHOP
	if stock_stone < 12:
		return Job.Type.MINE
	if stock_food < 30:
		# Split between forage and hunt
		var r: int = posmod(tick + pawn_id, 5)
		return Job.Type.HUNT if r == 0 else Job.Type.FORAGE
	# Everything is abundant — pawn picks by personality (skill-based)
	var skill_forage: int = int(data.skill_levels.get(HeelKawnianData.Skill.FORAGING, 0)) if "skill_levels" in data else 1
	var skill_chop: int = int(data.skill_levels.get(HeelKawnianData.Skill.CHOPPING, 0)) if "skill_levels" in data else 1
	var skill_mine: int = int(data.skill_levels.get(HeelKawnianData.Skill.MINING, 0)) if "skill_levels" in data else 1
	var best: int = Job.Type.FORAGE
	var best_skill: int = skill_forage
	if skill_chop > best_skill:
		best = Job.Type.CHOP
		best_skill = skill_chop
	if skill_mine > best_skill:
		best = Job.Type.MINE
		best_skill = skill_mine
	return best

static func _ambition_result(job_type: int, priority: int, reason: String) -> Dictionary:
	return {
		"job_type": int(job_type),
		"priority": priority,
		"reason": reason,
	}


static func _egregore_settlement_priority_bonus(settlement_id: int, job_type: int) -> int:
	if settlement_id < 0 or EgregoreMemory == null:
		return 0
	var norms: Array = EgregoreMemory.get_settlement_active_norms(settlement_id) if EgregoreMemory.has_method("get_settlement_active_norms") else []
	if norms.is_empty():
		return 0
	var bonus: int = 0
	for n in norms:
		var ns: String = str(n)
		match ns:
			"mutual_aid":
				if job_type in [Job.Type.BUILD_BED, Job.Type.BUILD_HEARTH, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_GRANARY, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH]:
					bonus += 1
			"martial_code":
				if job_type in [Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_BARRACKS, Job.Type.BUILD_WATCHTOWER, Job.Type.DEFEND, Job.Type.PROTECT]:
					bonus += 2
			"scholar_path":
				if job_type in [Job.Type.BUILD_LIBRARY, Job.Type.BUILD_SCHOOL, Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.PAPER_MAKING]:
					bonus += 2
			"austerity_rite":
				if job_type in [Job.Type.BUILD_CELLAR, Job.Type.BUILD_GRANARY, Job.Type.BUILD_STORAGE_HUT, Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH]:
					bonus += 1
			"market_charter":
				if job_type in [Job.Type.BUILD_MARKET, Job.Type.BUILD_TRADING_POST, Job.Type.BUILD_ROAD, Job.Type.TRADE_HAUL]:
					bonus += 2
	return clampi(bonus, -2, 3)


static func _scan_local_features(center: Vector2i, radius: int) -> Dictionary:
	var out: Dictionary = {
		"bed": 0,
		"wall": 0,
		"door": 0,
		"hearth": 0,
		"storage_hut": 0,
		"marker": 0,
		# Phase 6: new building counts
		"farm": 0,
		"workshop": 0,
		"loom": 0,
		"kiln": 0,
		"smelter": 0,
		"boatyard": 0,
		"dock": 0,
		"fisherman_hut": 0,
		"apothecary": 0,
		"library": 0,
		"school": 0,
		"barracks": 0,
		"watchtower": 0,
		"market": 0,
		"trading_post": 0,
		"road": 0,
		"granary": 0,
		"cellar": 0,
		"shrine": 0,
	}
	var main_node: Node = _root_node("Main")
	if main_node == null:
		return out
	var world_v: Variant = main_node.get("_world")
	if world_v == null:
		return out
	var world: World = world_v as World
	if world == null or world.data == null:
		return out
	var data: WorldData = world.data
	for y in range(center.y - radius, center.y + radius + 1):
		for x in range(center.x - radius, center.x + radius + 1):
			if not data.in_bounds(x, y):
				continue
			var feat: int = int(data.get_feature(x, y))
			match feat:
				TileFeature.Type.BED:
					out["bed"] = int(out["bed"]) + 1
				TileFeature.Type.WALL:
					out["wall"] = int(out["wall"]) + 1
				TileFeature.Type.DOOR:
					out["door"] = int(out["door"]) + 1
				TileFeature.Type.FIRE_PIT:
					out["hearth"] = int(out["hearth"]) + 1
				TileFeature.Type.STORAGE_HUT:
					out["storage_hut"] = int(out["storage_hut"]) + 1
				TileFeature.Type.MARKER_STONE:
					out["marker"] = int(out["marker"]) + 1
				# Phase 6: agriculture
				TileFeature.Type.FARM_WHEAT, TileFeature.Type.FARM_CORN, TileFeature.Type.FARM_VEGETABLES, TileFeature.Type.HERB_GARDEN:
					out["farm"] = int(out["farm"]) + 1
				# Phase 6: production
				TileFeature.Type.WORKSHOP:
					out["workshop"] = int(out["workshop"]) + 1
				TileFeature.Type.LOOM:
					out["loom"] = int(out["loom"]) + 1
				TileFeature.Type.KILN:
					out["kiln"] = int(out["kiln"]) + 1
				TileFeature.Type.SMELTER:
					out["smelter"] = int(out["smelter"]) + 1
				# Phase 6: maritime
				TileFeature.Type.BOATYARD:
					out["boatyard"] = int(out["boatyard"]) + 1
				TileFeature.Type.DOCK:
					out["dock"] = int(out["dock"]) + 1
				TileFeature.Type.FISHERMAN_HUT:
					out["fisherman_hut"] = int(out["fisherman_hut"]) + 1
				# Phase 6: medicine
				TileFeature.Type.APOTHECARY:
					out["apothecary"] = int(out["apothecary"]) + 1
				# Phase 6: knowledge
				TileFeature.Type.LIBRARY:
					out["library"] = int(out["library"]) + 1
				TileFeature.Type.SCHOOL:
					out["school"] = int(out["school"]) + 1
				# Phase 6: military
				TileFeature.Type.BARRACKS:
					out["barracks"] = int(out["barracks"]) + 1
				TileFeature.Type.WATCHTOWER:
					out["watchtower"] = int(out["watchtower"]) + 1
				# Phase 6: trade
				TileFeature.Type.MARKET:
					out["market"] = int(out["market"]) + 1
				TileFeature.Type.TRADING_POST:
					out["trading_post"] = int(out["trading_post"]) + 1
				# Phase 6: infrastructure
				TileFeature.Type.ROAD:
					out["road"] = int(out["road"]) + 1
				# Phase 6: storage
				TileFeature.Type.GRANARY:
					out["granary"] = int(out["granary"]) + 1
				TileFeature.Type.CELLAR:
					out["cellar"] = int(out["cellar"]) + 1
				TileFeature.Type.SHRINE:
					out["shrine"] = int(out["shrine"]) + 1
	return out


static func _estimate_local_population(pawn: Variant) -> int:
	var cands: Array = _nearby_pawn_candidates(pawn, 96, 20)
	return maxi(1, cands.size() + 1)


static func _deterministic_household_id(a: int, b: int) -> int:
	var lo: int = mini(a, b)
	var hi: int = maxi(a, b)
	return int(abs(lo * 73856093 + hi * 19349663) % 100000)


static func _deterministic_clan_id(settlement_id: int, household_id: int, pawn_id: int) -> int:
	var s: int = settlement_id if settlement_id >= 0 else 0
	var h: int = household_id if household_id >= 0 else pawn_id
	return int(abs(s * 83492791 + h * 2654435761) % 100000)


static func _deterministic_nation_id(settlement_id: int, clan_id: int) -> int:
	var s: int = settlement_id if settlement_id >= 0 else 0
	var c: int = clan_id if clan_id >= 0 else 0
	return int(abs(s * 961748927 + c * 31) % 10000)


static func _fallback_region_key(tile: Vector2i) -> int:
	var wm: Node = _root_node("WorldMemory")
	if wm != null and wm.has_method("_region_key"):
		return int(wm.call("_region_key", tile.x, tile.y))
	return tile.x * 73856093 + tile.y * 19349663


static func log_heelkawn_event(
		soul_id: String,
		event_type: String,
		payload: Dictionary,
		rationale: String,
		inputs_snapshot: Dictionary,
		tick: int
) -> void:
	var event: Dictionary = {
		"event_id": "heelkawnian_%s_%d" % [soul_id, tick],
		"source_ai": "HeelKawnianManager",
		"event_type": event_type,
		"payload": payload,
		"rationale": rationale,
		"inputs_snapshot": inputs_snapshot,
		"tick": tick,
	}
	var identity: HeelKawnianIdentity = _identity_by_soul.get(soul_id, null) as HeelKawnianIdentity
	if identity != null:
		identity.evolve(event)
	var wm: Node = _root_node("WorldMemory")
	if wm != null and wm.has_method("record_event"):
		var wm_event: Dictionary = event.duplicate(true)
		wm_event["type"] = "heelkawnian_development"
		wm.call("record_event", wm_event)
	elif OS.is_debug_build():
		print("HeelKawnianEventLog", event)


static func _log_settlement_chain_event(
		settlement_id: int,
		action: String,
		details: Dictionary,
		tick: int
) -> void:
	var payload: Dictionary = details.duplicate(true)
	payload["settlement_id"] = settlement_id
	payload["action"] = action
	var event: Dictionary = {
		"event_id": "settlement_chain_%d_%s_%d" % [settlement_id, action, tick],
		"source_ai": "HeelKawnianManager",
		"event_type": "settlement_chain",
		"payload": payload,
		"rationale": "settlement chain %s" % action,
		"inputs_snapshot": {},
		"tick": tick,
		"type": "heelkawnian_development",
	}
	var wm: Node = _root_node("WorldMemory")
	if wm != null and wm.has_method("record_event"):
		wm.call("record_event", event)
	elif OS.is_debug_build():
		print("SettlementChainEvent", event)


static func get_active_ambition_chains_debug() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for sid_any in _active_ambition_chains.keys():
		var sid: int = int(sid_any)
		var chain: Dictionary = (_active_ambition_chains[sid_any] as Dictionary).duplicate(true)
		chain["settlement_id"] = sid
		out.append(chain)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("settlement_id", 0)) < int(b.get("settlement_id", 0))
	)
	return out


static func _nearby_pawn_candidates(pawn: Variant, max_items: int, radius_tiles: int) -> Array:
	var out: Array = []
	var data: HeelKawnianData = _pawn_data(pawn)
	if data == null:
		return out
	var main_node: Node = _root_node("Main")
	if main_node == null:
		return out
	var spawner: Node = main_node.get_node_or_null("WorldViewport/PawnSpawner")
	if spawner == null:
		return out
	var pawns_v: Variant = spawner.get("pawns")
	if not (pawns_v is Array):
		return out
	var pawns: Array = pawns_v as Array
	var radius2: int = radius_tiles * radius_tiles
	for other in pawns:
		if other == null or not is_instance_valid(other) or other == pawn:
			continue
		var other_data: HeelKawnianData = _pawn_data(other)
		if other_data == null:
			continue
		var d2: int = data.tile_pos.distance_squared_to(other_data.tile_pos)
		if d2 > radius2:
			continue
		out.append({
			"id": int(other_data.id),
			"tile": other_data.tile_pos,
			"d2": d2,
			"rapport": float(data.get_social_rapport(int(other_data.id))),
			"trust": float(data.trust.get(int(other_data.id), 50.0)),
			"household_id": int(other_data.household_id),
			"settlement_id": int(other_data.settlement_id),
		})
		if out.size() >= max_items:
			break
	return out


static func _grudge_intensity(holder_id: int, target_id: int) -> float:
	var gm: Node = _root_node("GrudgeManager")
	if gm != null and gm.has_method("get_grudge_intensity"):
		return float(gm.call("get_grudge_intensity", holder_id, target_id))
	return 0.0


static func _reputation_for(pawn_id: int) -> float:
	var gossip: Node = _root_node("GossipManager")
	if gossip != null and gossip.has_method("get_reputation_for"):
		return float(gossip.call("get_reputation_for", pawn_id))
	return 0.0


static func _matrix_job_biases(profile: Dictionary, data: HeelKawnianData, identity: HeelKawnianIdentity, pawn: Variant = null) -> Dictionary:
	var biases: Dictionary = {}
	var drive: String = str(profile.get("development_drive", "serve_settlement"))
	match drive:
		"survive":
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH, Job.Type.DRY_MEAT, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS, Job.Type.GROW_FOOD], 8)
			if data.hunger < 45.0:
				_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.HARVEST_CROPS, Job.Type.GROW_FOOD], 4)
			if data.rest < 45.0 or data.health < 55.0:
				_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, Job.Type.MAINTAIN_STRUCTURE], 3)
		"recover":
			_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, Job.Type.MAINTAIN_STRUCTURE, Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.CARVE_GRAVE_MARKER], 7)
			_add_bias(biases, [Job.Type.HUNT, Job.Type.MINE, Job.Type.MINE_WALL], -2)
		"preserve":
			_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.CARVE_GRAVE_MARKER, Job.Type.BUILD_MARKER_STONE, Job.Type.PAPER_MAKING, Job.Type.INK_MAKING, Job.Type.BOOK_BINDING, Job.Type.TEACH_SKILL, Job.Type.MAINTAIN_STRUCTURE], 8)
			_add_bias(biases, [Job.Type.BUILD_SHRINE, Job.Type.BUILD_HEARTH], 3)
		"learn":
			_add_bias(biases, [Job.Type.APPRENTICESHIP, Job.Type.TEACH_SKILL, Job.Type.GATHER_FLINT, Job.Type.GATHER_STICK, Job.Type.CRAFT_KNIFE, Job.Type.CRAFT_TORCH, Job.Type.CRAFT_PICK, Job.Type.CRAFT_SPEAR], 7)
			_add_skill_practice_bias(biases, profile, 2)
		"practice":
			_add_skill_practice_bias(biases, profile, 7)
			_add_profession_practice_bias(biases, int(data.current_profession), 3)
		"bond":
			_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.TRADE_HAUL, Job.Type.BUILD_HEARTH, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH], 6)
		"innovate":
			_add_bias(biases, [Job.Type.TOOL_MAKING, Job.Type.PAPER_MAKING, Job.Type.INK_MAKING, Job.Type.BOOK_BINDING, Job.Type.CRAFT_PICK, Job.Type.CRAFT_SPEAR, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_SHRINE], 8)
			_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE], 3)
		"teach":
			_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.BUILD_HEARTH], 9)
		_:
			_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR], 3)
			_add_settlement_service_bias(biases, profile)
	_add_human_scale_biases(biases, profile, data)
	_apply_learning_biases(biases, profile, data, pawn)
	_apply_learning_target_biases(biases, data, pawn)
	_add_identity_trait_biases(biases, identity)
	_apply_pressure_bias_to_biases(biases, int(data.id))
	_apply_colony_pressure_biases(biases, data)
	_apply_light_need_biases(biases, data)
	_apply_knowledge_preservation_biases(biases, data)
	_apply_metaphysical_biases(biases, data, pawn)
	_apply_survival_contentment_dampen(biases, data)
	_clamp_biases(biases, -8, 16)
	
	# Apply preservation choice bias if pawn has critical knowledge to preserve
	var preservation_choice: Dictionary = get_preservation_choice_for_pawn(pawn)
	if not preservation_choice.is_empty():
		var action: String = str(preservation_choice.get("action", ""))
		match action:
			"teach":
				_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], 5)
			"inscribe_stone":
				_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.CARVE_GRAVE_MARKER], 6)
			"write_book":
				_add_bias(biases, [Job.Type.PAPER_MAKING, Job.Type.INK_MAKING, Job.Type.BOOK_BINDING, Job.Type.BUILD_LIBRARY], 5)
	
	return biases


static func _apply_knowledge_preservation_biases(biases: Dictionary, data: HeelKawnianData) -> void:
	if KnowledgeSystem == null:
		return
	
	var pid: int = int(data.id)
	var my_knowledge: Array = []
	if KnowledgeSystem.knowledge_carriers.has(pid):
		my_knowledge = KnowledgeSystem.knowledge_carriers[pid]
	
	if my_knowledge.is_empty():
		return
		
	var sid: int = data.settlement_id
	var security: Dictionary = KnowledgeSystem.get_knowledge_security_for_settlement(sid)
	var at_risk: Array = security.get("at_risk", [])
	
	for k in my_knowledge:
		var global_count: int = KnowledgeSystem.get_carrier_count(k)
		var is_at_risk_locally: bool = k in at_risk
		
		# If pawn is a critical carrier (rare globally or at risk in the settlement)
		if global_count < 5 or is_at_risk_locally:
			# Strong drive to preserve knowledge (+10 bias)
			_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], 10)
			break


static func _apply_metaphysical_biases(biases: Dictionary, data: HeelKawnianData, pawn: Variant) -> void:
	if data == null:
		return
	var tile: Vector2i = data.tile_pos
	# VeilSystem: thin veil → spiritual/mystical job bonuses (BUILD_SHRINE, CARVE_*)
	var VeilSystem: Node = Engine.get_main_loop().root.get_node_or_null("VeilSystem") if Engine.get_main_loop() != null else null
	if VeilSystem != null:
		var thin: bool = VeilSystem.is_thin_at(tile) if VeilSystem.has_method("is_thin_at") else false
		if thin:
			var intensity: float = VeilSystem.get_thin_spot_intensity(tile) if VeilSystem.has_method("get_thin_spot_intensity") else 0.5
			var bias_amount: int = clampi(int(round(intensity * 5.0)), 1, 5)
			_add_bias(biases, [Job.Type.BUILD_SHRINE, Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.CARVE_GRAVE_MARKER], bias_amount)
	# AshaDrujSystem: cosmic balance influences behavior
	var AshaDrujSystem: Node = Engine.get_main_loop().root.get_node_or_null("AshaDrujSystem") if Engine.get_main_loop() != null else null
	if AshaDrujSystem != null and AshaDrujSystem.has_method("get_balance"):
		var balance: Dictionary = AshaDrujSystem.get_balance()
		var asha: float = float(balance.get("asha", 50.0))
		var druj: float = float(balance.get("druj", 50.0))
		if asha > druj + 20:
			_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.BUILD_SHRINE, Job.Type.CARVE_LEDGER_STONE, Job.Type.TRADE_HAUL], 2)
		elif druj > asha + 20:
			_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR], 2)
	# EchoSystem: ancient echoes make preservation more urgent
	var EchoSystem: Node = Engine.get_main_loop().root.get_node_or_null("EchoSystem") if Engine.get_main_loop() != null else null
	if EchoSystem != null and EchoSystem.has_method("get_thin_spots"):
		var echoes: Array = EchoSystem.get_thin_spots()
		if not echoes.is_empty():
			var nearby_echo: bool = false
			for echo in echoes:
				var et: Vector2i = echo.get("tile", Vector2i(-1, -1)) if echo is Dictionary else Vector2i(-1, -1)
				if abs(et.x - tile.x) + abs(et.y - tile.y) < 20:
					nearby_echo = true
					break
			if nearby_echo:
				_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.BUILD_MARKER_STONE, Job.Type.BUILD_SHRINE], 3)

static func _apply_light_need_biases(biases: Dictionary, data: HeelKawnianData) -> void:
	if data == null or ColonySimServices == null or GameManager == null:
		return
	if not DayNightCycle.is_night_for_tick(GameManager.tick_count):
		return
	var tile: Vector2i = data.tile_pos
	var center_rk: int = SettlementMemory.get_center_region_for_region(
			WorldMemory._region_key(tile.x, tile.y)) if SettlementMemory != null else -1
	var light_press: float = ColonySimServices.get_light_pressure(center_rk)
	if light_press < 0.2:
		return
	if ColonySimServices.tile_has_hearth_coverage(tile):
		return
	var amount: int = clampi(int(ceil(light_press * 6.0)), 2, 6)
	_add_bias(biases, [Job.Type.CRAFT_TORCH, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_SHRINE], amount)


static func _apply_survival_contentment_dampen(biases: Dictionary, data: HeelKawnianData) -> void:
	if data == null:
		return
	var survival_sat: float = float(data.need_satisfaction.get("survival", 0.0))
	if survival_sat < 72.0:
		return
	var dampen: int = clampi(int(floor((survival_sat - 70.0) / 6.0)), 1, 5)
	_add_bias(
			biases,
			[
				Job.Type.BUILD_BED, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT,
				Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, Job.Type.BUILD_WALL,
				Job.Type.BUILD_DOOR, Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_GRANARY,
				Job.Type.BUILD_WORKSHOP, Job.Type.BUILD_LIBRARY, Job.Type.BUILD_MARKET,
				Job.Type.BUILD_CELLAR, Job.Type.BUILD_BARRACKS,
			],
			-dampen)


static func _add_settlement_service_bias(biases: Dictionary, profile: Dictionary) -> void:
	var axes: Dictionary = profile.get("axes", {})
	if int(axes.get("survival", 100)) < 70:
		_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.GROW_FOOD, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS], 4)
	if int(axes.get("innovation", 0)) >= 50:
		_add_bias(biases, [Job.Type.TOOL_MAKING, Job.Type.BUILD_STORAGE_HUT, Job.Type.BOOK_BINDING], 3)
	if int(axes.get("preservation", 0)) < 45:
		_add_bias(biases, [Job.Type.CARVE_LEDGER_STONE, Job.Type.CARVE_KNOWLEDGE_STONE], 3)


static func _add_human_scale_biases(biases: Dictionary, profile: Dictionary, data: HeelKawnianData) -> void:
	var hs: Dictionary = profile.get("human_scale", {})
	if hs.is_empty():
		return
	var next_level: String = str(hs.get("next_level", "world"))
	var family_score: int = int(hs.get("family", 0))
	var clan_score: int = int(hs.get("clan", 0))
	var nation_score: int = int(hs.get("nation", 0))
	var world_score: int = int(hs.get("world", 0))

	match next_level:
		"family":
			_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_HEARTH, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH, Job.Type.TEACH_SKILL, Job.Type.MAINTAIN_STRUCTURE], 6)
			if family_score < 25:
				_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_HEARTH], 3)
		"clan":
			_add_bias(biases, [Job.Type.BUILD_MARKER_STONE, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_ROAD, Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.MAINTAIN_STRUCTURE], 6)
			if clan_score < 25:
				_add_bias(biases, [Job.Type.BUILD_MARKER_STONE, Job.Type.PROTECT], 3)
		"nation":
			_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.TRADE_HAUL, Job.Type.BUILD_STORAGE_HUT, Job.Type.CARVE_LEDGER_STONE], 6)
			if nation_score < 25:
				_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND], 3)
		"world":
			_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.TOOL_MAKING, Job.Type.CARVE_KNOWLEDGE_STONE], 6)
			if world_score < 25:
				_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.TEACH_SKILL], 3)
		_:
			pass

	# If belonging is under pressure, de-prioritize isolation-heavy jobs slightly.
	var belonging_pressure: int = int(round((100 - family_score + 100 - clan_score) / 2.0))
	if belonging_pressure >= 50 and data.current_profession != HeelKawnianData.Profession.WARRIOR:
		_add_bias(biases, [Job.Type.MINE, Job.Type.MINE_WALL], -1)


static func _apply_learning_biases(biases: Dictionary, profile: Dictionary, data: HeelKawnianData, pawn: Variant = null) -> void:
	if biases.is_empty() or data == null:
		return

	var food_bias: int = int(round((_learning_weight_for_job(Job.Type.FORAGE, pawn) - 1.0) * 3.0))
	var resource_bias: int = int(round((_learning_weight_for_job(Job.Type.CHOP, pawn) - 1.0) * 3.0))
	var defense_bias: int = int(round((_learning_weight_for_job(Job.Type.DEFEND, pawn) - 1.0) * 3.0))
	var construction_bias: int = int(round((_learning_weight_for_job(Job.Type.BUILD_WALL, pawn) - 1.0) * 3.0))

	if food_bias != 0:
		_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.GROW_FOOD, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS], food_bias)
	if resource_bias != 0:
		_add_bias(biases, [Job.Type.CHOP, Job.Type.MINE, Job.Type.MINE_WALL, Job.Type.GATHER_FLINT, Job.Type.GATHER_STICK], resource_bias)
	if defense_bias != 0:
		_add_bias(biases, [Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_BARRACKS, Job.Type.BUILD_WATCHTOWER], defense_bias)
	if construction_bias != 0:
		var dampened: int = construction_bias
		if ColonySimServices != null:
			if ColonySimServices.colony_contentment_period() and construction_bias > 0:
				dampened = maxi(1, int(round(float(construction_bias) * 0.35)))
			var survival_ok: bool = ColonySimServices.get_food_pressure() <= 0.55 \
					and ColonySimServices.get_housing_pressure() <= 0.65 \
					and ColonySimServices.get_warmth_pressure() <= 0.35
			if survival_ok and construction_bias > 0:
				dampened = maxi(1, int(round(float(construction_bias) * 0.45)))
			elif not survival_ok and construction_bias < 0:
				dampened = mini(-1, construction_bias)
		_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_GRANARY, Job.Type.BUILD_WORKSHOP, Job.Type.BUILD_APOTHECARY, Job.Type.BUILD_LIBRARY, Job.Type.BUILD_MARKET, Job.Type.BUILD_CELLAR], dampened)


## Apply learning target biases: bias jobs that help the pawn acquire
## their target knowledge or skill (from get_learning_target_for_pawn).
static func _apply_learning_target_biases(biases: Dictionary, data: HeelKawnianData, pawn: Variant) -> void:
	if pawn == null or data == null:
		return
	var target: Dictionary = get_learning_target_for_pawn(pawn)
	if target.is_empty():
		return

	var target_knowledge: int = int(target.get("target_knowledge_type", -1))
	var target_skill: int = int(target.get("target_skill", -1))

	if target_knowledge >= 0:
		_add_bias(biases, [Job.Type.APPRENTICESHIP, Job.Type.TEACH_SKILL], 4)
		_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE], 3)
		match target_knowledge:
			KnowledgeSystem.KnowledgeType.CRAFTING:
				_add_bias(biases, [Job.Type.TOOL_MAKING, Job.Type.CRAFT_KNIFE, Job.Type.CRAFT_PICK, Job.Type.CRAFT_SPEAR], 4)
			KnowledgeSystem.KnowledgeType.AGRICULTURE:
				_add_bias(biases, [Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS, Job.Type.GROW_FOOD], 4)
			KnowledgeSystem.KnowledgeType.METALLURGY:
				_add_bias(biases, [Job.Type.MINE, Job.Type.MINE_WALL, Job.Type.CRAFT_PICK], 4)
			KnowledgeSystem.KnowledgeType.MEDICINE:
				_add_bias(biases, [Job.Type.BUILD_APOTHECARY, Job.Type.COOK_BERRIES, Job.Type.FORAGE], 3)
			KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION, KnowledgeSystem.KnowledgeType.WRITING:
				_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.PAPER_MAKING, Job.Type.INK_MAKING, Job.Type.BOOK_BINDING], 5)
			KnowledgeSystem.KnowledgeType.TEACHING:
				_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], 5)
			KnowledgeSystem.KnowledgeType.FIRE:
				_add_bias(biases, [Job.Type.BUILD_FIRE_PIT, Job.Type.CRAFT_TORCH, Job.Type.COOK_MEAT, Job.Type.COOK_FISH], 4)
			KnowledgeSystem.KnowledgeType.SHELTER_BUILDING:
				_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_SHELTER, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR], 4)
			KnowledgeSystem.KnowledgeType.FOOD_STORAGE:
				_add_bias(biases, [Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_GRANARY, Job.Type.BUILD_CELLAR, Job.Type.DRY_MEAT], 4)
			KnowledgeSystem.KnowledgeType.WEAPON_CRAFTING:
				_add_bias(biases, [Job.Type.CRAFT_SPEAR, Job.Type.CRAFT_KNIFE, Job.Type.TOOL_MAKING], 4)
			KnowledgeSystem.KnowledgeType.HOSPITALITY:
				_add_bias(biases, [Job.Type.BUILD_HEARTH, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH], 4)
			KnowledgeSystem.KnowledgeType.LEADERSHIP:
				_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.BUILD_MARKER_STONE, Job.Type.PROTECT], 3)

	if target_skill >= 0:
		match target_skill:
			HeelKawnianData.Skill.FORAGING:
				_add_bias(biases, [Job.Type.FORAGE, Job.Type.GATHER_STICK, Job.Type.COOK_BERRIES, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS], 4)
			HeelKawnianData.Skill.MINING:
				_add_bias(biases, [Job.Type.MINE, Job.Type.MINE_WALL, Job.Type.GATHER_FLINT], 4)
			HeelKawnianData.Skill.CHOPPING:
				_add_bias(biases, [Job.Type.CHOP, Job.Type.CRAFT_TORCH, Job.Type.BUILD_FIRE_PIT], 4)
			HeelKawnianData.Skill.BUILDING:
				_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_SHELTER, Job.Type.TOOL_MAKING], 4)
			HeelKawnianData.Skill.HUNTING:
				_add_bias(biases, [Job.Type.HUNT, Job.Type.CRAFT_SPEAR, Job.Type.DRY_MEAT, Job.Type.COOK_MEAT], 4)
		_add_bias(biases, [Job.Type.APPRENTICESHIP], 2)


static func _apply_colony_pressure_biases(biases: Dictionary, data: HeelKawnianData) -> void:
	if data == null or ColonySimServices == null:
		return
	var center_rk: int = -1
	if SettlementMemory != null:
		center_rk = SettlementMemory.get_center_region_for_region(
				WorldMemory._region_key(data.tile_pos.x, data.tile_pos.y))
	var warmth_p: float = ColonySimServices.get_warmth_pressure(center_rk)
	var cook_p: float = ColonySimServices.get_cooking_pressure(center_rk)
	var store_p: float = ColonySimServices.get_storage_pressure(center_rk)
	var haul_p: float = ColonySimServices.get_haul_pressure()
	var house_p: float = ColonySimServices.get_housing_pressure()
	if warmth_p > 0.15:
		_add_bias(biases, [Job.Type.BUILD_FIRE_PIT, Job.Type.CRAFT_TORCH], clampi(int(ceil(warmth_p * 6.0)), 1, 5))
	if cook_p > 0.12:
		_add_bias(biases, [Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH], clampi(int(ceil(cook_p * 5.0)), 1, 4))
	if store_p > 0.2 or haul_p > 0.35:
		var haul_amt: int = clampi(int(ceil(maxf(store_p, haul_p) * 5.0)), 1, 4)
		_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.BUILD_STORAGE_HUT], haul_amt)
		_add_bias(biases, [Job.Type.BUILD_GRANARY, Job.Type.BUILD_CELLAR], maxi(1, haul_amt - 1))
	var food_p: float = ColonySimServices.get_food_pressure() if ColonySimServices != null else 0.0
	if food_p > 0.45:
		_add_bias(biases, [Job.Type.FORAGE, Job.Type.HUNT, Job.Type.FISH, Job.Type.COOK_MEAT, Job.Type.COOK_FISH, Job.Type.COOK_BERRIES], clampi(int(ceil(food_p * 6.0)), 2, 6))
		_add_bias(biases, [Job.Type.PLANT_SEEDS, Job.Type.BUILD_FARM_WHEAT, Job.Type.BUILD_FARM_CORN, Job.Type.BUILD_FARM_VEGETABLES, Job.Type.GROW_FOOD], -clampi(int(ceil(food_p * 5.0)), 2, 5))
	if house_p > 0.35:
		_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_SHELTER], clampi(int(ceil(house_p * 4.0)), 1, 4))


static func _add_skill_practice_bias(biases: Dictionary, profile: Dictionary, amount: int) -> void:
	var skills: Dictionary = profile.get("skills", {})
	var highest: String = str(skills.get("highest_skill", "")).to_lower()
	match highest:
		"foraging":
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.GATHER_STICK, Job.Type.COOK_BERRIES, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS, Job.Type.GROW_FOOD], amount)
		"mining":
			_add_bias(biases, [Job.Type.MINE, Job.Type.MINE_WALL, Job.Type.GATHER_FLINT, Job.Type.CRAFT_PICK], amount)
		"chopping":
			_add_bias(biases, [Job.Type.CHOP, Job.Type.CRAFT_TORCH, Job.Type.BUILD_FIRE_PIT], amount)
		"building":
			_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH, Job.Type.TOOL_MAKING], amount)
		"healing":
			_add_bias(biases, [Job.Type.COOK_BERRIES, Job.Type.BUILD_HEARTH, Job.Type.TEACH_SKILL], amount)
		"hunting":
			_add_bias(biases, [Job.Type.HUNT, Job.Type.CRAFT_SPEAR, Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.DRY_MEAT, Job.Type.COOK_MEAT, Job.Type.COOK_FISH], amount)
		_:
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.CHOP, Job.Type.BUILD_BED], maxi(1, amount / 2))


static func _add_profession_practice_bias(biases: Dictionary, profession: int, amount: int) -> void:
	match profession:
		HeelKawnianData.Profession.FARMER:
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.PLANT_SEEDS, Job.Type.HARVEST_CROPS, Job.Type.GROW_FOOD, Job.Type.COOK_BERRIES], amount)
		HeelKawnianData.Profession.BUILDER:
			_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_FIRE_PIT, Job.Type.BUILD_STORAGE_HUT, Job.Type.BUILD_SHELTER, Job.Type.BUILD_HEARTH], amount)
		HeelKawnianData.Profession.GATHERER:
			_add_bias(biases, [Job.Type.FORAGE, Job.Type.CHOP, Job.Type.GATHER_FLINT, Job.Type.GATHER_STICK], amount)
		HeelKawnianData.Profession.WARRIOR:
			_add_bias(biases, [Job.Type.HUNT, Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.CRAFT_SPEAR], amount)
		HeelKawnianData.Profession.SCHOLAR:
			_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP, Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.PAPER_MAKING, Job.Type.BOOK_BINDING], amount)
		HeelKawnianData.Profession.TRADER:
			_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.CARVE_LEDGER_STONE], amount)
		HeelKawnianData.Profession.SMITH:
			_add_bias(biases, [Job.Type.TOOL_MAKING, Job.Type.CRAFT_KNIFE, Job.Type.CRAFT_PICK, Job.Type.CRAFT_SPEAR, Job.Type.MINE], amount)
		HeelKawnianData.Profession.HEALER:
			_add_bias(biases, [Job.Type.BUILD_HEARTH, Job.Type.COOK_BERRIES, Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], amount)


static func _add_identity_trait_biases(biases: Dictionary, identity: HeelKawnianIdentity) -> void:
	if identity == null:
		return
	var traits: Dictionary = identity.traits
	var curiosity: int = int(round(float(traits.get("curiosity", 0.0)) * 4.0))
	var knowledge_drive: int = int(round(float(traits.get("knowledge_drive", 0.0)) * 5.0))
	var preservation_drive: int = int(round(float(traits.get("preservation_drive", 0.0)) * 5.0))
	var labor_pride: int = int(round(float(traits.get("labor_pride", 0.0)) * 4.0))
	var caution: int = int(round(float(traits.get("caution", 0.0)) * 5.0))
	var mentor_drive: int = int(round(float(traits.get("mentor_drive", 0.0)) * 5.0))
	var social_memory: int = int(round(float(traits.get("social_memory", 0.0)) * 4.0))
	if curiosity > 0 or knowledge_drive > 0:
		_add_bias(biases, [Job.Type.APPRENTICESHIP, Job.Type.TEACH_SKILL, Job.Type.TOOL_MAKING, Job.Type.PAPER_MAKING, Job.Type.BOOK_BINDING], curiosity + knowledge_drive)
	if preservation_drive > 0:
		_add_bias(biases, [Job.Type.CARVE_KNOWLEDGE_STONE, Job.Type.CARVE_LEDGER_STONE, Job.Type.CARVE_GRAVE_MARKER], preservation_drive)
	if labor_pride > 0:
		_add_bias(biases, [Job.Type.BUILD_BED, Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.BUILD_STORAGE_HUT, Job.Type.CHOP, Job.Type.MINE], labor_pride)
	if caution > 0:
		_add_bias(biases, [Job.Type.BUILD_WALL, Job.Type.BUILD_DOOR, Job.Type.PROTECT, Job.Type.DEFEND, Job.Type.BUILD_SHELTER], caution)
		_add_bias(biases, [Job.Type.HUNT], -mini(3, caution))
	if mentor_drive > 0:
		_add_bias(biases, [Job.Type.TEACH_SKILL, Job.Type.APPRENTICESHIP], mentor_drive)
	if social_memory > 0:
		_add_bias(biases, [Job.Type.TRADE_HAUL, Job.Type.BUILD_HEARTH, Job.Type.COOK_MEAT, Job.Type.COOK_BERRIES, Job.Type.COOK_FISH], social_memory)


static func _add_bias(biases: Dictionary, job_types: Array, amount: int) -> void:
	for job_type in job_types:
		var key: int = int(job_type)
		biases[key] = int(biases.get(key, 0)) + amount


static func _clamp_biases(biases: Dictionary, low: int, high: int) -> void:
	for key in biases.keys():
		biases[key] = clampi(int(biases[key]), low, high)


static func _top_matrix_jobs(biases: Dictionary, max_items: int) -> Array[Dictionary]:
	var top: Array[Dictionary] = []
	for key in biases.keys():
		var bias: int = int(biases[key])
		if bias <= 0:
			continue
		top.append({
			"job_type": int(key),
			"job_name": Job.describe_type(int(key)),
			"bias": bias,
		})
	top.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ab: int = int(a.get("bias", 0))
		var bb: int = int(b.get("bias", 0))
		if ab == bb:
			return int(a.get("job_type", 0)) < int(b.get("job_type", 0))
		return ab > bb
	)
	if top.size() > max_items:
		top.resize(max_items)
	return top


static func _matrix_rationale(profile: Dictionary, top_jobs: Array[Dictionary]) -> String:
	var drive: String = str(profile.get("development_drive", "serve_settlement"))
	var need: String = str(profile.get("next_need", "serve local needs"))
	var phase: String = str(profile.get("development_phase", "unknown"))
	var jobs: Array[String] = []
	for item in top_jobs:
		if jobs.size() >= 3:
			break
		jobs.append("%s+%d" % [str(item.get("job_name", "Job")), int(item.get("bias", 0))])
	var job_line: String = ", ".join(jobs) if not jobs.is_empty() else "no strong job bias"
	return "%s phase is driven to %s; next need: %s; Matrix favors %s." % [phase, drive, need, job_line]


static func _matrix_inputs_snapshot(profile: Dictionary) -> Dictionary:
	return {
		"drive": str(profile.get("development_drive", "")),
		"phase": str(profile.get("development_phase", "")),
		"next_need": str(profile.get("next_need", "")),
		"era": str(profile.get("era", "")),
		"development_score": int(profile.get("development_score", 0)),
		"axes": profile.get("axes", {}).duplicate(true),
		"skills": profile.get("skills", {}).duplicate(true),
		"identity_traits": profile.get("identity_traits", {}).duplicate(true),
		"known_knowledge_count": int(profile.get("known_knowledge_count", 0)),
		"recent_event_count": int(profile.get("recent_event_count", 0)),
	}


static func _development_axes(
		data: HeelKawnianData,
		known: Array[int],
		civ: Dictionary,
		recent_events: Array[Dictionary],
		skills: Dictionary
) -> Dictionary:
	var avg_need: float = (
		clampf(data.hunger, 0.0, 100.0)
		+ clampf(data.thirst, 0.0, 100.0)
		+ clampf(data.rest, 0.0, 100.0)
		+ clampf(data.health, 0.0, 100.0)
	) / 4.0
	var survival: int = clampi(int(round(avg_need)), 0, 100)
	var highest_skill: int = int(skills.get("highest_level", 0))
	var practice: int = clampi(highest_skill * 5 + int(data.level * 3), 0, 100)
	var knowledge: int = clampi(known.size() * 8 + _knowledge_quality_bonus(known), 0, 100)
	var social: int = clampi(
		data.family_bonds.size() * 8
		+ data.trust.size() * 3
		+ data.children_ids.size() * 10
		+ int(data.reputation_score / 5.0),
		0,
		100
	)
	var preservation: int = clampi(
		data.biography.size() * 3
		+ data.known_historical_sites.size() * 8
		+ (20 if known.has(KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION) else 0)
		+ (30 if known.has(KnowledgeSystem.KnowledgeType.WRITING) else 0),
		0,
		100
	)
	var innovation: int = clampi(
		highest_skill * 3
		+ int(civ.get("score", 0)) / 2
		+ (20 if known.has(KnowledgeSystem.KnowledgeType.CRAFTING) else 0)
		+ (20 if known.has(KnowledgeSystem.KnowledgeType.ENGINEERING) else 0)
		+ (15 if known.has(KnowledgeSystem.KnowledgeType.PHILOSOPHY) else 0),
		0,
		100
	)
	var trauma_pressure: int = 0
	for ev in recent_events:
		var typ: String = str(ev.get("type", ""))
		if typ in ["pawn_death", "starvation_event", "fire_started", "disaster", "knowledge_lost"]:
			trauma_pressure += 10
	return {
		"survival": survival,
		"practice": practice,
		"knowledge": knowledge,
		"social": social,
		"preservation": preservation,
		"innovation": innovation,
		"trauma_pressure": clampi(trauma_pressure, 0, 100),
	}


static func _development_drive(data: HeelKawnianData, axes: Dictionary, known: Array[int], civ: Dictionary) -> String:
	var human_scale: Dictionary = _human_scale_levels(data)
	var human_next: String = str(human_scale.get("next_level", "world"))
	if int(axes.get("survival", 0)) < 45:
		return "survive"
	if int(axes.get("trauma_pressure", 0)) >= 30:
		return "recover"
	if human_next == "family":
		return "bond"
	if human_next == "clan":
		return "teach"
	if human_next == "nation":
		return "serve_settlement"
	if human_next == "world":
		return "innovate"
	if int(axes.get("preservation", 0)) < 25 and known.size() >= 2:
		return "preserve"
	if int(axes.get("knowledge", 0)) < 25:
		return "learn"
	if int(axes.get("practice", 0)) < 35:
		return "practice"
	if int(axes.get("social", 0)) < 30 and data.age >= 16:
		return "bond"
	if int(axes.get("innovation", 0)) >= 65 and int(civ.get("stage", 0)) >= 1:
		return "innovate"
	if int(axes.get("knowledge", 0)) >= 35 and int(axes.get("practice", 0)) >= 45:
		return "teach"
	return "serve_settlement"


static func _next_need_for_drive(
		drive: String,
		data: HeelKawnianData,
		axes: Dictionary,
		known: Array[int],
		civ: Dictionary
) -> String:
	match drive:
		"survive":
			if data.hunger < 50.0:
				return "secure food"
			if data.thirst < 50.0:
				return "secure water"
			if data.rest < 45.0:
				return "find rest"
			return "recover health"
		"recover":
			return "seek safety and lower trauma pressure"
		"preserve":
			if not known.has(KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION):
				return "learn memory preservation"
			if not known.has(KnowledgeSystem.KnowledgeType.WRITING):
				return "push toward writing and records"
			return "inscribe, teach, or copy knowledge"
		"learn":
			return "observe skilled pawns and practice unknown work"
		"practice":
			return "repeat useful labor until mastery branches unlock"
		"bond":
			return "build trust, family, and household stability"
		"innovate":
			return "combine mastered skill with knowledge to raise the era"
		"teach":
			return "teach apprentices before knowledge dies"
	return "serve local needs in %s era" % str(civ.get("stage_name", "Primitive"))


static func _human_scale_levels(data: HeelKawnianData) -> Dictionary:
	# Human ladder: individual -> family -> clan -> nation -> world
	var family_score: int = 0
	family_score += mini(30, data.family_bonds.size() * 8)
	family_score += mini(20, data.children_ids.size() * 10)
	if int(data.spouse_id) >= 0:
		family_score += 18
	if int(data.household_id) >= 0:
		family_score += 22
	family_score = clampi(family_score, 0, 100)

	var clan_score: int = 0
	if int(data.clan_id) >= 0:
		clan_score += 30
	clan_score += mini(25, int(round(data.clan_influence / 4.0)))
	clan_score += mini(25, data.clan_reputation.size() * 5)
	clan_score += mini(20, int(data.reputation_score / 5.0))
	clan_score = clampi(clan_score, 0, 100)

	var nation_score: int = 0
	if int(data.nation_id) >= 0:
		nation_score += 35
	nation_score += mini(20, data.law_compliance.size() * 3)
	nation_score += mini(20, int(data.national_citizenship) * 8)
	nation_score += mini(25, int(round(data.military_service_years * 1.5)))
	nation_score = clampi(nation_score, 0, 100)

	var world_score: int = 0
	world_score += mini(30, data.cross_region_influence.size() * 5)
	world_score += mini(25, data.trade_relationships.size() * 5)
	world_score += mini(20, data.world_events_witnessed.size() * 3)
	world_score += mini(25, int(round(data.legacy_score / 4.0)))
	world_score = clampi(world_score, 0, 100)

	var next_level: String = "world"
	if family_score < 40:
		next_level = "family"
	elif clan_score < 40:
		next_level = "clan"
	elif nation_score < 40:
		next_level = "nation"
	elif world_score < 40:
		next_level = "world"
	else:
		next_level = "world_complete"

	return {
		"individual": 100,
		"family": family_score,
		"clan": clan_score,
		"nation": nation_score,
		"world": world_score,
		"next_level": next_level,
	}


static func _development_score(axes: Dictionary, known: Array[int], data: HeelKawnianData) -> int:
	var score: int = 0
	score += int(axes.get("survival", 0)) / 5
	score += int(axes.get("practice", 0)) / 5
	score += int(axes.get("knowledge", 0)) / 5
	score += int(axes.get("social", 0)) / 10
	score += int(axes.get("preservation", 0)) / 10
	score += int(axes.get("innovation", 0)) / 10
	score += mini(10, known.size())
	score += mini(10, int(data.biography.size() / 2))
	return clampi(score, 0, 100)


static func _development_phase(score: int, civ: Dictionary) -> String:
	var stage: int = int(civ.get("stage", 0))
	if score < 20:
		return "survivor"
	if score < 40:
		return "worker"
	if score < 60:
		return "specialist"
	if score < 80:
		return "culture_carrier"
	if stage >= 2:
		return "civilization_builder"
	return "founder"


static func _skill_summary(data: HeelKawnianData) -> Dictionary:
	var levels: Dictionary = {}
	var highest_level: int = 0
	var highest_name: String = "none"
	for skill in HeelKawnianData.Skill.values():
		var level: int = data.get_skill_level(skill)
		var name: String = HeelKawnianData.skill_name(skill)
		levels[name] = level
		if level > highest_level:
			highest_level = level
			highest_name = name
	return {
		"levels": levels,
		"highest_level": highest_level,
		"highest_skill": highest_name,
		"skill_tree_count": data.skill_trees.size(),
		"mastery_perks": data.mastery_perks.size(),
	}


static func _known_knowledge_for_pawn(pawn_id: int) -> Array[int]:
	var ks: Node = _root_node("KnowledgeSystem")
	if ks == null:
		return []
	var carriers_v: Variant = ks.get("knowledge_carriers")
	if not (carriers_v is Dictionary):
		return []
	var arr_v: Variant = (carriers_v as Dictionary).get(pawn_id, [])
	var out: Array[int] = []
	if arr_v is Array:
		for kt in arr_v:
			out.append(int(kt))
	out.sort()
	return out


static func _knowledge_names(known: Array[int]) -> Array[String]:
	var out: Array[String] = []
	for kt in known:
		out.append(_knowledge_name(kt))
	return out


static func _knowledge_name(knowledge_type: int) -> String:
	var keys: Array = KnowledgeSystem.KnowledgeType.keys()
	if knowledge_type >= 0 and knowledge_type < keys.size():
		return str(keys[knowledge_type]).to_lower()
	return "knowledge_%d" % knowledge_type


static func _knowledge_quality_bonus(known: Array[int]) -> int:
	var bonus: int = 0
	for kt in known:
		match kt:
			KnowledgeSystem.KnowledgeType.TEACHING:
				bonus += 4
			KnowledgeSystem.KnowledgeType.MEMORY_PRESERVATION:
				bonus += 5
			KnowledgeSystem.KnowledgeType.WRITING:
				bonus += 8
			KnowledgeSystem.KnowledgeType.ENGINEERING, KnowledgeSystem.KnowledgeType.METALLURGY:
				bonus += 6
			KnowledgeSystem.KnowledgeType.PHILOSOPHY, KnowledgeSystem.KnowledgeType.MEDICINE:
				bonus += 5
	return bonus


static func _civilization_snapshot(settlement_id: int) -> Dictionary:
	var civ: Node = _root_node("CivilizationStage")
	if civ != null and civ.has_method("get_stage_snapshot"):
		return civ.call("get_stage_snapshot", settlement_id)
	return {"stage": 0, "stage_name": "Primitive", "score": 0}


static func _recent_events_for_pawn(pawn_id: int, max_items: int) -> Array[Dictionary]:
	var wm: Node = _root_node("WorldMemory")
	if wm != null and wm.has_method("get_recent_events_for_pawn"):
		return wm.call("get_recent_events_for_pawn", pawn_id, max_items)
	return []


static func _identity_traits(soul_id: String) -> Dictionary:
	var identity: HeelKawnianIdentity = _identity_by_soul.get(soul_id, null) as HeelKawnianIdentity
	if identity == null:
		return {}
	return identity.traits.duplicate(true)


static func _settlement_key_for_pawn(data: HeelKawnianData) -> int:
	if int(data.settlement_id) >= 0:
		return int(data.settlement_id)
	var wm: Node = _root_node("WorldMemory")
	if wm != null and wm.has_method("_region_key"):
		return int(wm.call("_region_key", data.tile_pos.x, data.tile_pos.y))
	return -1


static func _pawn_data(pawn: Variant) -> HeelKawnianData:
	if pawn == null or not is_instance_valid(pawn):
		return null
	var data_v: Variant = pawn.get("data")
	if data_v is HeelKawnianData:
		return data_v as HeelKawnianData
	return null


static func _pawn_data_for_id(pawn_id: int) -> HeelKawnianData:
	var ps: Node = _root_node("Main/WorldViewport/PawnSpawner")
	if ps == null or not ps.has_method("get_pawn_by_id"):
		return null
	var pawn: Variant = ps.call("get_pawn_by_id", pawn_id)
	if pawn == null or not is_instance_valid(pawn):
		return null
	return _pawn_data(pawn)


static func _profession_name(profession: int) -> String:
	var keys: Array = HeelKawnianData.Profession.keys()
	if profession >= 0 and profession < keys.size():
		return str(keys[profession]).to_lower()
	return "unknown"


static func _life_path_name(path: int) -> String:
	var keys: Array = HeelKawnianData.LifePath.keys()
	if path >= 0 and path < keys.size():
		return str(keys[path]).to_lower()
	return "unknown"


static func _root_node(name: String) -> Node:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null(name)


static func _world_seed() -> int:
	var wrng: Node = _root_node("WorldRNG")
	if wrng != null and wrng.has_method("current_seed"):
		return int(wrng.call("current_seed"))
	return 0


static func _get_preservation_pressure_for_settlement(settlement_id: int, data: HeelKawnianData) -> Dictionary:
	"""Query KnowledgeSystem for unified preservation pressure, with fallback for null settlement."""
	var ks: Node = _root_node("KnowledgeSystem")
	if ks == null or not ks.has_method("compute_preservation_pressure"):
		return {"urgent": [], "recommended": [], "stable": []}
	if settlement_id < 0:
		# Use pawn's current region as settlement proxy
		if data != null:
			var wm: Node = _root_node("WorldMemory")
			var sm: Node = _root_node("SettlementMemory")
			if wm != null and sm != null and wm.has_method("_region_key") and sm.has_method("get_center_region_for_region"):
				var rk: int = int(wm.call("_region_key", data.tile_pos.x, data.tile_pos.y))
				settlement_id = int(sm.call("get_center_region_for_region", rk))
	if settlement_id >= 0:
		return ks.call("compute_preservation_pressure", settlement_id)
	return {"urgent": [], "recommended": [], "stable": []}


static func _tick() -> int:
	var gm: Node = _root_node("GameManager")
	if gm != null:
		return int(gm.get("tick_count"))
	return 0


# --- Household Coordination Extensions ---

static func notify_household_task_complete(hid: int, job_type: int) -> void:
	if not _active_household_plans.has(hid):
		return

	var plan: Dictionary = _active_household_plans[hid]
	var tasks: Array = plan.get('tasks', [])
	var index: int = plan.get('current_task_index', 0)

	if index < tasks.size() and tasks[index] == job_type:
		plan['current_task_index'] = index + 1
		_active_household_plans[hid] = plan

		# Log the milestone
		if EventBus != null:
			EventBus.emit_signal('household_goal_progress', {
				'household_id': hid,
				'goal': plan.get('goal', 'unknown'),
				'task_index': index + 1,
				'total_tasks': tasks.size()
			})


static func get_household_plan_debug(hid: int) -> Dictionary:
	if hid < 0:
		return {}
	var plan: Dictionary = _active_household_plans.get(hid, {})
	if plan.is_empty():
		return {}
	var out: Dictionary = plan.duplicate(true)
	out["household_id"] = hid
	out["last_tick"] = int(_last_plan_tick_by_household.get(hid, -1000000))
	return out
