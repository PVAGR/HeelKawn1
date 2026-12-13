extends SceneTree

## Stage 4 probe: knowledge-loss notice attribution.
## Verifies (static, no world boot, tick 0, no saves touched):
##   1. KnowledgeSystem.gd + WorldAI.gd still compile (load() non-null).
##   2. WorldAI.on_knowledge_lost now takes (knowledge_type, last_known_location).
##   3. WorldMemory._region_key encode -> EmergenceDetector decode round-trip:
##      the r field on knowledge_lost events must decode back to the source
##      region (rx = rk & 0xFFFF, ry = rk >> 16).
## Run: Godot --headless --path . -s res://tools/diag_knowledge_loss_probe.gd

func _initialize() -> void:
	var failures: int = 0
	var ks: Script = load("res://autoloads/KnowledgeSystem.gd")
	var wa: Script = load("res://scripts/ai/WorldAI.gd")
	var wm: Script = load("res://autoloads/WorldMemory.gd")
	if ks == null:
		push_error("[KLOSS] KnowledgeSystem.gd failed to compile")
		failures += 1
	if wa == null:
		push_error("[KLOSS] WorldAI.gd failed to compile")
		failures += 1
	if wm == null:
		push_error("[KLOSS] WorldMemory.gd failed to compile")
		failures += 1
	if failures > 0:
		quit(1)
		return

	# 2. on_knowledge_lost arity (must accept the optional location param).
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

	# 3. Region-key encode/decode round-trip (the contract the r field relies on).
	# _region_key takes TILE coords and encodes the CONTAINING region
	# (rx = tx >> 4, ry = ty >> 4); the detector decodes rk the same way.
	for tile in [Vector2i(5, 7), Vector2i(0, 0), Vector2i(255, 255), Vector2i(152, 120)]:
		var rk: int = wm._region_key(tile.x, tile.y)
		var rx: int = rk & 0xFFFF
		var ry: int = (rk >> 16) & 0xFFFF
		if rx != tile.x >> 4 or ry != tile.y >> 4:
			push_error("[KLOSS] region round-trip failed for %s: rk=%d decoded=(%d,%d) expected=(%d,%d)" % [str(tile), rk, rx, ry, tile.x >> 4, tile.y >> 4])
			failures += 1
		else:
			print("[KLOSS] region round-trip %s -> rk=%d region=(%d,%d) OK" % [str(tile), rk, rx, ry])

	if failures == 0:
		print("[KLOSS] RESULT=PASS")
		quit(0)
	else:
		print("[KLOSS] RESULT=FAIL failures=%d" % failures)
		quit(1)
