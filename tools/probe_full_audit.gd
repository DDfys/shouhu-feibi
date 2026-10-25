extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	# ① 三路覆盖审计
	var a: Dictionary = Core.audit_all()
	print("[audit] 字段漏翻=", a["field_missing"].size(), " 枚举漏翻=", a["enum_missing"].size(), " 未归组=", a["group_missing"].size())
	if not a["field_missing"].is_empty():
		print("[audit]   字段明细：", a["field_missing"])
	if not a["enum_missing"].is_empty():
		print("[audit]   枚举明细：", a["enum_missing"])
	if not a["group_missing"].is_empty():
		print("[audit]   未归组明细：", a["group_missing"])
	# ② 加载 data/ 下**全部** .tres（损坏文件会在这里暴露 ✓）
	var dirs := ["units", "skills", "cards", "effects", "conditions", "auras", "enemies", "series"]
	var total := 0
	var bad: Array = []
	for d in dirs:
		var path := "res://data/" + String(d)
		var da := DirAccess.open(path)
		if da == null:
			print("[audit] 目录打不开：", path)
			continue
		for f in da.get_files():
			if not String(f).ends_with(".tres"):
				continue
			total += 1
			var full := path + "/" + String(f)
			var r = ResourceLoader.load(full)
			if r == null:
				bad.append(full)
	print("[audit] data/ 下 .tres 共 ", total, " 个；加载失败 ", bad.size(), " 个")
	for b in bad:
		print("[audit]   ✗ 损坏：", b)
	# ③ 关键类存在性 + 分类统计
	for d2 in dirs:
		var da2 := DirAccess.open("res://data/" + String(d2))
		var n := 0
		if da2 != null:
			for f2 in da2.get_files():
				if String(f2).ends_with(".tres"):
					n += 1
		print("[audit] data/", d2, " = ", n)
	quit()
