extends Node

# 【批 34-H】真实表终验（场景模式 ✓ 有 autoload ✓ 才能编译 GrantCardEffect / AddToPoolEffect ✓）
func _ready() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var path := "res://tools/talent_export.csv"
	if not FileAccess.file_exists(path):
		print("[probe] 找不到表：", path)
		get_tree().quit()
		return
	var txt := FileAccess.get_file_as_string(path)
	var r: Dictionary = Core.parse_talent_table(txt)
	var n_eff := 0
	var n_cnd := 0
	var n_act := 0
	var n_grant := 0
	var n_pool := 0
	var n_rule_pool := 0
	var n_rule_direct := 0
	var n_rule_undecided := 0
	for c in r["cards"]:
		n_eff += c.effects.size()
		n_cnd += c.conditional_effects.size()
		for a in c.actions:
			n_act += 1
			if a is GrantCardEffect:
				n_grant += 1
			elif a is AddToPoolEffect:
				n_pool += 1
		if c.unlock_rule == null:
			n_rule_undecided += 1
		elif c.unlock_rule.goes_to_pool():
			n_rule_pool += 1
		elif c.unlock_rule.grants_directly():
			n_rule_direct += 1
		else:
			n_rule_undecided += 1
	print("[probe] ══════ 真实表终验 ══════")
	print("[probe] 卡片=", r["cards"].size(), " 错误=", r["errors"].size(), " 待补=", r["unparsed"].size())
	print("[probe] 属性效果=", n_eff, " 条件效果=", n_cnd, " 动作=", n_act, "（获得卡=", n_grant, " 加池=", n_pool, "）")
	print("[probe] 解锁规则：进池=", n_rule_pool, " 直接给=", n_rule_direct, " 未定/无=", n_rule_undecided)
	print("[probe] 错误明细：")
	for e in r["errors"]:
		print("[probe]   ✗ ", String(e).substr(0, 120))
	get_tree().quit()
