extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	# 面板会显示这些类的字段（含数组元素类 ✓）；逐个查「标签 == 英文原名」= 漏翻 ✓
	var classes = [
		"res://scripts/units/unit_data.gd", "res://scripts/skills/skill_data.gd", "res://scripts/cards/card_data.gd",
		"res://scripts/cards/card_effect.gd", "res://scripts/cards/stat_modifier_effect.gd",
		"res://scripts/effects/growth_effect.gd", "res://scripts/effects/action_effect.gd",
		"res://scripts/effects/damage_effect.gd", "res://scripts/effects/gold_effect.gd",
		"res://scripts/effects/projectile_effect.gd", "res://scripts/effects/summon_effect.gd",
		"res://scripts/effects/sustained_aoe_effect.gd", "res://scripts/effects/sustained_aura_effect.gd",
		"res://scripts/effects/sustained_direction_effect.gd", "res://scripts/effects/transform_effect.gd",
		"res://scripts/effects/conditional_effect.gd", "res://scripts/effects/aura_data.gd",
		"res://scripts/combat/damage_modifier.gd", "res://scripts/cards/series_data.gd",
	]
	var missing: Array = []
	var seen: Dictionary = {}
	for p in classes:
		if not ResourceLoader.exists(p):
			continue
		var sc = load(p)
		if sc == null or not (sc is GDScript):
			continue
		var inst = (sc as GDScript).new()
		if inst == null:
			continue
		for pr in inst.get_property_list():
			var usage: int = int(pr["usage"])
			if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
				continue
			var nm := String(pr["name"])
			if nm.begins_with("_") or nm.find("/") >= 0 or nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			if seen.has(nm):
				continue
			seen[nm] = true
			if Core.field_label(nm) == nm:
				missing.append(nm)
	missing.sort()
	print("[probe] 漏翻字段共 ", missing.size(), " 个：")
	print("[probe] ", ", ".join(missing))
	quit()
