# tools/import_talent.gd
# 【一次性开发探针】把 tools/talent_export.csv 按「天赋包模板 v3」导入成 data/cards/*.tres ✓
#   逻辑与 addons/unit_editor/unit_editor_panel.gd 的 _do_import_table() **完全同款** ✓：
#   同名 .tres 跳过不覆盖 ✗（保护手工调过的卡 ✓）
#   ⚠️ 用**场景模式**跑 ✓（--script 模式没有 autoload ✗ GrantCardEffect 等引用 GameManager 会挂 ✗）
extends Node

const Core = preload("res://addons/unit_editor/unit_editor_core.gd")   # save_unit / CARDS_DIR 用 ✓
const TI = preload("res://tools/talent_importer.gd")                   # 【解耦 · 2026-10-25】解析器已拆出 ✓
const CSV_PATH := "res://tools/talent_export.csv"

func _ready() -> void:
	var txt := FileAccess.get_file_as_string(CSV_PATH)
	if txt == "":
		print("[导入] 读不到 ", CSV_PATH)
		get_tree().quit()
		return
	var r: Dictionary = TI.parse_talent_table(txt)
	var saved := 0
	var skipped := 0
	var failed := 0
	var failed_ids: Array[String] = []
	for c in r["cards"]:
		var p := Core.CARDS_DIR + "/" + String(c.id) + ".tres"
		if FileAccess.file_exists(p):
			skipped += 1
			continue
		if Core.save_unit(c, p):
			saved += 1
		else:
			failed += 1
			failed_ids.append(String(c.id))
	print("====== 导入结果 ======")
	print("  卡片总数=", r["cards"].size())
	print("  新建=", saved, "  跳过同名=", skipped, "  写盘失败=", failed)
	print("  错误=", r["errors"].size(), "  待补=", r["unparsed"].size(), "  说明=", r["notes"].size())
	if not failed_ids.is_empty():
		print("  写盘失败的 id: ", ", ".join(failed_ids.slice(0, 10)))
	for e in r["errors"].slice(0, 10):
		print("  ✗ ", String(e))
	print("  待补明细（全部）:")
	for u in r["unparsed"]:
		print("    ⚠ ", String(u))
	get_tree().quit()