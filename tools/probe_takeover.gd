extends SceneTree
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var sk = Core.make_skill("probe_skill")
	print("[probe] 新建技能 resource_path = [", sk.resource_path, "]（空 ✓ 预期）")
	sk.take_over_path("res://data/skills/probe_skill.tres")
	print("[probe] take_over_path 之后 = [", sk.resource_path, "]（应该是该路径 ✓ 才会写成 ExtResource ✓）")
	quit()
