extends CharacterBody2D

@export var speed = 100
@export var detection_range = 200

var player = null

func _physics_process(delta):
	if player != null:
		var distance = global_position.distance_to(
			player.global_position
		)

		if distance < detection_range:
			var direction = global_position.direction_to(
				player.global_position
			)

			velocity = direction * speed
		else:
			velocity = Vector2.ZERO

	move_and_slide()
