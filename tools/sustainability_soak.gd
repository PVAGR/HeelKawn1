extends SceneTree

## Stage 2 sustainability soak (docs/CREATOR_VISION_GAP_ASSESSMENT.md).
## Boots Main, runs at max speed, samples colony-health metrics every 100 ticks
## and prints a final event tally. Determinism note: only observation, no world writes.
## NOTE: run with `-s`, so autoloads are NOT compile-time identifiers; all access
## goes through root.get_node_or_null() like sim_boot_smoke.gd.
## Run: Godot --headless --path . -s res://tools/sustainability_soak.gd -- --ticks=10000

const SAMPLE_EVERY_TICKS: int = 100

var _target_tick: int = 10000
var _done: bool = false
var _samples: Array[Dictionary] = []
var _initial_counts: Dictionary = {}


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null and gm.has_method("set_game_tick_trace_enabled"):
		gm.call("set_game_tick_trace_enabled", false)
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[SOAK] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		# Snap to the fastest toolbar tier for soak throughput.
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	var wm: Node = root.get_node_or_null("WorldMemory")
	if wm != null and wm.has_method("get_event_type_counts"):
		_initial_counts = wm.call("get_event_type_counts")
	print("[SOAK] Main instantiated; speed=%s; target tick %d" % [
		str(gm.get("game_speed")) if gm != null else "?",
		_target_tick])


func _sample(tick: int) -> Dictionary:
	var s: Dictionary = {"tick": tick}
	var pawn_access: Node = root.get_node_or_null("PawnAccess")
	var alive: Array = pawn_access.call("find_alive_pawns") if pawn_access != null else []
	s["alive"] = alive.size()
	var hunger: float = 0.0
	var thirst: float = 0.0
	var rest: float = 0.0
	var health: float = 0.0
	var age: float = 0.0
	var starving: int = 0
	var counted: int = 0
	for p in alive:
		if p == null or not is_instance_valid(p) or p.get("data") == null:
			continue
		var d: Object = p.get("data")
		hunger += float(d.get("hunger"))
		thirst += float(d.get("thirst"))
		rest += float(d.get("rest"))
		health += float(d.get("health"))
		age += float(d.get("age_years"))
		if float(d.get("hunger")) < 25.0:
			starving += 1
		counted += 1
	if counted > 0:
		s["avg_hunger"] = snappedf(hunger / counted, 0.1)
		s["avg_thirst"] = snappedf(thirst / counted, 0.1)
		s["avg_rest"] = snappedf(rest / counted, 0.1)
		s["avg_health"] = snappedf(health / counted, 0.1)
		s["avg_age"] = snappedf(age / counted, 0.1)
	s["starving"] = starving
	var css: Node = root.get_node_or_null("ColonySimServices")
	if css != null:
		s["famine_press"] = snappedf(float(css.get("_food_press")), 0.01)
		s["housing_press"] = snappedf(float(css.get("_housing_press")), 0.01)
	var sm: Node = root.get_node_or_null("SettlementMemory")
	if sm != null and sm.has_method("get_formal_settlement_count"):
		s["settlements"] = sm.call("get_formal_settlement_count")
	var jm: Node = root.get_node_or_null("JobManager")
	if jm != null and jm.has_method("open_count"):
		s["jobs_open"] = jm.call("open_count")
	return s


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick > 0 and tick % SAMPLE_EVERY_TICKS == 0 and (_samples.is_empty() or int(_samples[-1]["tick"]) != tick):
		_samples.append(_sample(tick))
		print("[SOAK] %s" % JSON.stringify(_samples[-1]))
	if tick >= _target_tick:
		_finish(tick)
		return true
	return false


func _finish(tick: int) -> void:
	_done = true
	print("[SOAK] DONE tick=%d samples=%d" % [tick, _samples.size()])
	var wm: Node = root.get_node_or_null("WorldMemory")
	var counts: Dictionary = wm.call("get_event_type_counts") if wm != null and wm.has_method("get_event_type_counts") else {}
	var deltas: Dictionary = {}
	for k in counts:
		var delta: int = int(counts[k]) - int(_initial_counts.get(k, 0))
		if delta != 0:
			deltas[k] = delta
	print("[SOAK] EVENT_DELTAS %s" % JSON.stringify(deltas))
	# Death forensics: events store kind under "k" (0 = pawn, 1 = animal)
	if wm != null and wm.has_method("get_events"):
		var events: Array = wm.call("get_events")
		var death_lines: Array[String] = []
		for ev in events:
			var k: int = int(ev.get("k", -1))
			if k == 0 or k == 1:
				var data: Dictionary = ev.get("data", {}) if ev.get("data", {}) is Dictionary else {}
				death_lines.append("t=%d k=%d type=%s cause=%s pawn=%s" % [
					int(ev.get("tick", -1)), k,
					str(ev.get("type", "?")), str(ev.get("cause", data.get("cause", "?"))),
					str(ev.get("pawn_id", data.get("pawn_id", "?")))])
		print("[SOAK] DEATHS count=%d" % death_lines.size())
		for line in death_lines.slice(0, 60):
			print("[SOAK] DEATH %s" % line)
	var first: Dictionary = _samples[0] if _samples.size() > 0 else {}
	var last: Dictionary = _samples[-1] if _samples.size() > 0 else {}
	print("[SOAK] POPULATION %d -> %d | starving_last=%s | famine_press_last=%s" % [
		int(first.get("alive", 0)), int(last.get("alive", 0)),
		str(last.get("starving", "?")), str(last.get("famine_press", "?"))])
	quit(0)
