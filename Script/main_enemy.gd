extends CharacterBody2D

@export var speed: float = 100

@onready var hitbox: Area2D = $Hitbox

var player: Node2D
var dungeon_map: TileMapLayer
var room_box: Rect2i


func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING


func _physics_process(delta: float) -> void:

	if not is_instance_valid(player):
		velocity = Vector2.ZERO
		return

	if not is_instance_valid(dungeon_map):
		return

	var player_cell = dungeon_map.local_to_map(
		dungeon_map.to_local(player.global_position)
	)

	# Chase only if the player is inside this room
	if room_box.has_point(player_cell):

		var target = clamp_to_room(player.global_position)
		var offset = target - global_position

		velocity = offset.limit_length(speed * delta) / delta

	else:
		velocity = Vector2.ZERO

	move_and_slide()

	# Prevent the enemy from leaving its room
	global_position = clamp_to_room(global_position)

	# NEW: Continuously detect damage
	check_damage()

func clamp_to_room(world_pos: Vector2) -> Vector2:

	var first = dungeon_map.map_to_local(
		room_box.position
	)

	var last = dungeon_map.map_to_local(
		room_box.end - Vector2i.ONE
	)

	var local_pos = dungeon_map.to_local(world_pos)

	local_pos.x = clampf(local_pos.x, first.x, last.x)
	local_pos.y = clampf(local_pos.y, first.y, last.y)

	return dungeon_map.to_global(local_pos)

func check_damage() -> void:

	if not is_instance_valid(player):
		return

	if not player.has_method("take_damage"):
		return

	# Detect Hitbox overlap
	if hitbox.overlaps_body(player):
		player.take_damage(1)
		return
