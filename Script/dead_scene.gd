extends Control

func _on_restart_button_button_down() -> void:
	get_tree().change_scene_to_file("res://Scene/main.tscn")

func _on_quit_button_button_down() -> void:
	get_tree().quit()
