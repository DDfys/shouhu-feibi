extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var txt := FileAccess.get_file_as_string("res://templates/cards_template.csv")
	print("[probe] 模板文件长度=", txt.length())
	var r: Dictionary = Core.parse_talent_table(txt)
	print("[probe] 卡片=", r["cards"].size(), " 错误=", r["errors"].size(), " 待补=", r["unparsed"].size())
	for e in r["errors"]:
		print("[probe]   ✗ 错误：", e)
	for u in r["unparsed"]:
		print("[probe]   ⚠ 待补：", u)
	for c in r["cards"]:
		var desc: Array = []
		for ef in c.effects:
			if ef is StatModifierEffect:
				var se: StatModifierEffect = ef
				desc.append("%s(%s/%s/%s)" % [se.description, str(se.stat_type), ("%%" if se.value_type == 1 else "定值"), ("白字" if se.apply_to_base else "绿字")])
			else:
				desc.append(str(ef))
		print("[probe] ", c.id, " 名称=", c.card_name, " 稀有度=", c.rarity, " 占格=", c.is_occupying, " 效果=", desc)
	# 专项：重名自动加序号 / ×倍率 / 静态+百分比（应待补）/ 不占格
	var t2 := "id,名称,稀有度,效果描述,占格,效果\nhuoshen,重名测试,R,描述1,,攻击力+100\nhuoshen,重名测试2,R,描述2,,攻击力+100\n"
	var r2: Dictionary = Core.parse_talent_table(t2)
	var ids: Array = []
	for c in r2["cards"]:
		ids.append(c.id)
	print("[probe] 重名测试 ids=", ids, "（期望 huoshen / huoshen1 ✓）")
	for tok in ["攻击力×1.2", "静态攻击力+100", "静态全属性+50%", "此天赋不占格", "全属性+50%", "血上限+30", "物穿+10%", "经验获取+60%", "基础全属性成长+5"]:
		var pr: Dictionary = Core.parse_effect_token(tok)
		print("[probe]   ", tok, " → ", ("OK " + String(pr.get("kind", "")) if pr["ok"] else "待补：" + String(pr["reason"])))
	quit()
