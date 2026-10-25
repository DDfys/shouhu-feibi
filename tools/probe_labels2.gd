extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var classes = ["res://scripts/units/unit_data.gd", "res://scripts/skills/skill_data.gd", "res://scripts/cards/card_data.gd",
		"res://scripts/effects/conditional_effect.gd", "res://scripts/effects/aura_data.gd", "res://scripts/combat/damage_modifier.gd",
		"res://scripts/cards/stat_modifier_effect.gd", "res://scripts/cards/card_effect.gd", "res://scripts/effects/damage_effect.gd",
		"res://scripts/enemies/enemy_data.gd", "res://scripts/cards/series_data.gd", "res://scripts/effects/growth_effect.gd",
		"res://scripts/effects/sustained_aoe_effect.gd", "res://scripts/effects/projectile_effect.gd", "res://scripts/effects/transform_effect.gd"]
	for p in classes:
		if not ResourceLoader.exists(p): continue
		var sc = load(p)
		if sc == null or not (sc is GDScript): continue
		var inst = (sc as GDScript).new()
		if inst == null: continue
		for pr in inst.get_property_list():
			if int(pr["type"]) != TYPE_INT or int(pr["hint"]) != PROPERTY_HINT_ENUM: continue
			var nm := String(pr["name"])
			var names := String(pr["hint_string"]).split(",")
			var bad: Array = []
			for i in range(names.size()):
				var lbl: String = Core.enum_label(nm, i)
				var lbl2: String = Core.card_enum_label(nm, i)
				var lbl3: String = Core.skill_enum_label(nm, i)
				var lbl4: String = Core.cond_enum_label(nm, i)
				# ⚠️ 首版判据写错了 ✗：兜底返回的是 `nm(0)` 而不是 `nm` ✓ → 漏报了一大批 ✓（用户截图里 Multiply:0 就是证据 ✓）
				var fb := "%s(%d)" % [nm, i]
				if lbl == fb and lbl2 == fb and lbl3 == fb and lbl4 == fb:
					bad.append(str(i) + "=" + String(names[i]))
			if not bad.is_empty():
				print("[probe] ", p.get_file(), " · ", nm, " 未翻译：", ", ".join(bad))
	quit()
