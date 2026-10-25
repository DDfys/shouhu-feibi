extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	for f in ["slow_20pct", "crit_25pct", "lifesteal_20pct", "dodge_15pct"]:
		var p := "res://data/effects/%s.tres" % f
		var r = load(p)
		if r == null:
			print("[probe] ", f, " 加载失败 ✗")
			continue
		print("[probe] ", f, " → ", Core.summarize_res(r), " ｜ 适合 effects=", Core.choice_fits(p, "CardEffect"))
	quit()
