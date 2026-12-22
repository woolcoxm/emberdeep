extends RefCounted
class_name Entity

## Pure data object for anything that acts on the map (player or enemy).
## No Node dependencies: fully testable headlessly.

var id: int
var kind: String          # "player", "rat", "acolyte", "wraith", "guardian"
var display_name: String
var x: int
var y: int
var hp: int
var max_hp: int
var damage: int
var boss_trait: String = ""   # bosses: charger / summoner / warden
var alive: bool = true


func _init(p_id: int, p_kind: String, p_name: String, p_x: int, p_y: int, p_hp: int, p_damage: int) -> void:
	id = p_id
	kind = p_kind
	display_name = p_name
	x = p_x
	y = p_y
	hp = p_hp
	max_hp = p_hp
	damage = p_damage


func distance_to(other: Entity) -> int:
	return absi(x - other.x) + absi(y - other.y)


func is_adjacent_to(other: Entity) -> bool:
	return distance_to(other) == 1