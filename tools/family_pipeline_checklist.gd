extends SceneTree

## Stage 3 breadth: family/consent/caregiving pipeline checklist (a8-style).
## Drives the real systems directly so the whole sequence verifies in ~1
## minute headless instead of waiting ~16k organic ticks:
##   adult pawns -> marriage (arranged canon / love match on romance >= 0.7)
##   -> canonical spouse edges in KinshipSystem -> pregnancy -> live birth
##   -> lineage registered -> kin avoidance would block child×parent marriage.
## Run: Godot --headless --path . -s res://tools/family_pipeline_checklist.gd

var _done: bool = false
var _results: Array = []


func _initialize() -> void:
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[FAM] Failed to load Main.tscn")
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	print("[FAM] Main instantiated")


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	# Let pawns spawn and bind (age_years seeded) before driving the systems.
	if int(gm.get("tick_count")) < 120:
		return false
	_run_checks(int(gm.get("tick_count")))
	_done = true
	return true


func _check(name: String, ok: bool, detail: String = "") -> void:
	_results.append([name, ok, detail])
	print("[FAM] %s %s%s" % ["PASS" if ok else "FAIL", name, (" — " + detail) if detail != "" else ""])


func _run_checks(tick: int) -> void:
	var dyn: Node = root.get_node_or_null("DynastyFamilySystem")
	var kin: Node = root.get_node_or_null("KinshipSystem")
	var pa: Node = root.get_node_or_null("PawnAccess")
	if dyn == null or kin == null or pa == null:
		print("[FAM] RESULT 0/9 — missing autoload(s)")
		quit(1)
		return
	var pawns: Array = pa.call("find_alive_pawns")
	var pop_before: int = pawns.size()
	# Two unrelated adults to marry.
	var p1: Node = null
	var p2: Node = null
	for p in pawns:
		if p == null or not is_instance_valid(p) or p.get("data") == null:
			continue
		var age: int = int(p.data.get("age_years"))
		if age < 21:
			continue
		if p1 == null:
			p1 = p
		elif p2 == null:
			p2 = p
			break
	if p1 == null or p2 == null:
		print("[FAM] RESULT 0/9 — no two adult pawns found (pop=%d)" % pop_before)
		quit(1)
		return
	var id1: int = int(p1.data.id)
	var id2: int = int(p2.data.id)

	# 8. The kin-avoidance guard must NOT block unrelated founders.
	_check("unrelated_founders_not_blocked", not bool(kin.call("are_related", id1, id2)),
		"are_related(%d,%d)=false expected" % [id1, id2])

	# 1. Marriage forms through the real arrange path.
	var cand_a: Dictionary = {"pawn": p1, "id": id1, "age": int(p1.data.get("age_years")), "family_id": -1, "prestige": 0.0, "name": str(p1.data.display_name)}
	var cand_b: Dictionary = {"pawn": p2, "id": id2, "age": int(p2.data.get("age_years")), "family_id": -1, "prestige": 0.0, "name": str(p2.data.display_name)}
	dyn.call("_arrange_marriage", cand_a, cand_b, tick)
	var marriages: Dictionary = dyn.get("marriages")
	var found: Dictionary = {}
	for k in marriages.keys():
		var m: Dictionary = marriages[k]
		if int(m.get("spouse_a", -1)) == id1 and int(m.get("spouse_b", -1)) == id2:
			found = m
			break
	_check("marriage_formed", not found.is_empty(), "marriages=%d" % marriages.size())

	# 2. Canonical spouse edges (both directions, from the kinship graph).
	var sa: Array = kin.call("get_spouses", id1)
	var sb: Array = kin.call("get_spouses", id2)
	_check("spouse_edges_canonical", sa.has(id2) and sb.has(id1), "spouses(%d)=%s spouses(%d)=%s" % [id1, str(sa), id2, str(sb)])

	# 4. No polygamy: each newly-wed pawn has exactly one spouse.
	_check("no_polygamy", sa.size() == 1 and sb.size() == 1, "counts=%d/%d" % [sa.size(), sb.size()])

	# 3. Married pawns are no longer eligible partners.
	var eligible: Array = dyn.call("_find_eligible_partners", tick)
	var still_eligible: bool = false
	for e in eligible:
		var eid: int = int(e.get("id", -1))
		if eid == id1 or eid == id2:
			still_eligible = true
	_check("married_pawns_not_reeligible", not still_eligible, "eligible=%d" % eligible.size())

	# 5. Consent flag recorded: strangers with no romance bond marry as an
	# arranged match (canon default; love match requires romance >= 0.7).
	_check("arranged_consent_flag", str(found.get("is_arranged", "")) == "true" or bool(found.get("is_arranged", false)),
		"is_arranged=%s" % str(found.get("is_arranged", "?")))

	# 6. Pregnancy -> live birth via the real birth processor.
	dyn.get("pregnancies")[id1] = {
		"mother_id": id1, "father_id": id2,
		"conceived_tick": tick, "due_tick": tick + 2,
	}
	dyn.call("_process_births", tick + 5)
	kin.call("_on_game_tick", tick + 8)  # flush pending birth registrations
	var child_ids: Array = []
	for c in (found.get("children", []) as Array):
		if int(c) > 0:
			child_ids.append(int(c))
	var pop_after: int = (pa.call("find_alive_pawns") as Array).size()
	_check("child_born_live", not child_ids.is_empty() and pop_after == pop_before + 1,
		"children=%s pop %d->%d" % [str(child_ids), pop_before, pop_after])

	# 7. Child's lineage registered with the kinship graph.
	var lineage_ok: bool = not child_ids.is_empty()
	var child_id: int = child_ids[0] if not child_ids.is_empty() else -1
	if child_id > 0:
		var parents: Array = kin.call("get_lineage_parents", child_id)
		lineage_ok = parents.has(id1) or parents.has(id2)
	_check("child_lineage_registered", lineage_ok,
		"parents(%d)=%s" % [child_id, str(kin.call("get_lineage_parents", child_id))])

	# 9. Kin avoidance payoff: the child is blood kin of the mother, so a
	# future child×parent marriage must be rejected by the compatibility gate.
	var avoid_ok: bool = false
	if child_id > 0:
		avoid_ok = bool(kin.call("are_related", child_id, id1))
		var cc: Dictionary = {"pawn": null, "id": child_id, "age": 0, "family_id": -1, "prestige": 0.0}
		var pc: Dictionary = {"pawn": p1, "id": id1, "age": int(p1.data.get("age_years")), "family_id": -1, "prestige": 0.0}
		var compat: bool = bool(dyn.call("_are_compatible_partners", cc, pc, tick))
		avoid_ok = avoid_ok and not compat
	_check("kin_avoidance_blocks_parent_marriage", avoid_ok,
		"are_related(child,mother)=%s" % str(kin.call("are_related", child_id, id1)))

	var passed: int = 0
	for r in _results:
		if bool(r[1]):
			passed += 1
	print("[FAM] RESULT %d/%d at tick %d" % [passed, _results.size(), tick])
	quit(0 if passed == _results.size() else 1)
