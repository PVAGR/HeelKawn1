extends SceneTree

## Stage 2 combat stress soak: boot, let a settlement establish, then trigger a
## deterministic INVASION cataclysm at INVASION_TICK and keep observing. Verifies
## the death half of the kernel (deaths recorded, population recovers or collapses
## legibly, memorials/ruins appear) per docs/CREATOR_VISION_GAP_ASSESSMENT.md.
## NOTE: -s scripts are MainLoops: use _initialize(), not _ready().
## Run: Godot --headless --path . -s res://tools/stress_invasion_soak.gd -- --ticks=20000 --invasion-tick=6000

const SAMPLE_EVERY_TICKS: int = 100

var _target_tick: int = 20000
var _invasion_tick: int = 6000
var _mature: bool = false
var _invasion_fired: bool = false
var _done: bool = false
var _samples: Array[Dictionary] = []
var _initial_counts: Dictionary = {}


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
		elif arg.begins_with("--invasion-tick="):
			_invasion_tick = int(arg.get_slice("=", 1))
		elif arg == "--mature":
			# Age all pawns past the 35-day early-survival grace window
			# (health floored at 20 → pawns unkillable before tick 21000).
			_mature = true
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null and gm.has_method("set_game_tick_trace_enabled"):
		gm.call("set_game_tick_trace_enabled", false)
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[STRESS] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	var wm: Node = root.get_node_or_null("WorldMemory")
	if wm != null and wm.has_method("get_event_type_counts"):
		_initial_counts = wm.call("get_event_type_counts")
	print("[STRESS] Main instantiated; target tick %d; invasion at %d" % [_target_tick, _invasion_tick])


func _sample(tick: int) -> Dictionary:
	var s: Dictionary = {"tick": tick}
	var pawn_access: Node = root.get_node_or_null("PawnAccess")
	var alive: Array = pawn_access.call("find_alive_pawns") if pawn_access != null else []
	s["alive"] = alive.size()
	var hunger: float = 0.0
	var starving: int = 0
	var counted: int = 0
	for p in alive:
		if p == null or not is_instance_valid(p) or p.get("data") == null:
			continue
		var d: Object = p.get("data")
		hunger += float(d.get("hunger"))
		if float(d.get("hunger")) < 25.0:
			starving += 1
		counted += 1
	if counted > 0:
		s["avg_hunger"] = snappedf(hunger / counted, 0.1)
	s["starving"] = starving
	var sm: Node = root.get_node_or_null("SettlementMemory")
	if sm != null and sm.has_method("get_formal_settlement_count"):
		s["settlements"] = sm.call("get_formal_settlement_count")
	var es: Node = root.get_node_or_null("Main/WorldViewport/EnemySpawner")
	if es != null and es.has_method("get_enemy_count"):
		s["enemies"] = es.call("get_enemy_count")
	var ms: Node = root.get_node_or_null("MemorialSystem")
	if ms != null and ms.has_method("get_memorials"):
		s["memorials"] = (ms.call("get_memorials") as Array).size()
	# Raid diagnostics: where is the first enemy, where is it going?
	var es2: Node = root.get_node_or_null("Main/WorldViewport/EnemySpawner")
	if es2 != null and "enemies" in es2:
		var ens: Array = es2.get("enemies")
		if not ens.is_empty() and is_instance_valid(ens[0]):
			var e0: Node = ens[0]
			s["e_pos"] = str(e0.get("tile_pos"))
			s["e_dest"] = str(e0.get("raid_destination_tile"))
			s["e_path"] = (e0.get("_current_path") as Array).size()
			s["e_tgt"] = e0.get("_target_pawn") != null
	return s


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if not _invasion_fired and tick >= _invasion_tick:
		_invasion_fired = true
		if _mature:
			var pawn_access2: Node = root.get_node_or_null("PawnAccess")
			var mature_pawns: Array = pawn_access2.call("find_alive_pawns") if pawn_access2 != null else []
			for mp in mature_pawns:
				if mp != null and is_instance_valid(mp) and mp.get("data") != null:
					mp.get("data").birth_tick = tick - 30000  # age ~30k ticks: past grace
			print("[STRESS] matured %d pawns (birth_tick backdated)" % mature_pawns.size())
		var cs: Node = root.get_node_or_null("CataclysmSystem")
		if cs != null and cs.has_method("trigger_cataclysm"):
			cs.call("trigger_cataclysm", 1, 5, tick)  # 1 = INVASION, severity 5
			print("[STRESS] INVASION triggered at tick %d (severity 5)" % tick)
		else:
			print("[STRESS] CataclysmSystem not found — invasion skipped")
	if tick > 0 and tick % SAMPLE_EVERY_TICKS == 0 and (_samples.is_empty() or int(_samples[-1]["tick"]) != tick):
		_samples.append(_sample(tick))
		print("[STRESS] %s" % JSON.stringify(_samples[-1]))
	if tick >= _target_tick:
		_finish(tick)
		return true
	return false


func _finish(tick: int) -> void:
	_done = true
	print("[STRESS] DONE tick=%d samples=%d" % [tick, _samples.size()])
	var wm: Node = root.get_node_or_null("WorldMemory")
	var counts: Dictionary = wm.call("get_event_type_counts") if wm != null and wm.has_method("get_event_type_counts") else {}
	var deltas: Dictionary = {}
	for k in counts:
		var delta: int = int(counts[k]) - int(_initial_counts.get(k, 0))
		if delta != 0:
			deltas[k] = delta
	print("[STRESS] EVENT_DELTAS %s" % JSON.stringify(deltas))
	var pre: Dictionary = {}
	for s in _samples:
		if int(s["tick"]) <= _invasion_tick:
			pre = s
	var last: Dictionary = _samples[-1] if _samples.size() > 0 else {}
	print("[STRESS] POPULATION pre_invasion=%s -> final=%s | memorials=%s | enemies_last=%s" % [
		str(pre.get("alive", "?")), str(last.get("alive", "?")),
		str(last.get("memorials", "?")), str(last.get("enemies", "?"))])
	quit(0)
