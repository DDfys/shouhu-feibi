extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var txt := FileAccess.get_file_as_string("res://tools/talent_export.csv")
	var r: Dictionary = Core.parse_talent_table(txt)
	var n_effects := 0
	var n_actions := 0
	var n_grant_props: Array = []
	for c in r["cards"]:
		n_effects += c.effects.size() + c.conditional_effects.size()
		for a in c.actions:
			n_actions += 1
			if a is GrantCardEffect:
				n_grant_props.append("%s:count=%d src=%d tag=%s name=%s rarity=%d" % [c.card_name, a.count, a.source, a.tag_filter, a.name_filter, a.rarity_mode])
	print("[probe] 卡片=", r["cards"].size(), " 错误=", r["errors"].size(), " 待补=", r["unparsed"].size())
	print("[probe] 属性/触发效果=", n_effects, " 动作(actions)=", n_actions, " 其中获得卡=", n_grant_props.size())
	print("[probe] === 识别到的「获得卡」=== ")
	for p in n_grant_props:
		print("[probe]   ✓ ", p)
	quit()
