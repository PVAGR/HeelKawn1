extends SceneTree

## Desert polity probe: why does a sparse world (e.g. seed 1313) never
## formalize a settlement? Prints pawn clustering per region, settlement
## gate state, and the full guild_settlement_audit on a short cadence so a
## sub-3-minute run crosses at least one recompute (tick ~4043).
## Run: Godot --headless --path . --world-seed=1313 -s res://tools/settlement_gate_probe.gd -- --ticks=4600

const PRINT_EVERY: int = 400

var _target_tick: int = 4600
var _done: bool = false
var _next_print: int = PRINT_EVERY


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[PROBE] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	print("[PROBE] Main instantiated; target tick %d" % _target_tick)


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick >= _next_print:
		_next_print = tick + PRINT_EVERY
		_print_state(tick)
	if tick >= _target_tick:
		_finish(tick)
		return true
	return false


func _print_state(tick: int) -> void:
	var pa: Node = root.get_node_or_null("PawnAccess")
	var wm: Node = root.get_node_or_null("WorldMemory")
	var sm: Node = root.get_node_or_null("SettlementMemory")
	if pa == null or wm == null or sm == null:
		return
	var pawns: Array = pa.call("find_alive_pawns")
	# Pawn clustering: how many pawns share each 16x16 region?
	var per_region: Dictionary = {}
	for p in pawns:
		if p == null or not is_instance_valid(p) or p.get("data") == null:
			continue
		var tpos: Vector2i = p.data.tile_pos
		var rk: int = wm.call("_region_key", tpos.x, tpos.y)
		per_region[rk] = int(per_region.get(rk, 0)) + 1
	var clusters: Array = []
	var regions_with_two: int = 0
	for rk_any in per_region.keys():
		var n: int = int(per_region[rk_any])
		if n >= 2:
			regions_with_two += 1
		clusters.append([n, int(rk_any)])
	clusters.sort_custom(func(a, b) -> bool: return int(a[0]) > int(b[0]))
	var top: Array = []
	for i in range(mini(4, clusters.size())):
		var rk: int = int(clusters[i][1])
		top.append("%d@(r%d,%d)" % [int(clusters[i][0]), rk & 0xFFFF, (rk >> 16) & 0xFFFF])
	# Settlement gate state as last recorded by recompute / fast pass.
	var sts: Array = sm.get("settlements")
	var formal_n: int = 0
	var sum_lines: Array = []
	for st_any in sts:
		if not (st_any is Dictionary):
			continue
		var st: Dictionary = st_any as Dictionary
		if bool(st.get("is_formal_settlement", false)):
			formal_n += 1
		sum_lines.append("#%d kind=%s pop=%d reason=%s" % [
			int(st.get("center_region", -1)),
			str(st.get("settlement_kind", "?")),
			int(st.get("guild_member_count", 0)),
			str(st.get("guild_candidate_reason", "?")),
		])
	print("[PROBE] tick=%d alive=%d regions_2plus=%d top=%s protos=%d formals=%d details=[%s]" % [
		tick, pawns.size(), regions_with_two, " ".join(top), sts.size() - formal_n, formal_n, "; ".join(sum_lines)])
	var audit: String = str(sm.call("guild_settlement_audit"))
	if not audit.is_empty():
		for line in audit.split("\n"):
			print("[PROBE-AUDIT] " + line)


func _finish(tick: int) -> void:
	_done = true
	_print_state(tick)
	quit(0)
