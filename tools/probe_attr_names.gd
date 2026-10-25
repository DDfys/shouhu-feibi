extends SceneTree
func _initialize() -> void:
	var S = preload("res://scripts/stats/stat_block.gd")
	# 模板里承诺可用的 21 个中文属性名（+ 常见别名）
	var names := ["生命上限", "生命恢复", "攻击", "防御", "移速", "攻速", "射程", "技能伤害", "冷却缩减",
		"力量", "敏捷", "智力", "全属性", "暴击率", "暴击伤害", "吸血", "闪避", "经验获取", "物理穿透", "法术穿透",
		"攻击力", "护甲", "移动速度", "攻击速度", "攻击距离"]
	var bad: Array = []
	for n in names:
		var found := -1
		for st in S.StatType.values():
			if S.stat_display_name(st) == n:
				found = st
				break
		if found < 0:
			bad.append(n)
	print("[audit] 属性名核对：共 ", names.size(), " 个，找不到对应 StatType 的 = ", bad.size())
	if not bad.is_empty():
		print("[audit]   ✗ 未映射：", bad)
	else:
		print("[audit]   ✓ 全部可映射（含别名 攻击力/护甲/移动速度/攻击速度/攻击距离 需要导入器做别名表）")
	quit()
