extends SceneTree

## Diagnostic probe #3: (a) why does descend fail after the ward unravels,
## (b) trace the rusher bot into its floor-1 stalls.

const RogueGame := preload("res://src/core/rogue_game.gd")
const DIRS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]


func _init() -> void:
	print("=== mystery 1: ward descend ===")
	var g = RogueGame.new(99)
	g.floor_num = 1
	g._build_floor(1)
	g.on_stairs = true
	print("warded descend (expect false): ", g.descend())
	var boss = g.ward_boss()
	boss.hp = 1
	g._attack_entity(boss)
	print("cleared=%s pending=%d on_stairs=%s" % [g.cleared_floors[1], g.pending_boons.size(), g.on_stairs])
	if not g.pending_boons.is_empty():
		g.choose_boon(0)
	var res: bool = g.descend()
	print("after-kill descend (expect true): ", res,
		" floor=%d on_stairs=%s over=%s pending=%d" % [g.floor_num, g.on_stairs, g.game_over, g.pending_boons.size()])

	print("=== mystery 2: rusher stall trace (seed 1000) ===")
	var g2 = RogueGame.new(1000)
	var last_key := ""
	var same := 0
	var t := 0
	while not g2.game_over and t < 400:
		t += 1
		var pre := _desc(g2)
		_bot_turn(g2)
		var key := "%d,%d,%d,%d,%d" % [g2.player.x, g2.player.y, g2.player.hp, g2.potions, g2.floor_num]
		if same >= 1:
			print("t%d: %s -> %s | post: %s" % [t, pre, key, _desc(g2)])
		if key == last_key:
			same += 1
		else:
			same = 0
			last_key = key
		if same > 70:
			print("STALL confirmed at t=%d floor=%d" % [t, g2.floor_num])
			break
	print("end: over=%s won=%s floor=%d turns=%d" % [g2.game_over, g2.won, g2.floor_num, t])
	quit(0)


func _desc(g) -> String:
	var near_d := -1
	var near_k := "-"
	for e in g.enemies:
		var d: int = absi(e.x - g.player.x) + absi(e.y - g.player.y)
		if near_d < 0 or d < near_d:
			near_d = d
			near_k = e.kind
	return "pos(%d,%d) hp%d pot%d fl%d stairs_on=%s near:%s@%d" % [
		g.player.x, g.player.y, g.player.hp, g.potions, g.floor_num,
		str(g.on_stairs), near_k, near_d]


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