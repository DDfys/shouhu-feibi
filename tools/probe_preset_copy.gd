extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var src = load("res://data/cards/test_cond_def.tres")
	if src == null:
		print("[probe] 卡加载失败")
		quit()
		return
	var card = src.duplicate(true)
	var ok = Core.add_existing(card, "effects", "res://data/effects/buff_def_5.tres")
	var added = card.effects[card.effects.size() - 1]
	print("[probe] add_existing ok=", ok, " 元素数=", card.effects.size())
	print("[probe] 副本 resource_path = [", added.resource_path, "]  （空 = 正确 ✓ 非空 = 会存成 ExtResource ✗）")
	var err = ResourceSaver.save(card, "user://probe_copy.tres")
	print("[probe] 保存 err=", err)
	var txt = FileAccess.get_file_as_string("user://probe_copy.tres")
	print("[probe] 文件里 buff_def_5 出现次数=", txt.count("buff_def_5"), "（0 ✓ 无引用）｜[sub_resource] 块=", txt.count("[sub_resource"))
	quit()
