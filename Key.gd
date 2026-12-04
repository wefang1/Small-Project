extends Area2D

func _on_body_entered(body):
	if body.is_in_group("player"):
		body.keys += 1
		print("Keys: ", body.keys)
		queue_free()
