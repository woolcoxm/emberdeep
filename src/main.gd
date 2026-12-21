extends Node2D

## Emberdeep presentation layer: input handling, camera, drawing.
## All game rules live in src/core (pure logic, headlessly testable).

const TILE := 24
const RogueGameScript := preload("res://src/core/rogue_game.gd")
const DungeonGenScript := preload("res://src/core/dungeon_gen.gd")

const COL_BG := Color8(10, 8, 14)
const COL_WALL := Color8(46, 36, 56)
const COL_FLOOR := Color8(84, 69, 98)
const COL_STAIRS := Color8(255, 179, 71)
const COL_PLAYER := Color8(127, 212, 255)
const COL_POTION := Color8(255, 93, 143)
const COL_AMULET := Color8(255, 225, 74)
const COL_HP_OK := Color8(122, 226, 130)
const COL_HP_LOW := Color8(255, 93, 93)
const COL_ENEMY := {
	"rat": Color8(176, 133, 104),
	"acolyte": Color8(255, 107, 74),
	"wraith": Color8(155, 123, 255),
	"guardian": Color8(255, 210, 62),
}

var game = null
var _font: Font


func _ready() -> void:
	_font = ThemeDB.fallback_font
	var s := -1
	for arg in OS.get_cmdline_args():
		if arg.begins_with("--seed="):
			s = int(arg.get_slice("=", 1))
	if s == -1:
		for arg in OS.get_cmdline_user_args():
			if arg.begins_with("--seed="):
				s = int(arg.get_slice("=", 1))
	if s == -1 and OS.has_environment("EMBERDEEP_SEED"):
		s = int(OS.get_environment("EMBERDEEP_SEED"))
	if s == -1:
		s = randi()
	_new_game(s)


func _new_game(p_seed: int) -> void:
	game = RogueGameScript.new(p_seed)
	game.add_log("WASD/arrows move (bump enemies to attack) · Q potion · . wait · Enter descend · R new run")
	queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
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
		KEY_PERIOD:
			acted = game.wait_turn()
		KEY_ENTER, KEY_KP_ENTER:
			acted = game.descend()
		KEY_R:
			_new_game(randi())
			return
		KEY_ESCAPE:
			get_tree().quit()
		_:
			acted = false
	if acted:
		queue_redraw()


func _draw() -> void:
	var vp := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, vp), COL_BG, true)
	if game == null:
		return

	var map_px := Vector2(game.map_w * TILE, game.map_h * TILE)
	var center := Vector2(game.player.x * TILE + TILE * 0.5, game.player.y * TILE + TILE * 0.5)
	var cam := Vector2.ZERO
	if map_px.x > vp.x:
		cam.x = clampf(center.x - vp.x * 0.5, 0, map_px.x - vp.x)
	else:
		cam.x = (map_px.x - vp.x) * 0.5
	if map_px.y > vp.y:
		cam.y = clampf(center.y - vp.y * 0.5, 0, map_px.y - vp.y)
	else:
		cam.y = (map_px.y - vp.y) * 0.5

	var x0: int = maxi(0, int(cam.x / TILE))
	var y0: int = maxi(0, int(cam.y / TILE))
	var x1: int = mini(game.map_w, int((cam.x + vp.x) / TILE) + 2)
	var y1: int = mini(game.map_h, int((cam.y + vp.y) / TILE) + 2)

	# --- tiles ---
	for y in range(y0, y1):
		for x in range(x0, x1):
			if not game.is_explored(x, y):
				continue
			var t: int = game.tile_at(x, y)
			var col: Color = COL_WALL
			if t == DungeonGenScript.TILE_FLOOR:
				col = COL_FLOOR
			elif t == DungeonGenScript.TILE_STAIRS:
				col = COL_FLOOR
			if not game.is_tile_visible(x, y):
				col = col * 0.45
			draw_rect(Rect2(Vector2(x * TILE, y * TILE) - cam, Vector2(TILE, TILE)), col, true)
			if t == DungeonGenScript.TILE_STAIRS and game.is_tile_visible(x, y):
				var inner := Vector2(TILE * 0.3, TILE * 0.3)
				draw_rect(Rect2(Vector2(x * TILE, y * TILE) - cam + Vector2(TILE * 0.35, TILE * 0.35), inner), COL_STAIRS, true)

	# --- items (only while their tile is visible) ---
	for it in game.items_on_floor:
		var ix := int(it["x"])
		var iy := int(it["y"])
		if not game.is_tile_visible(ix, iy):
			continue
		var icol: Color = COL_POTION if it["kind"] == "potion" else COL_AMULET
		draw_rect(Rect2(Vector2(ix * TILE, iy * TILE) - cam + Vector2(TILE * 0.35, TILE * 0.35), Vector2(TILE * 0.3, TILE * 0.3)), icol, true)

	# --- enemies ---
	for e in game.enemies:
		if not game.is_tile_visible(e.x, e.y):
			continue
		var ecol: Color = COL_ENEMY.get(e.kind, Color.MAGENTA)
		draw_rect(Rect2(Vector2(e.x * TILE, e.y * TILE) - cam + Vector2(TILE * 0.2, TILE * 0.2), Vector2(TILE * 0.6, TILE * 0.6)), ecol, true)
		if e.hp < e.max_hp:
			var frac := float(e.hp) / float(e.max_hp)
			var bar_w := TILE * 0.6
			draw_rect(Rect2(Vector2(e.x * TILE, e.y * TILE) - cam + Vector2(TILE * 0.2, TILE * 0.08), Vector2(bar_w, 3)), Color8(40, 10, 10), true)
			draw_rect(Rect2(Vector2(e.x * TILE, e.y * TILE) - cam + Vector2(TILE * 0.2, TILE * 0.08), Vector2(bar_w * frac, 3)), COL_HP_LOW, true)

	# --- player ---
	draw_rect(Rect2(Vector2(game.player.x * TILE, game.player.y * TILE) - cam + Vector2(TILE * 0.2, TILE * 0.2), Vector2(TILE * 0.6, TILE * 0.6)), COL_PLAYER, true)

	# --- HUD: top bar ---
	# NOTE: Godot 4.8 signature (probed via ClassDB, see scripts/probe2.gd):
	# draw_string(font, pos, text, alignment, width, font_size, modulate, ...)
	draw_rect(Rect2(Vector2.ZERO, Vector2(vp.x, 54)), Color(0, 0, 0, 0.55), true)
	draw_string(_font, Vector2(12, 22), "EMBERDEEP", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, COL_STAIRS)
	var hp_frac := float(game.player.hp) / float(game.player.max_hp)
	var hp_col: Color = COL_HP_OK if hp_frac > 0.34 else COL_HP_LOW
	draw_rect(Rect2(Vector2(140, 10), Vector2(180, 14)), Color8(40, 10, 10), true)
	draw_rect(Rect2(Vector2(140, 10), Vector2(180 * hp_frac, 14)), hp_col, true)
	draw_string(_font, Vector2(140, 42), "HP %d/%d" % [game.player.hp, game.player.max_hp], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color.WHITE)
	draw_string(_font, Vector2(340, 22), "Floor %d/%d" % [game.floor_num, RogueGameScript.MAX_FLOOR], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, Color.WHITE)
	draw_string(_font, Vector2(460, 22), "Turn %d" % game.turn, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 16, Color.WHITE)
	draw_string(_font, Vector2(560, 22), "Potions %d · Amulets %d · Damage %d" % [game.potions, game.amulets, game.player_attack_damage()], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15, Color.WHITE)
	draw_string(_font, Vector2(vp.x - 300, 22), "Seed %d" % game.seed_value, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(160, 150, 170))

	# --- message log (bottom) ---
	var log_start := maxi(0, game.log_lines.size() - 6)
	var ly := vp.y - 16.0
	for i in range(game.log_lines.size() - 1, log_start - 1, -1):
		draw_string(_font, Vector2(12, ly), game.log_lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color8(220, 210, 230))
		ly -= 18.0

	# --- descend hint (properly centered via alignment+width) ---
	if game.on_stairs and not game.game_over:
		var hint := "Press ENTER to descend to floor %d" % (game.floor_num + 1)
		if game.floor_num >= RogueGameScript.MAX_FLOOR:
			hint = "Press ENTER to claim the Emberdeep"
		draw_rect(Rect2(Vector2(0, vp.y * 0.5 - 14), Vector2(vp.x, 30)), Color(0, 0, 0, 0.5), true)
		draw_string(_font, Vector2(vp.x * 0.5, vp.y * 0.5 + 6), hint, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 16, COL_STAIRS)

	# --- game over overlay ---
	if game.game_over:
		draw_rect(Rect2(Vector2.ZERO, vp), Color(0, 0, 0, 0.72), true)
		var title := "YOU CLAIMED THE EMBERDEEP"
		if not game.won:
			title = "YOU DIED"
		var title_col: Color = COL_STAIRS if game.won else COL_HP_LOW
		draw_string(_font, Vector2(vp.x * 0.5, vp.y * 0.44), title, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 32, title_col)
		var stats := "Floor %d · Turn %d · Seed %d · Amulets %d" % [game.floor_num, game.turn, game.seed_value, game.amulets]
		draw_string(_font, Vector2(vp.x * 0.5, vp.y * 0.54), stats, HORIZONTAL_ALIGNMENT_CENTER, vp.x, 16, Color.WHITE)
		draw_string(_font, Vector2(vp.x * 0.5, vp.y * 0.60), "Press R for a new run · ESC to quit", HORIZONTAL_ALIGNMENT_CENTER, vp.x, 14, Color8(180, 170, 190))