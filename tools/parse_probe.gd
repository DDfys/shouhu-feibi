extends SceneTree
const Core = preload("res://addons/unit_editor/unit_editor_core.gd")
func _init() -> void:
	for c in ["祭拜先祖：全队获得天赋上限+1", "全队获得天赋上限+1", "每波金币结算+500", "每波金币+500", "金币结算+500"]:
		var e := Core.parse_effect_token(c)
		print("--- ", c, "  | strip→", Core.strip_label_prefix(c), " | ok=", e["ok"], " kind=", e.get("kind", "-"), " reason=", e.get("reason", "-"))
	quit()