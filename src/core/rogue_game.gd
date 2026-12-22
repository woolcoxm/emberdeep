extends RefCounted
class_name RogueGame

## The complete game state and rules for Emberdeep. Pure logic, no Node
## dependencies: every rule is callable headlessly so the test suite can
## simulate entire games deterministically from seeds + input scripts.

const DungeonGen := preload("res://src/core/dungeon_gen.gd")
const EntityScript := preload("res://src/core/entity.gd")

const MAX_FLOOR := 10
const VISION_RADIUS := 8
const AGGRO_RANGE := 8
const POTION_HEAL := 15
const STAIR_HEAL := 10
const SHRINE_HEAL := 12
const PLAYER_MAX_HP := 30
const PLAYER_BASE_DAMAGE := 5
const DROP_CHANCE := 0.25

const ENEMY_STATS := {
	"rat": {"hp": 8, "damage": 2, "display_name": "Cave Rat"},
	"acolyte": {"hp": 14, "damage": 3, "display_name": "Ember Acolyte"},
	"wraith": {"hp": 20, "damage": 4, "display_name": "Hollow Wraith"},
	"hound": {"hp": 10, "damage": 3, "display_name": "Cinder Hound"},
	"shambler": {"hp": 30, "damage": 5, "display_name": "Slag Shambler"},
	"leech": {"hp": 12, "damage": 3, "display_name": "Ember Leech"},
	"guardian": {"hp": 55, "damage": 6, "display_name": "Ashen Guardian"},
}

const BURST_COOLDOWN := 8
const VENT_DAMAGE := 2

# --- state ---------------------------------------------------------------

var seed_value: int
var floor_num: int = 1
var turn: int = 0
var rng: RandomNumberGenerator

var map_w: int
var map_h: int
var tiles: PackedInt32Array
var rooms: Array = []
var stairs_pos := Vector2i.ZERO

var player: EntityScript
var enemies: Array = []          # living enemies only (dead ones are erased)
var items_on_floor: Array = []   # [{"kind": "potion"|"amulet", "x": int, "y": int}]

var explored := PackedInt32Array()
var visible_tiles := PackedInt32Array()

var potions := 2
var amulets := 0
var charms := 0
var damage_bonus := 0
var burst_cd := 0
var kills := 0
var potions_drunk := 0

## Presentation-layer event feed (pure data; the UI drains it each frame).
## Types: hit, kill, player_hurt, heal, pickup, floor_change, game_over, win.
var fx_queue: Array[Dictionary] = []

var log_lines: Array[String] = []
var game_over := false
var won := false
var on_stairs := false

var _next_id := 1


func _init(p_seed: int) -> void:
	seed_value = p_seed
	rng = RandomNumberGenerator.new()
	rng.seed = p_seed ^ 0x5EED  # gameplay rng stream, separate from dungeon gen
	_build_floor(1)
	add_log("You enter the Emberdeep. Seed %d." % seed_value)
	add_log("Descend %d floors and claim the heart below." % MAX_FLOOR)


# --- floor construction ----------------------------------------------------

func _build_floor(f: int) -> void:
	floor_num = f
	var res := DungeonGen.generate(seed_value, f)
	tiles = res["tiles"]
	map_w = DungeonGen.MAP_W
	map_h = DungeonGen.MAP_H
	rooms = res["rooms"]
	stairs_pos = res["stairs"]

	enemies.clear()
	items_on_floor.clear()
	explored = PackedInt32Array()
	explored.resize(map_w * map_h)
	explored.fill(0)
	visible_tiles = PackedInt32Array()
	visible_tiles.resize(map_w * map_h)
	visible_tiles.fill(0)
	on_stairs = false

	var start: Vector2i = res["start"]
	if player == null:
		player = EntityScript.new(_next_id, "player", "You", start.x, start.y, PLAYER_MAX_HP, PLAYER_BASE_DAMAGE)
		_next_id += 1
	else:
		player.x = start.x
		player.y = start.y

	for spawn in res["enemy_spawns"]:
		var st: Dictionary = ENEMY_STATS[spawn["kind"]]
		enemies.append(EntityScript.new(
			_next_id, spawn["kind"], st["display_name"],
			int(spawn["x"]), int(spawn["y"]), st["hp"], st["damage"]))
		_next_id += 1

	for spawn in res["item_spawns"]:
		items_on_floor.append({"kind": spawn["kind"], "x": int(spawn["x"]), "y": int(spawn["y"])})

	_update_visibility()
	add_log("--- Floor %d ---" % f)


# --- queries ---------------------------------------------------------------

func tile_at(x: int, y: int) -> int:
	if x < 0 or y < 0 or x >= map_w or y >= map_h:
		return DungeonGen.TILE_WALL
	return tiles[y * map_w + x]


func is_walkable(x: int, y: int) -> bool:
	var t := tile_at(x, y)
	return t == DungeonGen.TILE_FLOOR or t == DungeonGen.TILE_STAIRS \
		or t == DungeonGen.TILE_SHRINE or t == DungeonGen.TILE_VENT


func enemy_at(x: int, y: int) -> EntityScript:
	for e in enemies:
		if e.alive and e.x == x and e.y == y:
			return e
	return null


func item_at(x: int, y: int) -> Dictionary:
	for it in items_on_floor:
		if int(it["x"]) == x and int(it["y"]) == y:
			return it
	return {}


func player_attack_damage() -> int:
	return player.damage + damage_bonus


func is_explored(x: int, y: int) -> bool:
	if x < 0 or y < 0 or x >= map_w or y >= map_h:
		return false
	return explored[y * map_w + x] == 1


func is_tile_visible(x: int, y: int) -> bool:
	if x < 0 or y < 0 or x >= map_w or y >= map_h:
		return false
	return visible_tiles[y * map_w + x] == 1


# --- player actions (each returns whether a turn was consumed) -------------

func try_move(dx: int, dy: int) -> bool:
	if game_over:
		return false
	var nx := player.x + dx
	var ny := player.y + dy
	if not is_walkable(nx, ny):
		add_log("You bump into solid rock.")
		return false
	var foe := enemy_at(nx, ny)
	if foe != null:
		_attack_entity(foe)
		_end_turn()
		return true
	player.x = nx
	player.y = ny
	_check_pickups()
	_check_shrine()
	_check_vent()
	on_stairs = tile_at(nx, ny) == DungeonGen.TILE_STAIRS
	_end_turn()
	return true


func wait_turn() -> bool:
	if game_over:
		return false
	_end_turn()
	return true


## Ember Burst: a 3x3 nova around the player on a cooldown. Costs a turn.
func use_burst() -> bool:
	if game_over:
		return false
	if burst_cd > 0:
		add_log("The ember within you is still gathering. (%d turns)" % burst_cd)
		return false
	burst_cd = BURST_COOLDOWN
	_fx("burst", {"x": player.x, "y": player.y})
	add_log("Ember bursts outward in a ring of fire!")
	var hit_any := false
	for e in enemies.duplicate():
		if absi(e.x - player.x) <= 1 and absi(e.y - player.y) <= 1:
			_attack_entity(e)
			hit_any = true
	if not hit_any:
		add_log("...but nothing close enough caught fire.")
	_end_turn()
	return true


func drink_potion() -> bool:
	if game_over:
		return false
	if potions <= 0:
		add_log("You have no potions left.")
		return false
	if player.hp >= player.max_hp:
		add_log("You are already at full health.")
		return false
	var healed := mini(POTION_HEAL, player.max_hp - player.hp)
	player.hp += healed
	potions -= 1
	potions_drunk += 1
	_fx("heal", {"x": player.x, "y": player.y, "amount": healed, "source": "potion"})
	add_log("You drink a potion. +%d HP." % healed)
	_end_turn()
	return true


func descend() -> bool:
	if game_over:
		return false
	if not on_stairs:
		add_log("There are no stairs here.")
		return false
	if floor_num >= MAX_FLOOR:
		won = true
		game_over = true
		_fx("win", {})
		add_log("You descend past the last stair into the Emberdeep and claim its heart. YOU WIN.")
		return true
	_build_floor(floor_num + 1)
	_fx("floor_change", {"floor": floor_num})
	add_log("You descend the stairs...")
	var healed := mini(STAIR_HEAL, player.max_hp - player.hp)
	if healed > 0:
		player.hp += healed
		_fx("heal", {"x": player.x, "y": player.y, "amount": healed, "source": "stairs"})
		add_log("You catch your breath on the stairs. +%d HP." % healed)
	return true


# --- internals ---------------------------------------------------------------

func _attack_entity(foe: EntityScript) -> void:
	var dmg := player_attack_damage()
	foe.hp -= dmg
	_fx("hit", {"x": foe.x, "y": foe.y, "amount": dmg, "id": foe.id})
	if foe.hp > 0:
		add_log("You hit the %s for %d. (%d HP left)" % [foe.display_name, dmg, foe.hp])
	else:
		foe.alive = false
		enemies.erase(foe)
		kills += 1
		_fx("kill", {"x": foe.x, "y": foe.y, "kind": foe.kind, "id": foe.id})
		add_log("The %s is destroyed!" % foe.display_name)
		if rng.randf() < DROP_CHANCE:
			items_on_floor.append({"kind": "potion", "x": foe.x, "y": foe.y})
			add_log("It drops a potion.")


func _end_turn() -> void:
	turn += 1
	burst_cd = maxi(0, burst_cd - 1)
	run_enemy_phase()
	_update_visibility()


## Enemy phase, exposed so tests can drive it directly.
func run_enemy_phase() -> void:
	for e in enemies.duplicate():
		if game_over:
			break
		if not e.alive:
			continue
		_enemy_act(e)


func _enemy_act(e: EntityScript) -> void:
	if e.is_adjacent_to(player):
		_attack_player(e)
		return
	# Speeds: hounds take two steps; shamblers move on alternate turns only.
	var moves := 1
	if e.kind == "hound":
		moves = 2
	elif e.kind == "shambler" and (turn + e.id) % 2 != 0:
		moves = 0
	var moved := false
	for i in range(moves):
		if e.is_adjacent_to(player):
			_attack_player(e)
			return
		var dx: int = player.x - e.x
		var dy: int = player.y - e.y
		if absi(dx) + absi(dy) > AGGRO_RANGE:
			break
		var step := _step_toward(e, dx, dy)
		if step.x != 0 or step.y != 0:
			e.x += step.x
			e.y += step.y
			moved = true
	if moves == 0:
		return  # resting turn (shambler parity): dormant, no wander either
	if not moved and rng.randf() < 0.25:
		var dirs: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]
		var d: Vector2i = dirs[rng.randi_range(0, 3)]
		var nx: int = e.x + d.x
		var ny: int = e.y + d.y
		if is_walkable(nx, ny) and enemy_at(nx, ny) == null:
			e.x = nx
			e.y = ny


func _attack_player(e: EntityScript) -> void:
	var dmg := maxi(1, e.damage - charms)
	_hurt_player(dmg, e.kind, "The %s hits you for %d." % [e.display_name, dmg])
	if e.kind == "leech" and not game_over:
		var healed := mini(e.damage, e.max_hp - e.hp)
		if healed > 0:
			e.hp += healed
			_fx("heal", {"x": e.x, "y": e.y, "amount": healed, "source": "leech"})
			add_log("The %s drinks the blood. +%d HP." % [e.display_name, healed])


func _check_vent() -> void:
	if tile_at(player.x, player.y) != DungeonGen.TILE_VENT:
		return
	var dmg := maxi(1, VENT_DAMAGE - charms)
	_hurt_player(dmg, "vent", "An ember vent sears you for %d." % dmg)


func _hurt_player(dmg: int, source: String, log_text: String) -> void:
	player.hp -= dmg
	_fx("player_hurt", {"x": player.x, "y": player.y, "amount": dmg, "source": source})
	add_log(log_text)
	if player.hp <= 0:
		player.hp = 0
		game_over = true
		won = false
		_fx("game_over", {})
		add_log("You have died on floor %d. Press R to try again." % floor_num)


func _step_toward(e: EntityScript, dx: int, dy: int) -> Vector2i:
	var sx: int = signi(dx)
	var sy: int = signi(dy)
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
		var nx: int = e.x + c.x
		var ny: int = e.y + c.y
		if not is_walkable(nx, ny):
			continue
		if enemy_at(nx, ny) != null:
			continue
		if nx == player.x and ny == player.y:
			continue  # that tile is an attack, handled by _enemy_act
		return c
	return Vector2i.ZERO


func _check_pickups() -> void:
	for i in range(items_on_floor.size() - 1, -1, -1):
		var it: Dictionary = items_on_floor[i]
		if int(it["x"]) == player.x and int(it["y"]) == player.y:
			items_on_floor.remove_at(i)
			var kind := str(it["kind"])
			if kind == "potion":
				potions += 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You pick up a potion. (%d carried)" % potions)
			elif kind == "amulet":
				amulets += 1
				damage_bonus += 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You don an ember amulet. Damage +1 (now %d)." % player_attack_damage())
			elif kind == "charm":
				charms += 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You clasp an armor charm. Hits hurt %d less." % charms)
			elif kind == "tonic":
				player.max_hp += 4
				player.hp = mini(player.max_hp, player.hp + 4)
				_fx("heal", {"x": player.x, "y": player.y, "amount": 4, "source": "tonic"})
				add_log("You drink a tonic. Max HP +4 (now %d)." % player.max_hp)


func _check_shrine() -> void:
	if tile_at(player.x, player.y) != DungeonGen.TILE_SHRINE:
		return
	if player.hp >= player.max_hp:
		add_log("The ember shrine pulses softly. You are already whole.")
		return
	var healed := mini(SHRINE_HEAL, player.max_hp - player.hp)
	player.hp += healed
	tiles[player.y * map_w + player.x] = DungeonGen.TILE_FLOOR  # consumed
	_fx("heal", {"x": player.x, "y": player.y, "amount": healed, "source": "shrine"})
	add_log("You press your hand to the ember shrine. +%d HP. It flares and fades." % healed)


func _fx(type: String, data: Dictionary) -> void:
	data["type"] = type
	fx_queue.append(data)


func _update_visibility() -> void:
	visible_tiles.fill(0)
	var r2 := VISION_RADIUS * VISION_RADIUS
	var y0 := maxi(0, player.y - VISION_RADIUS)
	var y1 := mini(map_h, player.y + VISION_RADIUS + 1)
	var x0 := maxi(0, player.x - VISION_RADIUS)
	var x1 := mini(map_w, player.x + VISION_RADIUS + 1)
	for yy in range(y0, y1):
		for xx in range(x0, x1):
			var ddx := xx - player.x
			var ddy := yy - player.y
			if ddx * ddx + ddy * ddy <= r2:
				var idx := yy * map_w + xx
				visible_tiles[idx] = 1
				explored[idx] = 1


func add_log(s: String) -> void:
	log_lines.append(s)
	if log_lines.size() > 200:
		log_lines.pop_front()


## Deterministic fingerprint of the full game state, for replay/determinism tests.
func state_hash() -> String:
	var parts: Array[String] = []
	parts.append("f%d t%d seed%d" % [floor_num, turn, seed_value])
	parts.append("p:%d,%d,%d/%d,pot%d,amu%d,dmg%d,cha%d,bcd%d" % [
		player.x, player.y, player.hp, player.max_hp, potions, amulets, damage_bonus, charms, burst_cd])
	var sorted_enemies := enemies.duplicate()
	sorted_enemies.sort_custom(func(a, b): return a.id < b.id)
	for e in sorted_enemies:
		parts.append("e:%s,%d,%d,%d" % [e.kind, e.x, e.y, e.hp])
	var sorted_items := items_on_floor.duplicate()
	sorted_items.sort_custom(func(a, b):
		if int(a["x"]) != int(b["x"]):
			return int(a["x"]) < int(b["x"])
		return int(a["y"]) < int(b["y"]))
	for it in sorted_items:
		parts.append("i:%s,%d,%d" % [it["kind"], int(it["x"]), int(it["y"])])
	parts.append("over:%d,won:%d" % [1 if game_over else 0, 1 if won else 0])
	return "|".join(parts)