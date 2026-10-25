extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var card = load("res://data/cards/test_yandi.tres")
	for f in ["effects", "conditional_effects", "auras", "damage_modifiers", "actions", "granted_skills"]:
		var base = String(Core.ARRAY_BASE.get(f, ""))
		var subs = Core.subclasses_of(base)
		var own = Core.class_script_path(base)
		var before = Core.array_of(card, f).size()
		var made = null
		if subs.is_empty():
			if own != "":
				made = Core.add_new(card, f, own)
		else:
			made = Core.add_new(card, f, String(subs[0]["path"]))
		var after = Core.array_of(card, f).size()
		print("[probe] ", f, " base=", base, " subs=", subs.size(), " own=", (own.get_file() if own != "" else "-"), " made=", ("OK" if made != null else "NULL"), " ", before, "->", after)
	quit()
