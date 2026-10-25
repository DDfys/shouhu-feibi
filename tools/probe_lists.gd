extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	for f in ["effects", "actions", "passive_effects"]:
		var base = String(Core.ARRAY_BASE.get(f, ""))
		var dir = String(Core.ARRAY_DIR.get(f, ""))
		var subs = Core.subclasses_of(base)
		var newnames: Array = []
		for s in subs:
			newnames.append(Core.class_label(String(s["name"])))
		var lib: Array = []
		for c in Core.scan_choices(dir):
			if Core.choice_fits(String(c), base):
				lib.append(Core.choice_label(String(c)))
		print("[probe] ", f, "（基类 ", base, "）")
		print("[probe]   新建：", " ｜ ".join(newnames))
		print("[probe]   从库：", " ｜ ".join(lib))
	quit()
