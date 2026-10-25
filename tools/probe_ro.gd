extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var card = load("res://data/cards/test_yandi.tres")
	# ① 复现用户那个报错的现场：空数组是否只读
	var acts = card.get("actions")
	print("[probe] actions: size=", acts.size(), " is_read_only=", acts.is_read_only())
	var effs = card.get("effects")
	print("[probe] effects: size=", effs.size(), " is_read_only=", effs.is_read_only())
	# ② 修复后：往空 actions 里新建（用户失败的那一步）
	var made = Core.add_new(card, "actions", "res://scripts/effects/projectile_effect.gd")
	print("[probe] add_new(actions) → ", ("OK ✓" if made != null else "NULL ✗"), " 现在=", Core.array_of(card, "actions").size())
	# ③ 击杀 1 怪 → +10 金币 的预设能否被选到
	var conds = Core.scan_choices("res://data/conditions")
	print("[probe] data/conditions 候选：", conds)
	for c in conds:
		print("[probe]   ", Core.choice_label(String(c)), " 适合 conditional_effects=", Core.choice_fits(String(c), "ConditionalEffect"))
	# ④ 把那条条件装进卡里，验证结构
	var cond = load("res://data/conditions/kill_1_gold_10.tres")
	print("[probe] 条件: mode=", cond.mode, " trigger=", cond.trigger, " param=", cond.trigger_param, " actions=", cond.actions.size())
	if cond.actions.size() > 0:
		print("[probe]   动作: ", cond.actions[0].get_script().resource_path.get_file(), " gold=", cond.actions[0].get("gold_amount"))
	quit()
