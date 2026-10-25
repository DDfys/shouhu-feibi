extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var files = {"unit": ["res://scripts/units/unit_data.gd", "res://scripts/heroes/hero_data.gd"], "skill": ["res://scripts/skills/skill_data.gd"], "card": ["res://scripts/cards/card_data.gd"]}
	for mode in files:
		var other: Array = []
		var counts: Array = []
		for f in files[mode]:
			if not ResourceLoader.exists(f):
				continue
			var sc = load(f)
			var inst = (sc as GDScript).new()
			if inst == null:
				continue
			for pr in inst.get_property_list():
				var usage: int = int(pr["usage"])
				if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
					continue
				var nm := String(pr["name"])
				if nm.begins_with("_") or nm.find("/") >= 0 or nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
					continue
				if Core.group_of(mode, nm) >= Core.groups_for(mode).size():
					other.append(nm)
		print("[probe] ", mode, " 分组数=", Core.groups_for(mode).size(), "  没归组(其他)的字段：", ("（无 ✓）" if other.is_empty() else ", ".join(other)))
		for i in range(Core.groups_for(mode).size()):
			print("[probe]    [", i, "] ", Core.group_label_of(mode, i))
	quit()
