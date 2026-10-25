extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var card = load("res://data/cards/test_yandi.tres")
	# 把 actions 变成**真只读**（复现用户在编辑器里遇到的现场 ✓）
	var acts = card.get("actions")
	acts.make_read_only()
	print("[probe] actions is_read_only = ", acts.is_read_only(), " (期望 true)")
	var r1 = Core.add_new(card, "actions", "res://scripts/effects/gold_effect.gd")
	print("[probe] add_new(只读数组) → ", ("OK ✓" if r1 != null else "FAIL ✗"), " 现在=", Core.array_of(card, "actions").size(), " 新数组只读=", Core.array_of(card, "actions").is_read_only())
	var r2 = Core.add_existing(card, "actions", "res://data/effects/gold_10.tres")
	print("[probe] add_existing(只读数组) → ", ("OK ✓" if r2 else "FAIL ✗"), " 现在=", Core.array_of(card, "actions").size())
	var r3 = Core.remove_index(card, "actions", 0)
	print("[probe] remove_index(只读数组) → ", ("OK ✓" if r3 else "FAIL ✗"), " 现在=", Core.array_of(card, "actions").size())
	# 空的 effects 也试一遍（用户另一个高频场景）
	var empty = load("res://data/cards/test_yaolao.tres")
	var e = empty.get("conditional_effects")
	e.make_read_only()
	var r4 = Core.add_new(empty, "conditional_effects", "res://scripts/effects/conditional_effect.gd")
	print("[probe] 空数组新建条件效果 → ", ("OK ✓" if r4 != null else "FAIL ✗"), " 现在=", Core.array_of(empty, "conditional_effects").size())
	quit()
