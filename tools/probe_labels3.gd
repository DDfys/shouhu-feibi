extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	for nm in ["growth_stat_type", "growth_value", "growth_retroactive", "stat_type", "value", "value_type"]:
		print("[probe] field_label(", nm, ") = [", Core.field_label(nm), "]")
	print("[probe] --- stat_type=9 的四套枚举 ---")
	print("[probe] enum_label      = [", Core.enum_label("stat_type", 9), "]")
	print("[probe] card_enum_label = [", Core.card_enum_label("stat_type", 9), "]")
	print("[probe] skill_enum_label= [", Core.skill_enum_label("stat_type", 9), "]")
	print("[probe] cond_enum_label = [", Core.cond_enum_label("stat_type", 9), "]")
	print("[probe] growth_stat_type=9: enum_label=[", Core.enum_label("growth_stat_type", 9), "]")
	quit()
