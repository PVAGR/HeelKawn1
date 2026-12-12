## EnemySpawner.gd — Manages enemy spawning, waves, and difficulty scaling.
class_name EnemySpawner
extends Node

const INITIAL_RAID_SIZE: int = 3
const MAX_ENEMIES: int = 20
const MOBILE_INITIAL_RAID_SIZE: int = 2
const MOBILE_MAX_ENEMIES: int = 10
const RAID_INTERVAL_TICKS: int = 3000  # ~5 minutes at 1x speed = one raid every 5 in-game days
const SPAWN_INTERVAL_TICKS: int = RAID_INTERVAL_TICKS
const DIFFICULTY_SCALE: float = 1.1  # Increase difficulty by 10% each raid
const NO_TARGET_DESPAWN_TICKS: int = 200
const RAID_DURATION_TICKS: int = 500

var enemies: Array[Enemy] = []
@warning_ignore("unused_private_class_variable")
var _tick_counter: int = 0
@warning_ignore("unused_private_class_variable")
var _next_raid_tick: int = RAID_INTERVAL_TICKS
var _raid_number: int = 0
var _difficulty: float = 1.0
var _is_battle_active: bool = false
var _no_target_since_tick: int = -1
var _raid_start_tick: int = -1
var _encounter_kind: String = "none"
var _war_source_settlement_id: int = -1
var _war_target_settlement_id: int = -1
var _war_strength: float = 0.0


func _max_enemies_cap() -> int:
	if OS.has_feature("mobile") or DisplayServer.is_touchscreen_available():
		return MOBILE_MAX_ENEMIES
	return MAX_ENEMIES


func _ready() -> void:
	pass


func process_tick(world: World, tick: int) -> void:
	cleanup_dead_enemies()
	_is_battle_active = enemies.size() > 0
	if _is_battle_active:
		if _raid_start_tick >= 0 and (tick - _raid_start_tick) >= RAID_DURATION_TICKS:
			despawn_all()
			_no_target_since_tick = -1
			if tick % 100 == 0:
				print("[Combat] Battle cleared: timeout reached.")
			return
		var alive_pawns: int = PawnAccess.find_pawns().filter(
			func(p: HeelKawnian) -> bool: return is_instance_valid(p)
		).size()
		if alive_pawns < 2:
			if _no_target_since_tick < 0:
				_no_target_since_tick = tick
			elif tick - _no_target_since_tick >= NO_TARGET_DESPAWN_TICKS:
				despawn_all()
				_is_battle_active = false
				_no_target_since_tick = -1
				if tick % 100 == 0:
					print("[Combat] Raid cleared: No targets remaining.")
		else:
			_no_target_since_tick = -1
	else:
		_no_target_since_tick = -1
		_raid_start_tick = -1
	# Timed automatic raid spawning is disabled.
	# Raids must be spawned explicitly by war/battle state systems.


func spawn_raid(world: World) -> void:
	_raid_number += 1
	_difficulty = pow(DIFFICULTY_SCALE, _raid_number)
	var base_size: int = MOBILE_INITIAL_RAID_SIZE if (OS.has_feature("mobile") or DisplayServer.is_touchscreen_available()) else INITIAL_RAID_SIZE
	var raid_size: int = int(base_size * _difficulty)
	raid_size = clampi(raid_size, 1, _max_enemies_cap() - enemies.size())
	var spawn_edge: int = int((_raid_number + GameManager.tick_count / SPAWN_INTERVAL_TICKS) % 4)  # deterministic
	var spawned_count: int = _spawn_forces_internal(world, raid_size, spawn_edge, "raid", -1, -1, 0.0)
	if GameManager.tick_count % 100 == 0:
		print("[EnemySpawner] Raid #%d spawned: %d enemies (difficulty %.1fx)" % [_raid_number, spawned_count, _difficulty])


func spawn_war_forces(
		world: World,
		source_settlement_id: int,
		target_settlement_id: int,
		strength: float
) -> bool:
	if world == null or _is_battle_active or enemies.size() > 0:
		return false
	var norm_strength: float = maxf(0.0, strength)
	var war_size: int = clampi(2 + int(norm_strength / 60.0), 2, _max_enemies_cap())
	var edge_mix: int = int((source_settlement_id * 73856093) ^ (target_settlement_id * 19349663) ^ int(norm_strength * 100.0))
	var spawn_edge: int = abs(edge_mix) % 4
	var spawned_count: int = _spawn_forces_internal(
		world,
		war_size,
		spawn_edge,
		"war",
		source_settlement_id,
		target_settlement_id,
		norm_strength
	)
	if spawned_count <= 0:
		return false
	WorldMemory.record_event({
		"type": "war_battle_spawned",
		"source_settlement_id": source_settlement_id,
		"target_settlement_id": target_settlement_id,
		"strength": norm_strength,
		"spawned": spawned_count,
		"tick": GameManager.tick_count,
	})
	print("[War] Battle forces mobilized: %d units (src=%d -> dst=%d, strength=%.1f)" %
		[spawned_count, source_settlement_id, target_settlement_id, norm_strength])
	return true


func _spawn_forces_internal(
		world: World,
		force_size: int,
		spawn_edge: int,
		encounter_kind: String,
		source_settlement_id: int,
		target_settlement_id: int,
		strength: float
) -> int:
	_raid_start_tick = GameManager.tick_count
	_encounter_kind = encounter_kind
	_war_source_settlement_id = source_settlement_id
	_war_target_settlement_id = target_settlement_id
	_war_strength = strength
	var spawn_tiles: Array[Vector2i] = []

	# Raid destination: the formal settlement being raided (target if given,
	# else the first formal settlement). Raiders spawn on the nearest map edge
	# to it and march toward its center instead of wandering blind — without
	# this, edge-spawned raids time out before ever finding the village.
	var raid_center: Vector2i = Vector2i(-999999, -999999)
	var sm: Node = get_node_or_null("/root/SettlementMemory")
	if sm != null and sm.has_method("get_formal_settlements"):
		var formal: Array = sm.call("get_formal_settlements")
		var chosen: Dictionary = {}
		for s in formal:
			if not (s is Dictionary):
				continue
			if target_settlement_id >= 0 and int(s.get("settlement_id", -1)) != target_settlement_id:
				continue
			chosen = s
			break
		if chosen.is_empty() and not formal.is_empty() and formal[0] is Dictionary:
			chosen = formal[0]
		if not chosen.is_empty():
			# Settlements carry a center_region key (16x16-tile region index),
			# not a tile. Decode it to the region's center tile.
			var rk: int = int(chosen.get("center_region", -1))
			if rk >= 0:
				raid_center = Vector2i((rk & 0xFFFF) * 16 + 8, ((rk >> 16) & 0xFFFF) * 16 + 8)
	# No formal settlement yet: aim at the living pawn cluster instead so
	# early raids still march toward people rather than wandering blind.
	if raid_center.x < 0 and world != null:
		var pawns: Array = world.get_tree().get_nodes_in_group("pawns")
		var best_pawn: Node = null
		var best_id: int = 2147483647
		for p in pawns:
			if p == null or not is_instance_valid(p) or p.data == null or bool(p.data.is_dead):
				continue
			var pid: int = int(p.data.id)
			if pid < best_id:
				best_id = pid
				best_pawn = p
		if best_pawn != null:
			raid_center = best_pawn.data.tile_pos

	# When raiding a known settlement, pick the edge tile closest to it so the
	# march-in is short and readable (deterministic: pure distance comparison).
	if raid_center.x >= 0:
		var best_edge: int = spawn_edge
		var best_dist: int = 2147483647
		for e in range(4):
			var probe: Vector2i
			match e:
				0: probe = Vector2i(WorldData.WIDTH / 2, 0)
				1: probe = Vector2i(WorldData.WIDTH / 2, WorldData.HEIGHT - 1)
				2: probe = Vector2i(0, WorldData.HEIGHT / 2)
				3: probe = Vector2i(WorldData.WIDTH - 1, WorldData.HEIGHT / 2)
			var d: int = absi(probe.x - raid_center.x) + absi(probe.y - raid_center.y)
			if d < best_dist:
				best_dist = d
				best_edge = e
		spawn_edge = best_edge
	match spawn_edge:
		0:  # Top edge
			for x in range(0, WorldData.WIDTH, 5):
				spawn_tiles.append(Vector2i(x, 0))
		1:  # Bottom edge
			for x in range(0, WorldData.WIDTH, 5):
				spawn_tiles.append(Vector2i(x, WorldData.HEIGHT - 1))
		2:  # Left edge
			for y in range(0, WorldData.HEIGHT, 5):
				spawn_tiles.append(Vector2i(0, y))
		3:  # Right edge
			for y in range(0, WorldData.HEIGHT, 5):
				spawn_tiles.append(Vector2i(WorldData.WIDTH - 1, y))
	
	# Deterministic pseudo-shuffle: sort by stable hash tied to raid number.
	spawn_tiles.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		var kind_seed: int = 1 if encounter_kind == "war" else _raid_number
		var ha: int = int(((a.x * 73856093) ^ (a.y * 19349663) ^ (kind_seed * 83492791)) & 0x7FFFFFFF)
		var hb: int = int(((b.x * 73856093) ^ (b.y * 19349663) ^ (kind_seed * 83492791)) & 0x7FFFFFFF)
		return ha < hb
	)

	var spawned: int = 0
	for tile in spawn_tiles:
		if spawned >= force_size:
			break
		if enemies.size() >= _max_enemies_cap():
			break

		if not world.pathfinder.is_passable(tile):
			continue

		# Pick enemy type deterministically; war composition scales from strength.
		var enemy_type: int = Enemy.Type.RAIDER
		var ticket: int = int(((tile.x * 31 + tile.y * 17 + (spawned + 1) * 13 + spawn_edge * 19) & 0xFF))
		if encounter_kind == "war":
			if strength >= 220.0 and ticket % 10 < 4:
				enemy_type = Enemy.Type.BRIGAND
			if strength >= 360.0 and ticket % 10 < 2:
				enemy_type = Enemy.Type.WARLORD
		else:
			if _difficulty > 2.0 and ticket % 10 < 3:
				enemy_type = Enemy.Type.BRIGAND
			if _difficulty > 4.0 and ticket % 10 < 2:
				enemy_type = Enemy.Type.WARLORD

		var enemy := Enemy.new()
		add_child(enemy)
		enemies.append(enemy)
		enemy.bind(enemy_type, tile, world)
		# Point the enemy at the raid target so it marches in instead of wandering.
		if raid_center.x >= 0 and tile != raid_center:
			enemy.raid_destination_tile = raid_center
		spawned += 1
	_is_battle_active = enemies.size() > 0
	return spawned


func cleanup_dead_enemies() -> void:
	enemies = enemies.filter(func(e): return is_instance_valid(e) and e != null)
	if enemies.is_empty():
		_is_battle_active = false


func get_enemy_count() -> int:
	cleanup_dead_enemies()
	return enemies.size()


func despawn_all() -> void:
	cleanup_dead_enemies()
	for e in enemies:
		if e != null and is_instance_valid(e):
			e.queue_free()
	enemies.clear()
	_is_battle_active = false
	_raid_start_tick = -1
	_encounter_kind = "none"
	_war_source_settlement_id = -1
	_war_target_settlement_id = -1
	_war_strength = 0.0


func describe() -> String:
	return "Enemies: %d active / %d max (raid #%d, difficulty %.1fx)" % [
		get_enemy_count(), _max_enemies_cap(), _raid_number, _difficulty
	]
