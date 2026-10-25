extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var txt := FileAccess.get_file_as_string("res://templates/cards_template.csv")
	var r: Dictionary = Core.parse_talent_table(txt)
	print("[probe] 卡片=", r["cards"].size(), " 错误=", r["errors"].size(), " 待补=", r["unparsed"].size())
	for u in r["unparsed"]:
		print("[probe]   ⚠ 待补：", u)
	for c in r["cards"]:
		print("[probe] ", c.id, " 效果=", c.effects.size(), " 条件效果=", c.conditional_effects.size())
		for ce in c.conditional_effects:
			print("[probe]    条件：trigger=", ce.trigger, " param=", ce.trigger_param, " mode=", ce.mode, " effects=", ce.effects.size(), " actions=", ce.actions.size())
	# 专项：六种触发写法
	for tok in ["每击杀1只，金币+10", "击杀3只，攻击力+50", "本波开始时，攻击力+5%", "波次结算后，全属性+10%", "残血30%以下，攻击力+100%", "等级5时，全属性+20%", "每回合开始时，攻速+10%", "随便写点什么，攻击力+1"]:
		var pr: Dictionary = Core.parse_conditional_token(tok)
		print("[probe] ", tok, " → ", ("OK trigger=%d param=%.2f mode=%d body=%s" % [pr["trigger"], pr["param"], pr["mode"], pr["body"]] if pr["ok"] else "待补：" + String(pr["reason"])))
	quit()
