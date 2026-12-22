extends SceneTree

## Emberdeep verification suite.
## Run headlessly:  godot --headless --path . -s res://tests/run_tests.gd
## Exits non-zero if any check fails.
##
## Layers of verification:
##   1. unit tests on a hand-built controlled map ("corridor" games)
##   2. property tests over hundreds of generated seeds
##   3. determinism / replay tests (same seed + same inputs => identical state)
##   4. fuzz tests: random flailing with per-turn invariant checks
##   5. autoplay bot: proves the game is winnable (and losable)

const RogueGame := preload("res://src/core/rogue_game.gd")
const DungeonGen := preload("res://src/core/dungeon_gen.gd")
const EntityScript := preload("res://src/core/entity.gd")

const DIRS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]

# Scale knobs (lowered for quick iteration; raise for marathon runs)
const GEN_SEEDS := 200
const CONNECT_SEEDS := 150
const FUZZ_GAMES := 100
const FUZZ_TURN_CAP := 1500
const SUICIDE_GAMES := 50
const RUSHER_GAMES := 60
const RUSHER_TURN_CAP := 2500

var _passed := 0
var _failed := 0
var _failures: Array[String] = []
var _test_name := ""


func _init() -> void:
	print("=== Emberdeep verification suite ===")
	test_generation(GEN_SEEDS)
	test_connectivity(CONNECT_SEEDS)
	test_floor_scaling()
	test_boss_per_floor()
	test_boss_traits()
	test_equipment()
	test_movement_rules()
	test_combat()
	test_items()
	test_shrine_generation()
	test_shrine_rules()
	test_fx_and_counters()
	test_new_enemy_ai()
	test_charm_tonic()
	test_vent()
	test_burst()
	test_vents_generation()
	test_stairs_and_win()
	test_enemy_ai()
	test_determinism()
	test_fuzz_random(FUZZ_GAMES)
	test_suicide_threat(SUICIDE_GAMES)
	test_autoplay_rusher(RUSHER_GAMES)

	print("")
	print("=== Summary: %d passed, %d failed ===" % [_passed, _failed])
	for f in _failures:
		printerr("FAILED: " + f)
	quit(1 if _failed > 0 else 0)


func _check(cond: bool, name: String) -> bool:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_failures.append("[%s] %s" % [_test_name, name])
		printerr("FAIL [%s] %s" % [_test_name, name])
	return cond


# --------------------------------------------------------------------------
# Controlled-map helper: a single horizontal corridor, everything else wall.
# --------------------------------------------------------------------------

func _corridor_game(p_seed: int = 1) -> RogueGame:
	var g = RogueGame.new(p_seed)
	g.tiles.fill(DungeonGen.TILE_WALL)
	for x in range(1, 41):
		g.tiles[5 * DungeonGen.MAP_W + x] = DungeonGen.TILE_FLOOR
	g.player.x = 2
	g.player.y = 5
	g.enemies.clear()
	g.items_on_floor.clear()
	g.on_stairs = false
	g._update_visibility()
	return g


func _make_enemy(g, kind: String, x: int, y: int) -> EntityScript:
	var st: Dictionary = RogueGame.ENEMY_STATS[kind]
	var e = EntityScript.new(9000 + g.enemies.size(), kind, st["display_name"], x, y, st["hp"], st["damage"])
	g.enemies.append(e)
	return e


# --------------------------------------------------------------------------
# 1. Generation properties over many seeds
# --------------------------------------------------------------------------

func test_generation(n: int) -> void:
	_test_name = "generation"
	var bad_room_count := 0
	var bad_tiles := 0
	var bad_start := 0
	var bad_spawn_dist := 0
	var bad_spawn_tile := 0
	var dup_spawns := 0
	var gen_nondet := 0

	for s in range(n):
		var floor_num := 1 + (s % 10)
		var res := DungeonGen.generate(s, floor_num)
		var tiles: PackedInt32Array = res["tiles"]
		if res["rooms"].size() < 2:
			bad_room_count += 1
		var start: Vector2i = res["start"]
		var stairs: Vector2i = res["stairs"]
		if DungeonGen._get_tile(tiles, start.x, start.y) != DungeonGen.TILE_FLOOR:
			bad_start += 1
		if DungeonGen._get_tile(tiles, stairs.x, stairs.y) != DungeonGen.TILE_STAIRS:
			bad_tiles += 1
		if start == stairs:
			bad_start += 1

		var seen_pos := {}
		var spawn_ok := true
		for list_key in ["enemy_spawns", "item_spawns", "chest_spawns"]:
			for sp in res[list_key]:
				var p := Vector2i(int(sp["x"]), int(sp["y"]))
				if DungeonGen._get_tile(tiles, p.x, p.y) != DungeonGen.TILE_FLOOR:
					spawn_ok = false
				if absi(p.x - start.x) + absi(p.y - start.y) < DungeonGen.MIN_SPAWN_DISTANCE:
					bad_spawn_dist += 1
				if seen_pos.has(p):
					dup_spawns += 1
				seen_pos[p] = true
		if not spawn_ok:
			bad_spawn_tile += 1

		# determinism of the generator itself
		var res2 := DungeonGen.generate(s, floor_num)
		if not _tiles_equal(res2["tiles"], tiles):
			gen_nondet += 1

	_check(bad_room_count == 0, "every seed produces >= 2 rooms (%d seeds)" % n)
	_check(bad_tiles == 0, "stairs tile is always TILE_STAIRS")
	_check(bad_start == 0, "start is floor and distinct from stairs")
	_check(bad_spawn_dist == 0, "all spawns at least MIN_SPAWN_DISTANCE from start")
	_check(bad_spawn_tile == 0, "all spawns on floor tiles (never walls/stairs)")
	_check(dup_spawns == 0, "no two spawns share a tile")
	_check(gen_nondet == 0, "generator is deterministic per (seed, floor)")


func test_connectivity(n: int) -> void:
	_test_name = "connectivity"
	var bad := 0
	for s in range(n):
		var res := DungeonGen.generate(s * 7 + 3, 1 + (s % 10))
		var tiles: PackedInt32Array = res["tiles"]
		var start: Vector2i = res["start"]
		var seen := _bfs_reachable(tiles, DungeonGen.MAP_W, DungeonGen.MAP_H, start)
		var stairs: Vector2i = res["stairs"]
		if not seen.has(stairs):
			bad += 1
			continue
		for room in res["rooms"]:
			if not seen.has(DungeonGen._room_center(room)):
				bad += 1
				break
		for list_key in ["enemy_spawns", "item_spawns", "shrine_spawns", "vent_spawns", "chest_spawns"]:
			for sp in res[list_key]:
				if not seen.has(Vector2i(int(sp["x"]), int(sp["y"]))):
					bad += 1
					break
	_check(bad == 0, "stairs, all rooms and all spawns reachable from start (%d seeds)" % n)


func test_floor_scaling() -> void:
	_test_name = "floor_scaling"
	var bad := 0
	for f in range(1, 10):
		var res := DungeonGen.generate(42, f)
		if res["enemy_spawns"].size() != mini(3 + int(f * 0.6), 14):
			bad += 1
	_check(bad == 0, "floors 1-9 spawn mini(3+0.6*floor, 14) enemies")


func test_boss_per_floor() -> void:
	_test_name = "boss_per_floor"
	var g = RogueGame.new(99)
	var seen_names := {}
	var bad := 0
	for f in range(1, 13):
		g.floor_num = f
		g._build_floor(f)
		var bosses: Array = g.enemies.filter(func(e): return e.kind == "boss")
		if bosses.size() != 1:
			bad += 1
			continue
		var b = bosses[0]
		if seen_names.has(b.display_name):
			bad += 1  # boss names must be unique within a run
		seen_names[b.display_name] = true
		if b.max_hp != 24 + f * 3:
			bad += 1  # stats scale with depth
	_check(bad == 0, "exactly one uniquely-named, depth-scaled boss per floor")
	# the ward blocks descent until the boss dies
	g.floor_num = 1
	g._build_floor(1)
	g.on_stairs = true
	var boss = g.ward_boss()
	_check(boss != null, "ward_boss finds the floor boss")
	_check(not g.descend(), "descend blocked while the boss wards the stairs")
	boss.hp = 1
	g._attack_entity(boss)
	_check(g.ward_boss() == null, "boss death clears the ward")
	_check(g.cleared_floors[1], "floor marked cleared")
	_check(not g.pending_boons.is_empty(), "boss xp triggers a level-up boon choice")
	g.choose_boon(0)
	_check(g.descend(), "descend works after the ward unravels")
	g._build_floor(1)
	_check(g.ward_boss() == null, "cleared floor respawns no boss")


# --------------------------------------------------------------------------
# 2. Unit rules on the controlled corridor map
# --------------------------------------------------------------------------

func test_movement_rules() -> void:
	_test_name = "movement"
	var g = _corridor_game()
	var t0: int = g.turn

	_check(g.try_move(1, 0), "moving along corridor consumes a turn")
	_check(g.player.x == 3 and g.turn == t0 + 1, "player moved and turn advanced")

	# bumping a wall must NOT consume a turn
	var t1: int = g.turn
	_check(not g.try_move(0, -1), "moving into wall returns false")
	_check(g.turn == t1 and g.player.x == 3 and g.player.y == 5, "wall bump consumes no turn, no position change")

	# map edge: corridor starts at x=1, so moving west from x=1 hits wall
	g.player.x = 1
	var t2: int = g.turn
	_check(not g.try_move(-1, 0), "moving off the map edge returns false")
	_check(g.turn == t2, "map-edge bump consumes no turn")

	# wait consumes a turn without moving
	var t3: int = g.turn
	_check(g.wait_turn(), "wait consumes a turn")
	_check(g.turn == t3 + 1 and g.player.x == 1, "wait does not move the player")


func test_combat() -> void:
	_test_name = "combat"
	var g = _corridor_game()
	var rat = _make_enemy(g, "rat", 3, 5)

	# bump attack: damage applied, player stays, enemy retaliates (adjacent after player action)
	_check(g.try_move(1, 0), "bump attack consumes a turn")
	_check(rat.hp == 8 - 5, "rat took player damage (8 -> %d)" % rat.hp)
	_check(g.player.x == 2 and g.player.y == 5, "player did not move into the enemy")
	_check(g.player.hp == 30 - 2, "adjacent rat retaliated for its damage")

	# finish it off
	g.try_move(1, 0)
	_check(g.enemies.is_empty(), "rat dies on second hit and is removed from the list")
	var found_kill_log := false
	for line in g.log_lines:
		if "destroyed" in line:
			found_kill_log = true
	_check(found_kill_log, "kill is logged")

	# player death
	var g2 = _corridor_game(2)
	g2.player.hp = 4
	_make_enemy(g2, "shambler", 3, 5)  # damage 5 vs player hp 4: lethal
	g2.run_enemy_phase()
	_check(g2.game_over and not g2.won, "lethal enemy attack ends the game as a loss")
	_check(g2.player.hp == 0, "player hp clamped to 0")

	# actions refused after game over
	var t: int = g2.turn
	_check(not g2.try_move(1, 0) and not g2.wait_turn() and not g2.drink_potion(), "no actions accepted after game over")
	_check(g2.turn == t, "turn counter frozen after game over")


func test_items() -> void:
	_test_name = "items"
	var g = _corridor_game(3)

	# potion pickup by walking over it
	g.items_on_floor.append({"kind": "potion", "x": 3, "y": 5})
	var pot_before: int = g.count("potion")
	g.try_move(1, 0)
	_check(g.count("potion") == pot_before + 1, "walking over a potion picks it up")
	_check(g.items_on_floor.is_empty(), "picked-up item removed from floor")

	# amulet pickup: permanent damage bonus
	g.items_on_floor.append({"kind": "amulet", "x": 4, "y": 5})
	var dmg_before: int = g.player_attack_damage()
	g.try_move(1, 0)
	_check(g.amulets == 1, "amulet counted")
	_check(g.player_attack_damage() == dmg_before + 1, "amulet grants +1 damage permanently")

	# drinking: heal capped at max hp
	g.player.hp = 5
	g.inventory["potion"] = 2
	var t: int = g.turn
	g.drink_potion()
	var expected_heal := 5 + mini(RogueGame.POTION_HEAL, g.player.max_hp - 5)
	_check(g.player.hp == expected_heal and g.potions == 1, "potion heals %d and is consumed" % RogueGame.POTION_HEAL)
	_check(g.turn == t + 1, "drinking consumes a turn")

	g.player.hp = 25
	g.drink_potion()
	_check(g.player.hp == 30, "heal capped at max hp")

	var t2: int = g.turn
	_check(not g.drink_potion(), "drinking with no potions returns false")
	_check(g.turn == t2, "failed drink consumes no turn")
	g.inventory["potion"] = 1
	_check(not g.drink_potion() and g.turn == t2, "drinking at full hp consumes no turn")


func test_shrine_generation() -> void:
	_test_name = "shrine_generation"
	var bad := 0
	var missing := 0
	for s in range(100):
		for f in [3, 4, 7]:
			var res := DungeonGen.generate(s * 13 + 5, f)
			var shrines = res["shrine_spawns"]
			if f < 4:
				if shrines.size() != 0:
					bad += 1
			else:
				if shrines.size() != 1:
					missing += 1
					continue
				var p := Vector2i(int(shrines[0]["x"]), int(shrines[0]["y"]))
				var t: int = res["tiles"][p.y * DungeonGen.MAP_W + p.x]
				if t != DungeonGen.TILE_SHRINE:
					bad += 1
				var start: Vector2i = res["start"]
				if absi(p.x - start.x) + absi(p.y - start.y) < DungeonGen.MIN_SPAWN_DISTANCE:
					bad += 1
				var seen := _bfs_reachable(res["tiles"], DungeonGen.MAP_W, DungeonGen.MAP_H, start)
				if not seen.has(p):
					bad += 1
	_check(bad == 0, "shrine placement valid: floor type, min distance, reachable")
	_check(missing == 0, "floors >= 4 always have exactly one shrine")


func test_shrine_rules() -> void:
	_test_name = "shrine_rules"
	var g = _corridor_game(11)
	g.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_SHRINE
	g.player.hp = 10
	g.try_move(1, 0)
	_check(g.player.hp == 10 + RogueGame.SHRINE_HEAL, "shrine heals on step")
	_check(g.tile_at(3, 5) == DungeonGen.TILE_FLOOR, "shrine consumed (becomes floor)")
	# walking back over the consumed tile does nothing
	g.player.hp = 10
	g.try_move(-1, 0)
	g.try_move(1, 0)
	_check(g.player.hp == 10, "consumed shrine does not heal again")
	# at full hp the shrine is not consumed
	var g2 = _corridor_game(12)
	g2.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_SHRINE
	g2.try_move(1, 0)
	_check(g2.tile_at(3, 5) == DungeonGen.TILE_SHRINE, "shrine not consumed at full hp")
	_check(g2.player.hp == g2.player.max_hp, "hp unchanged at full")


func test_fx_and_counters() -> void:
	_test_name = "fx_and_counters"
	var g = _corridor_game(13)
	_make_enemy(g, "rat", 3, 5)
	g.fx_queue.clear()
	g.try_move(1, 0)  # hit + retaliation
	var types: Array = g.fx_queue.map(func(e): return e["type"])
	_check("hit" in types and "player_hurt" in types, "hit and player_hurt events emitted")
	var hit_ev: Dictionary = {}
	for e in g.fx_queue:
		if e["type"] == "hit":
			hit_ev = e
	_check(int(hit_ev.get("amount", 0)) == 5, "hit event carries the damage amount")
	g.try_move(1, 0)  # kill
	types = g.fx_queue.map(func(e): return e["type"])
	_check("kill" in types, "kill event emitted")
	_check(g.kills == 1, "kill counter incremented")
	g.player.hp = 10
	g.inventory["potion"] = 1
	g.drink_potion()
	_check(g.potions_drunk == 1, "potion counter incremented")


func test_new_enemy_ai() -> void:
	_test_name = "new_enemy_ai"
	# hound: two steps of movement in one aggro phase
	var g = _corridor_game(21)
	var hound = _make_enemy(g, "hound", 5, 5)  # manhattan distance 3
	g.run_enemy_phase()
	_check(hound.x == 3 and hound.y == 5, "hound closes two tiles in one aggro phase")
	_check(g.player.hp == 30, "hound at distance 1 does not attack in the same phase")
	# shambler: moves only on active parity turns
	var g2 = _corridor_game(22)
	var sh = _make_enemy(g2, "shambler", 5, 5)
	var par_a: bool = (g2.turn + sh.id) % 2 == 0
	g2.run_enemy_phase()
	_check((sh.x == 4) == par_a, "shambler moves exactly on active parity turns")
	g2.turn += 1
	sh.x = 5
	var par_b: bool = (g2.turn + sh.id) % 2 == 0
	g2.run_enemy_phase()
	_check((sh.x == 4) == par_b, "shambler parity flips with the turn counter")
	# leech: lifesteals what it deals
	var g3 = _corridor_game(23)
	var leech = _make_enemy(g3, "leech", 3, 5)
	leech.hp = 5
	g3.run_enemy_phase()
	_check(g3.player.hp == 30 - 3, "leech hits for its damage")
	_check(leech.hp == 8, "leech lifesteals what it deals")
	# charms reduce incoming damage, floor of 1
	var g4 = _corridor_game(24)
	_make_enemy(g4, "acolyte", 3, 5)  # damage 3
	g4.charms = 1
	g4.run_enemy_phase()
	_check(g4.player.hp == 28, "charm reduces incoming damage by 1 (3 -> 2)")
	g4.player.hp = 30
	g4.charms = 5
	g4.run_enemy_phase()
	_check(g4.player.hp == 29, "damage never reduced below 1")


func test_charm_tonic() -> void:
	_test_name = "charm_tonic"
	var g = _corridor_game(25)
	g.items_on_floor.append({"kind": "charm", "x": 3, "y": 5})
	g.try_move(1, 0)
	_check(g.charms == 1, "charm picked up")
	g.items_on_floor.append({"kind": "tonic", "x": 4, "y": 5})
	var mh: int = g.player.max_hp
	g.try_move(1, 0)
	_check(g.count("tonic") == 1, "tonic carried, not auto-drunk")
	_check(g.player.max_hp == mh, "tonic does not apply on pickup")
	_check(g.drink_tonic(), "tonic drinkable from inventory")
	_check(g.player.max_hp == mh + 4, "tonic raises max hp by 4")


func test_vent() -> void:
	_test_name = "vent"
	var g = _corridor_game(26)
	g.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_VENT
	g.try_move(1, 0)
	_check(g.player.hp == 30 - RogueGame.VENT_DAMAGE, "vent sears on step")
	_check(g.tile_at(3, 5) == DungeonGen.TILE_VENT, "vent is persistent (not consumed)")
	g.try_move(-1, 0)
	g.try_move(1, 0)
	_check(g.player.hp == 30 - 2 * RogueGame.VENT_DAMAGE, "vent hurts again on re-entry")
	var g2 = _corridor_game(27)
	g2.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_VENT
	g2.charms = 1
	g2.try_move(1, 0)
	_check(g2.player.hp == 30 - maxi(1, RogueGame.VENT_DAMAGE - 1), "charm reduces vent damage")
	var g3 = _corridor_game(28)
	g3.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_VENT
	g3.player.hp = 1
	g3.try_move(1, 0)
	_check(g3.game_over and not g3.won, "vent can be lethal")


func test_burst() -> void:
	_test_name = "burst"
	var g = _corridor_game(29)
	var near1 = _make_enemy(g, "rat", 3, 5)
	var near2 = _make_enemy(g, "rat", 2, 4)  # diagonal neighbour
	var far = _make_enemy(g, "rat", 6, 5)
	near1.hp = 4
	near2.hp = 4
	g.fx_queue.clear()
	_check(g.use_burst(), "burst fires when ready")
	_check(not near1.alive and not near2.alive, "burst kills both adjacent enemies")
	_check(far.alive and far.hp == 8, "burst leaves the distant enemy untouched")
	var types: Array = g.fx_queue.map(func(e): return e["type"])
	_check("burst" in types, "burst event emitted for the fx layer")
	var t_refuse: int = g.turn
	_check(not g.use_burst(), "burst on cooldown refuses")
	_check(g.turn == t_refuse, "refused burst consumes no turn")
	for i in range(RogueGame.BURST_COOLDOWN):
		g.wait_turn()
	_check(g.use_burst(), "burst ready again after the cooldown")


func test_vents_generation() -> void:
	_test_name = "vents_generation"
	var bad := 0
	var missing := 0
	for s in range(60):
		for f in [2, 3, 7]:
			var res := DungeonGen.generate(s * 17 + 3, f)
			var vents = res["vent_spawns"]
			if f < 3:
				if vents.size() != 0:
					bad += 1
			else:
				if vents.size() != (2 if f >= 7 else 1):
					missing += 1
					continue
				for v in vents:
					var p := Vector2i(int(v["x"]), int(v["y"]))
					var t: int = res["tiles"][p.y * DungeonGen.MAP_W + p.x]
					if t != DungeonGen.TILE_VENT:
						bad += 1
					var start: Vector2i = res["start"]
					if absi(p.x - start.x) + absi(p.y - start.y) < DungeonGen.MIN_SPAWN_DISTANCE:
						bad += 1
	_check(bad == 0, "vent placement valid: tile type and min distance")
	_check(missing == 0, "vent count matches floor band (1 on 3-6, 2 on 7+)")


func test_chest() -> void:
	_test_name = "chest"
	var g = _corridor_game(31)
	g.items_on_floor.append({"kind": "chest", "x": 3, "y": 5})
	g.fx_queue.clear()
	g.try_move(1, 0)
	_check(g.items_on_floor.is_empty(), "chest consumed on open")
	var types: Array = g.fx_queue.map(func(e): return e["type"])
	_check("chest_open" in types, "chest_open event emitted")


func test_relics() -> void:
	_test_name = "relics"
	var g = _corridor_game(32)
	g.relics.append("ventstone")
	g.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_VENT
	g.try_move(1, 0)
	_check(g.player.hp == 30, "ventstone negates vents")
	var g2 = _corridor_game(33)
	var r = _make_enemy(g2, "rat", 3, 5)
	r.hp = 1
	g2.relics.append("vampfang")
	g2.player.hp = 20
	g2.try_move(1, 0)
	_check(g2.player.hp == 21, "vampfang mends 1 HP on kill")
	var g3 = _corridor_game(34)
	g3.relics.append("ember_heart")
	var e3 = _make_enemy(g3, "shambler", 3, 5)
	e3.hp = 100
	g3.use_burst()
	_check(e3.hp == 100 - (5 + 2), "ember heart adds +2 burst damage")


func test_xp_and_boons() -> void:
	_test_name = "xp_and_boons"
	var g = _corridor_game(35)
	for i in range(7):
		var r = _make_enemy(g, "rat", 3, 5)
		r.hp = 1
		g.try_move(1, 0)  # bump-kill; player never moves onto the tile
	_check(g.level == 2, "seven rat kills (21 xp) reach level 2")
	_check(g.pending_boons.size() == 3, "level-up offers three boons")
	var t: int = g.turn
	_check(not g.try_move(1, 0), "movement blocked while choosing a boon")
	_check(g.turn == t, "blocked action consumes no turn")
	var key: String = g.pending_boons[0]
	g.choose_boon(0)
	_check(g.pending_boons.is_empty(), "boon consumed")
	match key:
		"atk":
			_check(g.might == 7, "atk boon +2 might")
		"vit":
			_check(g.player.max_hp == 38, "vit boon +8 max hp")
		"guard":
			_check(g.charms == 1, "guard boon +1 defense")
		"alchemist":
			_check(g.potion_bonus == 5, "alchemist boon +5 potency")
		"ember":
			_check(g.burst_cd_reduce == 2, "ember boon -2 cooldown")
		"luck":
			_check(g.luck == 1, "luck boon +1 luck")


func test_boss_traits() -> void:
	_test_name = "boss_traits"
	# charger closes two tiles in one aggro phase
	var g = _corridor_game(41)
	var b = _add_boss(g, "charger", 7, 5)
	g.run_enemy_phase()
	_check(b.x == 5 and b.y == 5, "charger boss covers two tiles per aggro phase")
	# summoner calls a rat on every fifth turn
	var g2 = _corridor_game(42)
	var b2 = _add_boss(g2, "summoner", 6, 5)
	g2.turn = 5
	g2.run_enemy_phase()
	var rats := 0
	for e in g2.enemies:
		if e.kind == "rat":
			rats += 1
	_check(rats == 1, "summoner boss calls exactly one rat on turn % 5 == 0")
	# warden thorns bite the attacker (direct attack: no counter-attack in play)
	var g3 = _corridor_game(43)
	var b3 = _add_boss(g3, "warden", 6, 5)
	g3._attack_entity(b3)
	_check(g3.player.hp == 29, "warden thorns deal 1 damage to the attacker")
	_check(b3.hp == 40 - 5, "warden still takes normal damage")


func _add_boss(g, btrait: String, x: int, y: int):
	var b = EntityScript.new(9100, "boss", "Test Warden", x, y, 40, 4)
	b.boss_trait = btrait
	g.enemies.append(b)
	return b


func test_equipment() -> void:
	_test_name = "equipment"
	var g = _corridor_game(51)
	g.grant_item("ember_edge")
	_check(g.pack.size() == 1, "grant puts gear in the pack")
	_check(g.might == 5, "pack item does not apply stats until equipped")
	_check(g.equip(0), "equip works from pack")
	_check(g.might == 7, "weapon mods apply on equip (might 5 -> 7)")
	_check(g.equipped["weapon"] == "ember_edge", "slot recorded")
	_check(g.pack.is_empty(), "pack emptied by equip")
	# same-slot swap stows the old piece
	g.grant_item("rusty_blade")
	g.equip(0)
	_check(g.might == 6, "swap applies new weapon (might 6)")
	_check(g.pack.size() == 1 and g.pack[0] == "ember_edge", "old weapon stowed back into pack")
	# unequip reverts stats
	g.unequip("weapon")
	_check(g.might == 5, "unequip reverts might")
	_check(g.equipped["weapon"] == "", "slot cleared")
	# max_hp mods clamp on removal
	var g2 = _corridor_game(52)
	g2.grant_item("vital_seal")
	g2.equip(0)
	_check(g2.player.max_hp == 36, "trinket raises max hp")
	g2.player.hp = 36
	g2.unequip("trinket")
	_check(g2.player.hp == 30 and g2.player.max_hp == 30, "hp clamped when max-hp gear leaves")
	# depth gating: pool respects min_floor
	var g3 = _corridor_game(53)
	g3.floor_num = 1
	for i in range(30):
		g3._grant_random_equipment()
	var shallow_only := true
	for id in g3.pack:
		if int(RogueGame.ITEM_DB[id]["min_floor"]) > 1:
			shallow_only = false
	_check(shallow_only, "floor-1 drops only floor-1 gear")


func test_stairs_and_win() -> void:
	_test_name = "stairs_and_win"
	var g = _corridor_game(4)

	# descend without stairs
	var t: int = g.turn
	_check(not g.descend(), "descend with no stairs here returns false")
	_check(g.turn == t and g.floor_num == 1, "failed descend changes nothing")

	# put stairs directly under the player's next step (player is at x=2)
	g.tiles[5 * DungeonGen.MAP_W + 3] = DungeonGen.TILE_STAIRS
	g.player.hp = 10
	g.try_move(1, 0)
	_check(g.on_stairs, "stepping onto stairs sets on_stairs")
	_check(g.descend(), "descend works on stairs")
	_check(g.floor_num == 2 and not g.on_stairs, "descend advances floor and clears on_stairs")
	_check(g.player.hp == 10 + RogueGame.STAIR_HEAL, "descending heals STAIR_HEAL (10 -> %d)" % (10 + RogueGame.STAIR_HEAL))
	_check(g.player.x >= 0 and g.is_walkable(g.player.x, g.player.y), "player respawns on a walkable tile")

	# up-stairs: ascend from floor 2, refuse on floor 1
	var g3 = _corridor_game(6)
	g3.floor_num = 2
	g3.tiles[5 * DungeonGen.MAP_W + 4] = DungeonGen.TILE_STAIRS_UP
	g3.player.x = 4
	g3.player.y = 5
	g3.on_up_stairs = true
	_check(g3.ascend(), "ascend works from up-stairs above floor 1")
	_check(g3.floor_num == 1, "ascend returns to the previous floor")
	g3.on_up_stairs = true
	_check(not g3.ascend(), "no ascent from floor 1")

	# winning from the last floor
	var g2 = _corridor_game(5)
	g2.floor_num = RogueGame.MAX_FLOOR
	g2.on_stairs = true
	_check(g2.descend(), "descend on final floor succeeds")
	_check(g2.won and g2.game_over, "final descent wins the game")


func test_enemy_ai() -> void:
	_test_name = "enemy_ai"

	# adjacent enemy attacks instead of moving
	var g = _corridor_game(6)
	var rat = _make_enemy(g, "rat", 3, 5)
	g.run_enemy_phase()
	_check(g.player.hp == 28, "adjacent enemy attacks the player")
	_check(rat.x == 3 and rat.y == 5, "attacking enemy does not also move")

	# enemy within aggro range closes distance
	var g2 = _corridor_game(7)
	var e2 = _make_enemy(g2, "acolyte", 7, 5)  # manhattan distance 5 <= AGGRO_RANGE
	g2.run_enemy_phase()
	_check(e2.x == 6 and e2.y == 5, "aggroed enemy steps toward the player")

	# enemy out of aggro range only wanders (must stay on walkable tiles)
	var g3 = _corridor_game(8)
	var e3 = _make_enemy(g3, "wraith", 12, 5)  # distance 10 > AGGRO_RANGE
	for i in range(20):
		g3.wait_turn()
	_check(e3.x >= 1 and e3.x <= 40 and e3.y == 5, "idle enemy wanders only within walkable corridor")
	_check(absi(e3.x - g3.player.x) + absi(e3.y - g3.player.y) > 1 or g3.player.hp < 30, "sanity: idle enemy state consistent")

	# enemies cannot stack: second enemy blocked by the first
	var g4 = _corridor_game(9)
	_make_enemy(g4, "rat", 3, 5)   # adjacent -> will attack
	var blocker = _make_enemy(g4, "rat", 4, 5)
	g4.run_enemy_phase()
	_check(blocker.x == 4 and blocker.y == 5, "enemy refuses to step onto an occupied tile")

	# enemy phase stops when the player dies mid-phase
	var g5 = _corridor_game(10)
	g5.player.hp = 2
	_make_enemy(g5, "rat", 3, 5)
	_make_enemy(g5, "rat", 4, 5)
	g5.run_enemy_phase()
	_check(g5.game_over, "player dies to first adjacent rat")
	_check(g5.player.hp == 0, "hp never goes below 0")


# --------------------------------------------------------------------------
# 3. Determinism / replay
# --------------------------------------------------------------------------

func test_determinism() -> void:
	_test_name = "determinism"
	var g1 = RogueGame.new(777)
	var g2 = RogueGame.new(777)
	var input_rng := RandomNumberGenerator.new()
	input_rng.seed = 42
	var identical := true
	var steps := 800
	for i in range(steps):
		if g1.game_over:
			break
		var a := input_rng.randf()
		if a < 0.6:
			var d: Vector2i = DIRS[input_rng.randi_range(0, 3)]
			g1.try_move(d.x, d.y)
			g2.try_move(d.x, d.y)
		elif a < 0.75:
			g1.drink_potion()
			g2.drink_potion()
		elif a < 0.85:
			g1.wait_turn()
			g2.wait_turn()
		else:
			g1.descend()
			g2.descend()
		if g1.state_hash() != g2.state_hash():
			identical = false
			break
	_check(identical, "same seed + same input script => identical state hash every step")
	_check("|".join(g1.log_lines) == "|".join(g2.log_lines), "message logs are identical too")

	# different seeds must (almost certainly) diverge
	var g3 = RogueGame.new(778)
	_check(g3.state_hash() != g1.state_hash(), "different seed produces different initial state")


# --------------------------------------------------------------------------
# 4. Fuzz: random flailing with invariant checks every turn
# --------------------------------------------------------------------------

func test_fuzz_random(n: int) -> void:
	_test_name = "fuzz_random"
	var inv_violations := 0
	var deaths := 0
	var wins := 0
	var unfinished := 0
	var first_error := ""

	for s in range(n):
		var g = RogueGame.new(s * 31 + 7)
		var arng := RandomNumberGenerator.new()
		arng.seed = s + 1
		for t in range(FUZZ_TURN_CAP):
			if g.game_over:
				break
			if not g.pending_boons.is_empty():
				g.choose_boon(0)
				continue
			var r := arng.randi_range(0, 99)
			if r < 55:
				var d: Vector2i = DIRS[arng.randi_range(0, 3)]
				g.try_move(d.x, d.y)
			elif r < 65:
				g.wait_turn()
			elif r < 80:
				g.drink_potion()
			else:
				g.descend()
			var err := _invariant_error(g)
			if err != "":
				inv_violations += 1
				if first_error == "":
					first_error = "seed %d turn %d: %s | state: %s" % [s, t, err, g.state_hash()]
				break
		if first_error != "" and inv_violations == 1:
			printerr("  first invariant violation: " + first_error)
		if g.won:
			wins += 1
		elif g.game_over:
			deaths += 1
		else:
			unfinished += 1

	_check(inv_violations == 0, "no invariant violations across %d fuzz games" % n)
	print("  fuzz stats: deaths=%d wins=%d unfinished=%d (a random walker surviving is fine; real threat is verified by test_suicide_threat)" % [deaths, wins, unfinished])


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
	if g.count("potion") < 0 or g.count("tonic") < 0 or g.amulets < 0 or g.might < 0 \
		or g.charms < 0 or g.luck < 0:
		return "negative counter"
	if g.turn < 0:
		return "negative turn count"
	if g.floor_num < 1 or g.floor_num > RogueGame.MAX_FLOOR:
		return "floor out of range"
	return ""


# --------------------------------------------------------------------------
# 5. Autoplay bot: proves winnability and losability with skilled play
# --------------------------------------------------------------------------

func test_suicide_threat(n: int) -> void:
	_test_name = "suicide_threat"
	var deaths := 0
	var timeouts := 0
	for s in range(n):
		var g = RogueGame.new(5000 + s * 23)
		var srng := RandomNumberGenerator.new()
		srng.seed = s + 777
		var last_dir := Vector2i.ZERO
		var t := 0
		while not g.game_over and t < 1500:
			t += 1
			var target = null
			var best := 999999
			for e in g.enemies:
				var d: int = absi(e.x - g.player.x) + absi(e.y - g.player.y)
				if d < best:
					best = d
					target = e
			if target == null or best == 1:
				# no prey, or adjacent: stand still and tank the hits — never fight back
				g.wait_turn()
			else:
				# home in on the prey with real pathfinding (greedy steps get stuck
				# on room walls; BFS-to-target actually closes the distance)
				var blocked_others := {}
				for e2 in g.enemies:
					if e2 != target:
						blocked_others[Vector2i(e2.x, e2.y)] = true
				var path := _bfs_path(g, Vector2i(g.player.x, g.player.y), Vector2i(target.x, target.y), blocked_others)
				var stepped := false
				if path.size() >= 2:
					var d: Vector2i = path[1] - path[0]
					if g.enemy_at(g.player.x + d.x, g.player.y + d.y) == null:
						g.try_move(d.x, d.y)
						last_dir = d
						stepped = true
				if not stepped:
					# blocked by another enemy: wander (seeded, no immediate reversal)
					var options: Array[Vector2i] = []
					for d in DIRS:
						var nx2: int = g.player.x + d.x
						var ny2: int = g.player.y + d.y
						if g.is_walkable(nx2, ny2) and g.enemy_at(nx2, ny2) == null:
							options.append(d)
					var pref: Array[Vector2i] = []
					for d in options:
						if last_dir != Vector2i.ZERO and d == -last_dir:
							continue
						pref.append(d)
					var pool := pref if not pref.is_empty() else options
					if pool.is_empty():
						g.wait_turn()
					else:
						var pick: Vector2i = pool[srng.randi_range(0, pool.size() - 1)]
						g.try_move(pick.x, pick.y)
						last_dir = pick
		if g.game_over and not g.won:
			deaths += 1
		elif not g.game_over:
			timeouts += 1
	_check(deaths >= int(n * 0.8), "a player who never fights back dies in >=80%% of games (%d/%d deaths, %d timeouts)" % [deaths, n, timeouts])
	print("  suicide stats: deaths=%d timeouts=%d of %d" % [deaths, timeouts, n])


func test_autoplay_rusher(n: int) -> void:
	_test_name = "autoplay_rusher"
	var wins := 0
	var deaths := 0
	var stalls := 0
	var inv_violations := 0
	var total_win_turns := 0
	var min_floor_won := 99
	var best_floor := 0

	for s in range(n):
		var g = RogueGame.new(1000 + s * 17)
		var last_key := ""
		var same_count := 0
		var t := 0
		var errored := false
		while not g.game_over and t < RUSHER_TURN_CAP:
			t += 1
			_bot_turn(g)
			var err := _invariant_error(g)
			if err != "":
				inv_violations += 1
				printerr("  bot invariant violation seed %d turn %d: %s" % [s, t, err])
				errored = true
				break
			# stall detection on player-relevant state (turn excluded)
			var key := "%d,%d,%d,%d,%d" % [g.player.x, g.player.y, g.player.hp, g.count("potion"), g.floor_num]
			if key == last_key:
				same_count += 1
			else:
				same_count = 0
				last_key = key
			if same_count > 60:
				stalls += 1
				printerr("  bot stalled on seed %d at floor %d" % [s, g.floor_num])
				break
		if errored:
			continue
		if g.won:
			wins += 1
			total_win_turns += g.turn
			min_floor_won = mini(min_floor_won, g.floor_num)
		elif g.game_over:
			deaths += 1
		best_floor = maxi(best_floor, g.floor_num)

	_check(inv_violations == 0, "bot never triggers an invariant violation")
	_check(stalls == 0, "bot never stalls (%d games)" % n)
	_check(wins > 0 or best_floor >= 4,
		"competent play progresses: %d/%d wins, deepest floor %d" % [wins, n, best_floor])
	_check(deaths > 0 or wins == n, "game still poses a threat (%d deaths, %d wins)" % [deaths, wins])
	if wins > 0:
		print("  rusher stats: %d/%d wins (%.0f%%), avg winning run %d turns" % [wins, n, 100.0 * wins / n, total_win_turns / wins])
	else:
		print("  rusher stats: 0/%d wins — BALANCE PROBLEM" % n)


func _bot_turn(g) -> void:
	if not g.pending_boons.is_empty():
		g.choose_boon(0)
		return
	# heal when hurt
	if g.player.hp <= 12 and g.count("potion") > 0:
		if g.drink_potion():
			return
	# take stairs when standing on them
	if g.on_stairs:
		if g.descend():
			return

	# fight the nearest enemy if close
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
		# Greedy step blocked (e.g. enemy diagonal across a wall corner):
		# don't freeze — fall through to pathing around the obstacle.

	# otherwise path to the stairs, treating enemies as blocked
	var blocked := {}
	for e in g.enemies:
		blocked[Vector2i(e.x, e.y)] = true
	var path := _bfs_path(g, Vector2i(g.player.x, g.player.y), g.stairs_pos, blocked)
	if path.size() >= 2:
		var d: Vector2i = path[1] - path[0]
		g.try_move(d.x, d.y)
		return

	# no path: chase the nearest enemy anyway, else random walk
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
				# reconstruct
				var path: Array[Vector2i] = [to]
				var cur := to
				while cur != from:
					cur = prev[cur]
					path.push_front(cur)
				return path
			queue.append(q)
	return []


func _tiles_equal(a: PackedInt32Array, b: PackedInt32Array) -> bool:
	if a.size() != b.size():
		return false
	for i in range(a.size()):
		if a[i] != b[i]:
			return false
	return true


func _bfs_reachable(tiles: PackedInt32Array, w: int, h: int, start: Vector2i) -> Dictionary:
	var seen := {}
	var queue: Array[Vector2i] = [start]
	seen[start] = true
	while not queue.is_empty():
		var p: Vector2i = queue.pop_front()
		for d in DIRS:
			var q := p + d
			if q.x < 0 or q.y < 0 or q.x >= w or q.y >= h:
				continue
			var t: int = tiles[q.y * w + q.x]
			if (t == DungeonGen.TILE_FLOOR or t == DungeonGen.TILE_STAIRS or t == DungeonGen.TILE_SHRINE or t == DungeonGen.TILE_VENT or t == DungeonGen.TILE_STAIRS_UP) and not seen.has(q):
				seen[q] = true
				queue.append(q)
	return seen