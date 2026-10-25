# addons/unit_editor/unit_editor_panel.gd
# 单位 / 技能 编辑器面板（第十六刀批 8）—— **只负责摆控件与显示** ✓ 逻辑全调 core ✓
#
# 【批 8 新增：技能库页】顶部「**单位库 / 技能库**」模式切换 ✓（对着老项目的「单位库 / 技能库」页签 ✓）
#   · 单位库：单位白板（data/units ✓）+ 大类页签 ✓
#   · 技能库：技能白板（data/skills ✓）—— 表单复用**同一套自动生成** ✓ 只是标签走 `skill_label` ✓
#     技能的 `effects` / `actions` 两个数组**复用同一个通用数组编辑器** ✓（可新建 ActionEffect 子资源 ✓ 可展开改它自己的字段 ✓）
@tool
extends Control

const Core := preload("res://addons/unit_editor/unit_editor_core.gd")
const MAX_DEPTH := 3

var _mode: TabBar = null
var _tabs: TabBar = null
var _list: ItemList = null
var _form: VBoxContainer = null
var _status: RichTextLabel = null
var _entries: Array = []
var _current: UnitData = null
var _skill: SkillData = null
var _card: CardData = null
var _current_path: String = ""
var _editors: Dictionary = {}
var _confirm: ConfirmationDialog = null

func _is_skill_mode() -> bool:
	return _mode != null and _mode.current_tab == 1

func _is_card_mode() -> bool:
	return _mode != null and _mode.current_tab == 2

# 非单位模式（技能 / 天赋）都不显示大类页签 ✓
func _is_library_mode() -> bool:
	return _is_skill_mode() or _is_card_mode()

func _ready() -> void:
	custom_minimum_size = Vector2(720, 480)
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(root)
	_mode = TabBar.new()
	for t in ["单位库", "技能库", "天赋库"]:
		_mode.add_tab(t)
	_mode.tab_changed.connect(func(_i):
		_tabs.visible = not _is_library_mode()
		_skill = null
		_card = null
		_current = null
		_current_path = ""
		_refresh_list())
	root.add_child(_mode)
	_tabs = TabBar.new()
	for t in ["全部", "建筑·兵种", "敌人", "英雄", "基地"]:
		_tabs.add_tab(t)
	_tabs.tab_changed.connect(func(_i): _refresh_list())
	root.add_child(_tabs)
	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(split)
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 260
	split.add_child(left)
	# 【批 30-B】**搜索框** ✓ —— 卡/单位多了以后必须能过滤 ✓（War3 也有 ✓；之前只能滚 ✗）
	var search := LineEdit.new()
	search.placeholder_text = "搜索名字 / ID…"
	search.clear_button_enabled = true
	search.text_changed.connect(func(txt: String):
		_search = txt.strip_edges().to_lower()
		_refresh_list())
	left.add_child(search)
	_list = ItemList.new()
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.item_selected.connect(_on_pick)
	left.add_child(_list)
	for k in [Core.Kind.SOLDIER, Core.Kind.TOWER, Core.Kind.ENEMY, Core.Kind.HERO, Core.Kind.BASE]:
		var b := Button.new()
		b.text = "新建" + Core.kind_label(k)
		b.pressed.connect(_new_unit.bind(k))
		left.add_child(b)
	var nb := Button.new()
	nb.text = "新建技能"
	nb.pressed.connect(_new_skill)
	left.add_child(nb)
	var cb2 := Button.new()
	cb2.text = "新建天赋卡"
	cb2.pressed.connect(_new_card)
	left.add_child(cb2)
	var right := VBoxContainer.new()
	split.add_child(right)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	right.add_child(scroll)
	_form = VBoxContainer.new()
	scroll.add_child(_form)
	var btns := HBoxContainer.new()
	for spec in [["保存", _on_save], ["重新加载", _on_reload], ["复制为新资源", _on_duplicate], ["删除", _on_delete], ["挂进基地的可建造列表", _on_attach], ["全部展开", _expand_all.bind(true)], ["全部收起", _expand_all.bind(false)]]:
		var bb := Button.new()
		bb.text = String(spec[0])
		bb.pressed.connect(spec[1])
		btns.add_child(bb)
	# 【批 30-A】**面板自检**按钮 ✓ —— 我在开发环境跑不起来面板 ✗（`@tool` + 编辑器类 ✓）
	#   → 给你一个一键自检 ✓：覆盖审计 + 当前对象全部字段值 + 常见非法值 ✓ 都打到 Output ✓
	#   你复制那段给我，我就能远程定位 ✓（不用每次截图 ✗）
	# 【批 34-D】导入天赋表 ✓（表格 → .tres ✓ 待补清单打到 Output ✓）
	var imp_btn := Button.new()
	imp_btn.text = "导入天赋表…"
	imp_btn.pressed.connect(_on_import_table)
	btns.add_child(imp_btn)
	var audit_btn := Button.new()
	audit_btn.text = "面板自检（看 Output）"
	audit_btn.pressed.connect(_run_audit)
	btns.add_child(audit_btn)
	right.add_child(btns)
	_status = RichTextLabel.new()
	_status.custom_minimum_size.y = 120
	right.add_child(_status)
	_confirm = ConfirmationDialog.new()
	_confirm.title = "确认删除"
	add_child(_confirm)
	_setup_autosave()
	_refresh_list()

func _kind_filter() -> Array:
	match _tabs.current_tab:
		1: return [Core.Kind.SOLDIER, Core.Kind.TOWER]
		2: return [Core.Kind.ENEMY]
		3: return [Core.Kind.HERO]
		4: return [Core.Kind.BASE]
	return []

# 【批 30-B】搜索匹配 ✓（空搜索 = 全通过 ✓；名字或 ID 包含即可 ✓ 不区分大小写 ✓）
func _match_search(e: Dictionary) -> bool:
	if _search == "":
		return true
	return String(e.get("name", "")).to_lower().find(_search) >= 0 or String(e.get("id", "")).to_lower().find(_search) >= 0

func _refresh_list() -> void:
	_list.clear()
	_entries = []
	if _is_card_mode():
		for e in Core.list_cards():
			if not _match_search(e):
				continue
			_entries.append(e)
			_list.add_item("%s（%s）" % [String(e["name"]), String(e["id"])])
			_list.set_item_metadata(_list.item_count - 1, e["path"])
		_status.text = "天赋库：%d 张卡 ✓（表单与单位/技能同一套自动生成 ✓）" % _entries.size()
		return
	if _is_skill_mode():
		for e in Core.list_resources(Core.SKILLS_DIR, "SkillData"):
			if not _match_search(e):
				continue
			_entries.append(e)
			_list.add_item("%s（槽 %s）" % [String(e["name"]), String(e["id"])])
			_list.set_item_metadata(_list.item_count - 1, e["path"])
		_status.text = "技能库：%d 张技能白板 ✓（表单与单位库同一套自动生成 ✓）" % _entries.size()
		return
	var f := _kind_filter()
	for e in Core.list_units():
		if not f.is_empty() and not f.has(int(e["kind"])):
			continue
		if not _match_search(e):
			continue
		_entries.append(e)
		_list.add_item("%s (%s)" % [String(e["name"]), String(e["id"])])
		_list.set_item_metadata(_list.item_count - 1, e["path"])
	_status.text = "单位库：本类 %d 张（共 %d）✓" % [_entries.size(), Core.list_units().size()]

func _on_pick(idx: int) -> void:
	var p: String = String(_list.get_item_metadata(idx))
	var r = load(p)
	if r == null:
		_status.text = "加载失败：" + p
		return
	_current_path = p
	if _is_card_mode() and r is CardData:
		_card = r as CardData
		_build_card_form(_card)
		return
	if _is_skill_mode() and r is SkillData:
		_skill = r as SkillData
		_build_skill_form(_skill)
		return
	if r is UnitData:
		_current = r as UnitData
		_build_form(_current)

# 【批 24】新建的资源**立刻**写入磁盘 ✓（重名自动加序号 ✓）
#   ⚠️ 旧实现只在内存建对象 ✗ → 不编辑就切走 = 白建 ✗
func _make_new_file(dir: String, base: String, res: Resource) -> void:
	_current_path = Core.unique_new_path(dir, base)
	if Core.save_unit(res, _current_path):
		_refresh_list()
		_select_in_list(_current_path)   # 【批 30-C】新建后**自动选中并滚到可见** ✓（以前要自己找 ✗）
		trace_ok("已创建 → " + _current_path)
	else:
		_status.text = "创建失败 ✗（只读环境？）"

# 【批 30-C】在左列表里选中指定路径并滚动到可见 ✓
func _select_in_list(path: String) -> void:
	for i in range(_entries.size()):
		if String(_entries[i].get("path", "")) == path:
			_list.select(i)
			_list.ensure_current_is_visible()
			_on_pick(i)
			return

func trace_ok(msg: String) -> void:
	print("[单位编辑器] ", msg)
	if _status != null:
		_status.text = msg

func _new_unit(kind: int) -> void:
	if _is_skill_mode():
		_mode.current_tab = 0
	_current = Core.make(kind, "new_unit", "新单位")
	# 【批 24】唯一路径 + **立即落盘** ✓（旧实现路径写死会覆盖 ✗ 且不保存就丢 ✗）
	_make_new_file(Core.UNITS_DIR, "new_unit", _current)
	_build_form(_current)

func _new_skill() -> void:
	if not _is_skill_mode():
		_mode.current_tab = 1
	_skill = Core.make_skill("new_skill")
	_make_new_file(Core.SKILLS_DIR, "new_skill", _skill)
	_build_skill_form(_skill)
	_status.text = "已创建空白技能 → %s（改完自动保存 ✓）" % _current_path

func _on_reload() -> void:
	if _current_path == "":
		return
	var r = load(_current_path)
	if r is SkillData and _is_skill_mode():
		_skill = r as SkillData
		_build_skill_form(_skill)
		_status.text = "已重新加载 ✓"
	elif r is UnitData:
		_current = r as UnitData
		_build_form(_current)
		_status.text = "已重新加载 ✓"

func _on_duplicate() -> void:
	if _current_path == "":
		return
	var stem := _current_path.get_file().get_basename()
	# 【批 27-C】复制必须**防重名** ✗ —— 旧写法 `xxx_copy.tres` 写死 ✓ → 复制第二次会**覆盖**第一次 ✗
	var new_path := Core.unique_new_path(_current_path.get_base_dir(), stem + "_copy")
	if _is_skill_mode():
		var cp := Core.clone_resource(_current_path, new_path) as SkillData
		if cp == null:
			_status.text = "复制失败"
			return
		_skill = cp
		_current_path = new_path
		_build_skill_form(_skill)
		_status.text = "已复制为 %s ✓（原名保持到保存为止 ✓）" % new_path
		return
	var copy := Core.clone_unit(_current_path, String(_current.id) + "_copy", String(_current.unit_name) + "·副本")
	if copy == null:
		_status.text = "复制失败"
		return
	_current = copy
	# 【批 27-C】同上：复制出的单位也要**唯一路径** ✗（否则连复制两次会互相覆盖 ✗）
	_current_path = Core.unique_new_path(Core.UNITS_DIR, String(copy.id))
	_build_form(_current)
	_status.text = "已复制 ✓ 保存路径：" + _current_path

func _on_delete() -> void:
	if _current_path == "" or not FileAccess.file_exists(_current_path):
		_status.text = "还没保存过 ✓"
		return
	if not _is_library_mode() and Core.is_referenced(_current_path):
		_status.text = "⚠️ 删不了：被别的白板的 builds 引用着 ✓"
		return
	_confirm.dialog_text = "确定删除？\n%s\n（不可撤销 ✓）" % _current_path
	if not _confirm.confirmed.is_connected(_do_delete):
		_confirm.confirmed.connect(_do_delete)
	_confirm.popup_centered()

func _do_delete() -> void:
	var dir := Core.UNITS_DIR
	if _is_card_mode():
		dir = Core.CARDS_DIR
	elif _is_skill_mode():
		dir = Core.SKILLS_DIR
	if Core.delete_resource(_current_path, dir):
		_status.text = "已删除 " + _current_path
		_skill = null
		_card = null
		_current = null
		_current_path = ""
		for c in _form.get_children():
			c.queue_free()
		_refresh_list()
	else:
		_status.text = "删除失败（可能被引用 / 或不在允许的目录里 ✓）"

# ---------- 表单（单位 / 技能共用同一套自动生成 ✓）----------
func _build_form(d: UnitData) -> void:
	_clear_form()
	_head("%s · %s" % [String(d.id), String(d.unit_name)])
	_fill_fields(d, _form, 0, true)
	_show_issues()

func _build_skill_form(s: SkillData) -> void:
	_clear_form()
	_head("技能 · %s" % String(s.skill_name))
	# 【批 28-A】**静态引用**信息 ✓：谁在用这个技能（扫 .tres 里的 ext_resource 路径 ✓ 不是运行时状态 ✗）
	#   用途：改参数前就知道会影响哪些单位 ✓（War3 的 used-by 同款 ✓）
	var ref_lab := Label.new()
	var refs: Array = Core.find_referencers(_current_path)
	if refs.is_empty():
		ref_lab.text = "（暂时没有单位/卡引用它 ✓ 是独立文件 ✓）"
	else:
		var ref_names: Array = []
		for rf in refs:
			ref_names.append(String(rf).get_file().get_basename())
		ref_lab.text = "被引用（%d 处 ✓ 改参数会影响它们 ✓）：%s" % [refs.size(), "、".join(ref_names)]
	ref_lab.add_theme_color_override("font_color", Color(0.75, 0.85, 0.75))
	_form.add_child(ref_lab)
	_fill_fields(s, _form, 0, true)
	_status.text = "技能「%s」✓ 冷却 %.1f 秒 ✓ 槽 %d ✓" % [String(s.skill_name), float(s.cooldown), int(s.slot_index)]

func _new_card() -> void:
	if not _is_card_mode():
		_mode.current_tab = 2
	_card = Core.make_card("new_card")
	_make_new_file(Core.CARDS_DIR, "new_card", _card)
	_build_card_form(_card)
	_status.text = "已创建空白天赋卡 → %s（改完自动保存 ✓）" % _current_path

func _build_card_form(c: CardData) -> void:
	_clear_form()
	_head("天赋卡 · %s" % String(c.card_name))
	_fill_fields(c, _form, 0, true)
	_status.text = "天赋卡「%s」✓ 稀有度 %s ✓ 效果 %d 条 ✓" % [String(c.card_name), Core.rarity_name_of(c), c.effects.size()]

func _clear_form() -> void:
	for c in _form.get_children():
		c.queue_free()
	_editors.clear()
	_expanders.clear()   # 【批 30-C】可展开项随表单一起重建 ✓

# 【批 30-C】全部展开 / 全部收起 ✓ —— 效果多的卡不再需要一个个点 ✗
func _expand_all(to_open: bool) -> void:
	for e in _expanders:
		var sub: VBoxContainer = e["sub"]
		var tg: Button = e["btn"]
		if to_open:
			if sub.get_child_count() == 0:
				_fill_fields(e["item"], sub, int(e["depth"]) + 1, false)
			sub.visible = true
			tg.text = "收起"
		else:
			sub.visible = false
			tg.text = "展开"
	_status.text = ("已全部展开 ✓（%d 组）" if to_open else "已全部收起 ✓（%d 组）") % _expanders.size()

func _head(txt: String) -> void:
	var head := Label.new()
	head.text = txt
	_form.add_child(head)
	var pathlab := Label.new()
	pathlab.text = "路径：" + _current_path
	pathlab.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	_form.add_child(pathlab)

func _label_for(nm: String) -> String:
	if nm in ["mode", "trigger", "trigger_param", "max_stacks", "clear_on_max", "reset_event", "rearm_on_reset"]:
		return Core.cond_label(nm)          # 条件效果的字段（批 12）三种库通用
	if _is_card_mode():
		return Core.card_label(nm)
	return Core.skill_label(nm) if _is_skill_mode() else Core.field_label(nm)

# 枚举显示名：依次试四套中文表 ✓ 都没有就用**英文枚举名** ✓（比 `prop(3)` 强得多 ✓ 也不假装中文化 ✗）
func _enum_for(nm: String, v: int, fallback: String = "") -> String:
	# 属性类枚举：**永远**走属性中文名 ✓（`Str:9` ✗ 用户截图抓到过 ✓；四套表里有点会返回别的兜底 ✗）
	if nm in ["stat_type", "primary_attr", "growth_stat_type"]:
		return Core.enum_label(nm, v)
	var tries: Array = [Core.cond_enum_label(nm, v), Core.card_enum_label(nm, v), Core.skill_enum_label(nm, v), Core.enum_label(nm, v)]
	var fb1 := "%s(%d)" % [nm, v]
	var fb2 := "%s:%d" % [nm, v]
	for t in tries:
		var s := String(t)
		# 一切「原名(:|()数字」形式都当兜底 ✓（两套兜底格式都要挡 ✓）
		if s != fb1 and s != fb2 and s != nm and not s.begins_with(nm + ":") and not s.begins_with(nm + "("):
			return s
	if fallback != "":
		return fallback
	return String(tries[tries.size() - 1])

func _fill_fields(res: Resource, into: VBoxContainer, depth: int, track: bool) -> void:
	# ---------- 【批 23】War3 式分组 ✓ ----------
	# 只在**顶层**（depth 0 ✓ 即单位/技能/卡本体）插分组标题 ✓；展开的效果/条件等子表单保持平铺 ✓
	# ⚠️ 只做**静态字段**分组 ✓ 不显示任何运行时信息 ✗（用户原话：编辑器不是查看器 ✓）
	var props: Array = []
	var idx := 0
	for p in res.get_property_list():
		props.append({"p": p, "i": idx})
		idx += 1
	var mode := "unit"
	if _is_card_mode():
		mode = "card"
	elif _is_skill_mode():
		mode = "skill"
	if depth == 0 and not Core.groups_for(mode).is_empty():
		# 组内保持类定义的原始顺序 ✓（sort_custom 不稳定 ✗ → 用 group*10000+原下标 排序 ✓）
		props.sort_custom(func(a, b):
			var ga: int = Core.group_of(mode, String(a["p"]["name"])) * 10000 + int(a["i"])
			var gb: int = Core.group_of(mode, String(b["p"]["name"])) * 10000 + int(b["i"])
			return ga < gb)
	var last_group := -2
	for rec in props:
		var p: Dictionary = rec["p"]
		if depth == 0 and not Core.groups_for(mode).is_empty():
			var gcur: int = Core.group_of(mode, String(p["name"]))
			if gcur != last_group:
				last_group = gcur
				var gl := Label.new()
				gl.text = "── " + Core.group_label_of(mode, gcur) + " ──"
				gl.add_theme_color_override("font_color", Color(0.85, 0.72, 0.42))
				into.add_child(gl)
		var usage: int = int(p["usage"])
		if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
			continue
		var nm := String(p["name"])
		# ⚠️ 含 `/` 的是 Godot 内部字段（如 `metadata/_custom_type_script`）✗ 不要显示 ✓
		if nm.begins_with("_") or nm.find("/") >= 0 or nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
			continue
		var t: int = int(p["type"])
		if t == TYPE_ARRAY:
			_add_array_editor(res, nm, into, depth)
			continue
		if t == TYPE_OBJECT:
			_add_resource_picker(res, nm, into, String(p["hint_string"]))
			continue
		var row := HBoxContainer.new()
		var lab := Label.new()
		lab.text = _label_for(nm)
		lab.custom_minimum_size.x = 170
		row.add_child(lab)
		var ctl := _make_editor(res, nm, t)
		if ctl != null:
			row.add_child(ctl)
			if track:
				_editors[nm] = ctl
		into.add_child(row)

# 【批 17 修的**真 bug**】所有控件**直接写回资源** ✓
#   首版把值留在界面上、只靠 `_collect()` 统一收集 ✗ → 而 `_collect` 只认顶层 `_editors`（track=true ✗）→
#   **效果展开后的参数（属性 / 数值 / 目标 …）永远写不回资源** ✗ → 用户看到的就是「编辑器是个空壳」✓ 根因
#   ⚠️ 以后新增控件也必须 `connect` 到 `res.set` ✓ —— 不要再加「只读界面、等统一收集」的控件 ✗
func _make_editor(res: Resource, nm: String, t: int) -> Control:
	match t:
		TYPE_BOOL:
			var cb := CheckBox.new()
			cb.button_pressed = bool(res.get(nm))
			cb.toggled.connect(func(v: bool): _apply(res, nm, v))
			return cb
		TYPE_COLOR:
			var cp := ColorPickerButton.new()
			cp.color = Color(String(res.get(nm)))
			cp.custom_minimum_size.x = 60
			cp.color_changed.connect(func(c: Color): _apply(res, nm, c.to_html(false)))
			return cp
		TYPE_INT, TYPE_FLOAT:
			var hint := _hint_of(res, nm)
			var hkind := _hint_kind_of(res, nm)
			# ★ 只有 **PROPERTY_HINT_ENUM** 才做下拉 ✓（范围提示 `0.0,11.0` 不是枚举 ✗）
			if t == TYPE_INT and hkind == PROPERTY_HINT_ENUM and hint != "":
				var ob := OptionButton.new()
				var names := hint.split(",")
				for i in range(names.size()):
					ob.add_item(_enum_for(nm, i, String(names[i])), i)
				ob.selected = int(res.get(nm))
				ob.item_selected.connect(func(i: int): _apply(res, nm, i))
				return ob
			var sp := SpinBox.new()
			sp.min_value = -999999.0
			sp.max_value = 999999.0
			sp.step = 1.0 if t == TYPE_INT else 0.1
			sp.value = float(res.get(nm))
			sp.value_changed.connect(func(v: float): _apply(res, nm, int(round(v)) if t == TYPE_INT else v))
			return sp
		TYPE_STRING:
			var le := LineEdit.new()
			le.text = String(res.get(nm))
			le.custom_minimum_size.x = 240
			le.text_changed.connect(func(txt: String): _apply(res, nm, txt))
			return le
		_:
			var l3 := Label.new()
			l3.text = str(res.get(nm))
			l3.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
			return l3

func _hint_of(res: Resource, nm: String) -> String:
	for p in res.get_property_list():
		if String(p["name"]) == nm:
			return String(p["hint_string"])
	return ""

# 提示种类（PROPERTY_HINT_ENUM=2 / PROPERTY_HINT_RANGE=1 …）—— 区分「枚举下拉」与「数值范围」 ✓
func _hint_kind_of(res: Resource, nm: String) -> int:
	for p in res.get_property_list():
		if String(p["name"]) == nm:
			return int(p["hint"])
	return PROPERTY_HINT_NONE

func _add_resource_picker(res: Resource, nm: String, into: VBoxContainer, hint: String) -> void:
	var row := HBoxContainer.new()
	var lab := Label.new()
	lab.text = _label_for(nm)
	lab.custom_minimum_size.x = 170
	row.add_child(lab)
	var pick := EditorResourcePicker.new()
	var bt := hint.get_slice(":", 0).strip_edges()
	pick.base_type = bt if bt != "" else "Resource"
	pick.edited_resource = res.get(nm)
	pick.resource_changed.connect(func(r): _apply(res, nm, r))
	pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(pick)
	var clr := Button.new()
	clr.text = "清空"
	clr.pressed.connect(func(): res.set(nm, null))
	row.add_child(clr)
	into.add_child(row)

func _add_array_editor(res: Resource, field: String, into: VBoxContainer, depth: int) -> void:
	var box := VBoxContainer.new()
	var arr := Core.array_of(res, field)
	var title := Label.new()
	title.text = "%s（%d 项）" % [_label_for(field), arr.size()]
	box.add_child(title)
	# 【批 16】逐行打印：若某一行**没渲染出来** ✓ 日志会停在它前一行 ✓ 一眼看出是哪一项 ✗
	print("[单位编辑器] %s：%d 项" % [field, arr.size()])
	for i in range(arr.size()):
		var item = arr[i]
		print("[单位编辑器]   行", i, " ← ", (item.get_script().resource_path.get_file() if (item != null and item is Resource and item.get_script() != null) else str(item)))
		var row := HBoxContainer.new()
		var lab := Label.new()
		lab.text = Core.summarize_res(item)
		lab.custom_minimum_size.x = 300
		# ⚠️ 展开区要在**行之前**就建好 ✓（lambda 捕获它 ✓；否则捕获到的是后面另一个空 VBox ✗）
		var sub := VBoxContainer.new()
		sub.visible = false
		row.add_child(lab)
		if item is Resource and depth < MAX_DEPTH:
			var tg := Button.new()
			tg.text = "展开"
			tg.pressed.connect(func():
				sub.visible = not sub.visible
				tg.text = "收起" if sub.visible else "展开"
				if sub.get_child_count() == 0:
					_fill_fields(item, sub, depth + 1, false))
			row.add_child(tg)
			# 【批 30-C】登记起来 ✓ 供「全部展开 / 全部收起」用 ✓
			_expanders.append({"btn": tg, "sub": sub, "item": item, "depth": depth})
		for spec in [["上移", -1], ["下移", 1]]:
			var mb := Button.new()
			mb.text = String(spec[0])
			mb.pressed.connect(func(): Core.move_index(res, field, i, int(spec[1])); _queue_save(); _rebuild())
			row.add_child(mb)
		# 【批 26-F】技能行给一个「去技能库编辑」的快捷入口 ✓
		#   注意：单位里的技能是**共享引用** ✓ → 去技能库改完 ✓ 这个单位自动跟着变 ✓（不是改副本 ✓）
		if item is SkillData:
			var jb := Button.new()
			jb.text = "去技能库编辑"
			jb.pressed.connect(func():
				_mode.current_tab = 1
				_refresh_list()
				trace_ok("已切到技能库 ✓ 在左侧点选「%s」即可编辑（改的是共享的那份 ✓）" % String((item as SkillData).skill_name)))
			row.add_child(jb)
		var db := Button.new()
		db.text = "删除"
		db.pressed.connect(func(): Core.remove_index(res, field, i); _queue_save(); _rebuild())
		row.add_child(db)
		box.add_child(row)
		if item is Resource and depth < MAX_DEPTH:
			box.add_child(sub)
	var add_row := HBoxContainer.new()
	var base_name: String = String(Core.ARRAY_BASE.get(field, ""))
	if base_name != "":
		var subs2 := Core.subclasses_of(base_name)
		# ⚠️ 有的元素类**没有子类** ✗（`ConditionalEffect` ✓）→ 列表会是空的 → 用户点「+ 新建」没反应 ✗
		#   → 兜底加一条「新建本类」✓（把基类自己列出来 ✓）
		if subs2.is_empty():
			var own := Core.class_script_path(base_name)
			if own != "":
				subs2 = [{"name": base_name, "path": own}]
		# ⚠️ **缩进 bug（用户报「其他新建全都无反应」✗ 的真因）**：这一整块原来缩在 `if subs2.is_empty():` 里面 ✗
		#   → 只有「没有子类」的字段（条件效果/光环/…）才建得出下拉 ✓；**有子类的（effects/actions）连下拉都没有** ✗
		#   → 现在放在 `if base_name != "":` 里面 ✓ 两半（有子类 / 没子类）都建 ✓
		var nb := OptionButton.new()
		nb.add_item("新建…", -1)
		for si in range(subs2.size()):
			# 用**脚本文件名**去查中文类名 ✓（注册表那条腿给的是 PascalCase `StatModifierEffect` ✗ 查不到 ✓）
			var stem_cn := String(subs2[si]["path"]).get_file().get_basename()
			nb.add_item("新建 " + Core.class_label(stem_cn), si)
		add_row.add_child(nb)
		var nbtn := Button.new()
		nbtn.text = "新建"
		nbtn.pressed.connect(func():
			# ⚠️ **`selected` 是下标 ✗ 不是 id** —— 占位项「新建…」(id=-1) 排第 0 位 ✓
			#   → 用 selected 会**整体错位一格** ✗（用户实测：选「加金币」得到「投射物」✗；选第二个类什么都没发生 ✗）
			var si2: int = nb.get_selected_id()
			if si2 >= 0 and si2 < subs2.size():
				var pth := String(subs2[si2]["path"])
				_trace("新建「%s」到 %s …" % [String(subs2[si2]["name"]), field])
				var made = Core.add_new(res, field, pth)
				_trace("新建结果：%s（%s）" % [("成功 ✓" if made != null else "失败 ✗"), pth])
				_queue_save()
				_rebuild())
		add_row.add_child(nbtn)
	# 【批 25-C】单位页的「技能」列表：额外给一个**新建独立技能文件**的入口 ✓
	#   （通用「新建…」建的是**内联副本**✗ → 只存在这张单位文件里 ✗ 技能库看不到 ✗）
	if field == "skills" and res is UnitData:
		var sk_btn := Button.new()
		sk_btn.text = "+ 新建空白技能（独立文件 ✓）"
		sk_btn.pressed.connect(func():
			var skp := Core.create_linked_skill(res as UnitData)
			if skp == "":
				_status.text = "新建技能失败 ✗"
			else:
				_queue_save()
				_rebuild()
				trace_ok("已创建技能 → %s（到「技能库」页选它就能编辑 ✓）" % skp))
		add_row.add_child(sk_btn)
	var dir := String(Core.ARRAY_DIR.get(field, ""))
	var choices: Array = [] if dir == "" else Core.scan_choices(dir)
	# 按字段的元素类型过滤 ✓（effects 看不到 ActionEffect 预设 ✓ 反之亦然 ✓）
	if base_name != "" and not choices.is_empty():
		var kept: Array = []
		for c in choices:
			if Core.choice_fits(String(c), base_name):
				kept.append(c)
		choices = kept
	if not choices.is_empty():
		var ob := OptionButton.new()
		ob.add_item("从库添加…", -1)
		for ci in range(choices.size()):
			ob.add_item(Core.choice_label(String(choices[ci])), ci)      # ★ 显示名字 ✓ 没名字用 id ✓
		add_row.add_child(ob)
		var abtn := Button.new()
		abtn.text = "添加"
		abtn.pressed.connect(func():
			# ⚠️ 同上：从库下拉也必须用 id ✓（用户实测：选「攻击+10」加进去是「护甲+5」✗）
			var ci2: int = ob.get_selected_id()
			if ci2 >= 0 and ci2 < choices.size():
				var pth2 := String(choices[ci2])
				_trace("从库添加 %s → %s …" % [pth2.get_file(), field])
				var ok2: bool = Core.add_existing(res, field, pth2)
				_trace("从库添加：%s（%s）" % [("成功 ✓" if ok2 else "失败 ✗"), pth2.get_file()])
				# ⚠️ 【批 23 补】**从库添加也必须排队自动保存** ✗ —— 批 17 加 auto-save 时漏了这一条 ✓
				#   实测：从库加成功 ✓ 但状态栏没有「已保存 → …」✗ 就是这里没落盘 ✓
				# ⚠️ 顺序很重要：`_rebuild()` 会重置界面 ✓ 它之后再排队保存 ✓
				#   否则「已修改 → 0.8 秒后自动保存…」会被 rebuild 覆盖掉 ✗（用户实测：只看得到旧的「已保存」✗）
				_rebuild()
				if ok2:
					_queue_save())
		add_row.add_child(abtn)
	if add_row.get_child_count() == 0:
		var tip := Label.new()
		tip.text = "（这个字段暂时没有可新建的子类 ✓）"
		tip.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
		add_row.add_child(tip)
	box.add_child(add_row)
	into.add_child(box)


# 【批 16】**步骤日志**：面板上任何一步失败，编辑器 Output 里都能看到 `[单位编辑器]` 那一行 ✓
#   （用户报「加效果失败」但看不到失败点 ✗ → 加这个就能定位 ✓）
# 【批 18】**自动保存**（用户报「重启 Godot 后修改变回去」✗ 的根治 ✓）
#   编辑器里改的东西只在内存里 ✓ 不点保存 + 重启 = 白改 ✗ → 任何修改都 0.8 秒后自动落盘 ✓
#   同时保留手动的「保存」按钮 ✓（想立刻写就点它 ✓）
var _save_timer: Timer = null
var _search := ""      # 【批 30-B】左侧列表搜索词 ✓（小写 ✓ 匹配 名字/ID ✓）
var _expanders: Array = []   # 【批 30-C】可展开项 [{"btn","sub","item","depth"}] ✓

func _queue_save() -> void:
	if _save_timer != null:
		_save_timer.start()
		# 即时反馈 ✓（0.8 秒后会自动落盘 ✓ 用户看得见 ✓）
		if _status != null:
			_status.text = "已修改 → 0.8 秒后自动保存…"

func _setup_autosave() -> void:
	_save_timer = Timer.new()
	_save_timer.one_shot = true
	_save_timer.wait_time = 0.8
	_save_timer.timeout.connect(func():
		if _current_path == "" and (_card == null or _skill == null):
			return
		_on_save())
	add_child(_save_timer)

# 改值 + 排队自动保存（所有控件都走这里 ✓ 保证「改了就落盘」✓）
func _apply(res: Resource, nm: String, v) -> void:
	res.set(nm, v)
	_queue_save()

# 【批 30-A】一键自检 ✓：三路覆盖 + 当前对象全字段 + 非法值 ✓
func _run_audit() -> void:
	var a: Dictionary = Core.audit_all()
	print("[单位编辑器自检] ===== 一、覆盖审计 =====")
	print("  字段漏翻 = ", a["field_missing"].size(), " → ", str(a["field_missing"]))
	print("  枚举漏翻 = ", a["enum_missing"].size(), " → ", str(a["enum_missing"]))
	print("  未归组   = ", a["group_missing"].size(), " → ", str(a["group_missing"]))
	var cur: Resource = null
	if _is_card_mode():
		cur = _card
	elif _is_skill_mode():
		cur = _skill
	else:
		cur = _current
	print("[单位编辑器自检] ===== 二、当前对象 = ", _current_path, " =====")
	var lines: Array = Core.audit_resource(cur)
	for line in lines:
		print("  ", line)
	_status.text = "自检完成 ✓ 详情已打到 Output（字段漏翻 %d / 枚举漏翻 %d / 未归组 %d / 当前对象字段 %d 行）" % [a["field_missing"].size(), a["enum_missing"].size(), a["group_missing"].size(), lines.size()]

# 【批 34-D】导入天赋表：选 .csv → 解析 → 生成 .tres（同名跳过 ✓ 不覆盖 ✗）
func _on_import_table() -> void:
	var dlg := EditorFileDialog.new()
	dlg.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	dlg.access = EditorFileDialog.ACCESS_FILESYSTEM
	dlg.add_filter("*.csv", "CSV 天赋表（UTF-8 带 BOM）")
	dlg.file_selected.connect(_do_import_table)
	add_child(dlg)
	dlg.popup_centered_ratio(0.6)

func _do_import_table(path: String) -> void:
	if not path.to_lower().ends_with(".csv"):
		_status.text = "目前只支持 .csv ✓（xlsx 下一步）✗ " + path.get_file()
		return
	var txt := FileAccess.get_file_as_string(path)
	if txt == "":
		_status.text = "读不到文件（或不是 UTF-8）：" + path
		return
	var r: Dictionary = TalentImporter.parse_talent_table(txt)
	var saved := 0
	var skipped := 0
	for c in r["cards"]:
		var p := Core.CARDS_DIR + "/" + String(c.id) + ".tres"
		if FileAccess.file_exists(p):
			skipped += 1
			continue
		if Core.save_unit(c, p):
			saved += 1
	var msg := "导入完成 ✓ 新建 %d / 跳过同名 %d / 待补 %d / 错误 %d" % [saved, skipped, r["unparsed"].size(), r["errors"].size()]
	print("[单位编辑器] " + msg)
	for e in r["errors"]:
		print("[单位编辑器]   ✗ ", String(e))
	for u in r["unparsed"]:
		print("[单位编辑器]   ⚠ 待补：", String(u))
	_refresh_list()
	_status.text = msg + "（明细见 Output ✓）"

func _trace(msg: String) -> void:
	print("[单位编辑器] ", msg)
	if _status != null:
		_status.text = msg

func _rebuild() -> void:
	if _card != null and _is_card_mode():
		_build_card_form(_card)
	elif _skill != null and _is_skill_mode():
		_build_skill_form(_skill)
	elif _current != null:
		_build_form(_current)

func _collect() -> void:
	var target: Resource = _current
	if _card != null and _is_card_mode():
		target = _card
	elif _skill != null and _is_skill_mode():
		target = _skill
	if target == null:
		return
	for nm in _editors.keys():
		var c = _editors[nm]
		if c is CheckBox:
			target.set(nm, (c as CheckBox).button_pressed)
		elif c is ColorPickerButton:
			target.set(nm, (c as ColorPickerButton).color.to_html(false))
		elif c is SpinBox:
			var v: float = (c as SpinBox).value
			target.set(nm, int(v) if target.get(nm) is int else v)
		elif c is LineEdit:
			target.set(nm, (c as LineEdit).text)
		elif c is OptionButton:
			target.set(nm, (c as OptionButton).selected)

func _show_issues() -> void:
	if _current == null:
		return
	var issues := Core.validate(_current, _current_path)
	if issues.is_empty():
		_status.text = "✅ 校验通过 ✓"
	else:
		_status.text = "⚠️ 校验发现 %d 个问题：\n" % issues.size()
		for i in issues:
			_status.text += "  · " + String(i) + "\n"

func _on_save() -> void:
	_collect()
	if _is_card_mode() and _card != null:
		# ⚠️ 卡同理：**改 id 不等于新建文件** ✗ → 否则每改次名就多一个文件 ✓（实测：技能已踩过 ✗）
		var cp2 := _current_path
		if cp2 == "" or not FileAccess.file_exists(cp2):
			cp2 = Core.unique_new_path(Core.CARDS_DIR, String(_card.id))
		if Core.save_unit(_card, cp2):
			_current_path = cp2
			_refresh_list()
			# 带上**文件修改时间** ✓ 你能一眼看出是不是真落盘了（时间没变 = 没写进去 ✗）
			_status.text = "已保存 → %s（文件时间 %s）" % [cp2, Time.get_time_string_from_unix_time(FileAccess.get_modified_time(cp2))]
		else:
			_status.text = "保存失败 ✗（只读环境必然如此 ✓ 请在编辑器里保存 ✓）"
		return
	if _is_skill_mode() and _skill != null:
		# ⚠️ 【批 27-Fix】**重命名 ≠ 新建文件** ✗ —— 旧条件 `path.ends_with("new_skill.tres")` 会在改名后
		#   派生 `名字测试.tres` ✗ → 用户实测：改个名字点保存 → 技能库里**多出一个**同名技能 ✗
		#   → 只有「没路径」或「文件不存在」才按名字派生 ✓（批 24 起新建时文件已存在 ✓ 所以永不派生 ✓）
		var path := _current_path
		if path == "" or not FileAccess.file_exists(path):
			path = Core.unique_new_path(Core.SKILLS_DIR, String(_skill.skill_name))
		if Core.save_unit(_skill, path):
			_current_path = path
			_refresh_list()
			_status.text = "已保存 → " + path
		else:
			_status.text = "保存失败 ✗（只读的运行环境必然如此 ✓ 请在**编辑器**里保存 ✓）"
		return
	if _current == null:
		return
	# ⚠️ 单位同理：**改 id 不等于新建文件** ✗（只有没路径/文件不存在才派生 ✓）
	var path2 := _current_path
	if path2 == "" or not FileAccess.file_exists(path2):
		path2 = Core.unique_new_path(Core.UNITS_DIR, String(_current.id))
	if Core.save_unit(_current, path2):
		_current_path = path2
		_refresh_list()
		_show_issues()
		_status.text = "已保存 → " + path2 + "\n" + _status.text
	else:
		_status.text = "保存失败 ✗（只读的运行环境必然如此 ✓ 请在**编辑器**里保存 ✓）"

func _on_attach() -> void:
	if _is_library_mode() or _current == null or _current_path == "":
		_status.text = "「挂进基地的可建造列表」只对单位库有效 ✓"
		return
	var base_path := Core.UNITS_DIR + "/test_base.tres"
	if Core.attach_to_base(base_path, _current_path):
		_status.text = "已挂进 " + base_path + " 的 builds ✓"
	else:
		_status.text = "没挂（要么已在 builds 里 ✓ 要么保存失败 ✓）"
