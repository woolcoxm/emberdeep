extends SceneTree

## Diagnostic probe (not part of the suite): finds connectivity failures and
## dump-maps them, and traces the autoplay bot into its stalls.

const RogueGame := preload("res://src/core/rogue_game.gd")
const DungeonGen := preload("res://src/core/dungeon_gen.gd")
const DIRS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]


func _init() -> void:
	probe_connectivity()
	probe_stall(0)
	probe_stall(1)
	quit(0)


# ---------------------------------------------------------------- connectivity

func probe_connectivity() -> void:
	print("=== connectivity probe ===")
	var found := 0
	for s in range(150):
		var seed_v := s * 7 + 3
		var f := 1 + (s % 10)
		var res := DungeonGen.generate(seed_v, f)
		var tiles: PackedInt32Array = res["tiles"]
		var start: Vector2i = res["start"]
		var seen := _bfs(tiles, start)
		var stairs: Vector2i = res["stairs"]
		var problems: Array[String] = []
		if not seen.has(stairs):
			problems.append("STAIRS unreachable")
		for i in range(res["rooms"].size()):
			var c: Vector2i = DungeonGen._room_center(res["rooms"][i])
			if not seen.has(c):
				problems.append("room %d center unreachable" % i)
		for sp in res["enemy_spawns"]:
			var p := Vector2i(int(sp["x"]), int(sp["y"]))
			if not seen.has(p):
				problems.append("enemy spawn (%d,%d) unreachable" % [p.x, p.y])
		for sp in res["item_spawns"]:
			var p := Vector2i(int(sp["x"]), int(sp["y"]))
			if not seen.has(p):
				problems.append("item spawn (%d,%d) unreachable" % [p.x, p.y])
		if problems.size() > 0:
			found += 1
			var floor_count := 0
			for i in range(tiles.size()):
				if tiles[i] == 1 or tiles[i] == 2:
					floor_count += 1
			print("SEED %d FLOOR %d start %s stairs %s | floors=%d reachable=%d" % [seed_v, f, str(start), str(stairs), floor_count, seen.size()])
			for pr in problems:
				print("  - " + pr)
			_dump_map(tiles, res, seen)
			if found >= 2:
				break
	if found == 0:
		print("no connectivity failures found in 150 seeds")


func _dump_map(tiles: PackedInt32Array, res: Dictionary, seen: Dictionary) -> void:
	var start: Vector2i = res["start"]
	var enemy_set := {}
	for sp in res["enemy_spawns"]:
		enemy_set[Vector2i(int(sp["x"]), int(sp["y"]))] = true
	var item_set := {}
	for sp in res["item_spawns"]:
		item_set[Vector2i(int(sp["x"]), int(sp["y"]))] = true
	print("  map (# wall, . floor, S stairs, P start, e enemy, i item, x UNREACHABLE floor):")
	for y in range(DungeonGen.MAP_H):
		var row := ""
		for x in range(DungeonGen.MAP_W):
			var p := Vector2i(x, y)
			var t: int = tiles[y * DungeonGen.MAP_W + x]
			var ch := "#"
			if t == 1:
				ch = "."
			if t == 2:
				ch = "S"
			if enemy_set.has(p):
				ch = "e"
			if item_set.has(p):
				ch = "i"
			if p == start:
				ch = "P"
			if (t == 1 or t == 2 or t == 3 or t == 5) and not seen.has(p):
				ch = "x"
			row += ch
		print("  " + row)


func _bfs(tiles: PackedInt32Array, start: Vector2i) -> Dictionary:
	var seen := {}
	var queue: Array[Vector2i] = [start]
	seen[start] = true
	while not queue.is_empty():
		var p: Vector2i = queue.pop_front()
		for d in DIRS:
			var q := p + d
			if q.x < 0 or q.y < 0 or q.x >= DungeonGen.MAP_W or q.y >= DungeonGen.MAP_H:
				continue
			var t: int = tiles[q.y * DungeonGen.MAP_W + q.x]
			if (t == 1 or t == 2 or t == 3 or t == 5) and not seen.has(q):
				seen[q] = true
				queue.append(q)
	return seen


# ------------------------------------------------------------------- bot stall

func probe_stall(p_seed: int) -> void:
	print("=== stall probe: rusher seed %d ===" % p_seed)
	var g = RogueGame.new(1000 + p_seed * 17)
	var last_key := ""
	var same := 0
	var t := 0
	while not g.game_over and t < 500:
		t += 1
		var pre := _describe(g)
		_bot_turn(g)
		var key := "%d,%d,%d,%d,%d" % [g.player.x, g.player.y, g.player.hp, g.potions, g.floor_num]
		if same >= 2:
			print("turn %d: %s -> %s | %s" % [t, pre, key, _describe(g)])
		if key == last_key:
			same += 1
		else:
			same = 0
			last_key = key
		if same > 60:
			print("STALL confirmed at turn %d (floor %d)" % [t, g.floor_num])
			break
	if not g.game_over and same <= 60:
		print("no stall; ended game_over=%s won=%s turn=%d" % [g.game_over, g.won, t])


func _describe(g) -> String:
	var nearest_d := -1
	var nearest_kind := "-"
	for e in g.enemies:
		var d: int = absi(e.x - g.player.x) + absi(e.y - g.player.y)
		if nearest_d < 0 or d < nearest_d:
			nearest_d = d
			nearest_kind = e.kind
	return "pos(%d,%d) hp%d pot%d fl%d stairs:%s near:%s@%d" % [
		g.player.x, g.player.y, g.player.hp, g.potions, g.floor_num,
		str(g.on_stairs), nearest_kind, nearest_d]


# --- copy of the test-suite bot, so the probe traces identical behavior ---

func _bot_turn(g) -> void:
	if g.player.hp <= 12 and g.potions > 0:
		if g.drink_potion():
			return
	if g.on_stairs:
		if g.descend():
			return
	var target = null
	var best := 999999
	for e in g.enemies:
		var d: int = absi(e.x - g.player.x) + absi(e.y - g.player.y)
		if d < best:
			best = d
			target = e
	if target != null and best <= 4:
		if best == 1:
			var dx: int = target.x - g.player.x
			var dy: int = target.y - g.player.y
			g.try_move(signi(dx), signi(dy))
			return
		var step := _greedy_step(g, target)
		if step.x != 0 or step.y != 0:
			g.try_move(step.x, step.y)
			return
		# blocked greedy step: fall through to pathing
	var blocked := {}
	for e in g.enemies:
		blocked[Vector2i(e.x, e.y)] = true
	var path := _bfs_path(g, Vector2i(g.player.x, g.player.y), g.stairs_pos, blocked)
	if path.size() >= 2:
		var d: Vector2i = path[1] - path[0]
		g.try_move(d.x, d.y)
		return
	if target != null:
		var step := _greedy_step(g, target)
		if step.x != 0 or step.y != 0:
			g.try_move(step.x, step.y)
			return
	for d in DIRS:
		if g.is_walkable(g.player.x + d.x, g.player.y + d.y):
			g.try_move(d.x, d.y)
			return
	g.wait_turn()


func _greedy_step(g, target) -> Vector2i:
	var dx: int = target.x - g.player.x
	var dy: int = target.y - g.player.y
	var sx := signi(dx)
	var sy := signi(dy)
	var cands: Array[Vector2i] = []
	if absi(dx) >= absi(dy):
		if sx != 0:
			cands.append(Vector2i(sx, 0))
		if sy != 0:
			cands.append(Vector2i(0, sy))
	else:
		if sy != 0:
			cands.append(Vector2i(0, sy))
		if sx != 0:
			cands.append(Vector2i(sx, 0))
	for c in cands:
		if g.is_walkable(g.player.x + c.x, g.player.y + c.y):
			return c
	return Vector2i.ZERO


func _bfs_path(g, from: Vector2i, to: Vector2i, blocked: Dictionary) -> Array:
	if from == to:
		return [from]
	if not g.is_walkable(to.x, to.y) or blocked.has(to):
		return []
	var prev := {}
	var queue: Array[Vector2i] = [from]
	prev[from] = from
	while not queue.is_empty():
		var p: Vector2i = queue.pop_front()
		for d in DIRS:
			var q := p + d
			if not g.is_walkable(q.x, q.y) or blocked.has(q) or prev.has(q):
				continue
			prev[q] = p
			if q == to:
				var path: Array[Vector2i] = [to]
				var cur := to
				while cur != from:
					cur = prev[cur]
					path.push_front(cur)
				return path
			queue.append(q)
	return []