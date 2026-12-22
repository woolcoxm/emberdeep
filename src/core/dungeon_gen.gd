extends RefCounted
class_name DungeonGen

## Seeded room-and-corridor dungeon generator.
## Guarantees:
##  - at least 2 rooms, all rooms connected by L-corridors between consecutive rooms
##  - stairs placed in the last room's center, player start in the first room's center
##  - enemy/item spawns only on floor tiles at Manhattan distance >= 8 from the start
## Fully deterministic for a given (seed, floor_num).

const TILE_WALL := 0
const TILE_FLOOR := 1
const TILE_STAIRS := 2
const TILE_SHRINE := 3
const TILE_VENT := 4

const MAP_W := 48
const MAP_H := 32
const MAX_ROOMS := 12
const MIN_SPAWN_DISTANCE := 8


static func generate(seed_value: int, floor_num: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(seed_value) * 1000003 + floor_num * 7919

	var rooms: Array[Rect2i] = []
	var attempts := 0
	while rooms.size() < MAX_ROOMS and attempts < 300:
		attempts += 1
		var rw := rng.randi_range(4, 9)
		var rh := rng.randi_range(4, 7)
		var rx := rng.randi_range(1, MAP_W - rw - 2)
		var ry := rng.randi_range(1, MAP_H - rh - 2)
		var rect := Rect2i(rx, ry, rw, rh)
		var ok := true
		for other: Rect2i in rooms:
			if rect.grow(1).intersects(other):
				ok = false
				break
		if ok:
			rooms.append(rect)

	# Fallback for pathological seeds: two fixed, well-separated rooms.
	if rooms.size() < 2:
		rooms.clear()
		rooms.append(Rect2i(1, 1, 8, 6))
		rooms.append(Rect2i(MAP_W - 10, MAP_H - 8, 8, 6))

	var tiles := PackedInt32Array()
	tiles.resize(MAP_W * MAP_H)
	tiles.fill(TILE_WALL)

	for room: Rect2i in rooms:
		_carve_room(tiles, room)

	# Connect consecutive rooms -> guarantees the whole map is one connected region.
	for i in range(1, rooms.size()):
		_carve_corridor(tiles, _room_center(rooms[i - 1]), _room_center(rooms[i]), rng)

	var start := _room_center(rooms[0])
	var stairs := _room_center(rooms[rooms.size() - 1])
	_set_tile(tiles, stairs.x, stairs.y, TILE_STAIRS)

	# Candidate spawn tiles: floor only (never stairs), far enough from the start.
	var eligible: Array[Vector2i] = []
	for y in range(MAP_H):
		for x in range(MAP_W):
			if _get_tile(tiles, x, y) == TILE_FLOOR:
				if absi(x - start.x) + absi(y - start.y) >= MIN_SPAWN_DISTANCE:
					eligible.append(Vector2i(x, y))
	# Shuffle deterministically so consecutive picks never overlap.
	for i in range(eligible.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp := eligible[i]
		eligible[i] = eligible[j]
		eligible[j] = tmp

	var enemy_count := 3 + floor_num
	if floor_num == 10:
		enemy_count = 6  # guardian + 5 adds
	var kinds := _enemy_kinds(rng, floor_num, enemy_count)

	var enemy_spawns: Array[Dictionary] = []
	var pick := 0
	for kind in kinds:
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick >= eligible.size():
			break
		enemy_spawns.append({"kind": kind, "x": eligible[pick].x, "y": eligible[pick].y})
		pick += 1

	var item_spawns: Array[Dictionary] = []
	var potion_count := rng.randi_range(1, 3)
	for i in range(potion_count):
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick >= eligible.size():
			break
		item_spawns.append({"kind": "potion", "x": eligible[pick].x, "y": eligible[pick].y})
		pick += 1
	if rng.randf() < 0.6:
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick < eligible.size():
			item_spawns.append({"kind": "amulet", "x": eligible[pick].x, "y": eligible[pick].y})
			pick += 1  # keep picks strictly monotonic so later spawns (shrines) can't collide
	if rng.randf() < 0.35:
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick < eligible.size():
			item_spawns.append({"kind": "charm", "x": eligible[pick].x, "y": eligible[pick].y})
			pick += 1
	if rng.randf() < 0.4:
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick < eligible.size():
			item_spawns.append({"kind": "tonic", "x": eligible[pick].x, "y": eligible[pick].y})
			pick += 1

	# Ember shrines: one-shot healing tiles on floors 4+, never near the start.
	var shrine_spawns: Array[Dictionary] = []
	if floor_num >= 4:
		while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
			pick += 1
		if pick < eligible.size():
			var sp := eligible[pick]
			shrine_spawns.append({"kind": "shrine", "x": sp.x, "y": sp.y})
			_set_tile(tiles, sp.x, sp.y, TILE_SHRINE)
			pick += 1

	var vent_spawns: Array[Dictionary] = []
	if floor_num >= 3:
		var vent_count := 2 if floor_num >= 7 else 1
		for i in range(vent_count):
			while pick < eligible.size() and _occupied_by_spawn(enemy_spawns, eligible[pick]):
				pick += 1
			if pick >= eligible.size():
				break
			var vp := eligible[pick]
			vent_spawns.append({"kind": "vent", "x": vp.x, "y": vp.y})
			_set_tile(tiles, vp.x, vp.y, TILE_VENT)
			pick += 1

	return {
		"tiles": tiles,
		"rooms": rooms,
		"start": start,
		"stairs": stairs,
		"enemy_spawns": enemy_spawns,
		"item_spawns": item_spawns,
		"shrine_spawns": shrine_spawns,
		"vent_spawns": vent_spawns,
	}


static func _occupied_by_spawn(spawns: Array[Dictionary], pos: Vector2i) -> bool:
	for s in spawns:
		if int(s["x"]) == pos.x and int(s["y"]) == pos.y:
			return true
	return false


static func _enemy_kinds(rng: RandomNumberGenerator, floor_num: int, count: int) -> Array[String]:
	var kinds: Array[String] = []
	var adds := count
	if floor_num == 10:
		kinds.append("guardian")
		adds = count - 1
	for i in range(adds):
		kinds.append(_pick_kind(rng, floor_num))
	return kinds


static func _pick_kind(rng: RandomNumberGenerator, floor_num: int) -> String:
	var roll := rng.randf()
	if floor_num >= 7:
		if roll < 0.2:
			return "rat"
		elif roll < 0.4:
			return "acolyte"
		elif roll < 0.6:
			return "hound"
		elif roll < 0.75:
			return "leech"
		elif roll < 0.9:
			return "shambler"
		else:
			return "wraith"
	if floor_num >= 5:
		if roll < 0.25:
			return "rat"
		elif roll < 0.5:
			return "acolyte"
		elif roll < 0.7:
			return "hound"
		elif roll < 0.85:
			return "leech"
		else:
			return "shambler"
	if floor_num >= 3:
		if roll < 0.35:
			return "rat"
		elif roll < 0.65:
			return "acolyte"
		elif roll < 0.85:
			return "leech"
		else:
			return "hound"
	if floor_num >= 2:
		return "rat" if roll < 0.6 else "acolyte"
	return "rat"


static func _room_center(room: Rect2i) -> Vector2i:
	return Vector2i(room.position.x + room.size.x / 2, room.position.y + room.size.y / 2)


static func _carve_room(tiles: PackedInt32Array, room: Rect2i) -> void:
	for y in range(room.position.y, room.position.y + room.size.y):
		for x in range(room.position.x, room.position.x + room.size.x):
			_set_tile(tiles, x, y, TILE_FLOOR)


static func _carve_corridor(tiles: PackedInt32Array, a: Vector2i, b: Vector2i, rng: RandomNumberGenerator) -> void:
	if rng.randf() < 0.5:
		_carve_h(tiles, a.x, b.x, a.y)
		_carve_v(tiles, a.y, b.y, b.x)
	else:
		_carve_v(tiles, a.y, b.y, a.x)
		_carve_h(tiles, a.x, b.x, b.y)


static func _carve_h(tiles: PackedInt32Array, x1: int, x2: int, y: int) -> void:
	var lo := mini(x1, x2)
	var hi := maxi(x1, x2)
	for x in range(lo, hi + 1):
		_set_tile(tiles, x, y, TILE_FLOOR)


static func _carve_v(tiles: PackedInt32Array, y1: int, y2: int, x: int) -> void:
	var lo := mini(y1, y2)
	var hi := maxi(y1, y2)
	for y in range(lo, hi + 1):
		_set_tile(tiles, x, y, TILE_FLOOR)


static func _get_tile(tiles: PackedInt32Array, x: int, y: int) -> int:
	if x < 0 or y < 0 or x >= MAP_W or y >= MAP_H:
		return TILE_WALL
	return tiles[y * MAP_W + x]


static func _set_tile(tiles: PackedInt32Array, x: int, y: int, v: int) -> void:
	if x < 0 or y < 0 or x >= MAP_W or y >= MAP_H:
		return
	tiles[y * MAP_W + x] = v