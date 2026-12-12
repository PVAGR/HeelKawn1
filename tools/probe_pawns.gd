extends SceneTree

## TEMP probe: what actually exists after boot? Dump root children + spawner state.

var _probe_done: bool = false


func _initialize() -> void:
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null and gm.has_method("set_game_tick_trace_enabled"):
		gm.call("set_game_tick_trace_enabled", false)
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		print("[PROBE] Main.tscn FAILED to load")
		quit(1)
		return
	var main: Node = packed.instantiate()
	root.add_child(main)
	print("[PROBE] main name=%s class=%s" % [main.name, main.get_class()])


func _process(_delta: float) -> bool:
	if _probe_done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick < 2:
		return false
	_probe_done = true
	var names: Array[String] = []
	for c in root.get_children():
		names.append(String(c.name))
	print("[PROBE] root children: %s" % ", ".join(names))
	var main: Node = root.get_node_or_null("Main")
	print("[PROBE] main found=%s" % str(main != null))
	if main != null:
		var wv: Node = main.get_node_or_null("WorldViewport")
		print("[PROBE] WorldViewport found=%s" % str(wv != null))
		if wv != null:
			var spawner: Node = wv.get_node_or_null("PawnSpawner")
			print("[PROBE] PawnSpawner found=%s" % str(spawner != null))
			if spawner != null:
				var pawns = spawner.get("pawns")
				print("[PROBE] pawns type=%s size=%s" % [typeof(pawns), str(pawns.size()) if pawns != null else "null"])
				if pawns != null:
					for p in pawns.slice(0, 5):
						if p != null and is_instance_valid(p):
							var d = p.get("data")
							print("[PROBE] pawn hunger=%s health=%s pos=%s" % [
								str(d.get("hunger")) if d != null else "nodata",
								str(d.get("health")) if d != null else "?",
								str(p.get("global_position")) if "global_position" in p else "?"])
		var wm: Node = root.get_node_or_null("WorldMemory")
		if wm != null and wm.has_method("event_count"):
			print("[PROBE] WorldMemory event_count=%d" % int(wm.call("event_count")))
	quit(0)
	return true
