extends SceneTree

## Emberdeep marathon runner: massive parallel playtesting.
##
## Usage:
##   godot --headless --path . -s res://scripts/marathon.gd -- \
##       --shard=0/8 --games=125000 --out=/tmp/marathon/shard0.txt
##
## Each shard plays `games` complete runs with the rusher bot (same policy as
## the verification suite's autoplay test), checking invariants every turn.
## Shards must cover disjoint seed ranges: seed = shard * 1000000007 + game_idx.
## Prints a progress line every 500 games with throughput, and writes final
## stats to --out. Exit code non-zero on any invariant violation or stall.
##
## NOTE: the bot + invariant checker are deliberately duplicated from
## tests/run_tests.gd so this script stays self-contained for --script mode.

const RogueGame := preload("res://src/core/rogue_game.gd")

const DIRS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]
const TURN_CAP := 30000

var _shard := 0
var _games := 1000
var _out_path := ""
var _wins := 0
var _deaths := 0
var _stalls := 0
var _timeouts := 0
var _violations := 0
var _total_turns := 0
var _win_turns := 0
var _floor_hist := {}

# stairs-path cache: the bot re-runs full BFS only when the cached next
# waypoint gets blocked or the path goes stale (~30 turns). Without this a
# shard runs at ~1.4 games/s; with it, several times faster.
var _cache_floor := -1
var _cache_path: Array = []
var _cache_idx := 0
var _cache_age := 0


func _init() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--shard="):
			var parts := arg.get_slice("=", 1).split("/")
			_shard = int(parts[0])
		elif arg.begins_with("--games="):
			_games = int(arg.get_slice("=", 1))
		elif arg.begins_with("--out="):
			_out_path = arg.get_slice("=", 1)
	var t0 := Time.get_ticks_msec()
	for g in range(_games):
		_play_one(_shard * 1000000007 + g + 1)
		if (g + 1) % 500 == 0:
			var elapsed := float(Time.get_ticks_msec() - t0) / 1000.0
			var rate := float(g + 1) / maxf(elapsed, 0.001)
			print("[shard %d] %d/%d games | %.1f games/s | w=%d d=%d s=%d t=%d v=%d" % [
				_shard, g + 1, _games, rate, _wins, _deaths, _stalls, _timeouts, _violations])
	var elapsed := float(Time.get_ticks_msec() - t0) / 1000.0
	var lines: Array[String] = []
	lines.append("shard %d games %d" % [_shard, _games])
	lines.append("elapsed_s %.1f" % elapsed)
	lines.append("wins %d deaths %d stalls %d timeouts %d violations %d" % [
		_wins, _deaths, _stalls, _timeouts, _violations])
	lines.append("total_turns %d win_turns %d" % [_total_turns, _win_turns])
	var hist_keys: Array = []
	for k in _floor_hist.keys():
		hist_keys.append(int(k))
	hist_keys.sort()
	for k in hist_keys:
		lines.append("floor %d reached %d times" % [int(k), int(_floor_hist[k])])
	if _out_path != "":
		var f := FileAccess.open(_out_path, FileAccess.WRITE)
		if f != null:
			f.store_string("\n".join(lines) + "\n")
			f.close()
		else:
			printerr("could not write out file: " + _out_path)
	print("[shard %d] DONE in %.1fs: %d wins / %d games (%.2f%%)" % [
		_shard, elapsed, _wins, _games, 100.0 * _wins / maxf(float(_games), 1.0)])
	quit(1 if (_violations > 0 or _stalls > 0) else 0)


func _play_one(p_seed: int) -> void:
	_cache_floor = -1
	_cache_path = []
	var g = RogueGame.new(p_seed)
	var last_key := ""
	var same_count := 0
	var t := 0
	while not g.game_over and t < TURN_CAP:
		t += 1
		_bot_turn(g)
		var err := _invariant_error(g)
		if err != "":
			_violations += 1
			printerr("[shard %d] seed %d turn %d: %s" % [_shard, p_seed, t, err])
			return
		var key := "%d,%d,%d,%d,%d" % [g.player.x, g.player.y, g.player.hp, g.count("potion"), g.floor_num]
		if key == last_key:
			same_count += 1
		else:
			same_count = 0
			last_key = key
		if same_count > 60:
			_stalls += 1
			return
	_total_turns += t
	var fh: int = _floor_hist.get(g.floor_num, 0)
	_floor_hist[g.floor_num] = int(fh) + 1
	if g.won:
		_wins += 1
		_win_turns += t
	elif g.game_over:
		_deaths += 1
	else:
		_timeouts += 1


# --- rusher bot (duplicated from tests/run_tests.gd on purpose) ------------

func _bot_turn(g) -> void:
	if not g.pending_boons.is_empty():
		g.choose_boon(0)
		return
	if g.player.hp <= 12 and g.count("potion") > 0:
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
		# greedy blocked: fall through to pathing
	# stairs pathing: follow a cached BFS path; recompute when blocked/stale
	if _cache_floor != g.floor_num:
		_cache_floor = g.floor_num
		_cache_path = []
		_cache_idx = 0
		_cache_age = 0
	_cache_age += 1
	var need_path := _cache_path.is_empty() or _cache_idx >= _cache_path.size() or _cache_age > 30
	if not need_path:
		var wp: Vector2i = _cache_path[_cache_idx]
		if not g.is_walkable(wp.x, wp.y) or g.enemy_at(wp.x, wp.y) != null:
			need_path = true
		else:
			var d: Vector2i = wp - Vector2i(g.player.x, g.player.y)
			if d.x == 0 and d.y == 0:
				_cache_idx += 1
				if _cache_idx < _cache_path.size():
					var wp2: Vector2i = _cache_path[_cache_idx]
					d = wp2 - Vector2i(g.player.x, g.player.y)
			if d.x != 0 or d.y != 0:
				g.try_move(d.x, d.y)
				_cache_idx += 1
				return
	if need_path:
		var blocked := {}
		for e in g.enemies:
			blocked[Vector2i(e.x, e.y)] = true
		var fresh := _bfs_path(g, Vector2i(g.player.x, g.player.y), g.stairs_pos, blocked)
		if fresh.size() >= 2:
			_cache_path = fresh
			_cache_idx = 1
			_cache_age = 0
			var d2: Vector2i = _cache_path[1] - Vector2i(g.player.x, g.player.y)
			g.try_move(d2.x, d2.y)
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


func _invariant_error(g) -> String:
	if g.game_over and not g.won and g.player.hp > 0:
		return "game declared lost but player is alive"
	if not g.game_over and g.player.hp <= 0:
		return "player dead but game not over"
	if not g.is_walkable(g.player.x, g.player.y):
		return "player on non-walkable tile (%d,%d)" % [g.player.x, g.player.y]
	if g.won and (g.floor_num != RogueGame.MAX_FLOOR or not g.game_over):
		return "won state inconsistent"
	for e in g.enemies:
		if not e.alive:
			return "dead enemy still in enemies list"
		if e.hp <= 0:
			return "enemy with hp<=0 still listed"
		if not g.is_walkable(e.x, e.y):
			return "enemy on non-walkable tile"
		if e.x == g.player.x and e.y == g.player.y:
			return "enemy sharing tile with player"
		for other in g.enemies:
			if other != e and other.x == e.x and other.y == e.y:
				return "two enemies sharing a tile"
	for it in g.items_on_floor:
		if not g.is_walkable(int(it["x"]), int(it["y"])):
			return "item on non-walkable tile"
	if g.potions < 0 or g.amulets < 0 or g.damage_bonus < 0:
		return "negative counter"
	if g.turn < 0:
		return "negative turn count"
	if g.floor_num < 1 or g.floor_num > RogueGame.MAX_FLOOR:
		return "floor out of range"
	return ""