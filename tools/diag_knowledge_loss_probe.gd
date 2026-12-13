extends SceneTree

## Stage 4 probe: §6.9 notice attribution for knowledge-loss and famine deaths.
## Verifies (no world boot, tick 0, no saves touched):
##   1. KnowledgeSystem.gd + WorldAI.gd + EmergenceDetector.gd compile.
##   2. WorldAI.on_knowledge_lost takes (knowledge_type, last_known_location).
##   3. WorldMemory._region_key tile→region encode/decode round-trip.
##   4. _detector_view_of compact-key fallback ("t") + cause copying.
##   5. EmergenceDetector routes a starvation/dehydration pawn_death to
##      region chains for the LIVING region-mates (never the dead pawn),
##      and ignores non-famine death causes.
## Run: Godot --headless --path . -s res://tools/diag_knowledge_loss_probe.gd

var _failures: int = 0
var _phase: int = 0  # 0 = static checks, 1 = waiting for live tree, 2 = done


func _initialize() -> void:
	var failures: int = 0

	# --- 1. Compile checks ---
	var ks: Script = load("res://autoloads/KnowledgeSystem.gd")
	var wa: Script = load("res://scripts/ai/WorldAI.gd")
	var wm: Script = load("res://autoloads/WorldMemory.gd")
	var ed: Script = load("res://autoloads/EmergenceDetector.gd")
	for pair in [["KnowledgeSystem", ks], ["WorldAI", wa], ["WorldMemory", wm], ["EmergenceDetector", ed]]:
		if pair[1] == null:
			push_error("[KLOSS] %s.gd failed to compile" % str(pair[0]))
			failures += 1
	if failures > 0:
		quit(1)
		return
	print("[KLOSS] compile OK (4 scripts)")

	# --- 2. on_knowledge_lost arity ---
	var wa_inst: Object = wa.new()
	var found: bool = false
	var argc: int = -1
	for m in wa_inst.get_method_list():
		if str(m.get("name", "")) == "on_knowledge_lost":
			found = true
			argc = (m.get("args", []) as Array).size()
			break
	wa_inst.free()
	if not found or argc != 2:
		push_error("[KLOSS] WorldAI.on_knowledge_lost arity=%d found=%s (expected 2 args)" % [argc, str(found)])
		failures += 1
	else:
		print("[KLOSS] on_knowledge_lost arity=2 OK")

	# --- 3. Region-key round-trip (tile coords -> containing region key) ---
	for tile in [Vector2i(5, 7), Vector2i(0, 0), Vector2i(255, 255), Vector2i(152, 120)]:
		var rk: int = wm._region_key(tile.x, tile.y)
		var rx: int = rk & 0xFFFF
		var ry: int = (rk >> 16) & 0xFFFF
		if rx != tile.x >> 4 or ry != tile.y >> 4:
			push_error("[KLOSS] region round-trip failed for %s: rk=%d decoded=(%d,%d) expected=(%d,%d)" % [str(tile), rk, rx, ry, tile.x >> 4, tile.y >> 4])
			failures += 1
		else:
			print("[KLOSS] region round-trip %s -> rk=%d region=(%d,%d) OK" % [str(tile), rk, rx, ry])

	# --- 4/5. Functional: view mapping + detector death routing ---
	# Autoloads register after _initialize under -s; run the functional part
	# on the first _process frame when the tree is live.
	_failures = failures
	_phase = 1


func _process(_delta: float) -> bool:
	if _phase == 1:
		_phase = 2
		_functional()
		return true
	return false


func _functional() -> void:
	var failures: int = _failures
	var wm_node: Node = root.get_node_or_null("/root/WorldMemory")
	var det: Node = root.get_node_or_null("/root/EmergenceDetector")
	if wm_node == null or det == null:
		push_error("[KLOSS] WorldMemory/EmergenceDetector singletons not registered under -s")
		failures += 1
		_finish(failures)
		return

	# 4. Detector view: compact "t" fallback + cause copying.
	var view_c: Dictionary = wm_node.call("_detector_view_of", {
		"type": "pawn_death", "t": 555, "r": 458761, "cause": "starvation", "pid": 99,
	})
	if int(view_c.get("tick", -1)) != 555 or str(view_c.get("cause", "")) != "starvation" or int(view_c.get("r", -1)) != 458761:
		push_error("[KLOSS] detector view compact/cause mapping failed: %s" % JSON.stringify(view_c))
		failures += 1
	else:
		print("[KLOSS] detector view compact-t + cause OK")
	var view_t: Dictionary = wm_node.call("_detector_view_of", {"type": "famine_warning", "tick": 77})
	if int(view_t.get("tick", -1)) != 77:
		push_error("[KLOSS] detector view tick-key mapping failed: %s" % JSON.stringify(view_t))
		failures += 1
	else:
		print("[KLOSS] detector view tick-key OK")

	# 5. Death routing. Swap in a stub PawnAccess (real one has no pawns
	# without a booted world) with living region-mates at region (9,7).
	var real_pa: Node = root.get_node_or_null("/root/PawnAccess")
	if real_pa != null:
		root.remove_child(real_pa)
	var pawn_src: GDScript = GDScript.new()
	pawn_src.source_code = "extends Node\nvar data: Variant = null\nfunc _init(d):\n\tdata = d\n"
	pawn_src.reload()
	var pa_src: GDScript = GDScript.new()
	pa_src.source_code = "extends Node\nvar _pawns: Array = []\nfunc find_alive_pawns() -> Array:\n\treturn _pawns\n"
	pa_src.reload()
	var stub_pa: Node = pa_src.new()
	var pawns: Array = []
	for pd in [{"id": 1, "tile_pos": Vector2i(152, 120)}, {"id": 2, "tile_pos": Vector2i(150, 118)}, {"id": 3, "tile_pos": Vector2i(155, 121)}, {"id": 4, "tile_pos": Vector2i(200, 200)}]:
		pawns.append(pawn_src.new(pd))
	stub_pa.set("_pawns", pawns)
	stub_pa.name = "PawnAccess"
	root.add_child(stub_pa)

	var opened_before: int = int(det.get("chains_opened_total"))
	det.call("observe", {"type": "pawn_death", "tick": 100, "r": 458761, "cause": "starvation", "pawn_id": 99})
	var opened_famine: int = int(det.get("chains_opened_total")) - opened_before
	var chains: Array = det.get("open_chains")
	var ids: Array = []
	var ok_shape: bool = opened_famine == 3
	for c in chains:
		ids.append(int((c as Dictionary).get("actor_id", -1)))
		if str((c as Dictionary).get("constraint", "")) != "food" or str((c as Dictionary).get("notice_type", "")) != "pawn_death":
			ok_shape = false
	if 99 in ids:
		ok_shape = false  # dead pawn must never be attributed
	if not ok_shape:
		push_error("[KLOSS] famine death routing failed: opened=%d ids=%s" % [opened_famine, JSON.stringify(ids)])
		failures += 1
	else:
		print("[KLOSS] famine death -> %d region chains for living mates %s (dead pawn 99 excluded) OK" % [opened_famine, JSON.stringify(ids)])

	var before_old: int = int(det.get("chains_opened_total"))
	det.call("observe", {"type": "pawn_death", "tick": 101, "r": 458761, "cause": "old_age", "pawn_id": 98})
	var opened_old: int = int(det.get("chains_opened_total")) - before_old
	if opened_old != 0:
		push_error("[KLOSS] non-famine death opened %d chains (expected 0)" % opened_old)
		failures += 1
	else:
		print("[KLOSS] non-famine death opens 0 chains OK")

	# Restore the real PawnAccess.
	root.remove_child(stub_pa)
	stub_pa.free()
	if real_pa != null:
		root.add_child(real_pa)

	_finish(failures)


func _finish(failures: int) -> void:
	if failures == 0:
		print("[KLOSS] RESULT=PASS")
		quit(0)
	else:
		print("[KLOSS] RESULT=FAIL failures=%d" % failures)
		quit(1)
