extends SceneTree

## Stage 4 emergence soak: run the sim headless and report §6.9 chains that
## EmergenceDetector caught automatically (notice → act → share → build).
## Run: Godot --headless --path . -s res://tools/emergence_soak.gd -- --ticks=20000

var _target_tick: int = 20000
var _done: bool = false
var _pending_finish: int = 0
var _last_progress: int = -500


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	## Permanent Tool Rule (AGENTS.md): this tool boots Main and advances the
	## simulation, so it MUST fence production autosave writes.
	if not OS.get_cmdline_user_args().has("--playtest-no-save"):
		push_error("[EMERGE] this tool boots Main and must run with --playtest-no-save; refusing to run")
		quit(1)
		return
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[EMERGE] Failed to load Main.tscn")
		quit(1)
		return
	var main: Node = packed.instantiate()
	root.add_child(main)
	if not bool(main.get("_save_writes_disabled_for_playtest")):
		push_error("[EMERGE] Main autosave fence not active (Main._save_writes_disabled_for_playtest=false); refusing to run")
		quit(1)
		return
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	print("[EMERGE] Main instantiated; target tick %d" % _target_tick)


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick >= _target_tick:
		# Defer the report so the target tick's own game_tick cascade finishes
		# before we snapshot: 104 listeners are dispatched across frames by
		# TickManager's resumable scheduler, and at 200x a deep pending-tick
		# backlog means late slots (e.g. the tick-3000 marriage pass) fire
		# seconds after tick_count shows the target. 120 frames ~= 2s.
		_pending_finish += 1
		if _pending_finish >= 120:
			_finish(tick)
			return true
	# Progress heartbeat so partial (timeout-killed) runs still report funnel trend.
	if tick - _last_progress >= 500:
		_last_progress = tick
		var det0: Node = root.get_node_or_null("EmergenceDetector")
		var s0: Dictionary = {}
		if det0 != null and det0.has_method("get_emergence_stats"):
			s0 = det0.call("get_emergence_stats")
		print("[EMERGE] t=%d opened=%s acted=%s shared=%s" % [tick, str(s0.get("opened_total", "?")), str(s0.get("acted_total", "?")), str(s0.get("shared_total", "?"))])
	return false


func _finish(tick: int) -> void:
	_done = true
	var det: Node = root.get_node_or_null("EmergenceDetector")
	var wm: Node = root.get_node_or_null("WorldMemory")
	var stats: Dictionary = det.call("get_emergence_stats") if det != null and det.has_method("get_emergence_stats") else {}
	print("[EMERGE] DONE tick=%d open_chains=%s completed=%s funnel opened=%s acted=%s shared=%s" % [tick, str(stats.get("open_chains", "?")), str(stats.get("completed_chains", "?")), str(stats.get("opened_total", "?")), str(stats.get("acted_total", "?")), str(stats.get("shared_total", "?"))])
	for c in (stats.get("completed", []) as Array):
		print("[EMERGE] CHAIN %s" % JSON.stringify(c))
	for c in (stats.get("open_detail", []) as Array):
		print("[EMERGE] OPEN %s" % JSON.stringify(c))
	# Who teaches? Chain completion needs a chain's ACTOR to teach, so a
	# teacher histogram vs the open-chain actors shows where the funnel dies.
	var ks: Node = root.get_node_or_null("KnowledgeSystem")
	if ks != null and "teaching_records" in ks:
		var teacher_counts: Dictionary = {}
		for r in (ks.get("teaching_records") as Array):
			var tid: int = int((r as Dictionary).get("teacher_id", -1))
			teacher_counts[tid] = int(teacher_counts.get(tid, 0)) + 1
		var pairs: Array = []
		var tkeys: Array = teacher_counts.keys()
		tkeys.sort()
		for tid in tkeys:
			pairs.append("%d:%d" % [tid, int(teacher_counts[tid])])
		print("[EMERGE] teachers_by_id %s" % " ".join(PackedStringArray(pairs)))
	# Full event-type histogram (top 12 by count) for notice-starvation diagnosis.
	var counts2: Dictionary = wm.call("get_event_type_counts") if wm != null and wm.has_method("get_event_type_counts") else {}
	var sorted_types: Array = counts2.keys()
	sorted_types.sort_custom(func(a, b): return int(counts2[a]) > int(counts2[b]))
	var top_parts: PackedStringArray = []
	for i in range(mini(12, sorted_types.size())):
		top_parts.append("%s=%d" % [str(sorted_types[i]), int(counts2[sorted_types[i]])])
	print("[EMERGE] event_types %s" % " ".join(top_parts))
	var counts: Dictionary = wm.call("get_event_type_counts") if wm != null and wm.has_method("get_event_type_counts") else {}
	print("[EMERGE] teaching_success=%s emergence_chain_complete=%s famine_warning=%s" % [
		str(counts.get("teaching_success", 0)), str(counts.get("emergence_chain_complete", 0)), str(counts.get("famine_warning", 0))])
	# Family funnel: organic marriages/pregnancies under the per-pass cap.
	var dfs: Node = root.get_node_or_null("DynastyFamilySystem")
	if dfs != null:
		print("[EMERGE] family marriages=%s pregnancies=%s" % [str(dfs.get("marriages").size() if dfs.get("marriages") is Dictionary else "?"), str(dfs.get("pregnancies").size() if dfs.get("pregnancies") is Dictionary else "?")])
		if dfs.has_method("_find_eligible_partners"):
			var elig: Array = dfs._find_eligible_partners(tick)
			var ages: Array = []
			for e in elig:
				ages.append(int(e.get("age", -1)))
			print("[EMERGE] eligible=%d ages=%s" % [elig.size(), str(ages)])
	# Age distribution of the living (canonical accumulating age).
	var pa: Node = root.get_node_or_null("PawnAccess")
	if pa != null and pa.has_method("find_alive_pawns"):
		var ys: Array = []
		for p in pa.find_alive_pawns():
			if p != null and is_instance_valid(p) and p.data != null:
				ys.append(int(p.data.age_years))
		ys.sort()
		print("[EMERGE] age_years min=%s max=%s n=%d" % [str(ys[0]) if ys.size() > 0 else "?", str(ys[ys.size() - 1]) if ys.size() > 0 else "?", ys.size()])
	# DIAG: is Dynasty actually connected to game_tick?
	var gmn: Node = root.get_node_or_null("GameManager")
	if gmn != null and gmn.has_signal("game_tick") and dfs != null:
		var conns: Array = gmn.game_tick.get_connections()
		var n: int = 0
		for c in conns:
			if c.callable.get_object() == dfs:
				n += 1
		print("[EMERGE] dynasty_game_tick_conns=%d total_conns=%d" % [n, conns.size()])
	quit(0)
