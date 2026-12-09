extends CharacterBody2D

@export var speed = 100
@export var detection_range = 200
var player: Node2D = null
@onready var animated_sprite = $AnimatedSprite2D

func _ready():
	$DetectionArea.body_entered.connect(_on_detection_area_body_entered)
	$DetectionArea.body_exited.connect(_on_detection_area_body_exited)

func _on_detection_area_body_entered(body):
	if body.is_in_group("player"):
		player = body
		print("Player detected!")

func _on_detection_area_body_exited(body):
	if body == player:
		player = null
		print("Player lost!")

func _on_area_2d_body_entered(body: Node2D) -> void:
	pass # Replace with function body.

#Run animation
