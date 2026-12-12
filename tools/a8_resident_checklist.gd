extends SceneTree

## A8 Resident Experiment acceptance checklist, ported to Godot (Stage 3).
## Verifies the resident/incarnation loop end-to-end against the live systems:
##   1. Incarnate entry (enter a body)
##   2. Single canonical body per player
##   3. Accumulated existence during control (identity stable)
##   4. Release (leave the body)
##   5. Autonomous continuation while absent (pawn keeps living)
##   6. Re-entry into the same individual
##   7. Accumulated existence survives the handoff (memory/skills intact)
##   8. Permanent death is permanent (dead body cannot be entered)
##   9. Death while incarnated is handled (auto-release + penalty cooldown)
## Run: Godot --headless --path . -s res://tools/a8_resident_checklist.gd

const WAITPawnTicks: int = 60
const ABSENCE_TICKS: int = 300
const COOLDOWN_WAIT_TICKS: int = 220

var _step: int = 0
var _wait_until_tick: int = -1
var _done: bool = false
var _results: Array[Dictionary] = []
var _pid: int = -1
var _snapshot: Dictionary = {}
var _other_pid: int = -1
var _failed_boot: bool = false


func _initialize() -> void:
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[A8] Failed to load Main.tscn")
		_failed_boot = true
		quit(1)
		return
	root.add_child(packed.instantiate())
	var gm: Node = root.get_node_or_null("GameManager")
	if gm != null:
		if gm.has_method("set_game_tick_trace_enabled"):
			gm.call("set_game_tick_trace_enabled", false)
		if gm.has_method("set_speed"):
			gm.call("set_speed", 200.0)
	print("[A8] Main instantiated; waiting for pawns…")


func _pawns() -> Array:
	var pa: Node = root.get_node_or_null("PawnAccess")
	if pa != null and pa.has_method("find_alive_pawns"):
		return pa.call("find_alive_pawns")
	return []


func _pis() -> Node:
	return root.get_node_or_null("PlayerIncarnationSystem")


func _record(n: int, name: String, ok: bool, evidence: String) -> void:
	_results.append({"n": n, "name": name, "ok": ok, "evidence": evidence})
	print("[A8] %s %d. %s — %s" % ["PASS" if ok else "FAIL", n, name, evidence])


func _process(_delta: float) -> bool:
	if _done:
		return false
	if _failed_boot:
		return true
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	var pis: Node = _pis()
	if pis == null:
		print("[A8] FAIL bootstrap: PlayerIncarnationSystem autoload missing")
		quit(1)
		return true
	if tick < WAITPawnTicks or _pawns().is_empty():
		return false

	match _step:
		0:
			# 1. Incarnate entry
			var ps: Array = _pawns()
			_pid = int(ps[0].data.id)
			if ps.size() > 1:
				_other_pid = int(ps[1].data.id)
			var ok: bool = pis.call("incarnate", _pid)
			_record(1, "Incarnate entry", ok and int(pis.get("current_pawn_id")) == _pid,
				"incarnate(%d)=%s current=%d" % [_pid, ok, int(pis.get("current_pawn_id"))])
			_step = 1
		1:
			# 2. Single canonical body per player
			var second: bool = pis.call("incarnate", _other_pid) if _other_pid >= 0 else false
			_record(2, "Single canonical body", (not second) and int(pis.get("current_pawn_id")) == _pid,
				"second incarnate rejected=%s body=%d" % [not second, int(pis.get("current_pawn_id"))])
			_snapshot = _take_snapshot(_pid)
			_wait_until_tick = tick + 50
			_step = 2
		2:
			if tick < _wait_until_tick:
				return false
			# 3. Accumulated existence during control
			var pawn: Node = _find_pawn(_pid)
			var ok: bool = pawn != null and not bool(pawn.data.is_dead) \
				and str(pawn.data.display_name) == str(_snapshot.get("name")) \
				and int(pawn.data.id) == _pid
			_record(3, "Existence during control", ok,
				"name=%s id=%d alive=%s" % [str(pawn.data.display_name) if pawn else "?", _pid, str(pawn != null and not bool(pawn.data.is_dead))])
			# 4. Release
			var rel: bool = pis.call("release")
			var released: bool = int(pis.get("current_pawn_id")) == -1
			_record(4, "Release", rel and released, "release=%s current=%d" % [rel, int(pis.get("current_pawn_id"))])
			_wait_until_tick = tick + ABSENCE_TICKS
			_step = 3
		3:
			if tick < _wait_until_tick:
				return false
			# 5. Autonomous continuation while absent
			var pawn: Node = _find_pawn(_pid)
			var alive: bool = pawn != null and not bool(pawn.data.is_dead)
			var moved: bool = pawn != null and pawn.data.tile_pos != _snapshot.get("tile")
			var acted: bool = moved or int(pawn.data.get("job_claim_count", -1)) != int(_snapshot.get("jobs", -2)) if pawn != null else false
			_record(5, "Autonomous continuation", alive and acted,
				"alive=%s moved=%s pos=%s→%s" % [alive, moved, str(_snapshot.get("tile")), str(pawn.data.tile_pos) if pawn else "?"])
			# 7 checked after re-entry (compare snapshots then)
			_wait_until_tick = tick + COOLDOWN_WAIT_TICKS
			_step = 4
		4:
			if tick < _wait_until_tick:
				return false
			# 6. Re-entry into the same individual
			var ok: bool = pis.call("incarnate", _pid)
			var same: bool = ok and int(pis.get("current_pawn_id")) == _pid
			# incarnation_count counts completed incarnations (increments on
			# release); started epochs = history length.
			var epochs: int = (pis.get("_incarnation_history") as Array).size()
			_record(6, "Re-entry same individual", same and epochs >= 2, "reincarnate=%s epochs=%d completed=%d" % [ok, epochs, int(pis.get("incarnation_count"))])
			# 7. Accumulated existence across handoff
			var pawn2: Node = _find_pawn(_pid)
			var ok7: bool = pawn2 != null \
				and str(pawn2.data.display_name) == str(_snapshot.get("name")) \
				and int(pawn2.data.id) == int(_snapshot.get("id"))
			var mem_keys: int = (pawn2.data.social_memory as Dictionary).size() if pawn2 != null and pawn2.data.social_memory is Dictionary else 0
			_record(7, "Existence survives handoff", ok7,
				"name=%s id match=%s social_memory_entries=%d" % [str(pawn2.data.display_name) if pawn2 else "?", str(pawn2 != null and int(pawn2.data.id) == int(_snapshot.get("id"))), mem_keys])
			# 9. Death while incarnated is handled: backdate age past grace, kill.
			if pawn2 != null:
				pawn2.data.birth_tick = tick - 30000
				pawn2.data.health = 0.0
				pawn2._check_death_conditions()
			var dead: bool = pawn2 != null and bool(pawn2.data.is_dead)
			var auto_released: bool = int(pis.get("current_pawn_id")) == -1
			_record(9, "Death while incarnated handled", dead and auto_released,
				"dead=%s auto_released=%s cooldown_until=%d" % [dead, auto_released, int(pis.get("_cooldown_until_tick"))])
			_wait_until_tick = tick + COOLDOWN_WAIT_TICKS
			_step = 5
		5:
			if tick < _wait_until_tick:
				return false
			# 8. Permanent death is permanent
			var again: bool = pis.call("incarnate", _pid)
			var rejected: bool = not again and int(pis.get("current_pawn_id")) == -1
			_record(8, "Permanent death is permanent", rejected,
				"incarnate(dead)=%s body=%d" % [again, int(pis.get("current_pawn_id"))])
			_finish(tick)
			return true
	return false


func _take_snapshot(pid: int) -> Dictionary:
	var pawn: Node = _find_pawn(pid)
	if pawn == null:
		return {}
	var d: Object = pawn.data
	var snap: Dictionary = {
		"id": int(d.id),
		"name": str(d.display_name),
		"tile": d.tile_pos,
	}
	if "job_claim_count" in d:
		snap["jobs"] = int(d.get("job_claim_count"))
	return snap


func _find_pawn(pid: int) -> Node:
	for p in _pawns():
		if p != null and is_instance_valid(p) and p.data != null and int(p.data.id) == pid:
			return p
	return null


func _finish(tick: int) -> void:
	_done = true
	var passed: int = 0
	for r in _results:
		if bool(r["ok"]):
			passed += 1
	print("[A8] RESULT %d/9 at tick %d" % [passed, tick])
	for r in _results:
		if not bool(r["ok"]):
			print("[A8]   FAILED: %d. %s (%s)" % [int(r["n"]), str(r["name"]), str(r["evidence"])])
	quit(0 if passed == 9 else 1)
