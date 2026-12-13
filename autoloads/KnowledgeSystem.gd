extends Node
## HEELKAWN Knowledge System - Knowledge only exists if carried by humans.
## Tracks discovery, apprenticeship, teaching, and forgetting of knowledge.

# Autoload references
@onready var WorldAI = get_node_or_null("/root/WorldAI")
@onready var WorldMemory = get_node_or_null("/root/WorldMemory")
@onready var GameManager = get_node_or_null("/root/GameManager")
func _get_pawn_spawner() -> PawnSpawner:
	var _main: Node = get_tree().get_root().get_node_or_null("Main")
	if _main == null:
		return null
	return _main.get_node_or_null("WorldViewport/PawnSpawner") as PawnSpawner

# OPTIMIZATION: Cached pawn array, updated only when pawns spawn/despawn
var _pawn_cache: Array[HeelKawnian] = []
var _pawn_cache_dirty: bool = true

enum KnowledgeType {
	FIRE_KEEPING = 0,
	FOOD_STORAGE = 1,
	TOOL_MAKING = 2,
	SEASON_READING = 3,
	SICKNESS_AVOIDANCE = 4,
	NAVIGATION = 5,
	SHELTER_BUILDING = 6,
	MEMORY_PRESERVATION = 7,
	RUIN_INTERPRETATION = 8,
	HOSPITALITY = 9,
	WINTER_SURVIVAL = 10,
	TEACHING = 11,
	# Phase 5 Expansion
	HUNTING = 12,
	FARMING = 13,
	COMBAT = 14,
	DIPLOMACY = 15,
	CRAFTING = 16,
	LEADERSHIP = 17,
	# Phase 6 Expansion
	METALLURGY = 18,      # Smithing, metalworking
	ANIMAL_HUSBANDRY = 19, # Domestication, breeding
	ARCHITECTURE = 20,     # Advanced building design
	MEDICINE = 21,         # Healing, surgery
	ASTRONOMY = 22,        # Star reading, calendars
	ENGINEERING = 23,      # Complex mechanisms
	WRITING = 24,          # Record keeping, literature
	PHILOSOPHY = 25,       # Abstract thinking, ethics
	AGRICULTURE = 26,      # Farming, crop cultivation
	FIRE = 27,             # Fire use, pyrotechnology
	WEAPON_CRAFTING = 28,  # Weapon and tool crafting
}

const KNOWLEDGE_DEGRADATION_INTERVAL_TICKS: int = 1000
const KNOWLEDGE_DEGRADATION_PHASE_OFFSET_TICKS: int = 127
const BASE_DISCOVERY_RESEARCH_POINTS: int = 3
const BASE_TEACHING_RESEARCH_POINTS: int = 2
const RESEARCH_POINT_ACCUM_INTERVAL_TICKS: int = 300
const RESEARCH_POINT_ACCUM_PHASE_OFFSET_TICKS: int = 61
const INNOVATION_CHECK_INTERVAL_TICKS: int = 500
const INNOVATION_CHECK_PHASE_OFFSET: int = 73
const RECIPE_EVOLUTION_INTERVAL_TICKS: int = 2400
const RECIPE_EVOLUTION_PHASE_OFFSET: int = 211
const MAX_EMERGENT_INNOVATION_RECIPES: int = 24

## Knowledge carriers: pawn_id -> Array[KnowledgeType]
var knowledge_carriers: Dictionary = {}

## Knowledge transmission records: who taught whom what when
var teaching_records: Array[Dictionary] = []

## Knowledge loss records: lost knowledge events
var lost_knowledge: Array[Dictionary] = []

## Rediscovery records: knowledge rediscovered after loss
var rediscovered_knowledge: Array[Dictionary] = []

## Knowledge degradation: knowledge_type -> degradation level (0.0-1.0)
var knowledge_degradation: Dictionary = {}
## settlement_id(String) -> research points (knowledge currency for TechnologySystem)
var research_points_by_settlement: Dictionary = {}

## Dormant knowledge: knowledge_type -> { last_known_location, last_practiced_tick, last_carrier_id, marker_placed }
## When the last carrier of a knowledge type dies, the knowledge enters dormant state.
## It can be rediscovered by curious/scholar pawns at the last known location.
var dormant_knowledge: Dictionary = {}

## Teaching debt: pawn_id -> { obligation_weight, last_taught_tick, knowledge_types_mastered }
## Masters who don't teach accumulate obligation weight, affecting mood and community support.
var teaching_debt: Dictionary = {}

## Knowledge genealogy: knowledge_type -> Array of { teacher_id, student_id, tick }
## Tracks the lineage of who learned from whom for each knowledge type.
var knowledge_genealogy: Dictionary = {}

## Knowledge security per settlement: settlement_id(str) -> { secure: [KnowledgeType], at_risk: [KnowledgeType], lost: [KnowledgeType] }
var knowledge_security: Dictionary = {}

## Record carriers: physical objects that store knowledge beyond death
## tile_key ("x,y") -> { knowledge_types: [KnowledgeType], inscribed_tick: int, inscriber_id: int, carrier_type: String }
var record_carriers: Dictionary = {}

## Book knowledge tracking: book_item_id -> Array[KnowledgeType]
## Maps placed books (by tile key "x,y") to the knowledge types written in them.
var book_contents: Dictionary = {}

## Literacy rate tracking: settlement_id -> { literacy_rate: float, literate_pawns: int, total_pawns: int, last_tick: int }
## Literacy rate = pawns with WRITING knowledge / total pawns in settlement
var literacy_rate_by_settlement: Dictionary = {}

## Tech diffusion tracking: settlement_id -> { known_knowledge: Array[int], diffusion_score: float, last_tick: int }
## Tracks which knowledge types are present in each settlement and calculates a diffusion score
var tech_diffusion_by_settlement: Dictionary = {}

const TEACHING_DEBT_INTERVAL_TICKS: int = 500
const LITERACY_TRACKING_INTERVAL_TICKS: int = 600
const TECH_DIFFUSION_TRACKING_INTERVAL_TICKS: int = 800
const TEACHING_DEBT_PHASE_OFFSET: int = 83
const KNOWLEDGE_SECURITY_INTERVAL_TICKS: int = 1000
const KNOWLEDGE_SECURITY_PHASE_OFFSET: int = 197
const MASTERY_XP_THRESHOLD: int = 100  # XP level at which a pawn is considered a "master"
const TEACHING_DEBT_MOOD_PENALTY: float = 0.5  # Mood reduction per 0.1 obligation weight
const REDISCOVERY_BASE_CHANCE: float = 0.05  # 5% per check at dormant location
const REDISCOVERY_CHECK_INTERVAL_TICKS: int = 200  # Check for rediscovery every 200 ticks
const REDISCOVERY_CHECK_PHASE_OFFSET: int = 47
const SCHOLAR_REDISCOVERY_BONUS: float = 0.15  # +15% chance for scholar pawns
const CURIOSITY_REDISCOVERY_BONUS: float = 0.08  # +8% per 0.1 curiosity trait
const INSCRIBE_JOB_WORK_TICKS: int = 200  # Ticks to inscribe knowledge on stone

func _ready() -> void:
	GameManager.game_tick.connect(_on_game_tick)
	_initialize_degradation()
	# OPTIMIZATION: Connect to pawn spawn/despawn for cache invalidation
	_refresh_pawn_cache()
	# Subscribe to pawn death via EventBus for settlement-level knowledge loss
	var _eb: Node = get_node_or_null("/root/EventBus")
	if _eb != null:
		_eb.subscribe(EventBus.EVENT_PAWN_DIED, self, "_on_pawn_died")

## OPTIMIZATION: Get cached pawn array, refresh only when dirty
func _get_pawns() -> Array[HeelKawnian]:
	if _pawn_cache_dirty:
		_refresh_pawn_cache()
	return _pawn_cache

func _refresh_pawn_cache() -> void:
	var pawn_spawner: PawnSpawner = _get_pawn_spawner()
	if pawn_spawner == null:
		return
	_pawn_cache = pawn_spawner.find_pawns()
	_pawn_cache_dirty = false

func _invalidate_pawn_cache() -> void:
	_pawn_cache_dirty = true

func _initialize_degradation() -> void:
	for k in KnowledgeType.values():
		knowledge_degradation[k] = 0.0

func _on_game_tick(tick: int) -> void:
	if GameManager.periodic_phase_due(tick, KNOWLEDGE_DEGRADATION_INTERVAL_TICKS, KNOWLEDGE_DEGRADATION_PHASE_OFFSET_TICKS):
		_update_knowledge_degradation()
	if GameManager.periodic_phase_due(tick, RESEARCH_POINT_ACCUM_INTERVAL_TICKS, RESEARCH_POINT_ACCUM_PHASE_OFFSET_TICKS):
		_accrue_research_points_from_knowledge_carriers()
	if GameManager.periodic_phase_due(tick, TEACHING_DEBT_INTERVAL_TICKS, TEACHING_DEBT_PHASE_OFFSET):
		_update_teaching_debt()
	if GameManager.periodic_phase_due(tick, KNOWLEDGE_SECURITY_INTERVAL_TICKS, KNOWLEDGE_SECURITY_PHASE_OFFSET):
		_update_knowledge_security()
	if GameManager.periodic_phase_due(tick, REDISCOVERY_CHECK_INTERVAL_TICKS, REDISCOVERY_CHECK_PHASE_OFFSET):
		_check_rediscovery_opportunities()
	if GameManager.periodic_phase_due(tick, 150, 73):
		_try_autonomous_teaching()
	if GameManager.periodic_phase_due(tick, INNOVATION_CHECK_INTERVAL_TICKS, INNOVATION_CHECK_PHASE_OFFSET):
		# DORMANT WORLD: Innovation checks only run after first knowledge is inscribed
		if DiscoveryGate == null or DiscoveryGate.is_unlocked("first_knowledge"):
			_check_innovation_opportunities()
	if GameManager.periodic_phase_due(tick, KNOWLEDGE_RECOVERY_INTERVAL_TICKS, KNOWLEDGE_RECOVERY_PHASE_OFFSET):
		_try_autonomous_knowledge_recovery()
	if GameManager.periodic_phase_due(tick, RECIPE_EVOLUTION_INTERVAL_TICKS, RECIPE_EVOLUTION_PHASE_OFFSET):
		if DiscoveryGate == null or DiscoveryGate.is_unlocked("first_knowledge"):
			_evolve_innovation_recipe_space(tick)

# === Knowledge Carrier Management ===

func add_knowledge_carrier(pawn_id: int, knowledge_type: KnowledgeType) -> void:
	if not knowledge_carriers.has(pawn_id):
		knowledge_carriers[pawn_id] = []
	
	var known: Array = knowledge_carriers[pawn_id]
	if not knowledge_type in known:
		known.append(knowledge_type)
		_record_knowledge_acquisition(pawn_id, knowledge_type)

func remove_knowledge_carrier(pawn_id: int, last_pos: Vector2i = Vector2i(-1, -1)) -> void:
	if knowledge_carriers.has(pawn_id):
		var known: Array = knowledge_carriers[pawn_id]
		for knowledge_type in known:
			# Record the dying carrier's location for dormant state
			_last_dying_carrier_pos = last_pos
			_last_dying_carrier_id = pawn_id
			_check_knowledge_loss(knowledge_type)
		# Emit pawn_died on EventBus for settlement-level knowledge loss checks
		# Include known types in payload so subscribers can check per-settlement loss
		var _eb: Node = get_node_or_null("/root/EventBus")
		if _eb != null:
			_eb.emit(EventBus.EVENT_PAWN_DIED, {
				"pawn_id": pawn_id,
				"tile_pos": {"x": last_pos.x, "y": last_pos.y},
				"knowledge_types": known.duplicate(),
			})
		knowledge_carriers.erase(pawn_id)
	# Remove teaching debt for dead pawn
	if teaching_debt.has(pawn_id):
		# If they died with unfulfilled obligation, record "knowledge sealed"
		var debt: Dictionary = teaching_debt[pawn_id]
		if float(debt.get("obligation_weight", 0.0)) > 0.3:
			WorldMemory.record_event({
				"type": "knowledge_sealed",
				"k": WorldMemory.Kind.TEACHING_EVENT,
				"r": WorldMemory._region_key(last_pos.x, last_pos.y) if last_pos.x >= 0 else 0,
				"t": GameManager.tick_count,
				"pawn_id": pawn_id,
				"obligation_weight": float(debt.get("obligation_weight", 0.0)),
			})
		teaching_debt.erase(pawn_id)

var _last_dying_carrier_pos: Vector2i = Vector2i(-1, -1)
var _last_dying_carrier_id: int = -1

func has_knowledge(pawn_id: int, knowledge_type: KnowledgeType) -> bool:
	if not knowledge_carriers.has(pawn_id):
		return false
	return knowledge_type in knowledge_carriers[pawn_id]

func get_carrier_count(knowledge_type: KnowledgeType) -> int:
	var count: int = 0
	for pawn_id in knowledge_carriers:
		if knowledge_type in knowledge_carriers[pawn_id]:
			count += 1
	return count

# === Discovery Mechanism ===

func discover_knowledge(pawn_id: int, knowledge_type: KnowledgeType, source_type: String = "observation") -> void:
	# HeelKawnian discovers knowledge through observation or experience
	if not has_knowledge(pawn_id, knowledge_type):
		add_knowledge_carrier(pawn_id, knowledge_type)
		_record_discovery_event(pawn_id, knowledge_type, source_type)

func attempt_discovery_from_observation(pawn_id: int, observer_tile: Vector2i, knowledge_type: KnowledgeType) -> bool:
	# Check if pawn can discover knowledge by observing nearby activity
	var nearby_carriers: Array[int] = _get_nearby_knowledge_carriers(observer_tile, knowledge_type, 10)
	
	if nearby_carriers.size() > 0:
		# Discovery chance based on proximity and observation time
		var discovery_chance: float = 0.1 * nearby_carriers.size()
		var salt: int = (
				GameManager.tick_count
				+ pawn_id * 1009
				+ observer_tile.x * 9176
				+ observer_tile.y * 131
				+ int(knowledge_type) * 37
		)
		if WorldRNG.chance_for(StringName("knowledge_discovery:%d" % int(knowledge_type)), discovery_chance, salt):
			discover_knowledge(pawn_id, knowledge_type, "observation")
			return true
	
	return false

# === Apprenticeship System ===

func start_apprenticeship(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType) -> bool:
	# Establish teaching relationship
	if not has_knowledge(teacher_id, knowledge_type):
		return false
	
	if not has_knowledge(apprentice_id, knowledge_type):
		_record_apprenticeship_start(teacher_id, apprentice_id, knowledge_type)
		return true
	
	return false

## Legacy compatibility: MemorialSystem (oral tradition) expects teach_knowledge.
## This does a deterministic “successful transmission” when the teacher has the knowledge.
## If the teacher lacks it, teaching fails silently.
func teach_knowledge(a: int, b: int, knowledge_type: KnowledgeType) -> void:
	# Compatibility teaching API.
	#
	# Different call sites use different argument order:
	# - Pawn/Pawn.gd: teach_knowledge(teacher_id, student_id, knowledge_type)
	# - MemorialSystem.gd: teach_knowledge(youth_id, elder_id, knowledge_type)
	#
	# We resolve deterministically by checking which id is actually a knowledge carrier.
	if a < 0 or b < 0:
		return
	var first_knows: bool = has_knowledge(a, knowledge_type)
	var second_knows: bool = has_knowledge(b, knowledge_type)
	if not first_knows and not second_knows:
		return  # no valid teacher
	# If both know (rare), treat `a` as teacher to keep it stable.
	var teacher_id: int = a if first_knows else b
	var apprentice_id: int = b if teacher_id == a else a
	if has_knowledge(apprentice_id, knowledge_type):
		return
	_record_apprenticeship_start(teacher_id, apprentice_id, knowledge_type)
	complete_teaching(teacher_id, apprentice_id, knowledge_type, true)

func complete_teaching(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType, success: bool) -> void:
	if success:
		if WorldRNG.chance_for(StringName("knowledge_distortion:%d:%d:%d" % [teacher_id, apprentice_id, int(knowledge_type)]), 0.18, GameManager.tick_count + teacher_id + apprentice_id + int(knowledge_type)):
			var mutated_type: KnowledgeType = _mutate_knowledge_type(knowledge_type, teacher_id, apprentice_id)
			add_knowledge_carrier(apprentice_id, mutated_type)
			_record_teaching_success(teacher_id, apprentice_id, mutated_type)
			_record_teaching_distortion(teacher_id, apprentice_id, mutated_type)
		else:
			add_knowledge_carrier(apprentice_id, knowledge_type)
			_record_teaching_success(teacher_id, apprentice_id, knowledge_type)
		# Award skill XP to the student for learning
		_award_student_xp(apprentice_id, knowledge_type)
		# Emit teaching_completed on EventBus for other systems
		var _eb: Node = get_node_or_null("/root/EventBus")
		if _eb != null:
			_eb.emit("teaching_completed", {
				"teacher_id": teacher_id,
				"student_id": apprentice_id,
				"knowledge_type": int(knowledge_type),
				"tick": GameManager.tick_count,
			})
	else:
		_record_teaching_failure(teacher_id, apprentice_id, knowledge_type)

# === Forgetting Mechanism ===

func _check_knowledge_loss(knowledge_type: KnowledgeType) -> void:
	var carrier_count: int = get_carrier_count(knowledge_type)
	
	if carrier_count == 0:
		# Check if record carriers (stones/books) still exist for this knowledge
		var has_record_safety: bool = _has_record_carrier_for_knowledge(int(knowledge_type))
		
		if has_record_safety:
			# Knowledge is degraded but not lost — records exist as safety net
			# Still mark as at-risk, but don't enter dormant state
			_record_knowledge_risk(knowledge_type, 0)
			_notify_world_ai_knowledge_risk(knowledge_type, 0)
			# Record knowledge_degraded event (not lost)
			WorldMemory.record_event({
				"type": "knowledge_degraded",
				"k": WorldMemory.Kind.TEACHING_EVENT,
				"t": GameManager.tick_count,
				"knowledge_type": int(knowledge_type),
				"reason": "no_living_carriers_but_records_exist",
				"last_carrier_id": _last_dying_carrier_id,
			})
			# Mark degradation higher when only records remain
			knowledge_degradation[int(knowledge_type)] = minf(knowledge_degradation.get(int(knowledge_type), 0.0) + 0.3, 1.0)
		else:
			# Truly lost — no living carriers AND no record carriers
			# Enter dormant state
			var last_location: Vector2i = Vector2i(-1, -1)
			var last_carrier_id: int = -1
			var last_tick: int = 0
			# Find the most recent carrier's info from lost_knowledge records
			for rec in lost_knowledge:
				if int(rec.get("knowledge_type", -1)) == int(knowledge_type):
					var rec_tick: int = int(rec.get("tick", 0))
					if rec_tick > last_tick:
						last_tick = rec_tick
						last_carrier_id = int(rec.get("last_carrier_id", -1))
						last_location = Vector2i(int(rec.get("last_x", -1)), int(rec.get("last_y", -1)))
			# Also check current dying carrier for location
			if last_carrier_id >= 0:
				# Try to get the dying pawn's last known position
				for n in _get_pawns():
					if n == null or not is_instance_valid(n):
						continue
					if not n.has_method("get"):
						continue
					var data_v: Variant = n.get("data")
					if data_v == null:
						continue
					if int(data_v.id) == last_carrier_id:
						last_location = data_v.tile_pos
						break
			dormant_knowledge[int(knowledge_type)] = {
				"last_known_location": last_location,
				"last_practiced_tick": last_tick,
				"last_carrier_id": last_carrier_id,
				"marker_placed": false,
				"truly_lost": true,
			}
			_record_knowledge_loss(knowledge_type, "no_carriers_and_no_records")
			_notify_world_ai_knowledge_loss(knowledge_type, last_location)
			# Record TRULY_LOST event for CivilizationStage and other consumers
			WorldMemory.record_event({
				"type": "knowledge_truly_lost",
				"k": WorldMemory.Kind.TEACHING_EVENT,
				"t": GameManager.tick_count,
				"knowledge_type": int(knowledge_type),
				"last_carrier_id": _last_dying_carrier_id,
				"reason": "last_living_carrier_died_without_records",
			})
			knowledge_lost.emit(int(knowledge_type), -1)
	elif carrier_count <= 2:
		# Knowledge is at risk — few carriers remain
		_record_knowledge_risk(knowledge_type, carrier_count)
		_notify_world_ai_knowledge_risk(knowledge_type, carrier_count)

func _update_knowledge_degradation() -> void:
	# Knowledge degrades over time without practice/teaching
	for knowledge_type in knowledge_degradation:
		var carrier_count: int = get_carrier_count(knowledge_type)
		var teaching_count: int = _count_recent_teaching(knowledge_type, 5000)
		
		# Degradation increases when few carriers and little teaching
		if carrier_count <= 3 and teaching_count == 0:
			knowledge_degradation[knowledge_type] = min(knowledge_degradation[knowledge_type] + 0.05, 1.0)
		elif carrier_count > 5 or teaching_count > 0:
			knowledge_degradation[knowledge_type] = max(knowledge_degradation[knowledge_type] - 0.02, 0.0)

func rediscover_knowledge(pawn_id: int, knowledge_type: KnowledgeType, method: String = "rediscovery") -> void:
	# Knowledge rediscovered after being lost
	if not has_knowledge(pawn_id, knowledge_type):
		add_knowledge_carrier(pawn_id, knowledge_type)
		_record_rediscovery(pawn_id, knowledge_type, method)


# === Knowledge Rediscovery (Phase 5: Knowledge Ecology) ===

func _check_rediscovery_opportunities() -> void:
	# Check for pawns near dormant knowledge locations who might rediscover lost knowledge
	if dormant_knowledge.is_empty():
		return

	var ps: PawnSpawner = _get_pawn_spawner()
	if ps == null:
		return

	# Check each dormant knowledge type
	for kt_key in dormant_knowledge:
		var kt: KnowledgeType = KnowledgeType.values()[kt_key]
		var dk: Dictionary = dormant_knowledge[kt_key]
		var last_pos: Vector2i = dk.get("last_known_location", Vector2i(-1, -1))
		if last_pos.x < 0:
			continue

		# Find pawns near the dormant knowledge location
		for p in ps.pawns:
			if p == null or not is_instance_valid(p) or p.data == null:
				continue

			# Check if pawn is near the dormant knowledge location
			var dist: int = abs(p.data.tile_pos.x - last_pos.x) + abs(p.data.tile_pos.y - last_pos.y)
			if dist <= 10:  # Within 10 tiles
				# Calculate rediscovery chance
				var chance: float = REDISCOVERY_BASE_CHANCE

				# Scholar profession bonus
				if p.data.current_profession == p.data.Profession.SCHOLAR:
					chance += SCHOLAR_REDISCOVERY_BONUS

				# Curiosity trait bonus
				if p.data.has("openness"):
					chance += float(p.data.openness) * CURIOSITY_REDISCOVERY_BONUS

				# Roll for rediscovery
				var salt: int = (
					GameManager.tick_count +
					int(p.data.id) * 1009 +
					last_pos.x * 9176 +
					last_pos.y * 131 +
					int(kt) * 37
				)
				if WorldRNG.chance_for(StringName("knowledge_rediscover:%d" % int(kt)), chance, salt):
					rediscover_knowledge(int(p.data.id), kt, "rediscovery")
					break  # One rediscovery per check


## Autonomous teaching: periodically find master+apprentice pairs in proximity
## and initiate knowledge transfer. This ensures knowledge spreads without
## requiring explicit player or pawn triggers.
func _try_autonomous_teaching() -> void:
	var pawns: Array[HeelKawnian] = _get_pawns()
	if pawns.size() < 2:
		return
	
	# Build a map of pawn_id -> tile for distance checks
	var pawn_tiles: Dictionary = {}
	for p in pawns:
		if is_instance_valid(p) and "data" in p:
			pawn_tiles[int(p.data.id)] = p.data.tile_pos
	
	# For each knowledge type, find masters and potential apprentices
	for kt in KnowledgeType.values():
		var carriers: Array[int] = []
		for pawn_id in knowledge_carriers:
			if kt in knowledge_carriers[pawn_id]:
				carriers.append(pawn_id)
		
		if carriers.is_empty():
			continue
		
		# Find pawns who don't know this knowledge but are near a carrier
		for p in pawns:
			if not is_instance_valid(p) or not ("data" in p):
				continue
			var pawn_id: int = int(p.data.id)
			if has_knowledge(pawn_id, kt):
				continue  # Already knows it
			
			var pawn_tile: Vector2i = p.data.tile_pos
			var nearest_carrier: int = -1
			var nearest_dist: int = 9999
			
			for carrier_id in carriers:
				if carrier_id in pawn_tiles:
					var carrier_tile: Vector2i = pawn_tiles[carrier_id]
					var dist: int = absi(carrier_tile.x - pawn_tile.x) + absi(carrier_tile.y - pawn_tile.y)
					if dist < nearest_dist and dist <= 8:  # Within 8 tiles
						nearest_dist = dist
						nearest_carrier = carrier_id
			
			if nearest_carrier >= 0:
				# Deterministic chance based on tick and pawn ids
				var teach_chance: float = 0.15  # 15% per check
				if WorldRNG.chance_for(StringName("auto_teach:%d:%d:%d" % [nearest_carrier, pawn_id, int(kt)]), teach_chance, GameManager.tick_count + pawn_id):
					teach_knowledge(nearest_carrier, pawn_id, kt)
					if GameManager.verbose_logs():
						print("[KnowledgeSystem] Autonomous teaching: pawn %d → %d, type %d" % [nearest_carrier, pawn_id, int(kt)])
					break  # One teaching per check to avoid spam


# === Record Carriers (Phase 5: Knowledge Preservation) ===

func inscribe_knowledge_on_stone(tile: Vector2i, knowledge_types: Array, inscriber_id: int, carrier_type: String = "knowledge_stone", last_words: String = "") -> void:
	# Inscribe knowledge onto a physical record carrier (stone, grave, ledger)
	var tile_key: String = "%d,%d" % [tile.x, tile.y]
	record_carriers[tile_key] = {
		"knowledge_types": knowledge_types.duplicate(),
		"inscribed_tick": GameManager.tick_count,
		"inscriber_id": inscriber_id,
		"carrier_type": carrier_type,
		"last_words": last_words,
	}
	# Record inscription event
	WorldMemory.record_event({
		"type": "knowledge_inscribed",
		"tile": {"x": tile.x, "y": tile.y},
		"knowledge_types": knowledge_types,
		"inscriber_id": inscriber_id,
		"carrier_type": carrier_type,
		"tick": GameManager.tick_count
	})
	
	# TEXT-RICH: Spawn interactive knowledge stone in world
	_spawn_knowledge_stone(tile, knowledge_types, inscriber_id, carrier_type)
	
	# TEXT-RICH: Show knowledge inscription notification
	var event_overlay: Node = get_node_or_null("/root/EventNotificationOverlay")
	if event_overlay != null and event_overlay.has_method("notify_knowledge_inscribed"):
		# Get pawn name
		var pawn_name: String = "Unknown"
		var ps: Node = _get_pawn_spawner()
		if ps != null and ps.has_method("pawn_data_for_id"):
			var pawn_data: HeelKawnianData = ps.call("pawn_data_for_id", inscriber_id)
			if pawn_data != null:
				pawn_name = pawn_data.display_name
		event_overlay.call("notify_knowledge_inscribed", pawn_name, knowledge_types)


# ==================== Interactive Knowledge Stone Spawning ====================

func _spawn_knowledge_stone(tile: Vector2i, knowledge_types: Array, inscriber_id: int, carrier_type: String) -> void:
	var main_node: Node = get_node_or_null("/root/Main")
	if main_node == null:
		return
	
	# Check if World node exists
	var world_node: Node = main_node.get_node_or_null("World")
	if world_node == null:
		return
	
	# Load knowledge stone scene or create from script
	var stone_script: GDScript = load("res://scripts/world/KnowledgeStone.gd")
	if stone_script == null:
		return
	
	# Create stone instance
	var stone: Node2D = Node2D.new()
	stone.set_script(stone_script)
	
	# Set stone data
	if stone.has_method("set_data"):
		stone.call("set_data", {
			"tile_pos": tile,
			"carrier_type": carrier_type,
			"inscriber_id": inscriber_id,
			"inscribed_tick": GameManager.tick_count,
			"knowledge_types": knowledge_types
		})
	
	# Add to world
	world_node.add_child(stone)


func read_knowledge_from_stone(pawn_id: int, tile: Vector2i) -> Array:
	# HeelKawnian reads knowledge from a record carrier, gaining any knowledge they don't have
	var tile_key: String = "%d,%d" % [tile.x, tile.y]
	if not record_carriers.has(tile_key):
		return []
	
	var carrier: Dictionary = record_carriers[tile_key]
	var gained: Array = []
	for kt in carrier.get("knowledge_types", []):
		if not has_knowledge(pawn_id, kt):
			add_knowledge_carrier(pawn_id, kt)
			gained.append(kt)
	
	if not gained.is_empty():
		# Record reading event
		WorldMemory.record_event({
			"type": "knowledge_read",
			"pawn_id": pawn_id,
			"tile": {"x": tile.x, "y": tile.y},
			"gained_knowledge": gained,
			"tick": GameManager.tick_count
		})
		
		# TEXT-RICH: Show knowledge reading notification
		var event_overlay: Node = get_node_or_null("/root/EventNotificationOverlay")
		if event_overlay != null and event_overlay.has_method("notify_knowledge_read"):
			event_overlay.call("notify_knowledge_read", pawn_id, gained.size())
	
	return gained

func get_record_carrier_at(tile: Vector2i) -> Dictionary:
	var tile_key: String = "%d,%d" % [tile.x, tile.y]
	return record_carriers.get(tile_key, {})

func has_record_carrier(tile: Vector2i) -> bool:
	var tile_key: String = "%d,%d" % [tile.x, tile.y]
	return record_carriers.has(tile_key)


# ==================== TEXT-RICH: Knowledge Stone Reader ====================

## Get full readable text for a knowledge stone.
func get_knowledge_stone_text(tile: Vector2i) -> String:
	var carrier: Dictionary = get_record_carrier_at(tile)
	if carrier.is_empty():
		return "[color=#666666]This stone bears no inscriptions.[/color]"
	
	var text: String = ""
	var carrier_type: String = str(carrier.get("carrier_type", "stone"))
	var inscriber_id: int = int(carrier.get("inscriber_id", -1))
	var inscribed_tick: int = int(carrier.get("inscribed_tick", 0))
	var knowledge_types: Array = carrier.get("knowledge_types", [])
	
	# Header based on carrier type
	match carrier_type:
		"grave_marker":
			text += "[color=#FF6B6B][b]━━━ GRAVE MARKER ━━━[/b][/color]\n\n"
		"knowledge_stone":
			text += "[color=#B084CC][b]━━━ KNOWLEDGE STONE ━━━[/b][/color]\n\n"
		"ledger_stone":
			text += "[color=#FFD166][b]━━━ LEDGER STONE ━━━[/b][/color]\n\n"
		_:
			text += "[color=#888888][b]━━━ INSCRIBED STONE ━━━[/b][/color]\n\n"
	
	# Get inscriber name
	var inscriber_name: String = "Unknown"
	var ps: Node = _get_pawn_spawner()
	if ps != null and ps.has_method("pawn_data_for_id"):
		var pawn_data: HeelKawnianData = ps.call("pawn_data_for_id", inscriber_id)
		if pawn_data != null:
			inscriber_name = pawn_data.display_name
	
	# Inscription info
	var years_ago: int = (GameManager.tick_count - inscribed_tick) / 360
	if years_ago > 0:
		text += "[color=#888888]Inscribed by %s, %d year%s ago[/color]\n\n" % [inscriber_name, years_ago, "s" if years_ago > 1 else ""]
	else:
		text += "[color=#888888]Inscribed by %s, recently[/color]\n\n" % inscriber_name
	
	# Knowledge types inscribed
	text += "[color=#B084CC][b]PRESERVED KNOWLEDGE:[/b][/color]\n"
	if knowledge_types.is_empty():
		text += "  [color=#666666]No knowledge types recorded[/color]\n"
	else:
		for kt in knowledge_types:
			var kt_name: String = _get_knowledge_type_name(int(kt))
			text += "  • %s\n" % kt_name
	
	text += "\n"
	
	# Epitaph based on carrier type
	var last_words: String = str(carrier.get("last_words", ""))
	match carrier_type:
		"grave_marker":
			text += "[color=#888888]\"Here rests %s. Their memory endures.\"[/color]\n" % inscriber_name
			if not last_words.is_empty():
				text += "\n[color=#FF6B6B][i]\"%s\"[/i][/color]" % last_words
		"knowledge_stone":
			text += "[color=#888888]\"Knowledge preserved, that it might not be lost.\"[/color]"
		"ledger_stone":
			text += "[color=#888888]\"Recorded for those who come after.\"[/color]"
		_:
			text += "[color=#888888]\"A mark upon the world.\"[/color]"
	
	return text


## Get knowledge type name from enum value.
func _get_knowledge_type_name(kt: int) -> String:
	match kt:
		0: return "Fire Keeping"
		1: return "Food Storage"
		2: return "Tool Making"
		3: return "Season Reading"
		4: return "Sickness Avoidance"
		5: return "Navigation"
		6: return "Shelter Building"
		7: return "Memory Preservation"
		8: return "Ruin Interpretation"
		9: return "Hospitality"
		10: return "Winter Survival"
		11: return "Teaching"
		12: return "Hunting"
		13: return "Farming"
		14: return "Combat"
		15: return "Diplomacy"
		16: return "Crafting"
		17: return "Leadership"
		18: return "Metallurgy"
		19: return "Animal Husbandry"
		20: return "Architecture"
		21: return "Medicine"
		22: return "Astronomy"
		23: return "Engineering"
		24: return "Writing"
		25: return "Philosophy"
		_: return "Unknown Knowledge #%d" % kt

# === Helper Functions ===

## Find ruined/abandoned settlements near a tile within [param radius] tiles.
func get_echo_ruins_near(tile: Vector2i, radius: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var sm: Node = get_node_or_null("/root/SettlementMemory")
	if sm == null:
		return result
	if not sm.has_method("get_settlements"):
		return result
	if not sm.has_method("get_state_at_region"):
		return result
	var settlements: Array = sm.get_settlements()
	for st in settlements:
		if not (st is Dictionary):
			continue
		var d: Dictionary = st as Dictionary
		var state: String = str(d.get("state", ""))
		if state != "abandoned" and state != "permanently_abandoned":
			continue
		var center_rk: int = int(d.get("center_region", -1))
		if center_rk < 0:
			continue
		var sp: Node = get_node_or_null("/root/SettlementPlanner")
		var center_tile: Vector2i = Vector2i.ZERO
		if sp != null and sp.has_method("_center_tile_of_region_key"):
			center_tile = sp._center_tile_of_region_key(center_rk)
		var dist: float = Vector2i(tile - center_tile).length()
		if dist <= float(radius):
			result.append({
				"center_region": center_rk,
				"name": str(d.get("name", "Ruins")),
				"state": state,
				"position": center_tile,
				"distance": int(dist),
			})
	return result


func _get_nearby_knowledge_carriers(tile: Vector2i, knowledge_type: KnowledgeType, radius: int) -> Array[int]:
	var nearby: Array[int] = []
	var pawn_spawner: Node = _get_pawn_spawner()
	
	for pawn_id in knowledge_carriers:
		if knowledge_type in knowledge_carriers[pawn_id]:
			# Get pawn tile position from PawnSpawner if available
			if pawn_spawner != null and pawn_spawner.has_method("get_pawn_by_id"):
				var pawn: Node = pawn_spawner.call("get_pawn_by_id", pawn_id)
				if pawn != null and is_instance_valid(pawn) and "data" in pawn:
					var pawn_tile: Vector2i = pawn.data.tile_pos
					var dist: int = absi(pawn_tile.x - tile.x) + absi(pawn_tile.y - tile.y)
					if dist <= radius:
						nearby.append(pawn_id)
			else:
				# Fallback: include all carriers if we can't check distance
				nearby.append(pawn_id)
	
	return nearby

func _count_recent_teaching(knowledge_type: KnowledgeType, within_ticks: int) -> int:
	var count: int = 0
	var current_tick: int = GameManager.tick_count
	
	for record in teaching_records:
		if record.get("knowledge_type") == knowledge_type:
			var record_tick: int = record.get("tick", 0)
			if current_tick - record_tick <= within_ticks:
				count += 1
	
	return count

func _notify_world_ai_knowledge_loss(knowledge_type: KnowledgeType, last_location: Vector2i = Vector2i(-1, -1)) -> void:
	# Notify WorldAI of knowledge loss to update neural network.
	# last_location lets the loss event carry the region whose community lost
	# the knowledge, so the emergence detector can attribute the NOTICE phase
	# to living pawns there (the dying carrier cannot act or teach).
	if WorldAI != null and WorldAI.has_method("on_knowledge_lost"):
		WorldAI.on_knowledge_lost(knowledge_type, last_location)

func _notify_world_ai_knowledge_risk(knowledge_type: KnowledgeType, carrier_count: int) -> void:
	# Notify WorldAI of knowledge risk to update neural network
	if WorldAI != null and WorldAI.has_method("on_knowledge_at_risk"):
		WorldAI.on_knowledge_at_risk(knowledge_type, carrier_count)

# === Event Recording ===

## EventBus handler: fired when a pawn dies.
## Checks settlement-level knowledge loss (distinct from global _check_knowledge_loss).
func _on_pawn_died(payload: Dictionary) -> void:
	var pawn_id: int = int(payload.get("pawn_id", -1))
	if pawn_id < 0:
		return
	var tile_v: Dictionary = payload.get("tile_pos", {})
	var last_pos: Vector2i = Vector2i(int(tile_v.get("x", -1)), int(tile_v.get("y", -1)))
	var knowledge_types: Array = payload.get("knowledge_types", [])
	if knowledge_types.is_empty():
		return
	# Determine settlement of the deceased
	var settlement_id: int = -1
	if last_pos.x >= 0 and SettlementMemory != null:
		var rk: int = WorldMemory._region_key(last_pos.x, last_pos.y)
		settlement_id = SettlementMemory.get_center_region_for_region(rk)
	if settlement_id < 0:
		return  # No settlement association
	# Check each knowledge type the deceased carried for settlement-level loss
	for kt in knowledge_types:
		var kt_int: int = int(kt)
		if _count_settlement_carriers(kt_int, settlement_id) == 0:
			# This knowledge is now lost in this settlement
			_mark_settlement_knowledge_lost(kt_int, settlement_id)


## Count how many living carriers of a knowledge type exist in a settlement.
func _count_settlement_carriers(knowledge_type: int, settlement_id: int) -> int:
	var count: int = 0
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		var pid: int = int(data_v.id)
		if not knowledge_carriers.has(pid):
			continue
		if not (knowledge_type in knowledge_carriers[pid]):
			continue
		var pos: Vector2i = data_v.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y)
		var pawn_sid: int = SettlementMemory.get_center_region_for_region(rk) if SettlementMemory != null else -1
		if pawn_sid == settlement_id:
			count += 1
	return count


## Mark a knowledge type as lost/dormant within a specific settlement.
func _mark_settlement_knowledge_lost(knowledge_type: int, settlement_id: int) -> void:
	var sid_key: String = str(settlement_id)
	# Update knowledge_security registry
	if not knowledge_security.has(sid_key):
		knowledge_security[sid_key] = {"secure": [], "at_risk": [], "lost": []}
	var sec: Dictionary = knowledge_security[sid_key]
	var lost_arr: Array = sec.get("lost", [])
	if not (knowledge_type in lost_arr):
		lost_arr.append(knowledge_type)
	sec["lost"] = lost_arr
	# Remove from secure/at_risk if present
	var secure_arr: Array = sec.get("secure", [])
	secure_arr.erase(knowledge_type)
	sec["secure"] = secure_arr
	var risk_arr: Array = sec.get("at_risk", [])
	risk_arr.erase(knowledge_type)
	sec["at_risk"] = risk_arr
	# Record KNOWLEDGE_LOST event in WorldMemory
	WorldMemory.record_event({
		"type": "KNOWLEDGE_LOST",
		"k": WorldMemory.Kind.TEACHING_EVENT,
		"r": settlement_id,
		"t": GameManager.tick_count,
		"knowledge_type": knowledge_type,
		"settlement_id": settlement_id,
		"reason": "last_settlement_carrier_died",
	})
	# Emit signal for CivilizationStage to consume
	knowledge_lost.emit(knowledge_type, settlement_id)

func _record_knowledge_acquisition(pawn_id: int, knowledge_type: KnowledgeType) -> void:
	var event: Dictionary = {
		"type": "knowledge_acquisition",
		"pawn_id": pawn_id,
		"knowledge_type": knowledge_type,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)

func _record_discovery_event(pawn_id: int, knowledge_type: KnowledgeType, source: String) -> void:
	var event: Dictionary = {
		"type": "knowledge_discovery",
		"pawn_id": pawn_id,
		"knowledge_type": knowledge_type,
		"source": source,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)
	_add_research_points_for_pawn(pawn_id, BASE_DISCOVERY_RESEARCH_POINTS, "discovery")

func _record_apprenticeship_start(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType) -> void:
	var event: Dictionary = {
		"type": "apprenticeship_start",
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)

func _record_teaching_success(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType) -> void:
	var record: Dictionary = {
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"success": true,
		"tick": GameManager.tick_count
	}
	teaching_records.append(record)
	
	var event: Dictionary = {
		"type": "teaching_success",
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)
	_add_research_points_for_pawn(teacher_id, BASE_TEACHING_RESEARCH_POINTS, "teaching_success")
	# Teaching debt: successful teaching reduces obligation
	on_teaching_success(teacher_id, int(knowledge_type))

func _record_teaching_failure(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType) -> void:
	var record: Dictionary = {
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"success": false,
		"tick": GameManager.tick_count
	}
	teaching_records.append(record)
	
	var event: Dictionary = {
		"type": "teaching_failure",
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)

func _record_teaching_distortion(teacher_id: int, apprentice_id: int, knowledge_type: KnowledgeType) -> void:
	var note: String = _teaching_distortion_phrase(knowledge_type, teacher_id, apprentice_id)
	var record: Dictionary = {
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"success": true,
		"distorted": true,
		"distortion": note,
		"tick": GameManager.tick_count
	}
	teaching_records.append(record)
	if not knowledge_genealogy.has(knowledge_type):
		knowledge_genealogy[knowledge_type] = []
	knowledge_genealogy[knowledge_type].append({
		"teacher_id": teacher_id,
		"student_id": apprentice_id,
		"tick": GameManager.tick_count,
		"distorted": true,
		"distortion": note,
	})
	WorldMemory.record_event({
		"type": "teaching_distortion",
		"teacher_id": teacher_id,
		"apprentice_id": apprentice_id,
		"knowledge_type": knowledge_type,
		"distortion": note,
		"tick": GameManager.tick_count,
	})

func _teaching_distortion_phrase(knowledge_type: KnowledgeType, teacher_id: int, apprentice_id: int) -> String:
	var settlement_culture: String = "generic"
	var sid: int = _settlement_id_for_pawn(teacher_id)
	if sid >= 0 and SettlementMemory != null:
		var profile: Dictionary = SettlementMemory.get_settlement_profile(sid)
		settlement_culture = str(profile.get("culture_name", "generic"))
	var phrases: Array[String] = []
	match settlement_culture:
		"defensive":
			phrases = [
				"retold as a warning against outsiders",
				"spoken only in whispers near the walls",
				"twisted by fear of the unknown",
				"remembered with clenched fists",
				"passed down as a cautionary tale",
			]
		"open":
			phrases = [
				"embellished with generous detail",
				"shared freely with newcomers",
				"made warmer in the retelling",
				"expanded to include everyone's version",
				"softened by kindness",
			]
		"cautious":
			phrases = [
				"measured and carefully pruned",
				"hedged with uncertainty",
				"qualified with 'perhaps' and 'maybe'",
				"preserved but doubted",
				"held back for the right ears",
			]
		_:
			phrases = [
				"retold with sharper edges",
				"remembered as a warning",
				"folded into ritual language",
				"shifted by the listener's fear",
				"made gentler for the child",
			]
	var idx: int = abs(int(teacher_id) * 17 + int(apprentice_id) * 11 + int(knowledge_type) * 7 + GameManager.tick_count) % phrases.size()
	return str(phrases[idx])

func _mutate_knowledge_type(kt: KnowledgeType, teacher_id: int, apprentice_id: int) -> KnowledgeType:
	var seed_val: int = absi(teacher_id * 1009 + apprentice_id * 131 + int(kt) * 37 + GameManager.tick_count)
	var roll: int = seed_val % 100
	
	# 10% chance to shift to adjacent enum value
	if roll < 10:
		var values: Array = KnowledgeType.values()
		var idx: int = int(kt)
		var adj_idx: int = idx + (1 if (seed_val % 2) == 0 else -1)
		adj_idx = clampi(adj_idx, 0, values.size() - 1)
		if adj_idx != idx:
			return values[adj_idx] as KnowledgeType
	
	# 5% chance to shift to semantically related type
	if roll < 15:
		var semantic_map: Dictionary = {
			KnowledgeType.FIRE_KEEPING: KnowledgeType.FOOD_STORAGE,
			KnowledgeType.FOOD_STORAGE: KnowledgeType.FARMING,
			KnowledgeType.FARMING: KnowledgeType.FOOD_STORAGE,
			KnowledgeType.TOOL_MAKING: KnowledgeType.CRAFTING,
			KnowledgeType.CRAFTING: KnowledgeType.TOOL_MAKING,
			KnowledgeType.SEASON_READING: KnowledgeType.ASTRONOMY,
			KnowledgeType.ASTRONOMY: KnowledgeType.SEASON_READING,
			KnowledgeType.SICKNESS_AVOIDANCE: KnowledgeType.MEDICINE,
			KnowledgeType.MEDICINE: KnowledgeType.SICKNESS_AVOIDANCE,
			KnowledgeType.SHELTER_BUILDING: KnowledgeType.ARCHITECTURE,
			KnowledgeType.ARCHITECTURE: KnowledgeType.SHELTER_BUILDING,
			KnowledgeType.COMBAT: KnowledgeType.HUNTING,
			KnowledgeType.HUNTING: KnowledgeType.COMBAT,
			KnowledgeType.MEMORY_PRESERVATION: KnowledgeType.WRITING,
			KnowledgeType.WRITING: KnowledgeType.MEMORY_PRESERVATION,
			KnowledgeType.NAVIGATION: KnowledgeType.ASTRONOMY,
			KnowledgeType.DIPLOMACY: KnowledgeType.HOSPITALITY,
			KnowledgeType.HOSPITALITY: KnowledgeType.DIPLOMACY,
			KnowledgeType.METALLURGY: KnowledgeType.ENGINEERING,
			KnowledgeType.ENGINEERING: KnowledgeType.METALLURGY,
		}
		if semantic_map.has(kt):
			return semantic_map[kt] as KnowledgeType
	
	return kt

func _record_knowledge_loss(knowledge_type: KnowledgeType, reason: String) -> void:
	var record: Dictionary = {
		"knowledge_type": knowledge_type,
		"reason": reason,
		"tick": GameManager.tick_count,
		"last_carrier_id": _last_dying_carrier_id,
		"last_x": _last_dying_carrier_pos.x,
		"last_y": _last_dying_carrier_pos.y,
	}
	lost_knowledge.append(record)
	
	var rk: int = 0
	if _last_dying_carrier_pos.x >= 0:
		rk = WorldMemory._region_key(_last_dying_carrier_pos.x, _last_dying_carrier_pos.y)
	var event: Dictionary = {
		"type": "knowledge_loss",
		"k": WorldMemory.Kind.TEACHING_EVENT,
		"r": rk,
		"t": GameManager.tick_count,
		"knowledge_type": knowledge_type,
		"reason": reason,
		"last_carrier_id": _last_dying_carrier_id,
	}
	WorldMemory.record_event(event)


# === Public Query Functions ===

func get_total_carrier_count() -> int:
	return knowledge_carriers.size()

func get_total_knowledge_count() -> int:
	var total: int = 0
	for carrier_id in knowledge_carriers:
		var knowledge: Array = knowledge_carriers[carrier_id]
		total += knowledge.size()
	return total

func _record_knowledge_risk(knowledge_type: KnowledgeType, carrier_count: int) -> void:
	var event: Dictionary = {
		"type": "knowledge_risk",
		"knowledge_type": knowledge_type,
		"carrier_count": carrier_count,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)

func _record_rediscovery(pawn_id: int, knowledge_type: KnowledgeType, method: String) -> void:
	var record: Dictionary = {
		"pawn_id": pawn_id,
		"knowledge_type": knowledge_type,
		"method": method,
		"tick": GameManager.tick_count
	}
	rediscovered_knowledge.append(record)
	
	var event: Dictionary = {
		"type": "knowledge_rediscovery",
		"pawn_id": pawn_id,
		"knowledge_type": knowledge_type,
		"method": method,
		"tick": GameManager.tick_count
	}
	WorldMemory.record_event(event)

# === Public Interface ===

func get_knowledge_status() -> Dictionary:
	var status: Dictionary = {}
	
	for k in KnowledgeType.values():
		status[KnowledgeType.keys()[k]] = {
			"carriers": get_carrier_count(k),
			"degradation": knowledge_degradation.get(k, 0.0),
			"lost": _is_knowledge_lost(k)
		}
	
	return status

func _is_knowledge_lost(knowledge_type: KnowledgeType) -> bool:
	return get_carrier_count(knowledge_type) == 0

func get_pawn_knowledge(pawn_id: int) -> Array:
	if knowledge_carriers.has(pawn_id):
		return knowledge_carriers[pawn_id]
	return []


func get_at_risk_knowledge_types(max_carriers: int = 1) -> Array:
	var out: Array = []
	for k in KnowledgeType.values():
		var carriers: int = get_carrier_count(k)
		if carriers > 0 and carriers <= max_carriers:
			out.append(k)
	return out

func clear() -> void:
	knowledge_carriers.clear()
	teaching_records.clear()
	lost_knowledge.clear()
	rediscovered_knowledge.clear()
	research_points_by_settlement.clear()
	dormant_knowledge.clear()
	teaching_debt.clear()
	knowledge_genealogy.clear()
	knowledge_security.clear()
	book_contents.clear()
	_initialize_degradation()


# === Teaching Debt System ===

## Update teaching debt for all masters. Masters who don't teach accumulate
## obligation weight, which reduces mood and community support.
func _update_teaching_debt() -> void:
	var tick: int = GameManager.tick_count
	# Scan all living pawns for mastery-level skills
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		var pid: int = int(data_v.id)
		# Check if this pawn carries any knowledge (is a carrier = potential master)
		if not knowledge_carriers.has(pid):
			continue
		var known: Array = knowledge_carriers[pid]
		if known.is_empty():
			continue
		# Initialize debt tracking if new
		if not teaching_debt.has(pid):
			teaching_debt[pid] = {
				"obligation_weight": 0.0,
				"last_taught_tick": -1,
				"knowledge_types_mastered": known.size(),
			}
		var debt: Dictionary = teaching_debt[pid]
		# Update mastered count
		debt["knowledge_types_mastered"] = known.size()
		# Check if they've taught recently
		var last_taught: int = int(debt.get("last_taught_tick", -1))
		var ticks_since_teaching: int = tick - last_taught if last_taught >= 0 else 9999
		# Obligation increases if they haven't taught in 2000+ ticks
		if ticks_since_teaching > 2000 and known.size() >= 1:
			var increment: float = 0.02 * float(known.size())  # More knowledge = more obligation
			debt["obligation_weight"] = minf(float(debt.get("obligation_weight", 0.0)) + increment, 1.0)
		elif ticks_since_teaching <= 500:
			# Recent teaching reduces obligation
			debt["obligation_weight"] = maxf(float(debt.get("obligation_weight", 0.0)) - 0.05, 0.0)
		# Apply mood penalty from obligation weight
		var mood_penalty: float = float(debt.get("obligation_weight", 0.0)) * TEACHING_DEBT_MOOD_PENALTY
		if mood_penalty > 0.1:
			data_v.mood = maxf(data_v.mood - mood_penalty, 0.0)
			# Record teaching debt penalty in WorldMemory for chronicle visibility
			var was_penalized: bool = bool(debt.get("penalty_recorded", false))
			if not was_penalized and float(debt.get("obligation_weight", 0.0)) >= 0.3:
				debt["penalty_recorded"] = true
				WorldMemory.record_event({
					"type": "teaching_debt_penalty",
					"pawn_id": pid,
					"obligation_weight": float(debt.get("obligation_weight", 0.0)),
					"mood_penalty": mood_penalty,
					"tick": GameManager.tick_count,
				})


## Record that a pawn taught successfully (reduces their debt)
func on_teaching_success(teacher_id: int, knowledge_type: int) -> void:
	if teaching_debt.has(teacher_id):
		teaching_debt[teacher_id]["last_taught_tick"] = GameManager.tick_count
		teaching_debt[teacher_id]["obligation_weight"] = maxf(
			float(teaching_debt[teacher_id].get("obligation_weight", 0.0)) - 0.15, 0.0)
		# Reset penalty flag when obligation is reduced below threshold
		if float(teaching_debt[teacher_id].get("obligation_weight", 0.0)) < 0.3:
			teaching_debt[teacher_id]["penalty_recorded"] = false
	# Record genealogy
	if not knowledge_genealogy.has(knowledge_type):
		knowledge_genealogy[knowledge_type] = []
	# Find the student from the most recent teaching record
	for rec in teaching_records:
		if int(rec.get("teacher_id", -1)) == teacher_id and int(rec.get("knowledge_type", -1)) == knowledge_type:
			knowledge_genealogy[knowledge_type].append({
				"teacher_id": teacher_id,
				"student_id": int(rec.get("apprentice_id", -1)),
				"tick": int(rec.get("tick", 0)),
			})
			break


# === Student XP Award ===

## Award skill XP to a student who just learned a knowledge type.
func _award_student_xp(student_id: int, knowledge_type: KnowledgeType) -> void:
	var skill: int = _skill_for_knowledge_type(knowledge_type)
	if skill < 0:
		return
	var student_data: HeelKawnianData = _get_pawn_data_by_id(student_id)
	if student_data == null:
		return
	student_data.add_skill_xp(skill, HeelKawnianData.XP_PER_WORK_TICK * 3.0)


## Map a KnowledgeType to the closest HeelKawnianData.Skill.
## Returns -1 if no meaningful mapping exists.
func _skill_for_knowledge_type(kt: KnowledgeType) -> int:
	match kt:
		KnowledgeType.FIRE_KEEPING, KnowledgeType.SHELTER_BUILDING, \
		KnowledgeType.TOOL_MAKING, KnowledgeType.CRAFTING, \
		KnowledgeType.ARCHITECTURE, KnowledgeType.ENGINEERING, \
		KnowledgeType.WRITING, KnowledgeType.MEMORY_PRESERVATION:
			return HeelKawnianData.Skill.BUILDING
		KnowledgeType.FOOD_STORAGE, KnowledgeType.SEASON_READING, \
		KnowledgeType.SICKNESS_AVOIDANCE, KnowledgeType.NAVIGATION, \
		KnowledgeType.HOSPITALITY, KnowledgeType.WINTER_SURVIVAL, \
		KnowledgeType.FARMING, KnowledgeType.ANIMAL_HUSBANDRY, \
		KnowledgeType.MEDICINE, KnowledgeType.ASTRONOMY:
			return HeelKawnianData.Skill.FORAGING
		KnowledgeType.HUNTING, KnowledgeType.COMBAT:
			return HeelKawnianData.Skill.HUNTING
		KnowledgeType.METALLURGY:
			return HeelKawnianData.Skill.MINING
		KnowledgeType.TEACHING, KnowledgeType.RUIN_INTERPRETATION, \
		KnowledgeType.DIPLOMACY, KnowledgeType.LEADERSHIP, \
		KnowledgeType.PHILOSOPHY:
			return HeelKawnianData.Skill.BUILDING  # Scholarship/leadership → building (same as TEACH_SKILL job)
	return -1


# === Knowledge Security ===

## Update knowledge security per settlement: which skills are secure, at-risk, or lost.
func _update_knowledge_security() -> void:
	knowledge_security.clear()
	# Count carriers per knowledge type per settlement
	var carriers_by_settlement: Dictionary = {}  # settlement_id(str) -> { knowledge_type -> count }
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		var pid: int = int(data_v.id)
		if not knowledge_carriers.has(pid):
			continue
		var pos: Vector2i = data_v.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y)
		var sid: int = SettlementMemory.get_center_region_for_region(rk)
		if sid < 0:
			continue
		var sid_key: String = str(sid)
		if not carriers_by_settlement.has(sid_key):
			carriers_by_settlement[sid_key] = {}
		for kt in knowledge_carriers[pid]:
			var kt_key: String = str(kt)
			carriers_by_settlement[sid_key][kt_key] = int(carriers_by_settlement[sid_key].get(kt_key, 0)) + 1
	# Classify each settlement's knowledge
	for sid_key in carriers_by_settlement.keys():
		var secure: Array = []
		var at_risk: Array = []
		var lost: Array = []
		var settlement_carriers: Dictionary = carriers_by_settlement[sid_key]
		for k in KnowledgeType.values():
			var count: int = int(settlement_carriers.get(str(k), 0))
			if count >= 3:
				secure.append(k)
			elif count >= 1:
				at_risk.append(k)
			# Lost = dormant knowledge that this settlement doesn't carry
			if count == 0 and dormant_knowledge.has(k):
				lost.append(k)
		knowledge_security[sid_key] = {
			"secure": secure,
			"at_risk": at_risk,
			"lost": lost,
		}


## Get knowledge security for a settlement. Returns { secure, at_risk, lost } arrays.
func get_knowledge_security_for_settlement(settlement_id: int) -> Dictionary:
	var key: String = str(settlement_id)
	if knowledge_security.has(key):
		return knowledge_security[key]
	return {"secure": [], "at_risk": [], "lost": []}


# === Dormant Knowledge & Rediscovery ===

## Check if a knowledge type is dormant (no living carriers).
func is_knowledge_dormant(knowledge_type: KnowledgeType) -> bool:
	return dormant_knowledge.has(int(knowledge_type)) and get_carrier_count(knowledge_type) == 0


## Check if any record carriers (stones or books) exist for a knowledge type.
## This means the knowledge isn't truly lost even if no living carriers remain.
func _has_record_carrier_for_knowledge(knowledge_type: int) -> bool:
	# Check stone/ledger/grave record carriers
	for tile_key in record_carriers:
		var carrier: Dictionary = record_carriers[tile_key]
		var ctypes: Array = carrier.get("knowledge_types", [])
		if knowledge_type in ctypes:
			return true
	# Check book contents
	for bk in book_contents:
		var btypes: Array = book_contents[bk]
		if knowledge_type in btypes:
			return true
	return false


## Check if knowledge is truly lost (no living carriers AND no record carriers).
func _is_knowledge_truly_lost(knowledge_type: int) -> bool:
	if get_carrier_count(knowledge_type as KnowledgeType) > 0:
		return false
	if _has_record_carrier_for_knowledge(knowledge_type):
		return false
	return true


## Attempt rediscovery: a pawn at a dormant knowledge's last known location
## may rediscover the knowledge. Deterministic chance based on pawn traits and location.
func attempt_rediscovery(pawn_id: int, pawn_pos: Vector2i, knowledge_type: KnowledgeType) -> bool:
	if not is_knowledge_dormant(knowledge_type):
		return false
	var dormant: Dictionary = dormant_knowledge.get(int(knowledge_type), {})
	var last_loc: Vector2i = Vector2i(int(dormant.get("last_known_location", Vector2i(-1, -1)).x), int(dormant.get("last_known_location", Vector2i(-1, -1)).y))
	# Must be within 5 tiles of the last known location
	if last_loc.x < 0:
		return false
	var dist: int = absi(pawn_pos.x - last_loc.x) + absi(pawn_pos.y - last_loc.y)
	if dist > 5:
		return false
	# Deterministic chance: scholars and curious pawns have higher chance
	var chance: float = REDISCOVERY_BASE_CHANCE
	# Check pawn profession
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		if int(data_v.id) != pawn_id:
			continue
		if data_v.current_profession == HeelKawnianData.Profession.SCHOLAR:
			chance += 0.10  # Scholars are better at rediscovery
		if data_v.openness > 0.7:
			chance += 0.03  # Open-minded pawns notice more
		break
	# Seed-based deterministic check
	var salt: int = pawn_id * 1009 + int(knowledge_type) * 37 + GameManager.tick_count / 100
	if WorldRNG.chance_for(StringName("knowledge_rediscovery:%d" % int(knowledge_type)), chance, salt):
		rediscover_knowledge(pawn_id, knowledge_type, "site_rediscovery")
		# Remove from dormant
		dormant_knowledge.erase(int(knowledge_type))
		return true
	return false


## Get all dormant knowledge types.
func get_dormant_knowledge_types() -> Array:
	return dormant_knowledge.keys()


## Get dormant info for a knowledge type.
func get_dormant_info(knowledge_type: int) -> Dictionary:
	return dormant_knowledge.get(knowledge_type, {})


## === Research Pool Integration ===

func get_research_points(settlement_id: int) -> int:
	return int(research_points_by_settlement.get(str(settlement_id), 0))


func add_research_points(settlement_id: int, amount: int, reason: String = "knowledge_flow") -> void:
	if settlement_id < 0 or amount <= 0:
		return
	var key: String = str(settlement_id)
	var now_points: int = int(research_points_by_settlement.get(key, 0))
	research_points_by_settlement[key] = now_points + amount
	WorldMemory.record_event({
		"type": "research_points_gain",
		"settlement_id": settlement_id,
		"amount": amount,
		"reason": reason,
		"tick": GameManager.tick_count,
	})


func spend_research_points(settlement_id: int, amount: int, tech_id: String = "") -> bool:
	if settlement_id < 0 or amount <= 0:
		return false
	var key: String = str(settlement_id)
	var now_points: int = int(research_points_by_settlement.get(key, 0))
	if now_points < amount:
		return false
	research_points_by_settlement[key] = now_points - amount
	WorldMemory.record_event({
		"type": "research_points_spend",
		"settlement_id": settlement_id,
		"amount": amount,
		"tech_id": tech_id,
		"tick": GameManager.tick_count,
	})
	return true


## Filter tree by prerequisite state + already researched state + available points.
func get_researchable_techs(settlement_id: int) -> Array:
	if TechnologySystem == null or not TechnologySystem.has_method("get_available_research"):
		return []
	return TechnologySystem.get_available_research(settlement_id)


func _add_research_points_for_pawn(pawn_id: int, amount: int, reason: String) -> void:
	if amount <= 0:
		return
	var settlement_id: int = _settlement_id_for_pawn(pawn_id)
	if settlement_id >= 0:
		add_research_points(settlement_id, amount, reason)


func _settlement_id_for_pawn(pawn_id: int) -> int:
	if SettlementMemory == null:
		return -1
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		if int(data_v.id) != pawn_id:
			continue
		var pos: Vector2i = data_v.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y)
		return SettlementMemory.get_center_region_for_region(rk)
	return -1


func _accrue_research_points_from_knowledge_carriers() -> void:
	var counts_by_settlement: Dictionary = _knowledge_carrier_counts_by_settlement()
	for sid_key in counts_by_settlement.keys():
		var carrier_count: int = int(counts_by_settlement.get(sid_key, 0))
		if carrier_count <= 0:
			continue
		# Deterministic baseline: every 2 carriers generate +1 point per accrual step, min 1.
		var gain: int = maxi(1, int(floor(float(carrier_count) / 2.0)))
		add_research_points(int(str(sid_key)), gain, "knowledge_carriers")


func _knowledge_carrier_counts_by_settlement() -> Dictionary:
	var out: Dictionary = {}
	if SettlementMemory == null:
		return out
	var carriers_present: Dictionary = {}
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		var pid: int = int(data_v.id)
		if not knowledge_carriers.has(pid):
			continue
		var held: Array = knowledge_carriers[pid] as Array
		if held.is_empty():
			continue
		var pos: Vector2i = data_v.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y)
		var settlement_id: int = SettlementMemory.get_center_region_for_region(rk)
		if settlement_id < 0:
			continue
		carriers_present[pid] = settlement_id
	for pid_any in carriers_present.keys():
		var sid: int = int(carriers_present[pid_any])
		var key: String = str(sid)
		out[key] = int(out.get(key, 0)) + 1
	return out


# === Innovation / Knowledge Combination System ===
# HeelKawnians can invent new knowledge by combining what they already know.
# This is the engine that drives civilization from primitive to post-scarcity.

signal innovation_discovered(pawn_id: int, result_knowledge: int, recipe_name: String)
signal knowledge_lost(knowledge_type: int, settlement_id: int)

# Combination recipes: key = sorted pair of knowledge types, value = result
# Format: "{lo,hi}" -> {"result": KnowledgeType, "name": String, "base_chance": float}
var _innovation_recipes: Dictionary = {
	"{12,16}": {"result": 2, "name": "Advanced Toolmaking", "base_chance": 0.04},       # Hunting + Crafting -> Tool Making
	"{13,6}": {"result": 20, "name": "Architectural Design", "base_chance": 0.04},       # Farming + Shelter -> Architecture
	"{16,18}": {"result": 23, "name": "Mechanical Engineering", "base_chance": 0.03},     # Crafting + Metallurgy -> Engineering
	"{17,15}": {"result": 25, "name": "Philosophical Governance", "base_chance": 0.04},   # Leadership + Diplomacy -> Philosophy
	"{16,17}": {"result": 24, "name": "Written Records", "base_chance": 0.05},            # Crafting + Leadership -> Writing
	"{14,12}": {"result": 19, "name": "War Hunting", "base_chance": 0.04},               # Combat + Hunting -> Animal Husbandry
	"{21,4}": {"result": 22, "name": "Astrological Medicine", "base_chance": 0.03},      # Medicine + Sickness Avoidance -> Astronomy
	"{18,2}": {"result": 23, "name": "Metallurgical Engineering", "base_chance": 0.03},   # Metallurgy + Tool Making -> Engineering
	"{13,1}": {"result": 13, "name": "Irrigation Farming", "base_chance": 0.05},          # Farming + Food Storage -> Advanced Farming
	"{7,24}": {"result": 7, "name": "Archival Preservation", "base_chance": 0.05},        # Memory Preservation + Writing -> Deep Preservation
	"{22,5}": {"result": 22, "name": "Celestial Navigation", "base_chance": 0.04},        # Astronomy + Navigation -> Advanced Astronomy
	"{20,23}": {"result": 20, "name": "Structural Architecture", "base_chance": 0.04},   # Architecture + Engineering -> Advanced Architecture
	"{25,17}": {"result": 25, "name": "Ethical Leadership", "base_chance": 0.05},          # Philosophy + Leadership -> Advanced Philosophy
	"{19,13}": {"result": 19, "name": "Selective Breeding", "base_chance": 0.04},         # Animal Husbandry + Farming -> Advanced Husbandry
	"{21,16}": {"result": 21, "name": "Crafted Remedies", "base_chance": 0.05},           # Medicine + Crafting -> Advanced Medicine
}

# Track innovations to prevent duplicates
var _innovations_discovered: Dictionary = {}  # recipe_key -> {pawn_id, tick, result}

# Innovation attempt cooldown per pawn (ticks)
const INNOVATION_PAWN_COOLDOWN: int = 600


func _check_innovation_opportunities() -> void:
	"""Periodic check: pawns with multiple knowledge types may innovate."""
	var tick: int = GameManager.tick_count if GameManager != null else 0
	for pawn in _get_pawns():
		if pawn == null or not is_instance_valid(pawn) or pawn.data == null:
			continue
		var pid: int = int(pawn.data.id)
		if not knowledge_carriers.has(pid):
			continue
		var known: Array = knowledge_carriers[pid] as Array
		if known.size() < 2:
			continue  # Need at least 2 knowledge types to combine
		# Check cooldown
		var last_attempt: int = int(_innovations_discovered.get("pawn_cd_%d" % pid, -999999))
		if tick - last_attempt < INNOVATION_PAWN_COOLDOWN:
			continue
		# Try all pairs of known knowledge types
		_try_innovate_for_pawn(pid, known, tick)


func _try_innovate_for_pawn(pawn_id: int, known: Array, tick: int) -> void:
	"""Try innovation for a pawn with their known knowledge types."""
	for i in range(known.size()):
		for j in range(i + 1, known.size()):
			var ka: int = int(known[i])
			var kb: int = int(known[j])
			var lo: int = mini(ka, kb)
			var hi: int = maxi(ka, kb)
			var key: String = "{%d,%d}" % [lo, hi]
			if not _innovation_recipes.has(key):
				continue
			var recipe: Dictionary = _innovation_recipes[key]
			# Check if already discovered by this pawn
			var disc_key: String = "%s_%d" % [key, pawn_id]
			if _innovations_discovered.has(disc_key):
				continue
			# Calculate success chance
			var chance: float = float(recipe.get("base_chance", 0.03))
			# Intelligence bonus (from HeelKawnianData)
			var pawn_data: HeelKawnianData = _get_pawn_data_by_id(pawn_id)
			if pawn_data != null:
				chance += float(pawn_data.intelligence) * 0.008
				# Higher skill level = better experimenter
				chance += float(pawn_data.level) * 0.005
			# Knowledge depth bonus: longer-held knowledge = more likely to combine
			chance += _get_knowledge_depth_bonus(pawn_id, lo, hi) * 0.01
			# Institution bonus (university/guild proximity)
			chance += _get_institution_bonus(pawn_id) * 0.02
			# Era bonus: higher civilization = more innovation-friendly
			if CivilizationStage != null and CivilizationStage.has_method("get_civilization_stage"):
				var stage: int = CivilizationStage.get_civilization_stage()
				chance += float(stage) * 0.005
			# Clamp
			chance = clampf(chance, 0.0, 0.35)
			# Roll
			var rng: Node = get_node_or_null("/root/WorldRNG")
			if rng != null and rng.has_method("for_pawn"):
				var gen = rng.call("for_pawn", pawn_id, tick)
				if gen.call("float") < chance:
					_succeed_innovation(pawn_id, key, recipe, tick)
					return  # One innovation per check cycle
			else:
				# Deterministic fallback: hash-based chance
				var hash_val: int = absi(str(pawn_id).hash() ^ str(tick).hash() ^ str(key).hash())
				if (hash_val % 1000) < int(chance * 1000.0):
					_succeed_innovation(pawn_id, key, recipe, tick)
					return
	# Mark cooldown even on failure
	_innovations_discovered["pawn_cd_%d" % pawn_id] = tick


func _succeed_innovation(pawn_id: int, recipe_key: String, recipe: Dictionary, tick: int) -> void:
	"""A pawn has successfully innovated! Record and propagate."""
	var result_kt: int = int(recipe.get("result", -1))
	var name: String = str(recipe.get("name", "unknown"))
	# Teach the new knowledge to the innovator
	if result_kt >= 0 and result_kt < KnowledgeType.size():
		add_knowledge_carrier(pawn_id, result_kt)
	# Record discovery
	var disc_key: String = "%s_%d" % [recipe_key, pawn_id]
	_innovations_discovered[disc_key] = {"pawn_id": pawn_id, "tick": tick, "result": result_kt, "name": name}
	_innovations_discovered["pawn_cd_%d" % pawn_id] = tick
	# Record in WorldMemory
	if WorldMemory != null and WorldMemory.has_method("record_event"):
		WorldMemory.call("record_event", {
			"type": "innovation",
			"pawn_id": pawn_id,
			"recipe": recipe_key,
			"result_knowledge": result_kt,
			"innovation_name": name,
			"tick": tick,
		})
	# Emit signal
	innovation_discovered.emit(pawn_id, result_kt, name)
	# Add research points bonus
	var sid: int = _settlement_id_for_pawn(pawn_id)
	if sid >= 0:
		add_research_points(sid, 15, "innovation_%s" % name)


func _get_pawn_data_by_id(pawn_id: int) -> HeelKawnianData:
	"""Look up HeelKawnianData by pawn ID."""
	for pawn in _get_pawns():
		if pawn != null and is_instance_valid(pawn) and pawn.data != null:
			if int(pawn.data.id) == pawn_id:
				return pawn.data
	return null


func _get_knowledge_depth_bonus(pawn_id: int, ka: int, kb: int) -> float:
	"""Bonus for how long a pawn has held both knowledge types."""
	# Approximate: more knowledge = more time to develop depth
	var known: Array = knowledge_carriers.get(pawn_id, []) as Array
	var depth: float = 0.0
	if known.has(ka):
		depth += 0.5
	if known.has(kb):
		depth += 0.5
	# Extra bonus if pawn knows many related types
	var related_count: int = 0
	for kt in known:
		if kt != ka and kt != kb:
			related_count += 1
	depth += mini(2.0, float(related_count) * 0.3)
	return depth


func _get_institution_bonus(pawn_id: int) -> float:
	"""Bonus from nearby institutions (guilds, universities)."""
	var bonus: float = 0.0
	# Check if near a knowledge stone (proxy for institutional knowledge)
	var pawn_data: HeelKawnianData = _get_pawn_data_by_id(pawn_id)
	if pawn_data == null:
		return 0.0
	var tile: Vector2i = pawn_data.tile_pos
	# Check for nearby knowledge stones
	if has_record_carrier(tile):
		bonus += 0.5
	# Check for nearby scholars (other knowledge carriers)
	var nearby_carriers: Array[int] = _get_nearby_knowledge_carriers(tile, KnowledgeType.TEACHING, 8)
	if nearby_carriers.size() > 0:
		bonus += 0.5
	# Writing knowledge enables better institutions
	if has_knowledge(pawn_id, KnowledgeType.WRITING):
		bonus += 1.0
	return bonus


func _evolve_innovation_recipe_space(tick: int) -> void:
	# Emergent recipe synthesis: each simulation can mint different innovation paths.
	if _count_emergent_recipes() >= MAX_EMERGENT_INNOVATION_RECIPES:
		return
	var ranked: Array[Dictionary] = _rank_knowledge_types_by_carriers()
	if ranked.size() < 2:
		return
	var pivot: int = mini(8, ranked.size())
	var idx_a: int = int((tick / RECIPE_EVOLUTION_INTERVAL_TICKS) % pivot)
	var idx_b: int = int((idx_a + 1 + int(tick / 97) % maxi(1, pivot - 1)) % pivot)
	if idx_a == idx_b:
		idx_b = (idx_b + 1) % pivot
	var ka: int = int(ranked[idx_a].get("knowledge", -1))
	var kb: int = int(ranked[idx_b].get("knowledge", -1))
	if ka < 0 or kb < 0 or ka == kb:
		return
	var lo: int = mini(ka, kb)
	var hi: int = maxi(ka, kb)
	var key: String = "{%d,%d}" % [lo, hi]
	var ca: int = int(ranked[idx_a].get("count", 1))
	var cb: int = int(ranked[idx_b].get("count", 1))
	if _innovation_recipes.has(key):
		# Existing recipe becomes stronger as civilization repeatedly practices the pair.
		var existing: Dictionary = _innovation_recipes[key]
		var old_chance: float = float(existing.get("base_chance", 0.03))
		var bump: float = clampf(float(ca + cb) / 220.0, 0.002, 0.02)
		var new_chance: float = clampf(old_chance + bump, 0.01, 0.35)
		if new_chance > old_chance + 0.0001:
			existing["base_chance"] = new_chance
			_innovation_recipes[key] = existing
			if WorldMemory != null and WorldMemory.has_method("record_event"):
				WorldMemory.call("record_event", {
					"type": "innovation_recipe_refined",
					"recipe": key,
					"old_chance": old_chance,
					"new_chance": new_chance,
					"tick": tick,
				})
		return
	var result_kt: int = _pick_emergent_recipe_result(ka, kb, tick)
	if result_kt < 0:
		return
	var left: String = _get_knowledge_type_name(lo)
	var right: String = _get_knowledge_type_name(hi)
	var recipe_name: String = "Emergent %s + %s Synthesis" % [left, right]
	var base_chance: float = clampf(0.02 + float(ca + cb) / 260.0, 0.02, 0.18)
	_innovation_recipes[key] = {
		"result": result_kt,
		"name": recipe_name,
		"base_chance": base_chance,
		"emergent": true,
		"created_tick": tick,
		"pair_counts": {"a": ca, "b": cb},
	}
	if WorldMemory != null and WorldMemory.has_method("record_event"):
		WorldMemory.call("record_event", {
			"type": "innovation_recipe_emerged",
			"recipe": key,
			"name": recipe_name,
			"result_knowledge": result_kt,
			"base_chance": base_chance,
			"tick": tick,
		})


func _rank_knowledge_types_by_carriers() -> Array[Dictionary]:
	var counts: Dictionary = {}
	for pid_any in knowledge_carriers.keys():
		var known: Array = knowledge_carriers.get(pid_any, []) as Array
		for kt_any in known:
			var kt: int = int(kt_any)
			counts[kt] = int(counts.get(kt, 0)) + 1
	var ranked: Array[Dictionary] = []
	for kt_any in counts.keys():
		ranked.append({
			"knowledge": int(kt_any),
			"count": int(counts[kt_any]),
		})
	ranked.sort_custom(func(a, b):
		var ac: int = int(a.get("count", 0))
		var bc: int = int(b.get("count", 0))
		if ac == bc:
			return int(a.get("knowledge", 0)) < int(b.get("knowledge", 0))
		return ac > bc
	)
	return ranked


func _pick_emergent_recipe_result(ka: int, kb: int, tick: int) -> int:
	var pool: Array[int] = [
		KnowledgeType.METALLURGY,
		KnowledgeType.ANIMAL_HUSBANDRY,
		KnowledgeType.ARCHITECTURE,
		KnowledgeType.MEDICINE,
		KnowledgeType.ASTRONOMY,
		KnowledgeType.ENGINEERING,
		KnowledgeType.WRITING,
		KnowledgeType.PHILOSOPHY,
	]
	var filtered: Array[int] = []
	for kt in pool:
		var kti: int = int(kt)
		if kti != ka and kti != kb:
			filtered.append(kti)
	if filtered.is_empty():
		return -1
	var seed: int = _stable_mix_hash(ka, kb, tick)
	var idx: int = posmod(seed, filtered.size())
	return int(filtered[idx])


func _count_emergent_recipes() -> int:
	var n: int = 0
	for key in _innovation_recipes.keys():
		var val: Variant = _innovation_recipes.get(key)
		if not (val is Dictionary):
			continue
		if bool((val as Dictionary).get("emergent", false)):
			n += 1
	return n


func _stable_mix_hash(a: int, b: int, c: int) -> int:
	var h: int = 2166136261
	h = (h ^ (a & 0xFF)) * 16777619
	h = (h ^ ((a >> 8) & 0xFF)) * 16777619
	h = (h ^ (b & 0xFF)) * 16777619
	h = (h ^ ((b >> 8) & 0xFF)) * 16777619
	h = (h ^ (c & 0xFF)) * 16777619
	h = (h ^ ((c >> 8) & 0xFF)) * 16777619
	return h & 0x7fffffff


func get_innovation_count() -> int:
	"""Return total number of innovations discovered."""
	var count: int = 0
	for key in _innovations_discovered.keys():
		if not str(key).begins_with("pawn_cd_"):
			count += 1
	return count


const BOOK_WRITE_JOB_WORK_TICKS: int = 300
const TRANSCRIBE_JOB_WORK_TICKS: int = 400
const KNOWLEDGE_RECOVERY_INTERVAL_TICKS: int = 800
const KNOWLEDGE_RECOVERY_PHASE_OFFSET: int = 131
const RECOVERY_BASE_CHANCE: float = 0.03
const SCHOLAR_RECOVERY_BONUS: float = 0.12
const CURIOSITY_RECOVERY_BONUS: float = 0.06
const LITERACY_TRANSCRIBE_BONUS: float = 0.10

func get_innovations_for_pawn(pawn_id: int) -> Array[Dictionary]:
	"""Return all innovations discovered by a specific pawn."""
	var out: Array[Dictionary] = []
	for key in _innovations_discovered.keys():
		if str(key).begins_with("pawn_cd_"):
			continue
		var val: Variant = _innovations_discovered.get(key)
		if val is Dictionary:
			var d: Dictionary = val as Dictionary
			if int(d.get("pawn_id", -1)) == pawn_id:
				out.append(d)
	return out


# ============================================================================
# UNIFIED KNOWLEDGE PRESERVATION LOOP
# Stones, books, teaching, literacy — one coherent system.
# ============================================================================

## Get the unified preservation state for a knowledge type in a settlement.
## Returns a composite view of how well-preserved the knowledge is across
## all carrier types: living pawns, stones, books, and teaching chains.
func get_knowledge_preservation_state(knowledge_type: int, settlement_id: int) -> Dictionary:
	var carrier_count: int = _count_settlement_carriers(knowledge_type, settlement_id)

	# Count stones inscribed with this knowledge in the settlement
	var inscribed_on_stone: bool = false
	var stone_count: int = 0
	for tile_key in record_carriers:
		var carrier: Dictionary = record_carriers[tile_key]
		var ctypes: Array = carrier.get("knowledge_types", [])
		if knowledge_type in ctypes:
			var parts: PackedStringArray = tile_key.split(",")
			if parts.size() == 2:
				var cx: int = int(parts[0])
				var cy: int = int(parts[1])
				var rk: int = WorldMemory._region_key(cx, cy)
				var carrier_sid: int = SettlementMemory.get_center_region_for_region(rk) if SettlementMemory != null else -1
				if carrier_sid == settlement_id or settlement_id < 0:
					inscribed_on_stone = true
					stone_count += 1

	# Count books containing this knowledge
	var written_in_books: int = 0
	for bk in book_contents:
		var btypes: Array = book_contents[bk]
		if knowledge_type in btypes:
			written_in_books += 1

	# Compute teaching chain depth (longest genealogy chain for this knowledge)
	var teaching_chains: int = _compute_teaching_chain_depth(knowledge_type)

	# Count literacy carriers: pawns who have both this knowledge AND WRITING
	var literacy_carriers: int = 0
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		var pid: int = int(data_v.id)
		if has_knowledge(pid, knowledge_type) and has_knowledge(pid, KnowledgeType.WRITING):
			var pos: Vector2i = data_v.tile_pos
			var rk: int = WorldMemory._region_key(pos.x, pos.y)
			var pawn_sid: int = SettlementMemory.get_center_region_for_region(rk) if SettlementMemory != null else -1
			if pawn_sid == settlement_id or settlement_id < 0:
				literacy_carriers += 1

	# Composite preservation score (0.0 - 1.0)
	var score: float = 0.0
	# Living carriers contribute most (up to 0.4)
	score += minf(float(carrier_count) * 0.1, 0.4)
	# Stone inscriptions are durable (up to 0.2)
	score += minf(float(stone_count) * 0.1, 0.2) if inscribed_on_stone else 0.0
	# Book copies are portable and durable (up to 0.2)
	score += minf(float(written_in_books) * 0.1, 0.2)
	# Teaching chains show active transmission (up to 0.1)
	score += minf(float(teaching_chains) * 0.02, 0.1)
	# Literacy carriers enable transcription (up to 0.1)
	score += minf(float(literacy_carriers) * 0.05, 0.1)
	score = clampf(score, 0.0, 1.0)

	# Determine risk level
	var risk_level: String
	if is_knowledge_dormant(knowledge_type):
		risk_level = "dormant"
	elif score >= 0.7:
		risk_level = "secure"
	elif score >= 0.5:
		risk_level = "stable"
	elif score >= 0.25:
		risk_level = "at_risk"
	else:
		risk_level = "critical"

	return {
		"knowledge_type": knowledge_type,
		"carrier_count": carrier_count,
		"inscribed_on_stone": inscribed_on_stone,
		"written_in_books": written_in_books,
		"teaching_chains": teaching_chains,
		"literacy_carriers": literacy_carriers,
		"preservation_score": score,
		"risk_level": risk_level,
	}


## Compute the teaching chain depth for a knowledge type.
## Returns the longest chain of teacher->student transmissions.
func _compute_teaching_chain_depth(knowledge_type: int) -> int:
	if not knowledge_genealogy.has(knowledge_type):
		return 0
	var chain: Array = knowledge_genealogy[knowledge_type]
	if chain.is_empty():
		return 0
	# Build a graph: student_id -> teacher_id
	var parent_map: Dictionary = {}
	for link in chain:
		var student: int = int(link.get("student_id", -1))
		var teacher: int = int(link.get("teacher_id", -1))
		if student >= 0 and teacher >= 0:
			parent_map[student] = teacher
	# Find longest chain by following parent pointers
	var max_depth: int = 0
	for node in parent_map:
		var depth: int = 0
		var current: int = int(node)
		var visited: Dictionary = {}
		while parent_map.has(current) and not visited.has(current):
			visited[current] = true
			current = int(parent_map[current])
			depth += 1
		max_depth = maxi(max_depth, depth)
	return max_depth


# ============================================================================
# BOOK KNOWLEDGE TRACKING
# ============================================================================

## Write knowledge types into a book at a specific tile.
## The pawn must have WRITING knowledge to perform this action.
func write_knowledge_in_book(pawn_id: int, book_tile: Vector2i, knowledge_types: Array) -> bool:
	if not has_knowledge(pawn_id, KnowledgeType.WRITING):
		return false
	if knowledge_types.is_empty():
		return false
	# Validate pawn actually knows the knowledge they're writing
	for kt in knowledge_types:
		if not has_knowledge(pawn_id, int(kt)):
			return false
	var book_key: String = "%d,%d" % [book_tile.x, book_tile.y]
	if not book_contents.has(book_key):
		book_contents[book_key] = []
	var existing: Array = book_contents[book_key]
	for kt in knowledge_types:
		var kt_int: int = int(kt)
		if not (kt_int in existing):
			existing.append(kt_int)
	book_contents[book_key] = existing
	# Record event
	WorldMemory.record_event({
		"type": "knowledge_written_in_book",
		"pawn_id": pawn_id,
		"tile": {"x": book_tile.x, "y": book_tile.y},
		"knowledge_types": knowledge_types,
		"tick": GameManager.tick_count,
	})
	return true


## Read knowledge from a book at a specific tile.
## Returns the knowledge types the pawn gains (ones they didn't already have).
func read_knowledge_from_book(pawn_id: int, book_tile: Vector2i) -> Array[int]:
	var book_key: String = "%d,%d" % [book_tile.x, book_tile.y]
	if not book_contents.has(book_key):
		return []
	var gained: Array[int] = []
	for kt in book_contents[book_key]:
		var kt_int: int = int(kt)
		if not has_knowledge(pawn_id, kt_int):
			add_knowledge_carrier(pawn_id, kt_int)
			gained.append(kt_int)
	if not gained.is_empty():
		WorldMemory.record_event({
			"type": "knowledge_read_from_book",
			"pawn_id": pawn_id,
			"tile": {"x": book_tile.x, "y": book_tile.y},
			"gained_knowledge": gained,
			"tick": GameManager.tick_count,
		})
	return gained


## Transcribe knowledge from a stone to a book.
## Requires WRITING knowledge. Copies all knowledge types from the stone into the book.
func transcribe_stone_to_book(pawn_id: int, stone_tile: Vector2i, book_tile: Vector2i) -> bool:
	if not has_knowledge(pawn_id, KnowledgeType.WRITING):
		return false
	var stone_key: String = "%d,%d" % [stone_tile.x, stone_tile.y]
	if not record_carriers.has(stone_key):
		return false
	var carrier: Dictionary = record_carriers[stone_key]
	var stone_types: Array = carrier.get("knowledge_types", [])
	if stone_types.is_empty():
		return false
	# Write all stone knowledge types into the book
	return write_knowledge_in_book(pawn_id, book_tile, stone_types)


## Transcribe knowledge from a book to a stone.
## Requires WRITING knowledge. Copies all knowledge types from the book onto the stone.
func transcribe_book_to_stone(pawn_id: int, book_tile: Vector2i, stone_tile: Vector2i) -> bool:
	if not has_knowledge(pawn_id, KnowledgeType.WRITING):
		return false
	var book_key: String = "%d,%d" % [book_tile.x, book_tile.y]
	if not book_contents.has(book_key):
		return false
	var book_types: Array = book_contents[book_key]
	if book_types.is_empty():
		return false
	# Inscribe book knowledge onto the stone
	inscribe_knowledge_on_stone(stone_tile, book_types, pawn_id, "knowledge_stone")
	return true


# ============================================================================
# LOST / REDISCOVERED KNOWLEDGE MECHANICS
# ============================================================================

## Find dormant knowledge near a location within a radius.
## Returns an array of dictionaries with knowledge type, distance, and last location.
func get_dormant_knowledge_near(tile: Vector2i, radius: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for kt_key in dormant_knowledge:
		var dk: Dictionary = dormant_knowledge[kt_key]
		var last_pos: Vector2i = dk.get("last_known_location", Vector2i(-1, -1))
		if last_pos.x < 0:
			continue
		var dist: int = absi(last_pos.x - tile.x) + absi(last_pos.y - tile.y)
		if dist <= radius:
			var kt: int = int(kt_key)
			result.append({
				"knowledge_type": kt,
				"knowledge_name": _get_knowledge_type_name(kt),
				"distance": dist,
				"last_location": last_pos,
				"last_practiced_tick": int(dk.get("last_practiced_tick", 0)),
				"last_carrier_id": int(dk.get("last_carrier_id", -1)),
			})
	# Sort by distance (nearest first)
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("distance", 9999)) < int(b.get("distance", 9999))
	)
	return result


## Attempt to recover dormant knowledge through research.
## A pawn with high curiosity or scholar profession can attempt recovery.
## Takes time and has a chance based on traits, proximity to last known location,
## and whether any record carriers (stones/books) exist with this knowledge.
func attempt_knowledge_recovery(pawn_id: int, dormant_type: int) -> bool:
	if not is_knowledge_dormant(dormant_type):
		return false
	var dormant: Dictionary = dormant_knowledge.get(int(dormant_type), {})
	var last_loc: Vector2i = dormant.get("last_known_location", Vector2i(-1, -1))
	if last_loc.x < 0:
		return false
	# Find the pawn and their position
	var pawn_pos: Vector2i = Vector2i(-1, -1)
	var pawn_data: HeelKawnianData = null
	for n in _get_pawns():
		if n == null or not is_instance_valid(n):
			continue
		if not n.has_method("get"):
			continue
		var data_v: Variant = n.get("data")
		if data_v == null:
			continue
		if int(data_v.id) == pawn_id:
			pawn_pos = data_v.tile_pos
			pawn_data = data_v
			break
	if pawn_data == null or pawn_pos.x < 0:
		return false
	# Calculate recovery chance
	var chance: float = RECOVERY_BASE_CHANCE
	# Scholar profession bonus
	if pawn_data.current_profession == HeelKawnianData.Profession.SCHOLAR:
		chance += SCHOLAR_RECOVERY_BONUS
	# Curiosity trait bonus
	chance += float(pawn_data.openness) * CURIOSITY_RECOVERY_BONUS
	# Proximity bonus: closer to last known location = higher chance
	var dist: int = absi(pawn_pos.x - last_loc.x) + absi(pawn_pos.y - last_loc.y)
	if dist <= 5:
		chance += 0.10
	elif dist <= 10:
		chance += 0.05
	# Record carrier bonus: stones/books with this knowledge nearby make recovery easier
	var has_nearby_carrier: bool = false
	for tile_key in record_carriers:
		var carrier: Dictionary = record_carriers[tile_key]
		if dormant_type in carrier.get("knowledge_types", []):
			var parts: PackedStringArray = tile_key.split(",")
			if parts.size() == 2:
				var cx: int = int(parts[0])
				var cy: int = int(parts[1])
				var cdist: int = absi(cx - pawn_pos.x) + absi(cy - pawn_pos.y)
				if cdist <= 15:
					has_nearby_carrier = true
					chance += 0.08
					break
	# Check book contents for this knowledge
	for bk in book_contents:
		if dormant_type in book_contents[bk]:
			var parts: PackedStringArray = bk.split(",")
			if parts.size() == 2:
				var bx: int = int(parts[0])
				var by: int = int(parts[1])
				var bdist: int = absi(bx - pawn_pos.x) + absi(by - pawn_pos.y)
				if bdist <= 15:
					has_nearby_carrier = true
					chance += 0.08
					break
	# Literacy bonus: pawns with WRITING can interpret records better
	if has_knowledge(pawn_id, KnowledgeType.WRITING):
		chance += LITERACY_TRANSCRIBE_BONUS
	# Intelligence bonus
	chance += float(pawn_data.intelligence) * 0.02
	chance = clampf(chance, 0.0, 0.5)
	# Deterministic roll
	var salt: int = pawn_id * 1009 + int(dormant_type) * 37 + GameManager.tick_count / 50
	if WorldRNG.chance_for(StringName("knowledge_recovery:%d" % int(dormant_type)), chance, salt):
		rediscover_knowledge(pawn_id, dormant_type, "research_recovery")
		dormant_knowledge.erase(int(dormant_type))
		# Record recovery event with details
		WorldMemory.record_event({
			"type": "knowledge_recovered",
			"k": WorldMemory.Kind.TEACHING_EVENT,
			"r": WorldMemory._region_key(pawn_pos.x, pawn_pos.y),
			"t": GameManager.tick_count,
			"pawn_id": pawn_id,
			"knowledge_type": int(dormant_type),
			"knowledge_name": _get_knowledge_type_name(int(dormant_type)),
			"method": "research_recovery",
			"recovery_chance": chance,
			"had_nearby_carrier": has_nearby_carrier,
		})
		return true
	return false


# ============================================================================
# KNOWLEDGE PRESERVATION PRESSURE
# Tells the Matrix AI which knowledge types need preservation action most urgently.
# ============================================================================

## Compute preservation pressure for all knowledge types in a settlement.
## Returns urgent, recommended, and stable lists for AI-driven preservation actions.
func compute_preservation_pressure(settlement_id: int) -> Dictionary:
	var urgent: Array[int] = []
	var recommended: Array[int] = []
	var stable: Array[int] = []
	for kt in KnowledgeType.values():
		var state: Dictionary = get_knowledge_preservation_state(int(kt), settlement_id)
		var risk: String = state.get("risk_level", "stable")
		var score: float = float(state.get("preservation_score", 0.0))
		match risk:
			"dormant", "critical":
				urgent.append(int(kt))
			"at_risk":
				# At-risk becomes urgent if degradation is high
				var deg: float = float(knowledge_degradation.get(int(kt), 0.0))
				if deg > 0.5 or score < 0.15:
					urgent.append(int(kt))
				else:
					recommended.append(int(kt))
			"stable":
				recommended.append(int(kt))
			"secure":
				stable.append(int(kt))
	# Sort urgent by preservation score (lowest first = most urgent)
	urgent.sort_custom(func(a: int, b: int) -> bool:
		var sa: float = float(get_knowledge_preservation_state(a, settlement_id).get("preservation_score", 0.0))
		var sb: float = float(get_knowledge_preservation_state(b, settlement_id).get("preservation_score", 0.0))
		return sa < sb
	)
	# Sort recommended by score (lowest first)
	recommended.sort_custom(func(a: int, b: int) -> bool:
		var sa: float = float(get_knowledge_preservation_state(a, settlement_id).get("preservation_score", 0.0))
		var sb: float = float(get_knowledge_preservation_state(b, settlement_id).get("preservation_score", 0.0))
		return sa < sb
	)
	return {
		"urgent": urgent,
		"recommended": recommended,
		"stable": stable,
	}


## Autonomous knowledge recovery: scholar/curious pawns near dormant knowledge
## locations may attempt to recover lost knowledge through research.
func _try_autonomous_knowledge_recovery() -> void:
	if dormant_knowledge.is_empty():
		return
	var ps: PawnSpawner = _get_pawn_spawner()
	if ps == null:
		return
	# Find pawns who are scholars or have high curiosity
	for p in ps.pawns:
		if p == null or not is_instance_valid(p) or p.data == null:
			continue
		var pawn_id: int = int(p.data.id)
		var is_scholar: bool = p.data.current_profession == p.data.Profession.SCHOLAR
		var is_curious: bool = float(p.data.openness) > 0.6
		if not is_scholar and not is_curious:
			continue
		# Find dormant knowledge near this pawn
		var nearby_dormant: Array[Dictionary] = get_dormant_knowledge_near(p.data.tile_pos, 12)
		for dk in nearby_dormant:
			var kt: int = int(dk.get("knowledge_type", -1))
			if kt < 0:
				continue
			# Skip if pawn already knows this knowledge
			if has_knowledge(pawn_id, kt):
				continue
			# Attempt recovery
			if attempt_knowledge_recovery(pawn_id, kt):
				if GameManager.verbose_logs():
					print("[KnowledgeSystem] Autonomous recovery: pawn %d recovered %s" % [pawn_id, _get_knowledge_type_name(kt)])
				break  # One recovery per check cycle


## ============================================================================
## LITERACY RATE TRACKING
## Track literacy rates per settlement for civilization stage metrics
## ============================================================================

## Calculate and update literacy rate for a settlement.
## Literacy rate = (pawns with WRITING knowledge) / (total pawns in settlement)
func update_literacy_rate_for_settlement(settlement_id: int) -> Dictionary:
	if GameManager == null:
		return {}
	var tick: int = GameManager.tick_count
	
	# Check if we need to update (every LITERACY_TRACKING_INTERVAL_TICKS)
	var entry: Dictionary = literacy_rate_by_settlement.get(settlement_id, {})
	var last_tick: int = int(entry.get("last_tick", 0))
	if tick - last_tick < LITERACY_TRACKING_INTERVAL_TICKS and not entry.is_empty():
		return entry
	
	# Count literate and total pawns in settlement
	var literate_pawns: int = 0
	var total_pawns: int = 0
	var ps: PawnSpawner = _get_pawn_spawner()
	if ps == null:
		return {}
	
	for p in ps.pawns:
		if p == null or not is_instance_valid(p) or p.data == null:
			continue
		var data: HeelKawnianData = p.data
		var pos: Vector2i = data.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y) if WorldMemory != null else -1
		var pawn_sid: int = SettlementMemory.get_center_region_for_region(rk) if SettlementMemory != null else -1
		
		if pawn_sid == settlement_id or (settlement_id < 0 and pawn_sid >= 0):
			total_pawns += 1
			if has_knowledge(int(data.id), KnowledgeType.WRITING):
				literate_pawns += 1
	
	var literacy_rate: float = 0.0
	if total_pawns > 0:
		literacy_rate = float(literate_pawns) / float(total_pawns)
	
	var result: Dictionary = {
		"literacy_rate": literacy_rate,
		"literate_pawns": literate_pawns,
		"total_pawns": total_pawns,
		"last_tick": tick,
	}
	
	literacy_rate_by_settlement[settlement_id] = result
	return result


## Get literacy rate for a settlement.
func get_literacy_rate_for_settlement(settlement_id: int) -> float:
	var entry: Dictionary = update_literacy_rate_for_settlement(settlement_id)
	return float(entry.get("literacy_rate", 0.0))


## Update literacy rates for all settlements.
func update_all_literacy_rates() -> void:
	if SettlementMemory == null:
		return
	for st_v in SettlementMemory.settlements:
		if st_v is Dictionary:
			var sid: int = int((st_v as Dictionary).get("center_region", -1))
			if sid >= 0:
				update_literacy_rate_for_settlement(sid)


## Get global literacy rate across all settlements.
func get_global_literacy_rate() -> float:
	if literacy_rate_by_settlement.is_empty():
		update_all_literacy_rates()
	
	var total_literate: int = 0
	var total_pawns: int = 0
	
	for sid in literacy_rate_by_settlement.keys():
		var entry: Dictionary = literacy_rate_by_settlement[sid] as Dictionary
		total_literate += int(entry.get("literate_pawns", 0))
		total_pawns += int(entry.get("total_pawns", 0))
	
	if total_pawns > 0:
		return float(total_literate) / float(total_pawns)
	return 0.0


## ============================================================================
## TECH DIFFUSION TRACKING
## Track knowledge diffusion per settlement for civilization stage metrics
## ============================================================================

## Calculate and update tech diffusion for a settlement.
## Diffusion score = (known knowledge types / total knowledge types) weighted by carrier count
func update_tech_diffusion_for_settlement(settlement_id: int) -> Dictionary:
	if GameManager == null:
		return {}
	var tick: int = GameManager.tick_count
	
	# Check if we need to update (every TECH_DIFFUSION_TRACKING_INTERVAL_TICKS)
	var entry: Dictionary = tech_diffusion_by_settlement.get(settlement_id, {})
	var last_tick: int = int(entry.get("last_tick", 0))
	if tick - last_tick < TECH_DIFFUSION_TRACKING_INTERVAL_TICKS and not entry.is_empty():
		return entry
	
	# Collect all knowledge types known by pawns in this settlement
	var known_knowledge: Array[int] = []
	var knowledge_carrier_counts: Dictionary = {}  # knowledge_type -> carrier count
	var ps: PawnSpawner = _get_pawn_spawner()
	if ps == null:
		return {}
	
	for p in ps.pawns:
		if p == null or not is_instance_valid(p) or p.data == null:
			continue
		var data: HeelKawnianData = p.data
		var pos: Vector2i = data.tile_pos
		var rk: int = WorldMemory._region_key(pos.x, pos.y) if WorldMemory != null else -1
		var pawn_sid: int = SettlementMemory.get_center_region_for_region(rk) if SettlementMemory != null else -1
		
		if pawn_sid == settlement_id or (settlement_id < 0 and pawn_sid >= 0):
			var pid: int = int(data.id)
			if knowledge_carriers.has(pid):
				for kt in knowledge_carriers[pid]:
					var kt_int: int = int(kt)
					if kt_int not in known_knowledge:
						known_knowledge.append(kt_int)
					knowledge_carrier_counts[kt_int] = int(knowledge_carrier_counts.get(kt_int, 0)) + 1
	
	# Calculate diffusion score (0.0 - 1.0)
	var total_knowledge_types: int = KnowledgeType.size()
	var diffusion_score: float = 0.0
	if total_knowledge_types > 0:
		# Base score: fraction of knowledge types known
		var base_score: float = float(known_knowledge.size()) / float(total_knowledge_types)
		
		# Weight by carrier diversity: knowledge with more carriers contributes more
		var weighted_sum: float = 0.0
		for kt in known_knowledge:
			var carriers: int = int(knowledge_carrier_counts.get(kt, 1))
			# Cap carrier contribution at 5 for diminishing returns
			var carrier_weight: float = minf(float(carriers) / 5.0, 1.0)
			weighted_sum += carrier_weight
		
		var carrier_diversity: float = 0.0
		if known_knowledge.size() > 0:
			carrier_diversity = weighted_sum / float(known_knowledge.size())
		
		# Combine base score and carrier diversity (70% base, 30% diversity)
		diffusion_score = (base_score * 0.7) + (carrier_diversity * 0.3)
		diffusion_score = clampf(diffusion_score, 0.0, 1.0)
	
	var result: Dictionary = {
		"known_knowledge": known_knowledge,
		"known_count": known_knowledge.size(),
		"total_knowledge_types": total_knowledge_types,
		"diffusion_score": diffusion_score,
		"carrier_counts": knowledge_carrier_counts,
		"last_tick": tick,
	}
	
	tech_diffusion_by_settlement[settlement_id] = result
	return result


## Get tech diffusion for a settlement.
func get_tech_diffusion_for_settlement(settlement_id: int) -> Dictionary:
	var entry: Dictionary = update_tech_diffusion_for_settlement(settlement_id)
	return entry


## Get tech diffusion score for a settlement (0.0 - 1.0).
func get_tech_diffusion_score_for_settlement(settlement_id: int) -> float:
	var entry: Dictionary = get_tech_diffusion_for_settlement(settlement_id)
	return float(entry.get("diffusion_score", 0.0))


## Update tech diffusion for all settlements.
func update_all_tech_diffusion() -> void:
	if SettlementMemory == null:
		return
	for st_v in SettlementMemory.settlements:
		if st_v is Dictionary:
			var sid: int = int((st_v as Dictionary).get("center_region", -1))
			if sid >= 0:
				update_tech_diffusion_for_settlement(sid)


## Get global tech diffusion score across all settlements.
func get_global_tech_diffusion_score() -> float:
	if tech_diffusion_by_settlement.is_empty():
		update_all_tech_diffusion()
	
	var total_score: float = 0.0
	var settlement_count: int = 0
	
	for sid in tech_diffusion_by_settlement.keys():
		var entry: Dictionary = tech_diffusion_by_settlement[sid] as Dictionary
		total_score += float(entry.get("diffusion_score", 0.0))
		settlement_count += 1
	
	if settlement_count > 0:
		return total_score / float(settlement_count)
	return 0.0


## Get knowledge types that are known in one settlement but not another.
## Useful for tracking tech transfer opportunities.
func get_knowledge_diffusion_gap(from_settlement_id: int, to_settlement_id: int) -> Array[int]:
	var from_data: Dictionary = get_tech_diffusion_for_settlement(from_settlement_id)
	var to_data: Dictionary = get_tech_diffusion_for_settlement(to_settlement_id)
	
	var from_known: Array[int] = from_data.get("known_knowledge", [])
	var to_known: Array[int] = to_data.get("known_knowledge", [])
	
	var gap: Array[int] = []
	for kt in from_known:
		if kt not in to_known:
			gap.append(kt)
	
	return gap
