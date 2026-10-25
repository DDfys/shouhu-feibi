# tools/label_audit.gd —— 一次性审计：编辑器里哪些字段/枚举值**还没有中文名**
# 跑法：godot --headless --path <项目> --script res://tools/label_audit.gd
extends SceneTree

const DIRS := ["data/units", "data/skills", "data/cards", "data/effects", "data/auras", "data/enemies"]
const SKIP := ["script", "resource_path", "resource_name", "resource_local_to_scene"]

func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var missing_field: Dictionary = {}
	var missing_enum: Dictionary = {}
	for d in DIRS:
		_collect_dir(Core, "res://" + d, missing_field, missing_enum)
	print("=== 字段缺中文名（回退成英文属性名）===")
	if missing_field.is_empty():
		print("  （无 ✓）")
	for k in missing_field.keys():
		print("  ", k)
	print("=== 枚举值缺中文名（下拉里会显示英文枚举名或 prop(n)）===")
	if missing_enum.is_empty():
		print("  （无 ✓）")
	for k in missing_enum.keys():
		print("  ", k)
	quit()

func _collect_dir(Core, path: String, mf: Dictionary, me: Dictionary) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for f in d.get_files():
		if not f.ends_with(".tres"):
			continue
		var r = load(path + "/" + f)
		if r == null:
			continue
		_audit(Core, r, mf, me)
	for sub in d.get_directories():
		_collect_dir(Core, path + "/" + sub, mf, me)

func _audit(Core, res, mf: Dictionary, me: Dictionary) -> void:
	var cls := ""
	if res.get_script() != null:
		cls = String(res.get_script().resource_path).get_file()
	for p in res.get_property_list():
		var usage: int = int(p["usage"])
		if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
			continue
		var nm := String(p["name"])
		if nm.begins_with("_") or nm.find("/") >= 0 or nm in SKIP:
			continue
		if nm == "script" or nm.begins_with("resource_"):
			continue
		var t: int = int(p["type"])
		var hint := String(p["hint_string"])
		if t == TYPE_ARRAY or t == TYPE_OBJECT:
			continue
		# 枚举：hint 是逗号分隔的枚举名 ✓（Godot 对 int 枚举属性的惯例）
		# ⚠️ 只认 **PROPERTY_HINT_ENUM** ✓ —— 范围提示（`0.0,11.0`）也带逗号 ✗ 首版把它当成枚举了 ✓
		if t == TYPE_INT and int(p["hint"]) == PROPERTY_HINT_ENUM and hint != "":
			var names := hint.split(",")
			for i in range(names.size()):
				var lab: String = Core.card_enum_label(nm, i)
				var lab2: String = Core.skill_enum_label(nm, i)
				var lab3: String = Core.cond_enum_label(nm, i)
				var lab4: String = Core.enum_label(nm, i)
				if lab == lab2 and lab2 == lab3 and lab3 == lab4 and lab == ("%s(%d)" % [nm, i]):
					me["%s.%s[%d] = %s" % [cls, nm, i, names[i]]] = true
			continue
		# 普通字段：看标签是不是回退成了属性名
		var fl: String = Core.field_label(nm)
		var cl: String = Core.card_label(nm)
		var sl: String = Core.skill_label(nm)
		var ql: String = Core.cond_label(nm)
		if fl == nm and cl == nm and sl == nm and ql == nm:
			mf["%s.%s" % [cls, nm]] = true
