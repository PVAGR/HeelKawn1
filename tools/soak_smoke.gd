extends SceneTree

## TEMPORARY soak variant of sim_boot_smoke.gd: exits once GameManager reaches a
## higher tick target (default 600) so runtime errors surface over more sim time.
## Target tick can be overridden: Godot --headless --path . -s res://tools/soak_smoke.gd -- --ticks=600

var _target_tick: int = 600
var _done: bool = false


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("pause"):
			gm.call("pause")
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[SOAK] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null and gm.has_method("set_game_tick_trace_enabled"):
		gm.call("set_game_tick_trace_enabled", false)
	print("[SOAK] Main instantiated; target tick %d" % _target_tick)


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick >= _target_tick:
		_done = true
		print("[SOAK] OK reached tick_count=%d" % tick)
		quit(0)
		return true
	return false
