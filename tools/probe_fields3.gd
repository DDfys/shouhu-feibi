extends SceneTree
func _initialize() -> void:
	for p in ["res://scripts/units/unit_data.gd", "res://scripts/skills/skill_data.gd", "res://scripts/cards/card_data.gd"]:
		var sc = load(p)
		if sc == null:
			continue
		var inst = (sc as GDScript).new()
		var names: Array = []
		for pr in inst.get_property_list():
			var usage: int = int(pr["usage"])
			if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
				continue
			var nm := String(pr["name"])
			if nm.begins_with("_") or nm.find("/") >= 0 or nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			names.append(nm)
		print("[probe] ", p.get_file(), " (", names.size(), ")：", ", ".join(names))
	quit()
