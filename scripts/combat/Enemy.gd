## Enemy.gd — Hostile entity (raider, brigand) that attacks the colony.
## Enemies spawn in groups, patrol the map, and attempt to destroy buildings/kill pawns.
extends Node2D
class_name Enemy

enum Type { RAIDER, BRIGAND, WARLORD }

const ENEMY_AI_INTERVAL_TICKS: int = 2
const TARGET_SCAN_INTERVAL_TICKS: int = 30
const CHASE_REPATH_INTERVAL_TICKS: int = 10
const ENEMY_WANDER_PATH_INTERVAL_TICKS: int = 12
const ENEMY_WANDER_RETRY_TICKS: int = 45
const ENEMY_CHASE_RETRY_TICKS: int = 15

const SPECIES_DATA: Dictionary = {
	Type.RAIDER: {
		"name": "Raider",
		"color": Color("#8b0000"),  # dark red
		"speed": 280.0,  # px/s at 1x; pawns walk 240px/s (24 tiles/s) — enemies must outrun them
		"size": 5.0,
		"health": 30.0,
		"melee_damage": 8.0,  # per hit
		"attack_cooldown": 60,  # ticks between attacks
		"vision_range": 80.0,
	},
	Type.BRIGAND: {
		"name": "Brigand",
		"color": Color("#b22222"),  # firebrick
		"speed": 320.0,
		"size": 5.5,
		"health": 40.0,
		"melee_damage": 10.0,
		"attack_cooldown": 50,
		"vision_range": 100.0,
	},
	Type.WARLORD: {
		"name": "Warlord",
		"color": Color("#8b0000"),  # dark red
		"speed": 360.0,
		"size": 6.5,
		"health": 60.0,
		"melee_damage": 15.0,
		"attack_cooldown": 40,
		"vision_range": 120.0,
	},
}

@export var enemy_type: Type = Type.RAIDER

var tile_pos: Vector2i = Vector2i.ZERO
var world_pos: Vector2 = Vector2.ZERO
var health: float = 30.0
var max_health: float = 30.0
var age_ticks: int = 0
var attack_cooldown: int = 0
var _world: World = null
var _target_pawn: HeelKawnian = null
var _current_path: Array[Vector2i] = []
var _path_index: int = 0
var _dead: bool = false
var _incapacitated: bool = false
var _anim_t: float = 0.0
var _sfx: AudioStreamPlayer2D = null
var _hit_flash_ticks: int = 0
var _stable_enemy_id: int = 0
var _last_target_scan_tick: int = -TARGET_SCAN_INTERVAL_TICKS
var _last_chase_repath_tick: int = -CHASE_REPATH_INTERVAL_TICKS
var _last_chase_target_tile: Vector2i = Vector2i(-999999, -999999)
var _last_wander_path_fail_target: Vector2i = Vector2i(-999999, -999999)
var _next_wander_path_retry_tick: int = -1
var _last_chase_path_fail_target: Vector2i = Vector2i(-999999, -999999)
## Where this raid is headed (settlement center) while no pawn is in vision.
## Set by EnemySpawner at spawn; enemies march there, then wander normally.
var raid_destination_tile: Vector2i = Vector2i(-999999, -999999)
var _next_chase_path_retry_tick: int = -1

func _enemy_stream(label: String) -> StringName:
	return StringName("enemy:%d:%d:%d:%s" % [int(enemy_type), tile_pos.x, tile_pos.y, label])


func _enemy_salt(extra: int = 0) -> int:
	return GameManager.tick_count + age_ticks * 1009 + int(enemy_type) * 37 + extra

func _ready() -> void:
	add_to_group("enemies")
	GameManager.game_tick.connect(_on_game_tick)
	_sfx = AudioStreamPlayer2D.new()
	_sfx.max_distance = 360.0
	_sfx.volume_db = -4.0
	add_child(_sfx)
	queue_redraw()


func bind(p_enemy_type: Type, p_tile: Vector2i, p_world: World) -> void:
	enemy_type = p_enemy_type
	tile_pos = p_tile
	world_pos = p_world.tile_to_world(tile_pos)
	position = world_pos
	_world = p_world
	var spec = SPECIES_DATA[enemy_type]
	health = spec.health
	max_health = spec.health
	age_ticks = 0
	attack_cooldown = 0
	_stable_enemy_id = _make_stable_enemy_id(p_enemy_type, p_tile)


func _physics_process(delta: float) -> void:
	if _dead or _incapacitated or _world == null:
		return

	_anim_t += delta * 5.5
	
	# Move along current path or toward target pawn
	var target_world: Vector2
	var chasing_pawn: bool = false
	if _target_pawn != null and is_instance_valid(_target_pawn):
		target_world = _target_pawn.position
		chasing_pawn = true
	elif not _current_path.is_empty() and _path_index < _current_path.size():
		target_world = _world.tile_to_world(_current_path[_path_index])
	else:
		return

	var spec = SPECIES_DATA[enemy_type]
	# Enemies move in real time but all game logic (raid timers, AI, combat
	# cooldowns) runs on game ticks. Scale movement by the game speed so a
	# raid can actually cross the map within its tick budget at high speeds.
	# Pawns move 24 tiles (240px) per game tick, so enemy spec speeds (~280px/s
	# = 280px per 1s tick) keep raids able to run down fleeing pawns.
	var speed_scale: float = clampf(GameManager.game_speed if GameManager != null else 1.0, 1.0, 200.0)
	var step: float = spec.speed * delta * speed_scale
	# Sweep through waypoints: a large step must carry over to the next tile
	# instead of overshooting and oscillating around it forever.
	while step > 0.0:
		var to_target: Vector2 = target_world - position
		var d: float = to_target.length()
		if step < d:
			position += to_target.normalized() * step
			break
		# Reached this waypoint; snap and continue with leftover step.
		position = target_world
		tile_pos = _world.world_to_tile(target_world)
		step -= d
		if chasing_pawn:
			break
		if not _current_path.is_empty() and _path_index < _current_path.size():
			_path_index += 1
			if _path_index < _current_path.size():
				target_world = _world.tile_to_world(_current_path[_path_index])
			else:
				break
		else:
			break


func _on_game_tick(tick: int) -> void:
	if _dead or _incapacitated or _world == null:
		return
	if _hit_flash_ticks > 0:
		_hit_flash_ticks -= 1
	
	# Keep the same per-enemy cadence, but spread phases by stable enemy id.
	if not _enemy_ai_due(tick):
		return
	
	age_ticks += 1
	if attack_cooldown > 0:
		attack_cooldown -= 1
	
	# Look for target pawn
	_select_target(tick)
	
	# If we have a target, attack or move toward it
	if _target_pawn != null and is_instance_valid(_target_pawn):
		var dist_to_target: float = position.distance_to(_target_pawn.position)
		var spec = SPECIES_DATA[enemy_type]

		if dist_to_target < spec.size * 3 + 8:  # Melee range
			_attack_pawn(_target_pawn)
		else:
			var target_tile: Vector2i = _world.world_to_tile(_target_pawn.position)
			_maybe_repath_to_target(target_tile, tick)
	else:
		# March toward the raid destination (settlement) if set and unreached,
		# otherwise random wander. Keeps edge-spawned raids from timing out
		# before they ever find the village.
		var dest_valid: bool = raid_destination_tile.x >= 0 \
			and raid_destination_tile != tile_pos \
			and _world.data.in_bounds(raid_destination_tile.x, raid_destination_tile.y)
		if dest_valid:
			var dest_world: Vector2 = _world.tile_to_world(raid_destination_tile)
			if position.distance_to(dest_world) > _world.TILE_PIXELS * 2.0:
				_maybe_repath_to_target(raid_destination_tile, tick)
			else:
				# Arrived at the raid target area; vision-based targeting
				# (80-120px = 8-12 tiles) now takes over. Do not drop early:
				# the old vision*1.5 threshold (120px) fired ~12 tiles away,
				# after which enemies wandered blind and raids timed out.
				raid_destination_tile = Vector2i(-999999, -999999)
		if _current_path.is_empty() and WorldRNG.chance_for(_enemy_stream("idle_wander"), 0.05, _enemy_salt(3)):
			_wander()


func _select_target(tick: int) -> void:
	if _has_valid_target() and tick - _last_target_scan_tick < TARGET_SCAN_INTERVAL_TICKS:
		return
	if not _target_scan_due(tick):
		return
	_last_target_scan_tick = tick
	
	var spec = SPECIES_DATA[enemy_type]
	var range_sq: float = spec.vision_range * spec.vision_range
	
	# Target closest pawn
	var closest_pawn: HeelKawnian = null
	var closest_dist_sq: float = INF
	
	for pawn in PawnAccess.find_alive_pawns():
		if not is_instance_valid(pawn):
			continue
		var dist_sq: float = (pawn.position - position).length_squared()
		if dist_sq < range_sq and dist_sq < closest_dist_sq:
			closest_pawn = pawn
			closest_dist_sq = dist_sq
	
	_target_pawn = closest_pawn


func _attack_pawn(pawn: HeelKawnian) -> void:
	if attack_cooldown > 0 or pawn == null or not is_instance_valid(pawn):
		return

	var spec = SPECIES_DATA[enemy_type]
	var damage: float = spec.melee_damage

	damage *= WorldRNG.range_for(_enemy_stream("attack_damage"), 0.8, 1.2, _enemy_salt(5))

	pawn.data.health = max(0.0, pawn.data.health - damage)
	pawn.data.add_mood_event(MoodEvent.Type.DREAD, 80.0, 400)
	attack_cooldown = spec.attack_cooldown
	_play_sfx("res://assets/audio/enemy_attack.ogg", WorldRNG.range_for(_enemy_stream("attack_pitch"), 0.9, 1.05, _enemy_salt(7)))

	if GameManager.verbose_logs():
		print("[Enemy] %s attacked %s for %.1f damage (health %.1f)" %
			[spec.name, pawn.data.display_name, damage, pawn.data.health])

	# If pawn dies from this hit, trigger despair cascade
	if pawn.data.health <= 0:
		pawn._check_death_conditions()


func _wander() -> void:
	if _has_active_path():
		return
	var tick: int = GameManager.tick_count if GameManager != null else 0
	if not _enemy_wander_path_due(tick):
		return
	var spec = SPECIES_DATA[enemy_type]
	var range_tiles: int = int(spec.vision_range / 8.0)

	var spread: int = range_tiles * 2 + 1
	var target_x: int = tile_pos.x + WorldRNG.index_for(_enemy_stream("wander_x"), spread, _enemy_salt(11)) - range_tiles
	var target_y: int = tile_pos.y + WorldRNG.index_for(_enemy_stream("wander_y"), spread, _enemy_salt(13)) - range_tiles
	target_x = clampi(target_x, 0, WorldData.WIDTH - 1)
	target_y = clampi(target_y, 0, WorldData.HEIGHT - 1)
	var target_tile: Vector2i = Vector2i(target_x, target_y)
	if target_tile == tile_pos:
		return
	if target_tile == _last_wander_path_fail_target and tick < _next_wander_path_retry_tick:
		return

	_current_path = _world.pathfinder.find_path(tile_pos, target_tile)
	_path_index = 0
	if _current_path.is_empty():
		_last_wander_path_fail_target = target_tile
		_next_wander_path_retry_tick = tick + ENEMY_WANDER_RETRY_TICKS
	else:
		_last_wander_path_fail_target = Vector2i(-999999, -999999)
		_next_wander_path_retry_tick = -1


func _maybe_repath_to_target(target_tile: Vector2i, tick: int) -> void:
	var target_changed: bool = target_tile != _last_chase_target_tile
	var path_stale: bool = not _has_active_path()
	var interval_due: bool = tick - _last_chase_repath_tick >= CHASE_REPATH_INTERVAL_TICKS and _chase_repath_due(tick)
	if not path_stale and not interval_due and not (target_changed and _chase_repath_due(tick)):
		return
	if target_tile == _last_chase_path_fail_target and tick < _next_chase_path_retry_tick:
		return
	_current_path = _world.pathfinder.find_path(tile_pos, target_tile)
	_path_index = 0
	_last_chase_target_tile = target_tile
	_last_chase_repath_tick = tick
	if _current_path.is_empty():
		_last_chase_path_fail_target = target_tile
		_next_chase_path_retry_tick = tick + ENEMY_CHASE_RETRY_TICKS
	else:
		_last_chase_path_fail_target = Vector2i(-999999, -999999)
		_next_chase_path_retry_tick = -1


func _has_valid_target() -> bool:
	return _target_pawn != null and is_instance_valid(_target_pawn) and _target_pawn.data != null and not bool(_target_pawn.data.is_dead)


func _has_active_path() -> bool:
	return not _current_path.is_empty() and _path_index < _current_path.size()


func _make_stable_enemy_id(p_enemy_type: Type, p_tile: Vector2i) -> int:
	return abs((p_tile.y * WorldData.WIDTH + p_tile.x) * 8 + int(p_enemy_type))


func _enemy_ai_due(tick: int) -> bool:
	return posmod(tick + _stable_enemy_id, ENEMY_AI_INTERVAL_TICKS) == 0


func _target_scan_due(tick: int) -> bool:
	return posmod(tick + _stable_enemy_id, TARGET_SCAN_INTERVAL_TICKS) == 0


func _chase_repath_due(tick: int) -> bool:
	return posmod(tick + _stable_enemy_id, CHASE_REPATH_INTERVAL_TICKS) == 0


func _enemy_wander_path_due(tick: int) -> bool:
	return posmod(tick + _stable_enemy_id, ENEMY_WANDER_PATH_INTERVAL_TICKS) == 0


func take_damage(damage: float) -> void:
	if _dead or _incapacitated:
		return
	health = max(0.0, health - damage)
	_hit_flash_ticks = 4
	if health <= 0:
		if not _incapacitate():
			_die()


## Attempt to incapacitate instead of kill. Returns true if successfully incapacitated.
func _incapacitate() -> bool:
	if PrisonerManager == null:
		return false
	if not PrisonerManager.capture_enemy(self):
		return false
	_incapacitated = true
	_current_path.clear()
	_target_pawn = null
	remove_from_group("enemies")
	add_to_group("prisoners")
	queue_redraw()
	if GameManager.verbose_logs():
		print("[Enemy] %s incapacitated and taken prisoner" % get_species_name())
	return true


func _die() -> void:
	_dead = true
	var _spec = SPECIES_DATA[enemy_type]
	# Drop loot
	_drop_loot()
	_play_sfx("res://assets/audio/enemy_die.ogg", 0.9)
	remove_from_group("enemies")
	queue_free()


func _drop_loot() -> void:
	# Enemies drop random loot: wood, stone, or items
	var loot_type: int = Item.Type.NONE
	var loot_qty: int = 0
	
	match WorldRNG.index_for(_enemy_stream("loot_type"), 3, _enemy_salt(17)):
		0:  # Wood
			loot_type = Item.Type.WOOD
			loot_qty = WorldRNG.index_for(_enemy_stream("loot_qty_wood"), 3, _enemy_salt(19)) + 1
		1:  # Stone
			loot_type = Item.Type.STONE
			loot_qty = WorldRNG.index_for(_enemy_stream("loot_qty_stone"), 3, _enemy_salt(23)) + 2
		2:  # Food
			loot_type = Item.Type.MEAT
			loot_qty = WorldRNG.index_for(_enemy_stream("loot_qty_meat"), 2, _enemy_salt(29)) + 1
	
	if loot_type != Item.Type.NONE:
		var sp: Stockpile = StockpileManager.find_drop_zone(loot_type, tile_pos, _world.pathfinder)
		if sp != null:
			sp.add_item(loot_type, loot_qty)
			if GameManager.verbose_logs():
				print("[Enemy] %s dropped %d %s" % [SPECIES_DATA[enemy_type].name, loot_qty, Item.name_for(loot_type)])


func _draw() -> void:
	if _dead:
		return
	var spec = SPECIES_DATA[enemy_type]
	var color: Color = spec.color
	if _incapacitated:
		color = Color(0.5, 0.5, 0.5, 0.7)
		draw_circle(Vector2.ZERO, spec.size * 0.8, color)
		draw_circle(Vector2.ZERO, 1.5, Color(0.9, 0.5, 0.2))
		return
	var pulse: float = 0.2 + 0.2 * (sin(_anim_t) * 0.5 + 0.5)
	# Health affects color brightness
	var health_factor: float = clamp(health / max_health, 0.2, 1.0)
	color = color.lerp(Color.BLACK, 1.0 - health_factor)
	draw_circle(Vector2.ZERO, spec.size, color)
	if _hit_flash_ticks > 0:
		draw_circle(Vector2.ZERO, spec.size + 0.6, Color(1.0, 0.35, 0.2, 0.45))
	draw_circle(Vector2.ZERO, spec.size + 0.8, Color(color.r, color.g, color.b, pulse), false)
	# Compact health bar under enemy
	var ratio: float = clamp(health / max_health, 0.0, 1.0)
	var w: float = spec.size * 2.2
	var bg := Rect2(Vector2(-w * 0.5, spec.size + 2.8), Vector2(w, 1.1))
	draw_rect(bg, Color(0, 0, 0, 0.7), true)
	if ratio > 0.0:
		draw_rect(Rect2(bg.position, Vector2(bg.size.x * ratio, bg.size.y)), Color(1.0, 0.25, 0.2), true)


func get_species_name() -> String:
	return SPECIES_DATA[enemy_type].name


func _play_sfx(path: String, pitch: float = 1.0) -> void:
	if _sfx == null:
		return
	if ResourceLoader.exists(path):
		var stream: AudioStream = load(path)
		if stream != null:
			_sfx.stream = stream
			_sfx.pitch_scale = pitch
			_sfx.play()
			return
	_play_tone(180.0 * pitch, 0.055, 0.09)


func _play_tone(freq: float, duration: float, amp: float) -> void:
	if _sfx == null:
		return
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = 22050
	gen.buffer_length = max(0.06, duration + 0.03)
	_sfx.stop()
	_sfx.stream = gen
	_sfx.pitch_scale = 1.0
	_sfx.play()
	var pb: AudioStreamGeneratorPlayback = _sfx.get_stream_playback() as AudioStreamGeneratorPlayback
	if pb == null:
		return
	var frames: int = int(gen.mix_rate * duration)
	for i in range(frames):
		var t: float = float(i) / float(gen.mix_rate)
		var sample: float = sin(TAU * freq * t) * amp
		pb.push_frame(Vector2(sample, sample))
