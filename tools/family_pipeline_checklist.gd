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

	_run_caregiving_checks(tick, kin, p1, p2, id1, id2)

	var passed: int = 0
	for r in _results:
		if bool(r[1]):
			passed += 1
	print("[FAM] RESULT %d/%d at tick %d" % [passed, _results.size(), tick])
	quit(0 if passed == _results.size() else 1)


## CAREGIVING slice: a starving household member requests kin care through the
## obligation ledger; a well-fed member picks up food from a stockpile and
## feeds them on arrival.
func _run_caregiving_checks(tick: int, kin: Node, p1: Node, p2: Node, id1: int, id2: int) -> void:
	var sm: Node = root.get_node_or_null("StockpileManager")
	var wm: Node = root.get_node_or_null("WorldMemory")
	if sm == null or wm == null:
		_check("caregiving_systems_present", false, "missing StockpileManager/WorldMemory")
		return
	# Shared household so the care request targets the other check pawn.
	var hh: int = int(kin.call("create_household", id1))
	kin.call("add_to_household", hh, id1)
	kin.call("add_to_household", hh, id2)
	p1.data.household_id = hh
	p2.data.household_id = hh
	# Fresh stockpile zone seeded with berries (organic world may have none yet).
	var sp_script: Script = load("res://scripts/stockpile/Stockpile.gd")
	var sp: Node2D = sp_script.new()
	sp.tile = p1.data.tile_pos
	root.add_child(sp)
	sm.call("register", sp)
	sp.call("add_item", 1, 4)  # Item.Type.BERRY
	# 10. The starving pawn requests kin care via the obligation ledger.
	p1.data.hunger = 5.0
	p2.data.hunger = 85.0
	p1.call("_request_kin_care")
	var care_ob: Dictionary = {}
	for ob_any in kin.call("get_obligations_for_person", id2):
		var ob: Dictionary = ob_any if ob_any is Dictionary else {}
		if str(ob.get("type", "")) == "care_feed" and int(ob.get("to_id", -1)) == id1:
			care_ob = ob
			break
	_check("care_request_recorded", not care_ob.is_empty(),
		"caregiver=%s" % str(care_ob.get("from_id", "?")))
	# 11. The caregiver (idle) accepts: picks up food and walks to the kin member.
	p2.set("_current_job", null)
	p2.set("_state", 0)  # State.IDLE
	var accepted: bool = bool(p2.call("_try_answer_kin_care"))
	_check("caregiver_accepts_care_task", accepted and int(p2.data.carrying) == 1,
		"carrying=%s" % str(p2.data.carrying))
	# 12. Delivery feeds the kin member, closes the obligation, records the act.
	var hunger_before: float = float(p1.data.hunger)
	p2.call("_finish_kin_care_delivery", p1, int(care_ob.get("obligation_id", -1)))
	var ob_closed: bool = true
	for ob_any2 in kin.call("get_obligations_for_person", id2):
		var ob2: Dictionary = ob_any2 if ob_any2 is Dictionary else {}
		if str(ob2.get("type", "")) == "care_feed" and int(ob2.get("to_id", -1)) == id1 and not bool(ob2.get("fulfilled", false)):
			ob_closed = false
	var counts: Dictionary = wm.call("get_event_type_counts") if wm.has_method("get_event_type_counts") else {}
	_check("care_delivery_feeds_kin", float(p1.data.hunger) > hunger_before + 3.0 and ob_closed,
		"hunger %.0f->%.0f closed=%s family_care_events=%s" % [
			hunger_before, float(p1.data.hunger), str(ob_closed), str(counts.get("family_care", 0))])
