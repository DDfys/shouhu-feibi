extends Panel

var is_dragging = false

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			is_dragging = true
		else:
			is_dragging = false
	elif event is InputEventMouseMotion and is_dragging:
		position += event.relative
