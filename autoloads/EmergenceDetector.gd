extends Node

## EmergenceDetector — automated §6.9 proof-of-concept detection (Stage 4).
##
## Contemplations §6.9: an agent notices a real environmental constraint →
## proposes/acts with available resources → retains learning → shares it; a
## later agent builds on it. The creator should not have to watch for this:
## this detector watches every WorldMemory event and, when a full §6.9 chain
## occurs, records an "emergence_chain_complete" event with the evidence.
##
## Chain shape (all phases time-windowed, deterministic):
##   NOTICE : famine_warning / knowledge_lost / gear_break / settlement_collapse
##            / survival_warning — a real constraint touching the pawn's world
##            / pawn_death with cause starvation|dehydration — a famine death
##            region-attributed to the living neighbors (see observe())
##   ACT    : same pawn acts with available resources (structure_built /
##            hearth_built / storage_built / tool_crafted / forage / gather /
##            job_completed) within the window
##   SHARE  : same pawn successfully teaches (teaching_success)
##   BUILD  : a taught pawn later performs the same action category → chain
##            completes; neither creator nor developer instructed any of it.
##
## WorldMemory calls observe() for every recorded event (loose optional hook).

const CHAIN_WINDOW_TICKS: int = 6000
const MAX_OPEN_CHAINS: int = 64

const NOTICE_TYPES: Dictionary = {
	"famine_warning": "food",
	"knowledge_lost": "knowledge",
	"gear_break": "tools",
	"survival_warning": "survival",
	"settlement_collapse": "shelter",
}
const ACT_TYPES: Dictionary = {
	"structure_built": "shelter",
	"hearth_built": "shelter",
	"storage_built": "food",
	"tool_crafted": "tools",
	"forage_event": "food",
	"resource_gathered": "food",
	"food_cooked": "food",
	"job_completed": "general",
}
# Constraint → action categories that count as a relevant response.
const RELEVANT_RESPONSE: Dictionary = {
	"food": ["food", "general"],
	"knowledge": ["knowledge", "general"],
	"tools": ["tools", "general"],
	"survival": ["general", "shelter", "food"],
	"shelter": ["shelter", "general"],
}

var open_chains: Array[Dictionary] = []
var completed_chains: Array[Dictionary] = []
# Funnel diagnostics: where do chains die?
var chains_opened_total: int = 0
var chains_acted_total: int = 0
var chains_shared_total: int = 0


func _ready() -> void:
	if GameManager != null and not GameManager.game_tick.is_connected(_on_game_tick):
		GameManager.game_tick.connect(_on_game_tick)


var _last_expiry_tick: int = -101


func _on_game_tick(tick: int) -> void:
	# Expire stale chains on a 100-tick cadence; per-event expiry allocated on
	# every record_event and dominated the hot path.
	if tick - _last_expiry_tick >= 100:
		_last_expiry_tick = tick
		_expire_stale(tick)


func _expire_stale(tick: int) -> void:
	open_chains = open_chains.filter(func(c): return tick - int(c["notice_tick"]) <= CHAIN_WINDOW_TICKS)


## Called by WorldMemory.record_event for every event. Expiry runs on a tick
## cadence (see _on_game_tick), not per event — this is a hot path.
func observe(e: Dictionary) -> void:
	var etype: String = str(e.get("type", ""))
	if etype.is_empty():
		return
	var tick: int = int(e.get("tick", GameManager.tick_count if GameManager != null else 0))

	if NOTICE_TYPES.has(etype):
		var pid: int = _event_pawn_id(e)
		if pid >= 0:
			_open_chain(pid, NOTICE_TYPES[etype], etype, tick)
		elif e.has("r"):
			# Region-level constraint (e.g. famine_warning): the pawns living
			# in that region are the ones who notice it.
			_open_region_chains(int(e["r"]), NOTICE_TYPES[etype], etype, tick)
	elif etype == "pawn_death":
		# A famine death is a famine signal: living pawns in the same region
		# face the same constraint. The dead pawn cannot act or teach, so the
		# notice is region-attributed (same proven path as famine_warning),
		# never pawn-attributed — a pawn_id attribution would dead-end the
		# chain on a corpse.
		var dcause: String = str(e.get("cause", ""))
		if dcause == "starvation" or dcause == "dehydration":
			if e.has("r"):
				_open_region_chains(int(e["r"]), "food", etype, tick)
	elif ACT_TYPES.has(etype):
		_on_action(e, etype, tick)
	elif etype == "teaching_success":
		_on_teaching(e, tick)


func _open_region_chains(rk: int, constraint: String, etype: String, tick: int) -> void:
	var pa: Node = get_node_or_null("/root/PawnAccess")
	if pa == null or not pa.has_method("find_alive_pawns"):
		return
	var rx: int = rk & 0xFFFF
	var ry: int = (rk >> 16) & 0xFFFF
	var opened: int = 0
	var pawns: Array = pa.call("find_alive_pawns")
	# Up to 8 affected pawns notice the constraint (was 3): the chain's later
	# phases need the ACTOR to also be a natural teacher, and with only 3
	# attributed pawns the funnel starved when the lowest-id pawns happened to
	# be non-teachers (measured: shared_total stayed 0 across whole soaks).
	var attribution_cap: int = 8
	for p in pawns:
		if opened >= attribution_cap:
			break
		if p == null or not is_instance_valid(p) or p.data == null:
			continue
		var tp: Vector2i = p.data.tile_pos
		if tp.x >> 4 == rx and tp.y >> 4 == ry:
			_open_chain(int(p.data.id), constraint, etype, tick)
			opened += 1
	if opened == 0 and rk == 0:
		# Unknown region (no formal settlement yet): a colony-wide constraint
		# like famine pressure touches everyone — attribute to the lowest-id
		# living pawns (deterministic).
		var candidates: Array = []
		for p in pawns:
			if p != null and is_instance_valid(p) and p.data != null:
				candidates.append(p)
		candidates.sort_custom(func(a, b): return int(a.data.id) < int(b.data.id))
		for p in candidates:
			if opened >= attribution_cap:
				break
			_open_chain(int(p.data.id), constraint, etype, tick)
			opened += 1


func _event_pawn_id(e: Dictionary) -> int:
	if e.has("pawn_id"):
		return int(e["pawn_id"])
	return -1


func _open_chain(pid: int, constraint: String, etype: String, tick: int) -> void:
	var constraint_key: String = constraint
	# One open chain per (pawn, constraint) to avoid duplicates.
	for c in open_chains:
		if int(c["actor_id"]) == pid and str(c["constraint"]) == constraint_key:
			return
	if open_chains.size() >= MAX_OPEN_CHAINS:
		open_chains.pop_front()
	chains_opened_total += 1
	open_chains.append({
		"actor_id": pid,
		"constraint": constraint_key,
		"notice_type": etype,
		"notice_tick": tick,
		"acted": false,
		"act_type": "",
		"act_tick": -1,
		"shared_with": [],
	})


func _on_action(e: Dictionary, etype: String, tick: int) -> void:
	var pid: int = _event_pawn_id(e)
	if pid < 0:
		return
	var category: String = ACT_TYPES[etype]
	# Progress any open chain this pawn can advance.
	for c in open_chains:
		if int(c["actor_id"]) != pid:
			continue
		var relevant: Array = RELEVANT_RESPONSE.get(str(c["constraint"]), ["general"])
		if not c["acted"] and category in relevant:
			c["acted"] = true
			c["act_type"] = etype
			c["act_tick"] = tick
			chains_acted_total += 1
	# BUILD phase: a taught pawn repeating the shared action category.
	for c in open_chains:
		if not bool(c["acted"]) or (c["shared_with"] as Array).is_empty():
			continue
		var shared_acts: Array = RELEVANT_RESPONSE.get(str(c["constraint"]), ["general"])
		if pid in (c["shared_with"] as Array) and category in shared_acts:
			_complete_chain(c, pid, etype, tick)


func _on_teaching(e: Dictionary, tick: int) -> void:
	var teacher: int = int(e.get("teacher_id", -1))
	var apprentice: int = int(e.get("apprentice_id", -1))
	if teacher < 0 or apprentice < 0 or teacher == apprentice:
		return
	for c in open_chains:
		if int(c["actor_id"]) == teacher and bool(c["acted"]) and not (apprentice in (c["shared_with"] as Array)):
			(c["shared_with"] as Array).append(apprentice)
			c["share_tick"] = tick
			chains_shared_total += 1


func _complete_chain(c: Dictionary, builder_id: int, build_type: String, tick: int) -> void:
	completed_chains.append({
		"actor_id": int(c["actor_id"]),
		"builder_id": builder_id,
		"constraint": str(c["constraint"]),
		"notice_type": str(c["notice_type"]),
		"notice_tick": int(c["notice_tick"]),
		"act_type": str(c["act_type"]),
		"act_tick": int(c["act_tick"]),
		"build_type": build_type,
		"build_tick": tick,
	})
	open_chains.erase(c)
	var initiator_name: String = _pawn_name(int(c["actor_id"]))
	if WorldMemory != null and WorldMemory.has_method("record_event"):
		WorldMemory.record_event({
			"type": "emergence_chain_complete",
			"initiator_id": int(c["actor_id"]),
			"initiator_name": initiator_name,
			"builder_id": builder_id,
			"constraint": str(c["constraint"]),
			"notice_type": str(c["notice_type"]),
			"notice_tick": int(c["notice_tick"]),
			"act_type": str(c["act_type"]),
			"act_tick": int(c["act_tick"]),
			"build_type": build_type,
			"build_tick": tick,
			"tick": tick,
		})


func _pawn_name(pid: int) -> String:
	var pa: Node = get_node_or_null("/root/PawnAccess")
	if pa != null and pa.has_method("find_alive_pawns"):
		for p in pa.call("find_alive_pawns"):
			if p != null and is_instance_valid(p) and p.data != null and int(p.data.id) == pid:
				return str(p.data.display_name)
	return ""


func get_emergence_stats() -> Dictionary:
	var open_detail: Array = []
	for c in open_chains:
		open_detail.append({
			"actor_id": int(c["actor_id"]),
			"constraint": str(c["constraint"]),
			"notice_tick": int(c["notice_tick"]),
			"acted": bool(c["acted"]),
			"act_type": str(c["act_type"]),
			"shared_count": (c["shared_with"] as Array).size(),
		})
	return {
		"open_chains": open_chains.size(),
		"completed_chains": completed_chains.size(),
		"completed": completed_chains.duplicate(true),
		"opened_total": chains_opened_total,
		"acted_total": chains_acted_total,
		"shared_total": chains_shared_total,
		"open_detail": open_detail,
	}
