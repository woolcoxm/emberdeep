extends Node2D

## Emberdeep presentation layer: input, camera, sprites, fx, and the
## shot-mode harness. All game rules live in src/core (pure logic); this
## file only reads game state, drains the core's fx event queue into
## juice (floats/flashes/shake/corpses), and draws.
##
## Launch with `-- --shots=DIR` to have the game play a scripted,
## deterministic sequence and save PNG frames into DIR — that is how the
## agent visually audits its own game without human hands.

const TILE := 32
const RogueGameScript := preload("res://src/core/rogue_game.gd")
const DungeonGenScript := preload("res://src/core/dungeon_gen.gd")
const AudioSynthScript := preload("res://src/audio_synth.gd")

const CARDINALS: Array[Vector2i] = [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]
const SHOT_MOVES: Array[Vector2i] = [
	Vector2i(1, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 0),
	Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(0, 1),
	Vector2i(-1, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1),
	Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, 1),
]

const SPRITE_SIZE := {
	"player": 30.0, "rat": 22.0, "acolyte": 30.0, "wraith": 32.0,
	"hound": 26.0, "shambler": 34.0, "leech": 24.0, "guardian": 40.0,
	"potion": 20.0, "amulet": 24.0, "charm": 22.0, "tonic": 22.0, "shrine": 28.0,
	"chest": 24.0, "boss": 36.0,
}

const COL_BG := Color8(10, 8, 14)
const COL_WALL := Color8(34, 27, 42)
const COL_FLOOR := Color8(100, 82, 112)
const COL_STAIRS := Color8(255, 179, 71)
const COL_PLAYER := Color8(127, 212, 255)
const COL_POTION := Color8(255, 93, 143)
const COL_AMULET := Color8(255, 225, 74)
const COL_HP_OK := Color8(122, 226, 130)
const COL_HP_LOW := Color8(255, 93, 93)
const BIOME_NAMES := ["Ember Depths", "Bone Crypt", "Fungal Grotto", "Ashen Bastion", "Void Reach", "Molten Vault"]

const COL_ENEMY := {
	"rat": Color8(176, 133, 104),
	"acolyte": Color8(255, 107, 74),
	"wraith": Color8(155, 123, 255),
	"hound": Color8(255, 120, 50),
	"shambler": Color8(150, 150, 160),
	"leech": Color8(200, 60, 60),
	"guardian": Color8(255, 210, 62),
	"boss": Color8(255, 90, 90),
}

var game = null
var _font: Font
var _tex := {}
var _light_mask_tex: Texture2D = null
var _cam := Vector2.ZERO

# fx visual state (presentation-only; the core just emits events)
var _floats: Array[Dictionary] = []
var _corpses: Array[Dictionary] = []
var _rings: Array[Dictionary] = []
var _flashes := {}            # enemy id -> expiry (msec)
var _player_flash_until := 0
var _shake := 0.0

# shot mode
var _shot_mode := false
var _shot_dir := ""
var _shot_seed := 42
var _shot_frame := 0

# presentation systems
var _biome_tex: Array = []      # per biome: {"floor": Texture2D, "wall": Texture2D}
var _frames := {}               # kind -> Array[Texture2D] animation cycle
var _prev_pos := {}             # entity id -> last Vector2i (walk animation)
var _last_move_ms := {}         # entity id -> msec of last move
var _show_sheet := false
var _show_controls := false
var _show_pack := false
var _toast := ""
var _toast_until := 0
var _tutorial_seen := {}
var _sfx := {}
var _ambience: AudioStreamPlayer = null
var _ambience_biome := -1


func _ready() -> void:
	_font = ThemeDB.fallback_font
	for kind: String in SPRITE_SIZE.keys():
		var path := "res://assets/sprites/%s.png" % kind
		if ResourceLoader.exists(path):
			_tex[kind] = load(path)
		else:
			_tex[kind] = null
			push_warning("Emberdeep: missing sprite " + path + " — using rect fallback")
	_build_light_mask()
	_load_biome_textures()
	_load_frames()
	_build_audio()

	var s := -1
	var all_args: Array = OS.get_cmdline_args() + OS.get_cmdline_user_args()
	for arg in all_args:
		if typeof(arg) != TYPE_STRING:
			continue
		if arg.begins_with("--seed="):
			s = int(arg.get_slice("=", 1))
		elif arg.begins_with("--shots="):
			_shot_mode = true
			_shot_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--shotseed="):
			_shot_seed = int(arg.get_slice("=", 1))
	if s == -1:
		s = _shot_seed if _shot_mode else randi()
	_new_game(s)


func _new_game(p_seed: int) -> void:
	game = RogueGameScript.new(p_seed)
	game.add_log("WASD/arrows move (bump to attack) · Q potion · T tonic · E burst · Enter stairs · 1/2/3 boons · C sheet · H controls · . wait · R new run")
	_set_ambience(game.biome)
	_floats.clear()
	_corpses.clear()
	_flashes.clear()
	_player_flash_until = 0
	_shake = 0.0
	queue_redraw()


func _equip_name(id: String) -> String:
	if id == "":
		return "-"
	return str(RogueGameScript.ITEM_DB[id]["name"])


func _load_biome_textures() -> void:
	for bi in range(RogueGameScript.BIOME_COUNT):
		var entry := {}
		var fpath := "res://assets/sprites/tiles_b%d_floor.png" % bi
		var wpath := "res://assets/sprites/tiles_b%d_wall.png" % bi
		if ResourceLoader.exists(fpath):
			entry["floor"] = load(fpath)
		if ResourceLoader.exists(wpath):
			entry["wall"] = load(wpath)
		_biome_tex.append(entry)


func _load_frames() -> void:
	for kind: String in SPRITE_SIZE.keys():
		var fr: Array[Texture2D] = []
		for fi in range(4):
			var fp := "res://assets/sprites/%s_f%d.png" % [kind, fi]
			if ResourceLoader.exists(fp):
				fr.append(load(fp))
		if fr.size() > 0:
			_frames[kind] = fr


func _build_audio() -> void:
	for sname in ["impact", "hurt", "glug", "chime", "chest", "whoosh",
			"stone", "fanfare", "roar", "death", "step", "hiss"]:
		var p := AudioStreamPlayer.new()
		p.stream = AudioSynthScript.build(sname)
		add_child(p)
		_sfx[sname] = p
	_ambience = AudioStreamPlayer.new()
	add_child(_ambience)


func _play_sfx(name: String) -> void:
	if _sfx.has(name):
		(_sfx[name] as AudioStreamPlayer).play()


func _toast_once(key: String, text: String, now: int) -> void:
	if _tutorial_seen.has(key):
		return
	_tutorial_seen[key] = true
	_toast = text
	_toast_until = now + 6500


func _set_ambience(biome: int) -> void:
	if _ambience == null or biome == _ambience_biome:
		return
	_ambience_biome = biome
	_ambience.stream = AudioSynthScript.ambience(biome)
	_ambience.play()


## Remember positions so entities can switch to walk frames when they move.
func _track_positions(now: int) -> void:
	if game == null:
		return
	var pid: int = game.player.id
	var ppos := Vector2i(game.player.x, game.player.y)
	if _prev_pos.has(pid):
		var old: Vector2i = _prev_pos[pid]
		if old != ppos:
			_last_move_ms[pid] = now
	_prev_pos[pid] = ppos
	for e in game.enemies:
		var eid: int = e.id
		var epos := Vector2i(e.x, e.y)
		if _prev_pos.has(eid):
			var eold: Vector2i = _prev_pos[eid]
			if eold != epos:
				_last_move_ms[eid] = now
		_prev_pos[eid] = epos


func _build_light_mask() -> void:
	# Radial torch mask: clear near the player, fading to darkness outward.
	var size := 768
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var c := float(size) * 0.5
	var r_clear := TILE * 6.0
	var r_fade := TILE * 11.0
	for y in range(size):
		for x in range(size):
			var d := Vector2(x - c, y - c).length()
			var a := clampf((d - r_clear) / (r_fade - r_clear), 0.0, 1.0) * 0.62
			img.set_pixel(x, y, Color(0.02, 0.01, 0.05, a))
	_light_mask_tex = ImageTexture.create_from_image(img)


func _unhandled_input(event: InputEvent) -> void:
	if _shot_mode:
		return
	if not (event is InputEventKey) or not event.pressed:
		return
	# Movement keys accept OS key-repeat so holding a direction walks;
	# one-shot actions ignore repeat.
	var is_move: bool = event.keycode in [KEY_W, KEY_A, KEY_S, KEY_D, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT]
	if event.echo and not is_move:
		return
	var acted := true
	match event.keycode:
		KEY_W, KEY_UP:
			acted = game.try_move(0, -1)
		KEY_S, KEY_DOWN:
			acted = game.try_move(0, 1)
		KEY_A, KEY_LEFT:
			acted = game.try_move(-1, 0)
		KEY_D, KEY_RIGHT:
			acted = game.try_move(1, 0)
		KEY_Q:
			acted = game.drink_potion()
		KEY_T:
			acted = game.drink_tonic()
		KEY_PERIOD:
			acted = game.wait_turn()
		KEY_E:
			acted = game.use_burst()
		KEY_ENTER, KEY_KP_ENTER:
			if game.on_up_stairs:
				acted = game.ascend()
			else:
				acted = game.descend()
		KEY_1, KEY_2, KEY_3:
			if not game.pending_boons.is_empty():
				acted = game.choose_boon(event.keycode - KEY_1)
			elif _show_pack:
				acted = game.equip(event.keycode - KEY_1)
			else:
				acted = false
		KEY_I:
			_show_pack = not _show_pack
			_show_sheet = false
			_show_controls = false
			acted = true
		KEY_C:
			_show_sheet = not _show_sheet
			_show_controls = false
			acted = true
		KEY_H:
			_show_controls = not _show_controls
			acted = true
		KEY_R:
			_new_game(randi())
			return
		KEY_ESCAPE:
			get_tree().quit()
		_:
			acted = false
	if acted:
		if is_move:
			_play_sfx("step")
		queue_redraw()


func _process(delta: float) -> void:
	if _shot_mode:
		_shot_tick()
	var now := Time.get_ticks_msec()
	_track_positions(now)
	if game != null:
		for ev in game.fx_queue:
			_handle_fx(ev, now)
		game.fx_queue.clear()
	var kept_floats: Array[Dictionary] = []
	for f in _floats:
		if now - int(f["born"]) < 900:
			kept_floats.append(f)
	_floats = kept_floats
	var kept_corpses: Array[Dictionary] = []
	for c in _corpses:
		if now - int(c["born"]) < 450:
			kept_corpses.append(c)
	_corpses = kept_corpses
	var kept_rings: Array[Dictionary] = []
	for r in _rings:
		if now - int(r["born"]) < 350:
			kept_rings.append(r)
	_rings = kept_rings
	_shake = maxf(0.0, _shake - delta * 22.0)
	queue_redraw()


# ---------------------------------------------------------------- fx handling

func _handle_fx(ev: Dictionary, now: int) -> void:
	match ev["type"]:
		"hit":
			_flashes[int(ev["id"])] = now + 160
			_play_sfx("impact")
			_add_float(Vector2(int(ev["x"]), int(ev["y"])), "-%d" % int(ev["amount"]), Color8(255, 170, 90), now)
		"kill":
			_corpses.append({"kind": ev["kind"], "x": int(ev["x"]), "y": int(ev["y"]), "born": now})
			if str(ev["kind"]) == "boss":
				_play_sfx("roar")
		"player_hurt":
			_shake = 6.0
			_player_flash_until = now + 200
			_add_float(Vector2(game.player.x, game.player.y), "-%d" % int(ev["amount"]), COL_HP_LOW, now)
			if str(ev.get("source", "")) == "vent":
				_play_sfx("hiss")
				_toast_once("vent", "Ember vents sear you on step. Armor charms soften them.", now)
			else:
				_play_sfx("hurt")
				_toast_once("hurt", "You're hurt. Q drinks a potion (%d carried)." % game.count("potion"), now)
			if game.player.hp > 0 and game.player.hp <= 10:
				_toast_once("lowhp", "Low HP! Q to drink, or hunt a shrine for free healing.", now)
		"heal":
			_add_float(Vector2(int(ev["x"]), int(ev["y"])), "+%d" % int(ev["amount"]), COL_HP_OK, now)
			if str(ev.get("source", "")) in ["potion", "tonic"]:
				_play_sfx("glug")
			else:
				_play_sfx("chime")
		"pickup":
			var label := "potion!" if ev["kind"] == "potion" else str(ev["kind"]) + "!"
			_add_float(Vector2(int(ev["x"]), int(ev["y"])), label, COL_AMULET, now)
		"item":
			_play_sfx("chime")
			_toast_once("gear", "New gear in your pack — press I to equip it.", now)
		"burst":
			_rings.append({"pos": Vector2(int(ev["x"]) * TILE + TILE * 0.5, int(ev["y"]) * TILE + TILE * 0.5), "born": now})
			_play_sfx("whoosh")
		"levelup":
			_play_sfx("fanfare")
		"floor_change":
			_play_sfx("stone")
			_set_ambience(game.biome)
		_:
			pass  # game_over / win: the message log and overlays cover them


func _add_float(tile_pos: Vector2i, text: String, color: Color, now: int) -> void:
	_floats.append({
		"pos": Vector2(tile_pos.x * TILE + TILE * 0.5, tile_pos.y * TILE - 4.0),
		"text": text, "color": color, "born": now,
	})


# ---------------------------------------------------------------- drawing

func _draw() -> void:
	var vp := get_viewport_rect().size
	var now := Time.get_ticks_msec()
	draw_rect(Rect2(Vector2.ZERO, vp), COL_BG, true)
	if game == null:
		return

	var map_px := Vector2(game.map_w * TILE, game.map_h * TILE)
	var center := Vector2(game.player.x * TILE + TILE * 0.5, game.player.y * TILE + TILE * 0.5)
	if map_px.x > vp.x:
		_cam.x = clampf(center.x - vp.x * 0.5, 0, map_px.x - vp.x)
	else:
		_cam.x = (map_px.x - vp.x) * 0.5
	if map_px.y > vp.y:
		_cam.y = clampf(center.y - vp.y * 0.5, 0, map_px.y - vp.y)
	else:
		_cam.y = (map_px.y - vp.y) * 0.5
	if _shake > 0.01:
		_cam += Vector2(randf() * 2.0 - 1.0, randf() * 2.0 - 1.0) * _shake

	var x0: int = maxi(0, int(_cam.x / TILE))
	var y0: int = maxi(0, int(_cam.y / TILE))
	var x1: int = mini(game.map_w, int((_cam.x + vp.x) / TILE) + 2)
	var y1: int = mini(game.map_h, int((_cam.y + vp.y) / TILE) + 2)

	# --- tiles (with deterministic jitter, wall faces, speckles) ---
	for y in range(y0, y1):
		for x in range(x0, x1):
			if not game.is_explored(x, y):
				continue
			var t: int = game.tile_at(x, y)
			var j := _tile_jitter(x, y)
			var px := Vector2(x * TILE, y * TILE) - _cam
			var vis: bool = game.is_tile_visible(x, y)
			var dimf := 1.0 if vis else 0.5
			var bentry: Dictionary = {}
			if game.biome >= 0 and game.biome < _biome_tex.size():
				bentry = _biome_tex[game.biome]
			var texkind := "wall" if t == DungeonGenScript.TILE_WALL else "floor"
			if bentry.has(texkind):
				# hash-mixed variants: pick a 64px sub-region per tile
				var h1 := int(_tile_jitter(x, y) * 65536.0)
				var h2 := int(_tile_jitter(y + 7, x + 13) * 65536.0)
				var vx := h1 % 4
				var vy := h2 % 4
				# walls read darker than floors so rooms stay legible
				var shade := 1.0 if texkind == "floor" else 0.62
				draw_texture_rect_region(
					bentry[texkind], Rect2(px, Vector2(TILE, TILE)),
					Rect2(vx * 64.0, vy * 64.0, 64.0, 64.0), Color(dimf * shade, dimf * shade, dimf * shade))
			else:
				var col: Color = COL_WALL
				if t == DungeonGenScript.TILE_FLOOR or t == DungeonGenScript.TILE_STAIRS \
					or t == DungeonGenScript.TILE_SHRINE or t == DungeonGenScript.TILE_STAIRS_UP:
					col = COL_FLOOR * (0.9 + 0.2 * j)
				else:
					col = COL_WALL * (0.82 + 0.36 * j)
				draw_rect(Rect2(px, Vector2(TILE, TILE)), col * dimf, true)
				if t == DungeonGenScript.TILE_WALL and game.is_walkable(x, y + 1):
					draw_rect(Rect2(px + Vector2(0, TILE - TILE * 0.25), Vector2(TILE, TILE * 0.25)), col * 1.6 * dimf, true)
			# floor speckle (fallback path only)
			if not bentry.has(texkind) and t != DungeonGenScript.TILE_WALL and j > 0.72 and vis:
				var sx := px.x + fmod(j * 977.0, 16.0)
				var sy := px.y + fmod(j * 613.0, 16.0)
				draw_rect(Rect2(Vector2(sx, sy), Vector2(2.0, 2.0)), COL_FLOOR * 0.7 * dimf, true)
			# up-stairs: teal ascending glyph
			if t == DungeonGenScript.TILE_STAIRS_UP and game.is_tile_visible(x, y):
				var upulse := 0.7 + 0.3 * sin(float(now) / 260.0 + 1.5)
				var uc: Color = Color8(120, 220, 200) * upulse
				for i in range(3):
					var bw2 := float(TILE) * (0.72 - 0.2 * float(i))
					draw_rect(Rect2(px + Vector2((float(TILE) - bw2) * 0.5, TILE * 0.18 + TILE * 0.18 * float(i)), Vector2(bw2, TILE * 0.16)), uc, true)
			# vents: dark crack with a pulsing ember core
			if t == DungeonGenScript.TILE_VENT and game.is_tile_visible(x, y):
				var vpulse := 0.6 + 0.4 * sin(float(now) / 220.0 + float(x * 3 + y))
				draw_rect(Rect2(px + Vector2(TILE * 0.25, TILE * 0.25), Vector2(TILE * 0.5, TILE * 0.5)), Color8(30, 12, 8), true)
				draw_rect(Rect2(px + Vector2(TILE * 0.4, TILE * 0.4), Vector2(TILE * 0.2, TILE * 0.2)), Color(vpulse, 0.45 * vpulse, 0.1 * vpulse, 1.0), true)
			# stairs: pulsing step glyph
			if t == DungeonGenScript.TILE_STAIRS and game.is_tile_visible(x, y):
				var pulse := 0.7 + 0.3 * sin(float(now) / 260.0)
				var sc: Color = COL_STAIRS * pulse
				for i in range(3):
					var bw := float(TILE) * (0.72 - 0.2 * float(i))
					draw_rect(Rect2(px + Vector2((float(TILE) - bw) * 0.5, TILE - TILE * 0.18 - TILE * 0.18 * float(i)), Vector2(bw, TILE * 0.16)), sc, true)

	# --- shrine overlay sprites (after tiles so their overflow isn't painted over) ---
	for y in range(y0, y1):
		for x in range(x0, x1):
			if game.tile_at(x, y) == DungeonGenScript.TILE_SHRINE and game.is_tile_visible(x, y):
				var pulse := 1.0 + 0.18 * sin(float(now) / 300.0 + float(x + y))
				_draw_sprite("shrine", x, y, Color(pulse, pulse * 0.95, pulse * 0.8, 1.0))

	# --- items ---
	for it in game.items_on_floor:
		var ix: int = int(it["x"])
		var iy: int = int(it["y"])
		if not game.is_tile_visible(ix, iy):
			continue
		var kind := str(it["kind"])
		if not SPRITE_SIZE.has(kind):
			kind = "potion"
		var bob_i := sin(float(now) / 400.0 + float(ix + iy)) * 1.5
		_draw_sprite(kind, ix, iy, Color.WHITE, bob_i)

	# --- corpses (fade + sink) ---
	for c in _corpses:
		var age := clampf(float(now - int(c["born"])) / 450.0, 0.0, 1.0)
		_draw_sprite(c["kind"], int(c["x"]), int(c["y"]), Color(1, 1, 1, 1.0 - age), age * 8.0)

	# --- entities, painter's order (lower tiles drawn in front of higher ones) ---
	var draw_list: Array[Dictionary] = []
	for e in game.enemies:
		if not game.is_tile_visible(e.x, e.y):
			continue
		draw_list.append({"y": e.y, "x": e.x, "kind": e.kind, "id": e.id, "hp": e.hp, "max_hp": e.max_hp})
	draw_list.append({"y": game.player.y, "x": game.player.x, "kind": "player", "id": -1, "hp": game.player.hp, "max_hp": game.player.max_hp})
	draw_list.sort_custom(func(a, b):
		if int(a["y"]) != int(b["y"]):
			return int(a["y"]) < int(b["y"])
		return int(a["x"]) < int(b["x"]))
	for item in draw_list:
		var kind := str(item["kind"])
		var ex: int = int(item["x"])
		var ey: int = int(item["y"])
		var emod := Color.WHITE
		var bob := 0.0
		if kind == "player":
			if now < _player_flash_until:
				emod = Color(2.1, 1.7, 1.7, 1.0)
			bob = sin(float(now) / 380.0) * 1.2
		else:
			var eid := int(item["id"])
			if _flashes.has(eid) and now < int(_flashes[eid]):
				emod = Color(2.4, 2.4, 2.4, 1.0)
			bob = sin(float(now) / 320.0 + float(eid) * 1.7) * 1.4
		var shadow_c := Vector2(ex * TILE + TILE * 0.5 - _cam.x, ey * TILE + TILE * 0.86 - _cam.y)
		draw_rect(Rect2(shadow_c + Vector2(-TILE * 0.28, 0), Vector2(TILE * 0.56, 4.0)), Color(0, 0, 0, 0.35), true)
		_draw_sprite(kind, ex, ey, emod, bob, int(item["id"]))
		if kind == "player":
			continue  # player HP lives in the HUD, not a bar over the head
		var ehp: int = int(item["hp"])
		if ehp < int(item["max_hp"]):
			var frac := float(ehp) / float(int(item["max_hp"]))
			var bar_w := TILE * 0.7
			var bx := Vector2(ex * TILE + TILE * 0.15, ey * TILE - TILE * 0.18) - _cam
			draw_rect(Rect2(bx, Vector2(bar_w, TILE * 0.12)), Color8(40, 10, 10), true)
			draw_rect(Rect2(bx, Vector2(bar_w * frac, TILE * 0.12)), COL_HP_LOW, true)

	# --- torch light mask ---
	if _light_mask_tex != null:
		var flick := 0.92 + 0.08 * sin(float(now) / 400.0)
		var mpos := Vector2(game.player.x * TILE + TILE * 0.5 - 256.0, game.player.y * TILE + TILE * 0.5 - 256.0) - _cam
		draw_texture(_light_mask_tex, mpos, Color(1, 1, 1, flick))

	# --- ember burst rings ---
	for r in _rings:
		var rage := clampf(float(now - int(r["born"])) / 350.0, 0.0, 1.0)
		var rs := TILE * (1.0 + rage * 2.5)
		var rc := Color(1.0, 0.55, 0.15, 0.8 * (1.0 - rage))
		draw_rect(Rect2(Vector2(r["pos"].x - rs * 0.5, r["pos"].y - rs * 0.5) - _cam, Vector2(rs, rs)), rc, false)

	# --- floating combat text ---
	for f in _floats:
		var fage := clampf(float(now - int(f["born"])) / 900.0, 0.0, 1.0)
		var fc: Color = f["color"]
		fc.a = 1.0 - fage
		var fpos := Vector2(f["pos"].x - 60.0, f["pos"].y - fage * 26.0) - _cam
		draw_string(_font, fpos, f["text"], HORIZONTAL_ALIGNMENT_CENTER, 120.0, 14, fc)

	_draw_hud(vp, now)


func _tile_jitter(x: int, y: int) -> float:
	return float(((x * 73856093) ^ (y * 19349663)) % 100) / 100.0


func _draw_sprite(kind: String, tx: int, ty: int, mod: Color, y_off: float = 0.0, eid: int = -1) -> void:
	var size_f: float = SPRITE_SIZE.get(kind, 32.0)
	var tex = _tex.get(kind, null)
	# animation cycle: walk frames while moving, idle/special blink at rest
	var frames: Array = _frames.get(kind, [])
	if frames.size() > 0:
		var now_ms := Time.get_ticks_msec()
		var idx := 0
		if eid >= 0 and _last_move_ms.has(eid) and now_ms - int(_last_move_ms[eid]) < 350:
			idx = 1 + (int(now_ms / 120.0) % 2)
		elif frames.size() > 3:
			idx = 3 if int(now_ms / 450.0) % 2 == 1 else 0
		tex = frames[clampi(idx, 0, frames.size() - 1)]
	var cx := tx * TILE + TILE * 0.5 - _cam.x
	var bottom := ty * TILE + TILE - TILE * 0.12 - _cam.y + y_off
	if tex != null:
		# Scale via transform: draw_texture itself takes no size argument.
		# (Baking the scale into the texture is not an option: compressed
		# imports return null from get_image().)
		var s := size_f / float(tex.get_height())
		var tw := float(tex.get_width()) * s
		var th := float(tex.get_height()) * s
		draw_set_transform(Vector2(cx, bottom), 0.0, Vector2(s, s))
		draw_texture(tex, Vector2(-float(tex.get_width()) * 0.5, -float(tex.get_height())), mod)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	else:
		var fb: Color = COL_ENEMY.get(kind, COL_AMULET)
		if kind == "player":
			fb = COL_PLAYER
		elif kind == "potion":
			fb = COL_POTION
		elif kind == "shrine":
			fb = Color8(255, 140, 60)
		elif kind == "chest":
			fb = Color8(160, 110, 60)
		draw_rect(Rect2(Vector2(cx - size_f * 0.3, bottom - size_f * 0.62), Vector2(size_f * 0.6, size_f * 0.62)), fb * mod, true)


func _draw_hud(vp: Vector2, now: int) -> void:
	# top bar
	draw_rect(Rect2(Vector2.ZERO, Vector2(vp.x, 54)), Color(0, 0, 0, 0.55), true)
	draw_rect(Rect2(Vector2(0, 52.0), Vector2(vp.x, 2.0)), COL_STAIRS * 0.6, true)
	draw_string(_font, Vector2(12, 22), "EMBERDEEP", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, COL_STAIRS)
	var hp_frac := float(game.player.hp) / float(game.player.max_hp)
	var hp_col: Color = COL_HP_OK if hp_frac > 0.34 else COL_HP_LOW
	draw_rect(Rect2(Vector2(140, 10), Vector2(184.0, 18.0)), Color8(40, 10, 10), true)
	draw_rect(Rect2(Vector2(140, 10), Vector2(184.0 * hp_frac, 18.0)), hp_col, true)
	draw_rect(Rect2(Vector2(140, 10), Vector2(184.0, 18.0)), Color(0, 0, 0, 0), false)
	draw_string(_font, Vector2(146, 25), "%d/%d" % [game.player.hp, game.player.max_hp], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color.WHITE)
	draw_string(_font, Vector2(344, 22), "Floor %d/%d" % [game.floor_num, RogueGameScript.MAX_FLOOR], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, Color.WHITE)
	draw_string(_font, Vector2(460, 22), "Turn %d" % game.turn, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, Color.WHITE)
	draw_string(_font, Vector2(556, 22), "Pot %d · Ton %d · Might %d · Def %d · Luck %d · Pack %d" % [game.count("potion"), game.count("tonic"), game.might, game.charms, game.luck, game.pack.size()], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14, Color.WHITE)
	var burst_label := "Burst ready" if game.burst_cd == 0 else "Burst in %d" % game.burst_cd
	draw_string(_font, Vector2(806, 22), burst_label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14, COL_STAIRS if game.burst_cd == 0 else Color8(150, 140, 160))
	# level / xp strip and ward status line
	var xp_need: int = game._xp_need()
	var xp_frac := clampf(float(game.xp) / float(xp_need), 0.0, 1.0)
	draw_rect(Rect2(Vector2(140, 44), Vector2(184.0, 6.0)), Color8(40, 30, 10), true)
	draw_rect(Rect2(Vector2(140, 44), Vector2(184.0 * xp_frac, 6.0)), COL_STAIRS * 0.9, true)
	draw_string(_font, Vector2(330, 42), "Lv %d" % game.level, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color8(200, 190, 210))
	var boss_ref = game.ward_boss()
	var ward_line := "stairs open" if boss_ref == null else "WARD: %s (%s)" % [boss_ref.display_name, boss_ref.boss_trait]
	draw_string(_font, Vector2(556, 42), ward_line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, COL_HP_OK if boss_ref == null else COL_HP_LOW)
	draw_string(_font, Vector2(vp.x - 260, 22), "Seed %d" % game.seed_value, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(160, 150, 170))

	# message log panel
	var log_start := maxi(0, game.log_lines.size() - 6)
	var n_lines: int = game.log_lines.size() - log_start
	if n_lines > 0:
		draw_rect(Rect2(Vector2(4, vp.y - 14.0 - 18.0 * float(n_lines)), Vector2(vp.x - 8.0, 18.0 * float(n_lines) + 12.0)), Color(0, 0, 0, 0.45), true)
	var ly := vp.y - 16.0
	for i in range(game.log_lines.size() - 1, log_start - 1, -1):
		draw_string(_font, Vector2(12, ly), game.log_lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(220, 210, 230))
		ly -= 18.0

	# descend hint
	if game.on_stairs and not game.game_over:
		var hint := "Press ENTER to descend to floor %d" % (game.floor_num + 1)
		if game.floor_num >= RogueGameScript.MAX_FLOOR:
			hint = "Press ENTER to claim the Emberdeep"
		draw_rect(Rect2(Vector2(0, vp.y * 0.5 - 14), Vector2(vp.x, 30)), Color(0, 0, 0, 0.5), true)
		# NOTE: with CENTER alignment the width-box starts at pos.x, so the box
		# must start at 0 to center on screen (learned the hard way from shot 04).
		draw_string(_font, Vector2(0, vp.y * 0.5 + 6), hint, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 16, COL_STAIRS)

	# --- boon modal (blocks the dungeon until chosen) ---
	if not game.pending_boons.is_empty():
		draw_rect(Rect2(Vector2.ZERO, vp), Color(0, 0, 0, 0.6), true)
		var panel := Rect2(vp.x * 0.5 - 280.0, vp.y * 0.32, 560.0, 210.0)
		draw_rect(panel, Color(0.08, 0.06, 0.1, 0.95), true)
		draw_rect(Rect2(panel.position, Vector2(panel.size.x, 2.0)), COL_STAIRS, true)
		draw_string(_font, Vector2(0, vp.y * 0.38), "LEVEL %d — CHOOSE A BOON" % game.level, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 20, COL_STAIRS)
		var by := vp.y * 0.46
		for i in range(game.pending_boons.size()):
			var bkey := str(game.pending_boons[i])
			draw_string(_font, Vector2(vp.x * 0.5 - 250.0, by), "%d)  %s" % [i + 1, RogueGameScript.BOON_TEXT[bkey]], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15, Color.WHITE)
			by += 30.0
		draw_string(_font, Vector2(0, vp.y * 0.32 + 190.0), "press 1 / 2 / 3 — the offers you decline are spent", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 12, Color8(170, 160, 180))
		return

	# game over overlay
	if game.game_over:
		draw_rect(Rect2(Vector2.ZERO, vp), Color(0, 0, 0, 0.72), true)
		var title := "YOU CLAIMED THE EMBERDEEP"
		if not game.won:
			title = "YOU DIED"
		var title_col: Color = COL_STAIRS if game.won else COL_HP_LOW
		draw_string(_font, Vector2(0, vp.y * 0.44), title, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 32, title_col)
		var stats := "Floor %d · Turn %d · Seed %d" % [game.floor_num, game.turn, game.seed_value]
		draw_string(_font, Vector2(0, vp.y * 0.54), stats, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 16, Color.WHITE)
		var stats2 := "Kills %d · Potions drunk %d · Amulets %d" % [game.kills, game.potions_drunk, game.amulets]
		draw_string(_font, Vector2(0, vp.y * 0.585), stats2, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 14, Color8(200, 190, 210))
		draw_string(_font, Vector2(0, vp.y * 0.63), "Press R for a new run · ESC to quit", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 14, Color8(180, 170, 190))

	# --- tutorial toast ---
	if _toast != "" and now < _toast_until:
		draw_rect(Rect2(Vector2(vp.x * 0.5 - 330.0, vp.y - 128.0), Vector2(660.0, 34.0)), Color(0.05, 0.04, 0.08, 0.85), true)
		draw_string(_font, Vector2(0, vp.y - 118.0), _toast, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 14, Color8(235, 225, 240))

	# --- character sheet (C) ---
	if _show_sheet:
		var sp := Rect2(8.0, 70.0, 320.0, 350.0)
		draw_rect(sp, Color(0.06, 0.05, 0.09, 0.92), true)
		draw_rect(Rect2(sp.position, Vector2(sp.size.x, 2.0)), COL_STAIRS, true)
		var sy := 84.0
		draw_string(_font, Vector2(20, sy), "CHARACTER SHEET", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, COL_STAIRS)
		sy += 26
		for line in [
			"%s — floor %d/%d" % [BIOME_NAMES[game.biome % BIOME_NAMES.size()], game.floor_num, RogueGameScript.MAX_FLOOR],
			"Level %d   XP %d/%d" % [game.level, game.xp, game._xp_need()],
			"HP %d/%d" % [game.player.hp, game.player.max_hp],
			"Might %d   Defense %d   Luck %d" % [game.might, game.charms, game.luck],
			"Carried: %d potions, %d tonics" % [game.count("potion"), game.count("tonic")],
			"Equipped: W %s / A %s / T %s" % [
				_equip_name(game.equipped["weapon"]),
				_equip_name(game.equipped["armor"]),
				_equip_name(game.equipped["trinket"])],
			"Relics: %s" % (", ".join(game.relics) if not game.relics.is_empty() else "none yet"),
			"Kills %d   Amulets %d" % [game.kills, game.amulets],
			"Seed %d" % game.seed_value,
		]:
			draw_string(_font, Vector2(20, sy), line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(225, 215, 235))
			sy += 22
		draw_string(_font, Vector2(20, sy + 8), "C closes · H controls", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11, Color8(160, 150, 170))

	# --- pack panel (I) ---
	if _show_pack:
		var pk := Rect2(vp.x * 0.5 - 300.0, vp.y * 0.5 - 170.0, 600.0, 340.0)
		draw_rect(pk, Color(0.05, 0.04, 0.08, 0.95), true)
		draw_rect(Rect2(pk.position, Vector2(pk.size.x, 2.0)), COL_STAIRS, true)
		draw_string(_font, Vector2(0, vp.y * 0.5 - 152.0), "PACK", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 18, COL_STAIRS)
		var py := vp.y * 0.5 - 124.0
		for slot in ["weapon", "armor", "trinket"]:
			draw_string(_font, Vector2(vp.x * 0.5 - 280.0, py), "%-7s %s" % [slot, _equip_name(game.equipped[slot])], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(170, 160, 185))
			py += 20
		py += 8
		if game.pack.is_empty():
			draw_string(_font, Vector2(0, py), "the pack is empty — chests and drops hold gear", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 13, Color8(160, 150, 170))
		else:
			for i in range(game.pack.size()):
				var tmpl: Dictionary = RogueGameScript.ITEM_DB[game.pack[i]]
				var mods_txt := ""
				for mk in tmpl["mods"]:
					mods_txt += " +%d %s" % [int(tmpl["mods"][mk]), str(mk)]
				draw_string(_font, Vector2(vp.x * 0.5 - 280.0, py),
					"%d) %s [%s]%s" % [i + 1, tmpl["name"], tmpl["slot"], mods_txt],
					HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14, Color.WHITE)
				py += 22
			draw_string(_font, Vector2(0, pk.position.y + pk.size.y - 26.0),
				"press the number to equip (swaps same-slot gear) · I closes",
				HORIZONTAL_ALIGNMENT_CENTER, vp.x, 12, Color8(170, 160, 180))

	# --- controls overlay (H) ---
	if _show_controls:
		var cp := Rect2(vp.x * 0.5 - 240.0, vp.y * 0.5 - 160.0, 480.0, 320.0)
		draw_rect(cp, Color(0.05, 0.04, 0.08, 0.95), true)
		draw_rect(Rect2(cp.position, Vector2(cp.size.x, 2.0)), COL_STAIRS, true)
		var cy := vp.y * 0.5 - 140.0
		draw_string(_font, Vector2(0, cy), "CONTROLS", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 18, COL_STAIRS)
		cy += 30
		for line in [
			"WASD / arrows — move (bump enemies to attack)",
			"Q potion · T tonic · E ember burst",
			"Enter — stairs (down descends, up climbs)",
			"1 / 2 / 3 — choose a boon on level-up",
			"I — pack: equip gear with 1/2/3",
			"C character sheet · . wait · R new run · Esc quit",
			"Kill each floor's boss to break its stair ward.",
		]:
			draw_string(_font, Vector2(0, cy), line, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 14, Color8(225, 215, 235))
			cy += 26


# ---------------------------------------------------------------- shot mode

func _shot_tick() -> void:
	_shot_frame += 1
	var f := _shot_frame
	if f >= 4 and f <= 40:
		var d: Vector2i = SHOT_MOVES[(f - 4) % SHOT_MOVES.size()]
		if not game.try_move(d.x, d.y):
			# scripted walker must actually explore, not grind against walls
			for alt in CARDINALS:
				if game.try_move(alt.x, alt.y):
					break
	match f:
		2:
			_capture("01_start")
		46:
			_capture("02_explored")
		50:
			_setup_combat_shot()
		56:
			_capture("03_combat")
		60:
			_setup_vents_shot()
		66:
			_capture("04_vents")
		70:
			_setup_hint_shot()
		76:
			_capture("05_stairs_hint")
		80:
			_setup_death_shot()
		86:
			_capture("06_death")
		90:
			game = RogueGameScript.new(_shot_seed)
			game.won = true
			game.game_over = true
			_floats.clear()
			_corpses.clear()
			_rings.clear()
			_flashes.clear()
		96:
			_capture("07_win")
		102:
			get_tree().quit()


func _capture(tag: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var path := _shot_dir + "/" + tag + ".png"
	img.save_png(path)
	print("[shot] ", path)


func _setup_combat_shot() -> void:
	_clear_fx()
	if game.enemies.is_empty():
		return
	var target = game.enemies[0]
	for e in game.enemies:
		var dd: int = absi(e.x - game.player.x) + absi(e.y - game.player.y)
		var dt: int = absi(target.x - game.player.x) + absi(target.y - game.player.y)
		if dd < dt:
			target = e
	for d in CARDINALS:
		var nx: int = target.x + d.x
		var ny: int = target.y + d.y
		if game.is_walkable(nx, ny) and game.enemy_at(nx, ny) == null:
			game.player.x = nx
			game.player.y = ny
			break
	game.try_move(signi(target.x - game.player.x), signi(target.y - game.player.y))


func _setup_vents_shot() -> void:
	# debug-only: jump to a floor with vents and stand next to one
	_clear_fx()
	game._build_floor(3)
	for y in range(game.map_h):
		var found := false
		for x in range(game.map_w):
			if game.tile_at(x, y) == DungeonGenScript.TILE_VENT:
				for d in [Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 0), Vector2i(-1, 0)]:
					var px2: int = x + d.x
					var py2: int = y + d.y
					if game.is_walkable(px2, py2):
						game.player.x = px2
						game.player.y = py2
						found = true
						break
				if found:
					break
		if found:
			break
	game._update_visibility()


func _clear_fx() -> void:
	_floats.clear()
	_corpses.clear()
	_rings.clear()
	_flashes.clear()
	_player_flash_until = 0
	_shake = 0.0


func _setup_hint_shot() -> void:
	_clear_fx()
	game.player.x = game.stairs_pos.x
	game.player.y = game.stairs_pos.y
	game.on_stairs = true


func _setup_death_shot() -> void:
	_clear_fx()
	if game.enemies.is_empty():
		return
	var e = game.enemies[0]
	for d in CARDINALS:
		var nx: int = game.player.x + d.x
		var ny: int = game.player.y + d.y
		if game.is_walkable(nx, ny):
			e.x = nx
			e.y = ny
			break
	game.player.hp = 1
	game.run_enemy_phase()