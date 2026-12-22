extends RefCounted
class_name RogueGame

## The complete game state and rules for Emberdeep. Pure logic, no Node
## dependencies: every rule is callable headlessly so the test suite can
## simulate entire games deterministically from seeds + input scripts.

const DungeonGen := preload("res://src/core/dungeon_gen.gd")
const EntityScript := preload("res://src/core/entity.gd")

const MAX_FLOOR := 100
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
}

const BURST_COOLDOWN := 8
const VENT_DAMAGE := 2
const BIOME_COUNT := 6

const XP_BY_KIND := {
	"rat": 3, "acolyte": 5, "hound": 6, "leech": 6,
	"wraith": 9, "shambler": 10, "boss": 40,
}

const BOON_POOL := ["atk", "vit", "guard", "alchemist", "ember", "luck"]
const BOON_TEXT := {
	"atk": "Sharpened Ember: +2 might",
	"vit": "Kindled Vitality: +8 max HP",
	"guard": "Warded Skin: +1 defense",
	"alchemist": "Deep Pouches: potions +5 potency",
	"ember": "Quickened Flame: burst cooldown -2",
	"luck": "Fortune's Eye: +1 luck",
}

const RELICS := ["ember_heart", "thick_hide", "vampfang", "ventstone"]

## Equipment database: slot, display name, depth gate, and stat mods.
## Mods keys: might / charms / luck / max_hp.
const ITEM_DB := {
	"rusty_blade": {"slot": "weapon", "name": "Rusty Blade", "min_floor": 1, "mods": {"might": 1}},
	"ember_edge": {"slot": "weapon", "name": "Ember Edge", "min_floor": 4, "mods": {"might": 2}},
	"cinder_fang": {"slot": "weapon", "name": "Cinder Fang", "min_floor": 9, "mods": {"might": 3}},
	"leather_vest": {"slot": "armor", "name": "Leather Vest", "min_floor": 1, "mods": {"charms": 1}},
	"warded_plate": {"slot": "armor", "name": "Warded Plate", "min_floor": 5, "mods": {"charms": 2}},
	"obsidian_aegis": {"slot": "armor", "name": "Obsidian Aegis", "min_floor": 10, "mods": {"charms": 3}},
	"luck_charm": {"slot": "trinket", "name": "Luck Charm", "min_floor": 2, "mods": {"luck": 1}},
	"vital_seal": {"slot": "trinket", "name": "Vital Seal", "min_floor": 3, "mods": {"max_hp": 6}},
	"ember_ring": {"slot": "trinket", "name": "Ember Ring", "min_floor": 6, "mods": {"might": 1, "luck": 1}},
}

const EQUIP_DROP_CHANCE := 0.18

const BOSS_PREFIX := [
	"Ashen", "Bone", "Fungal", "Molten", "Void", "Rust",
	"Gloom", "Sunken", "Cinder", "Obsidian", "Storm", "Grave",
]
const BOSS_SPECIES := [
	"Warden", "Stalker", "Colossus", "Serpent", "Herald", "Tyrant",
	"Maw", "Choir", "Jackal", "Idol", "Weaver", "Crown",
]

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

var inventory := {"potion": 2, "tonic": 0}
var amulets := 0
var might := 5
var charms := 0
var luck := 0
var burst_cd := 0
var burst_cd_reduce := 0
var burst_bonus := 0
var potion_bonus := 0
var level := 1
var xp := 0
var pending_boons: Array[String] = []
var relics: Array[String] = []
var pack: Array[String] = []
var equipped := {"weapon": "", "armor": "", "trinket": ""}
var cleared_floors: Array[bool] = []
var biome := 0
var on_up_stairs := false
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
	cleared_floors.resize(MAX_FLOOR + 1)
	cleared_floors.fill(false)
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
	on_up_stairs = false
	biome = (seed_value * 31 + f * 7) % BIOME_COUNT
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
		# Difficulty scaling: deeper floors hit harder and soak more.
		var mult := 1.0 + (f - 1) * 0.05
		var dmg_extra := int((f - 1) / 10.0)
		enemies.append(EntityScript.new(
			_next_id, spawn["kind"], st["display_name"],
			int(spawn["x"]), int(spawn["y"]),
			int(round(float(st["hp"]) * mult)), int(st["damage"]) + dmg_extra))
		_next_id += 1

	# One boss per floor; it stands ON the down-stairs it wards shut.
	if not cleared_floors[f]:
		var pool_size := BOSS_PREFIX.size() * BOSS_SPECIES.size()
		var idx := (seed_value + f * 13) % pool_size
		var bname := "%s %s" % [BOSS_PREFIX[idx % BOSS_PREFIX.size()], BOSS_SPECIES[idx / BOSS_PREFIX.size()]]
		var bpos: Vector2i = res["stairs"]
		var traits := ["charger", "summoner", "warden"]
		var btrait: String = traits[(seed_value + f * 29) % 3]
		var boss_e := EntityScript.new(
			_next_id, "boss", bname, bpos.x, bpos.y,
			24 + f * 3, 2 + int(f / 4.0))
		boss_e.boss_trait = btrait
		enemies.append(boss_e)
		_next_id += 1
		add_log("You sense the presence of the %s, a %s. Its ward seals the way down." % [bname, btrait])

	for spawn in res["chest_spawns"]:
		items_on_floor.append({"kind": "chest", "x": int(spawn["x"]), "y": int(spawn["y"])})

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
		or t == DungeonGen.TILE_SHRINE or t == DungeonGen.TILE_VENT \
		or t == DungeonGen.TILE_STAIRS_UP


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
	return might


func count(kind: String) -> int:
	return int(inventory.get(kind, 0))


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
	if game_over or _boon_pending():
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
	on_up_stairs = tile_at(nx, ny) == DungeonGen.TILE_STAIRS_UP
	_end_turn()
	return true


func wait_turn() -> bool:
	if game_over or _boon_pending():
		return false
	_end_turn()
	return true


## Ember Burst: a 3x3 nova around the player on a cooldown. Costs a turn.
func use_burst() -> bool:
	if game_over or _boon_pending():
		return false
	if burst_cd > 0:
		add_log("The ember within you is still gathering. (%d turns)" % burst_cd)
		return false
	burst_cd = maxi(1, BURST_COOLDOWN - burst_cd_reduce)
	_fx("burst", {"x": player.x, "y": player.y})
	add_log("Ember bursts outward in a ring of fire!")
	var hit_any := false
	for e in enemies.duplicate():
		if absi(e.x - player.x) <= 1 and absi(e.y - player.y) <= 1:
			_attack_entity(e, burst_bonus)
			hit_any = true
	if not hit_any:
		add_log("...but nothing close enough caught fire.")
	_end_turn()
	return true


func drink_potion() -> bool:
	if game_over:
		return false
	var healed := mini(POTION_HEAL + potion_bonus, player.max_hp - player.hp)
	if count("potion") <= 0:
		add_log("You have no potions left.")
		return false
	if player.hp >= player.max_hp:
		add_log("You are already at full health.")
		return false
	inventory["potion"] = count("potion") - 1
	player.hp += healed
	potions_drunk += 1
	_fx("heal", {"x": player.x, "y": player.y, "amount": healed, "source": "potion"})
	add_log("You drink a potion. +%d HP." % healed)
	_end_turn()
	return true


## Tonics are carried now: drinking one raises max HP and heals to match.
func drink_tonic() -> bool:
	if game_over or _boon_pending():
		return false
	if count("tonic") <= 0:
		add_log("You have no tonics left.")
		return false
	inventory["tonic"] = count("tonic") - 1
	player.max_hp += 4
	player.hp = mini(player.max_hp, player.hp + 4)
	_fx("heal", {"x": player.x, "y": player.y, "amount": 4, "source": "tonic"})
	add_log("You drink a tonic. Max HP +4 (now %d)." % player.max_hp)
	_end_turn()
	return true


func descend() -> bool:
	if game_over or _boon_pending():
		return false
	if not on_stairs:
		add_log("There are no stairs here.")
		return false
	var boss := ward_boss()
	if boss != null:
		add_log("The down-stairs are sealed by the ward of the %s." % boss.display_name)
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


## Climb back up. Up-stairs exist from floor 2 and are randomly placed too.
func ascend() -> bool:
	if game_over or _boon_pending():
		return false
	if not on_up_stairs:
		add_log("There are no stairs up here.")
		return false
	if floor_num <= 1:
		add_log("The Emberdeep begins here. There is nothing above.")
		return false
	_build_floor(floor_num - 1)
	add_log("You climb the up-stairs...")
	return true


func ward_boss() -> EntityScript:
	for e in enemies:
		if e.kind == "boss" and e.alive:
			return e
	return null


func _boon_pending() -> bool:
	return not pending_boons.is_empty()


func _xp_need() -> int:
	return 12 + level * 8


func _gain_xp(n: int) -> void:
	xp += n
	while xp >= _xp_need():
		xp -= _xp_need()
		level += 1
		_roll_boons()


func _roll_boons() -> void:
	var pool := BOON_POOL.duplicate()
	for i in range(pool.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp: String = pool[i]
		pool[i] = pool[j]
		pool[j] = tmp
	pending_boons.clear()
	for i in range(3):
		pending_boons.append(pool[i])
	_fx("levelup", {"level": level})
	add_log("Level %d! Choose a boon: 1) %s  2) %s  3) %s" % [
		level, BOON_TEXT[pool[0]], BOON_TEXT[pool[1]], BOON_TEXT[pool[2]]])


func choose_boon(i: int) -> bool:
	if pending_boons.is_empty() or i < 0 or i >= pending_boons.size():
		return false
	var key := pending_boons[i]
	pending_boons.remove_at(i)
	match key:
		"atk":
			might += 2
		"vit":
			player.max_hp += 8
			player.hp = mini(player.max_hp, player.hp + 8)
		"guard":
			charms += 1
		"alchemist":
			potion_bonus += 5
		"ember":
			burst_cd_reduce = mini(burst_cd_reduce + 2, 6)
		"luck":
			luck += 1
	# pick-one-of-three: the offers you didn't take are spent with yours
	pending_boons.clear()
	add_log("Boon taken: %s" % BOON_TEXT[key])
	return true


# --- internals ---------------------------------------------------------------

func _attack_entity(foe: EntityScript, bonus: int = 0) -> void:
	var dmg := player_attack_damage() + bonus
	foe.hp -= dmg
	if foe.kind == "boss" and foe.boss_trait == "warden":
		_hurt_player(1, "warden", "Thorns of the warder bite you for 1.")
	_fx("hit", {"x": foe.x, "y": foe.y, "amount": dmg, "id": foe.id})
	if foe.hp > 0:
		add_log("You hit the %s for %d. (%d HP left)" % [foe.display_name, dmg, foe.hp])
	else:
		foe.alive = false
		enemies.erase(foe)
		kills += 1
		_fx("kill", {"x": foe.x, "y": foe.y, "kind": foe.kind, "id": foe.id})
		add_log("The %s is destroyed!" % foe.display_name)
		if foe.kind == "boss":
			cleared_floors[floor_num] = true
			add_log("The %s collapses. Its ward unravels — the way down is open." % foe.display_name)
		_gain_xp(int(XP_BY_KIND.get(foe.kind, 3)) + (floor_num if foe.kind == "boss" else 0))
		if relics.has("vampfang") and not game_over:
			player.hp = mini(player.max_hp, player.hp + 1)
		if rng.randf() < mini(DROP_CHANCE + luck * 0.05, 0.6):
			if rng.randf() < mini(EQUIP_DROP_CHANCE + luck * 0.02, 0.4):
				_grant_random_equipment()
			else:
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
	if e.kind == "boss" and e.boss_trait == "summoner" and turn % 5 == 0:
		_summon_rat(e)
	# Speeds: hounds take two steps; shamblers move on alternate turns only.
	var moves := 1
	if e.kind == "boss" and e.boss_trait == "charger":
		moves = 2
	elif e.kind == "hound":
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


func _summon_rat(e: EntityScript) -> void:
	for d in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
		var nx: int = e.x + d.x
		var ny: int = e.y + d.y
		if is_walkable(nx, ny) and enemy_at(nx, ny) == null and not (nx == player.x and ny == player.y):
			var rat := EntityScript.new(_next_id, "rat", "Summoned Rat", nx, ny,
				int(round(8.0 * (1.0 + (floor_num - 1) * 0.05))), 2)
			_next_id += 1
			enemies.append(rat)
			_fx("summon", {"x": nx, "y": ny})
			add_log("The %s calls a rat from the dark!" % e.display_name)
			return


func _check_vent() -> void:
	if tile_at(player.x, player.y) != DungeonGen.TILE_VENT:
		return
	if relics.has("ventstone"):
		return  # the ventstone drinks the heat
	var dmg := maxi(1, VENT_DAMAGE - charms)
	_hurt_player(dmg, "vent", "An ember vent sears you for %d." % dmg)


func _open_chest() -> void:
	_fx("chest_open", {"x": player.x, "y": player.y})
	var roll := rng.randf()
	var relic_cut := 0.85 + mini(luck * 0.03, 0.10)
	if roll < 0.30:
		inventory["potion"] = count("potion") + 1
		add_log("The chest holds a potion. (%d carried)" % count("potion"))
	elif roll < 0.45:
		inventory["tonic"] = count("tonic") + 1
		add_log("A tonic inside the chest! Pocketed.")
	elif roll < 0.60:
		charms += 1
		add_log("An armor charm inside the chest. (%d)" % charms)
	elif roll < 0.75:
		amulets += 1
		might += 1
		add_log("An ember amulet inside the chest. Might +1.")
	elif roll < relic_cut:
		_variants_relic()
	elif roll < relic_cut + EQUIP_DROP_CHANCE + mini(luck * 0.02, 0.1):
		_grant_random_equipment()
	else:
		add_log("The chest is empty. Of course it is.")


## Hand an equipment item to the pack (logs + fx for the UI toast).
func grant_item(id: String) -> void:
	pack.append(id)
	var tmpl: Dictionary = ITEM_DB[id]
	_fx("item", {"id": id, "x": player.x, "y": player.y})
	add_log("You obtained: %s (%s). Press I to equip it." % [tmpl["name"], tmpl["slot"]])


func _grant_random_equipment() -> void:
	var pool: Array[String] = []
	for id: String in ITEM_DB:
		if int(ITEM_DB[id]["min_floor"]) <= floor_num:
			pool.append(id)
	if pool.is_empty():
		grant_item("rusty_blade")
		return
	grant_item(pool[rng.randi_range(0, pool.size() - 1)])


## Equip pack item i; a same-slot swap stows the old piece back into the pack.
func equip(i: int) -> bool:
	if game_over or i < 0 or i >= pack.size():
		return false
	var id := pack[i]
	var tmpl: Dictionary = ITEM_DB[id]
	var slot: String = tmpl["slot"]
	var old: String = equipped[slot]
	pack.remove_at(i)
	if old != "":
		_unapply(ITEM_DB[old]["mods"])
		pack.append(old)
	equipped[slot] = id
	_apply(tmpl["mods"])
	add_log("You equip the %s." % tmpl["name"])
	return true


func unequip(slot: String) -> bool:
	var old: String = equipped.get(slot, "")
	if old == "":
		return false
	equipped[slot] = ""
	_unapply(ITEM_DB[old]["mods"])
	pack.append(old)
	add_log("You stow the %s." % ITEM_DB[old]["name"])
	return true


func _apply(mods: Dictionary) -> void:
	for k in mods:
		var v := int(mods[k])
		match k:
			"might":
				might += v
			"charms":
				charms += v
			"luck":
				luck += v
			"max_hp":
				player.max_hp += v
				player.hp = mini(player.max_hp, player.hp + v)


func _unapply(mods: Dictionary) -> void:
	for k in mods:
		var v := int(mods[k])
		match k:
			"might":
				might -= v
			"charms":
				charms -= v
			"luck":
				luck -= v
			"max_hp":
				player.max_hp -= v
				player.hp = mini(player.hp, player.max_hp)


func _variants_relic() -> void:
	var options: Array[String] = []
	for r in RELICS:
		if not relics.has(r):
			options.append(r)
	if options.is_empty():
		inventory["potion"] = count("potion") + 1
		add_log("A relic, but you already carry them all. It becomes a potion.")
		return
	var pick: String = options[rng.randi_range(0, options.size() - 1)]
	relics.append(pick)
	match pick:
		"ember_heart":
			burst_bonus += 2
			add_log("RELIC — Ember Heart: burst damage +2.")
		"thick_hide":
			player.max_hp += 6
			player.hp = mini(player.max_hp, player.hp + 6)
			add_log("RELIC — Thick Hide: max HP +6.")
		"vampfang":
			add_log("RELIC — Vampfang: kills mend 1 HP.")
		"ventstone":
			add_log("RELIC — Ventstone: ember vents no longer burn you.")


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
				inventory["potion"] = count("potion") + 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You pocket a potion. (%d carried)" % count("potion"))
			elif kind == "amulet":
				amulets += 1
				might += 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You don an ember amulet. Might +1 (now %d)." % might)
			elif kind == "charm":
				charms += 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You clasp an armor charm. Hits hurt %d less." % charms)
			elif kind == "tonic":
				inventory["tonic"] = count("tonic") + 1
				_fx("pickup", {"x": player.x, "y": player.y, "kind": kind})
				add_log("You pocket a tonic. (%d carried)" % count("tonic"))
			elif kind == "chest":
				_open_chest()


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
	parts.append("p:%d,%d,%d/%d,pot%d,ton%d,amu%d,mgt%d,cha%d,lck%d,bcd%d" % [
		player.x, player.y, player.hp, player.max_hp, count("potion"), count("tonic"),
		amulets, might, charms, luck, burst_cd])
	parts.append("prog:lvl%d,xp%d,rel%d,potb%d,burb%d,up%d" % [
		level, xp, relics.size(), potion_bonus, burst_bonus, 1 if on_up_stairs else 0])
	parts.append("gear:%s,%s,%s,pack%d" % [equipped["weapon"], equipped["armor"], equipped["trinket"], pack.size()])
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