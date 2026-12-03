## Job Claim Snapshot Smoke Test — Automated verification that the indexed job
## claim path stays deterministic, performant, and index-consistent.
## Attach to a Node in the scene tree and call run_test() to begin.
## Outputs a pass/fail report to the Godot console.
##
## Usage: In the Godot editor, create a Node in the scene, attach this script,
## and run the scene. The test will automatically execute and print results.
##
## Pass Criteria:
## - JobManager index integrity valid on every sample
## - open_jobs never > 200
## - null_claim_with_open does not grow unbounded while open jobs exist
## - Average claim latency stays under 2ms after warmup
## - claimed_jobs >= 5 by 60s mark

class_name JobClaimSnapshotSmokeTest
extends Node

const SAMPLE_INTERVAL_SEC: float = 1.0
const PHASE_1X_DURATION_SEC: float = 30.0
const PHASE_200X_DURATION_SEC: float = 60.0
const PHASE_RETURN_1X_DURATION_SEC: float = 30.0
const MAX_OPEN_JOBS_LIMIT: int = 200
const MAX_AVG_CLAIM_LATENCY_US: int = 2000
const MIN_CLAIMED_JOBS_AT_60S: int = 5

enum Phase { IDLE, PHASE_1X, PHASE_200X, PHASE_RETURN_1X, DONE }

var _phase: int = Phase.IDLE
var _phase_start_time: float = 0.0
var _last_sample_time: float = 0.0
var _samples: Array[Dictionary] = []
var _passed: bool = true
var _fail_reasons: Array[String] = []

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	call_deferred("run_test")

func run_test() -> void:
	print("\n" + "=".repeat(80))
	print("  JOB CLAIM SNAPSHOT SMOKE TEST STARTING")
	print("=".repeat(80))
	if GameManager != null:
		GameManager.set_speed_index(0)
		if GameManager.is_paused:
			GameManager.resume()
	_phase = Phase.PHASE_1X
	_phase_start_time = Time.get_ticks_msec() / 1000.0
	_last_sample_time = _phase_start_time
	_samples.clear()
	_passed = true
	_fail_reasons.clear()

func _process(_delta: float) -> void:
	if _phase == Phase.IDLE or _phase == Phase.DONE:
		return
	var now: float = Time.get_ticks_msec() / 1000.0
	var elapsed: float = now - _phase_start_time

	match _phase:
		Phase.PHASE_1X:
			if elapsed >= PHASE_1X_DURATION_SEC:
				print("[SMOKE] Switching to 200x...")
				if GameManager != null:
					GameManager.set_speed_index(5)
				_phase = Phase.PHASE_200X
				_phase_start_time = now
		Phase.PHASE_200X:
			if elapsed >= PHASE_200X_DURATION_SEC:
				print("[SMOKE] Switching back to 1x...")
				if GameManager != null:
					GameManager.set_speed_index(0)
				_phase = Phase.PHASE_RETURN_1X
				_phase_start_time = now
		Phase.PHASE_RETURN_1X:
			if elapsed >= PHASE_RETURN_1X_DURATION_SEC:
				_phase = Phase.DONE
				_generate_report()
				return

	if now - _last_sample_time >= SAMPLE_INTERVAL_SEC:
		_last_sample_time = now
		_sample()

func _sample() -> void:
	var s: Dictionary = {
		"phase": _phase,
		"time": Time.get_ticks_msec() / 1000.0,
		"tick": GameManager.tick_count if GameManager != null else 0,
		"open_jobs": 0,
		"claimed_jobs": 0,
		"null_claim_with_open": 0,
		"avg_claim_latency_us": 0,
		"index_valid": false,
		"index_errors": [],
	}

	if JobManager != null:
		s["open_jobs"] = JobManager.open_count()
		s["claimed_jobs"] = JobManager.claimed_count()
		s["null_claim_with_open"] = int(JobManager._diag_null_claim_with_open)
		if JobManager._claim_latency_samples > 0:
			s["avg_claim_latency_us"] = int(JobManager._claim_latency_total_us / JobManager._claim_latency_samples)
		var integrity: Dictionary = JobManager._verify_index_integrity()
		s["index_valid"] = bool(integrity.get("valid", false))
		s["index_errors"] = integrity.get("errors", [])

	_samples.append(s)

func _generate_report() -> void:
	print("\n" + "=".repeat(80))
	print("  JOB CLAIM SNAPSHOT SMOKE TEST REPORT")
	print("=".repeat(80))

	for s in _samples:
		if not s.index_valid:
			_fail("[index] integrity invalid at t=%.1f: %s" % [s.time, str(s.index_errors)])
		if s.open_jobs > MAX_OPEN_JOBS_LIMIT:
			_fail("[jobs] open_jobs=%d > %d at t=%.1f" % [s.open_jobs, MAX_OPEN_JOBS_LIMIT, s.time])

	# Claim latency after warmup (skip first 10s)
	for s in _samples:
		if s.time >= 10.0 and s.avg_claim_latency_us > MAX_AVG_CLAIM_LATENCY_US:
			_fail("[perf] avg claim latency %dus > %dus at t=%.1f" % [s.avg_claim_latency_us, MAX_AVG_CLAIM_LATENCY_US, s.time])
			break

	# Null claim with open jobs should not grow unbounded
	var max_null_claim: int = 0
	for s in _samples:
		max_null_claim = maxi(max_null_claim, s.null_claim_with_open)
	if max_null_claim > 500:
		_fail("[jobs] null_claim_with_open peaked at %d (possible claim starvation)" % max_null_claim)

	# Claimed jobs by 60s
	var s60: Dictionary = {}
	for s in _samples:
		if s.time >= 60.0:
			s60 = s
			break
	if s60.is_empty():
		_fail("[jobs] no sample at 60s mark")
	elif s60.claimed_jobs < MIN_CLAIMED_JOBS_AT_60S:
		_fail("[jobs] claimed_jobs=%d < %d at 60s" % [s60.claimed_jobs, MIN_CLAIMED_JOBS_AT_60S])

	if _passed:
		print("\n  RESULT: ALL CHECKS PASSED")
	else:
		print("\n  RESULT: FAILED")
		for reason in _fail_reasons:
			print("    - %s" % reason)
	print("=".repeat(80) + "\n")

func _fail(reason: String) -> void:
	_passed = false
	_fail_reasons.append(reason)
	print("[SMOKE_FAIL] %s" % reason)
