extends SceneTree

## Claim-perf regression checklist: boots Main at 200x, suppresses the periodic
## JOB_DIAG window (its handler RESETS _claim_perf and the debug counters at
## tick 600), and snapshots the claim-path instrumentation at ~tick 640 so the
## numbers cover the whole boot->target span. Asserts generous ceilings that
## catch gross regressions of the fixed recompute storms (commit 48bf07c8)
## without being flaky on a loaded machine:
##   - claim worst_us   (fixed runs ~4.5-6.2ms; storm era 8-26ms)
##   - matrix recomputes (fixed ~42/window; per-tick storm era 82+)
##   - neural state misses (fixed ~75; region-churn era ~81-90)
##   - sum_ground_resources worst (fixed ~13us; uncached whole-map walks are ms)
## Run: Godot --headless --path . -s res://tools/claim_perf_checklist.gd
## Exit 0 = PASS, 1 = FAIL (threshold breached), 2 = harness broken.

const DEFAULT_TARGET_TICK: int = 599

const MAX_CLAIM_WORST_US: int = 15000
const MIN_CLAIM_SAMPLES: int = 100
const MAX_MATRIX_COMPUTES: int = 70
const MAX_NEURAL_MISSES: int = 110
const MAX_SGR_CALLS: int = 200
const MAX_SGR_WORST_US: int = 5000

var _target_tick: int = DEFAULT_TARGET_TICK
var _done: bool = false
var _pending_finish: int = 0
var _failed: bool = false


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ticks="):
			_target_tick = int(arg.get_slice("=", 1))
	call_deferred("_spawn_main")


func _spawn_main() -> void:
	## Permanent Tool Rule (AGENTS.md): this tool boots Main and advances the
	## simulation, so it MUST fence production autosave writes.
	if not OS.get_cmdline_user_args().has("--playtest-no-save"):
		push_error("[CLAIMCHK] this tool boots Main and must run with --playtest-no-save; refusing to run")
		quit(2)
		return
	var packed: PackedScene = load("res://scenes/main/Main.tscn") as PackedScene
	if packed == null:
		push_error("[CLAIMCHK] Failed to load Main.tscn")
		quit(2)
		return
	var main: Node = packed.instantiate()
	root.add_child(main)
	if not bool(main.get("_save_writes_disabled_for_playtest")):
		push_error("[CLAIMCHK] Main autosave fence not active (Main._save_writes_disabled_for_playtest=false); refusing to run")
		quit(2)
		return
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		push_error("[CLAIMCHK] GameManager missing after boot")
		quit(2)
		return
	if gm.has_method("set_game_tick_trace_enabled"):
		gm.call("set_game_tick_trace_enabled", false)
	if gm.has_method("set_speed"):
		gm.call("set_speed", 200.0)
	# Suppress the periodic JOB_DIAG window (its handler RESETS _claim_perf and
	# every debug counter at tick 600, mid-defer — without this the snapshot
	# below would only cover ticks 600+). The checklist prints its own numbers.
	var jm0: Node = root.get_node_or_null("JobManager")
	if jm0 != null:
		jm0.set("_job_diag_last_tick", 2147483647)
	print("[CLAIMCHK] Main instantiated; target tick %d (diag window suppressed)" % _target_tick)


func _process(_delta: float) -> bool:
	if _done:
		return false
	var gm: Node = root.get_node_or_null("GameManager")
	if gm == null:
		return false
	var tick: int = int(gm.get("tick_count"))
	if tick >= _target_tick:
		# Defer so the target tick's resumable cascade finishes before snapshot
		# (TickManager dispatches late slots across frames at 200x).
		_pending_finish += 1
		if _pending_finish >= 120:
			_finish(tick)
			return true
	return false


func _check(label: String, value_ok: bool, detail: String) -> void:
	if value_ok:
		print("[CLAIMCHK] PASS %s %s" % [label, detail])
	else:
		_failed = true
		print("[CLAIMCHK] FAIL %s %s" % [label, detail])


func _finish(tick: int) -> void:
	_done = true
	var jm: Node = root.get_node_or_null("JobManager")
	if jm == null or not jm.has_method("get_claim_perf_snapshot"):
		print("[CLAIMCHK] FAIL harness JobManager unavailable")
		quit(2)
		return
	var perf: Dictionary = jm.call("get_claim_perf_snapshot")
	var samples: int = int(perf.get("samples", 0))
	var worst_us: int = int(perf.get("worst_us", 0))
	var avg_cands: float = float(perf.get("avg_candidates", 0.0))
	var phase_parts: PackedStringArray = []
	for phase in ["ctx_vis", "ctx_vis_cached", "score_loop", "mutate"]:
		if perf.has(phase):
			var pd: Dictionary = perf[phase]
			phase_parts.append("%s avg=%d worst=%d n=%d" % [
				phase, int(pd.get("avg_us", 0)), int(pd.get("worst_us", 0)), int(pd.get("samples", 0))])
	print("[CLAIMCHK] tick=%d CLAIM samples=%d worst=%dus avg_candidates=%.1f %s" % [
		tick, samples, worst_us, avg_cands, " ".join(phase_parts)])
	_check("claim_samples", samples >= MIN_CLAIM_SAMPLES, "samples=%d min=%d" % [samples, MIN_CLAIM_SAMPLES])
	_check("claim_worst", worst_us <= MAX_CLAIM_WORST_US, "worst=%dus max=%dus" % [worst_us, MAX_CLAIM_WORST_US])
	# Neural-state recompute counters (WorldAI autoload, debug builds only).
	var wai: Node = root.get_node_or_null("WorldAI")
	var n_calls: int = -1
	var n_miss: int = -1
	var n_worst: int = -1
	if wai != null and "_gns_dbg_calls" in wai:
		n_calls = int(wai.get("_gns_dbg_calls"))
		n_miss = int(wai.get("_gns_dbg_miss"))
		n_worst = int(wai.get("_gns_dbg_worst_us"))
	print("[CLAIMCHK] NEURAL calls=%s miss=%s worst=%sus" % [str(n_calls), str(n_miss), str(n_worst)])
	if n_calls >= 0:
		_check("neural_misses", n_miss <= MAX_NEURAL_MISSES, "miss=%d max=%d" % [n_miss, MAX_NEURAL_MISSES])
	# Matrix-decision recompute counters (statics on the autoload script; read
	# via the Script resource because -s scripts compile before autoloads exist).
	var m_calls: int = -1
	var m_worst: int = -1
	var hm_script: Script = load("res://autoloads/HeelKawnianManager.gd")
	if hm_script != null:
		var mc_v: Variant = hm_script.get("_cmd_dbg_calls")
		if mc_v != null:
			m_calls = int(mc_v)
			m_worst = int(hm_script.get("_cmd_dbg_worst_us"))
	print("[CLAIMCHK] MATRIX computes=%s worst=%sus" % [str(m_calls), str(m_worst)])
	if m_calls >= 0:
		_check("matrix_computes", m_calls <= MAX_MATRIX_COMPUTES, "computes=%d max=%d" % [m_calls, MAX_MATRIX_COMPUTES])
	# Ground-resource scan counters (World node, debug builds only).
	var world: Node = root.get_node_or_null("Main/WorldViewport/World")
	if world != null and "_sgr_dbg_calls" in world:
		var s_calls: int = int(world.get("_sgr_dbg_calls"))
		var s_worst: int = int(world.get("_sgr_dbg_worst_us"))
		var tiles: int = int(world.get("_ground_items").size())
		print("[CLAIMCHK] SGR calls=%d worst=%dus ground_tiles=%d" % [s_calls, s_worst, tiles])
		_check("sgr_calls", s_calls <= MAX_SGR_CALLS, "calls=%d max=%d" % [s_calls, MAX_SGR_CALLS])
		_check("sgr_worst", s_worst <= MAX_SGR_WORST_US, "worst=%dus max=%dus" % [s_worst, MAX_SGR_WORST_US])
	if _failed:
		print("[CLAIMCHK] RESULT FAIL (threshold breached; see FAIL lines above)")
		quit(1)
	else:
		print("[CLAIMCHK] RESULT PASS")
		quit(0)
