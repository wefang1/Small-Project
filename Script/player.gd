extends CharacterBody2D

@export var damage_cooldown: float = 1.0

var damage_timer: float = 0.0

@export var move_speed: float = 200
@export var acceleration: float = 50
@export var breaking: float = 20
@export var camera_zoom: float = 1

@export var health: int = 2

var move_input_x: float
var move_input_y: float

var keys: int = 0

@onready var sprite: Sprite2D = $Sprite
@onready var anim: AnimationPlayer = $AnimationPlayer
@onready var camera: Camera2D = $Camera2D


func _ready():
	camera.zoom = Vector2(camera_zoom, camera_zoom)
	add_to_group("player")


func _physics_process(delta):
	if health <= 0:
		return

	damage_timer = maxf(0.0, damage_timer - delta)
	
	move_input_x = Input.get_axis("move_left", "move_right")
	move_input_y = Input.get_axis("move_up", "move_down")

	if move_input_x != 0:
		velocity.x = lerpf(
			velocity.x,
			move_input_x * move_speed,
			clampf(acceleration * delta, 0.0, 1.0)
		)
	else:
		velocity.x = lerpf(
			velocity.x,
			0.0,
			clampf(breaking * delta, 0.0, 1.0)
		)

	if move_input_y != 0:
		velocity.y = lerpf(
			velocity.y,
			move_input_y * move_speed,
			clampf(acceleration * delta, 0.0, 1.0)
		)
	else:
		velocity.y = lerpf(
			velocity.y,
			0.0,
			clampf(breaking * delta, 0.0, 1.0)
		)

	move_and_slide()


func _process(_delta):
	if health <= 0:
		return

	if move_input_x != 0:
		sprite.flip_h = move_input_x < 0

	_manage_animation()


func _manage_animation():
	if move_input_x != 0 or move_input_y != 0:
		anim.play("move")
	else:
		anim.play("idle")


func take_damage(amount: int):

	# Ignore damage during cooldown
	if health <= 0 or damage_timer > 0:
		return

	# Reduce health
	health = maxi(0, health - amount)

	# Reset cooldown
	damage_timer = damage_cooldown

	print("Player health: ", health)

	if health <= 0:
		velocity = Vector2.ZERO
		call_deferred("game_over")
	else:
		_damage_flash()

func _damage_flash():
	sprite.modulate = Color.RED
	await get_tree().create_timer(0.05).timeout
	sprite.modulate = Color.WHITE

func game_over():
	get_tree().change_scene_to_file("res://Scene/loss_scene.tscn")
