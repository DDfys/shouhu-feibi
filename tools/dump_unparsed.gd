extends Node
func _ready() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var txt := FileAccess.get_file_as_string("res://tools/talent_export.csv")
	var r: Dictionary = Core.parse_talent_table(txt)
	var n_eff := 0
	var n_cnd := 0
	var n_act := 0
	for c in r["cards"]:
		n_eff += c.effects.size()
		n_cnd += c.conditional_effects.size()
		n_act += c.actions.size()
	print("[probe] 卡片=", r["cards"].size(), " 错误=", r["errors"].size(), " 待补=", r["unparsed"].size(), " 说明=", r["notes"].size())
	print("[probe] 属性效果=", n_eff, " 条件效果=", n_cnd, " 动作=", n_act)
	# 抽查：退休管家・陈伯 的「掌库筹粮：结算金币+400，天赋上限+1」
	for c in r["cards"]:
		if String(c.card_name).find("退休管家") >= 0:
			print("[probe] 抽查 ", c.card_name, "：效果=", c.effects.size(), " 条件=", c.conditional_effects.size())
			for ce in c.conditional_effects:
				print("[probe]   条件 trigger=", ce.trigger, " mode=", ce.mode, " effects=", ce.effects.size(), " actions=", ce.actions.size())
				for a in ce.actions:
					if a is GoldEffect:
						print("[probe]     金币动作：", a.gold_amount)
	var f := FileAccess.open("res://tools/unparsed_list.txt", FileAccess.WRITE)
	for u in r["unparsed"]:
		f.store_line(String(u))
	f.store_line("===== 说明（不算待补）=====")
	for n in r["notes"]:
		f.store_line(String(n))
	f.close()
	get_tree().quit()
