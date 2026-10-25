extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var card = load("res://data/cards/test_yandi.tres")
	print("[probe] card=", card, " id=", card.id, " rarity=", card.rarity, " effects=", card.effects.size())
	for p in card.get_property_list():
		if String(p["name"]) == "effects":
			print("[probe] effects 属性: type=", p["type"], " hint=", p["hint"], " hint_string=", p["hint_string"])
	var e = card.effects
	print("[probe] 数组: typed_builtin=", e.get_typed_builtin(), " typed_class=", e.get_typed_class_name(), " typed_script=", e.get_typed_script())
	for i in range(e.size()):
		print("[probe]   [", i, "] ", e[i], " script=", (e[i].get_script() if e[i] != null else null))
	print("--- add_new ---")
	var r1 = Core.add_new(card, "effects", "res://scripts/cards/stat_modifier_effect.gd")
	print("[probe] add_new → ", r1, " 现在=", card.effects.size())
	print("--- add_existing ---")
	var r2 = Core.add_existing(card, "effects", "res://data/effects/buff_str_3.tres")
	print("[probe] add_existing → ", r2, " 现在=", card.effects.size())
	quit()
