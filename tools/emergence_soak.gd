extends SceneTree

## Stage 4 emergence soak: run the sim headless and report §6.9 chains that
## EmergenceDetector caught automatically (notice → act → share → build).
## Run: Godot --headless --path . -s res://tools/emergence_soak.gd -- --ticks=20000

var _target_tick: int = 20000
var _done: bool = false
var _last_progress: int = -500


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[EMERGE] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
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
	var counts: Dictionary = wm.call("get_event_type_counts") if wm != null and wm.has_method("get_event_type_counts") else {}
	print("[EMERGE] teaching_success=%s emergence_chain_complete=%s famine_warning=%s" % [
		str(counts.get("teaching_success", 0)), str(counts.get("emergence_chain_complete", 0)), str(counts.get("famine_warning", 0))])
	quit(0)
