extends RefCounted
class_name DungeonGen

## Seeded room-and-corridor dungeon generator.
## Guarantees:
##  - at least 2 rooms, all rooms connected by L-corridors between consecutive rooms
##  - player start in the first room's center
##  - down-stairs AND up-stairs placed on RANDOM eligible floor tiles (never the
##    start room vicinity), so every layout puts them somewhere different
##  - enemies / items / chests / shrine / vents only on floor tiles at Manhattan
##    distance >= MIN_SPAWN_DISTANCE from the start, never overlapping
## Fully deterministic for a given (seed, floor_num).

const TILE_WALL := 0
const TILE_FLOOR := 1
const TILE_STAIRS := 2      # down
const TILE_SHRINE := 3
const TILE_VENT := 4
const TILE_STAIRS_UP := 5   # up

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

	# Candidate tiles: floor only, far enough from the start. Shuffle so every
	# category picks from a different random spread each seed.
	var eligible: Array[Vector2i] = []
	for y in range(MAP_H):
		for x in range(MAP_W):
			if _get_tile(tiles, x, y) == TILE_FLOOR:
				if absi(x - start.x) + absi(y - start.y) >= MIN_SPAWN_DISTANCE:
					eligible.append(Vector2i(x, y))
	for i in range(eligible.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp := eligible[i]
		eligible[i] = eligible[j]
		eligible[j] = tmp

	var pick := 0
	var taken: Array[Vector2i] = []

	# --- enemies ---
	var enemy_count := mini(3 + int(floor_num * 0.6), 14)
	var kinds := _enemy_kinds(rng, floor_num, enemy_count)
	var enemy_spawns: Array[Dictionary] = []
	for kind in kinds:
		var t1 := _take(eligible, taken, pick)
		var p: Vector2i = t1[0]
		pick = int(t1[1])
		if p.x < 0:
			break
		taken.append(p)
		enemy_spawns.append({"kind": kind, "x": p.x, "y": p.y})

	# --- items (potions, amulets, charms, tonics) ---
	var item_spawns: Array[Dictionary] = []
	var item_count := rng.randi_range(2, 4)
	for i in range(item_count):
		var t2 := _take(eligible, taken, pick)
		var p2: Vector2i = t2[0]
		pick = int(t2[1])
		if p2.x < 0:
			break
		taken.append(p2)
		item_spawns.append({"kind": _pick_item(rng), "x": p2.x, "y": p2.y})

	# --- treasure chests (1, plus a second on deeper floors) ---
	var chest_count := 2 if floor_num >= 5 else 1
	var chest_spawns: Array[Dictionary] = []
	for i in range(chest_count):
		var t3 := _take(eligible, taken, pick)
		var p3: Vector2i = t3[0]
		pick = int(t3[1])
		if p3.x < 0:
			break
		taken.append(p3)
		chest_spawns.append({"kind": "chest", "x": p3.x, "y": p3.y})

	# --- shrine (floors 4+) ---
	var shrine_spawns: Array[Dictionary] = []
	if floor_num >= 4:
		var t4 := _take(eligible, taken, pick)
		var p4: Vector2i = t4[0]
		pick = int(t4[1])
		if p4.x >= 0:
			taken.append(p4)
			shrine_spawns.append({"kind": "shrine", "x": p4.x, "y": p4.y})
			_set_tile(tiles, p4.x, p4.y, TILE_SHRINE)

	# --- vents (floors 3+) ---
	var vent_spawns: Array[Dictionary] = []
	if floor_num >= 3:
		var vent_count := 2 if floor_num >= 7 else 1
		for i in range(vent_count):
			var t5 := _take(eligible, taken, pick)
			var p5: Vector2i = t5[0]
			pick = int(t5[1])
			if p5.x < 0:
				break
			taken.append(p5)
			vent_spawns.append({"kind": "vent", "x": p5.x, "y": p5.y})
			_set_tile(tiles, p5.x, p5.y, TILE_VENT)

	# --- stairs: down always, up from floor 2; random eligible tiles ---
	var t6 := _take(eligible, taken, pick)
	var stairs: Vector2i = t6[0]
	pick = int(t6[1])
	if stairs.x < 0:
		stairs = _room_center(rooms[rooms.size() - 1])  # pathological fallback
	_set_tile(tiles, stairs.x, stairs.y, TILE_STAIRS)

	var upstairs := Vector2i(-1, -1)
	if floor_num >= 2:
		var t7 := _take(eligible, taken, pick)
		upstairs = t7[0]
		pick = int(t7[1])
		if upstairs.x >= 0:
			_set_tile(tiles, upstairs.x, upstairs.y, TILE_STAIRS_UP)

	return {
		"tiles": tiles,
		"rooms": rooms,
		"start": start,
		"stairs": stairs,
		"upstairs": upstairs,
		"enemy_spawns": enemy_spawns,
		"item_spawns": item_spawns,
		"chest_spawns": chest_spawns,
		"shrine_spawns": shrine_spawns,
		"vent_spawns": vent_spawns,
	}


static func _take(eligible: Array[Vector2i], taken: Array[Vector2i], pick: int) -> Array:
	"""Returns [position Vector2i (or (-1,-1) when exhausted), new pick cursor]."""
	while pick < eligible.size():
		var cand := eligible[pick]
		pick += 1
		if not _in_list(taken, cand):
			return [cand, pick]
	return [Vector2i(-1, -1), pick]


static func _in_list(list: Array[Vector2i], v: Vector2i) -> bool:
	for e in list:
		if e == v:
			return true
	return false


static func _pick_item(rng: RandomNumberGenerator) -> String:
	var roll := rng.randf()
	if roll < 0.45:
		return "potion"
	elif roll < 0.7:
		return "amulet"
	elif roll < 0.87:
		return "tonic"
	else:
		return "charm"


static func _enemy_kinds(rng: RandomNumberGenerator, floor_num: int, count: int) -> Array[String]:
	var kinds: Array[String] = []
	for i in range(count):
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