# scenes/ui/ui_layout.gd
# 【UI 布局服务（方案 C：最小编辑模式）】—— 唯一收口：面板注册 / 存档 / 应用 / 重置
#
# 设计要点：
#   · **不是 Autoload** ✗（项目硬约束只要 3 个）→ 做成 Main 的第一个子节点 ✓ 用**组** `ui_layout` 找它 ✓
#   · 面板可以**晚注册**（各面板 _ready 里注册 ✓），没找到服务就跳过 ✓（自检单独实例化面板时不会报错 ✓）
#   · 默认 rect **懒捕获**：进编辑模式那一刻才记默认 ✓（那时布局已经算完 ✓ 尺寸不会还是 0 ✓）
#   · 存 `user://ui_layout.cfg`（ConfigFile ✓）—— 这是**玩家存档**，与「静态数据必须 .tres」不冲突 ✓
#   · 兜底：启动时按住 **Shift** 忽略存档（万一拖坏到进不去 UI ✓）
extends Node

const OVERLAY := preload("res://scenes/ui/ui_edit_overlay.gd")
# 存档路径：优先 user://（玩家真实存档 ✓）；写不进去（开发机受限 / 只读导出）就退到 res:// ✓
const PATH := "user://ui_layout.cfg"
const FALLBACK_PATH := "res://ui_layout.cfg"
var active_path := PATH
const GROUP := "ui_layout"
const MIN_SIZE := Vector2(120.0, 80.0)   # 缩放下限（防拖成 0 ✓）
const SNAP := 8.0                        # 吸附网格（Alt 自由微调 ✓）

var editing := false
var overlay = null

var _panels: Dictionary = {}    # id -> {control, extras, offsets, default, label}
var _saved: Dictionary = {}     # id -> Rect2（磁盘里读出来的）
var _ignore_save := false

func _ready() -> void:
	add_to_group(GROUP)
	_ignore_save = Input.is_key_pressed(KEY_SHIFT)   # 启动瞬间按住 Shift → 忽略存档 ✓
	if _ignore_save:
		print("[UILayout] 检测到 Shift：忽略已保存的布局 ✓")
	else:
		_load_from_disk()
	overlay = OVERLAY.new()
	overlay.name = "UIEditOverlay"
	add_child(overlay)
	overlay.setup(self)
	EventBus.ui_edit_mode_requested.connect(_on_edit_requested)
	# 启动后 1 秒内按 Shift 也算（窗口刚开时可能还没收到按键 ✓）
	_watch_shift_early()

func _watch_shift_early() -> void:
	for i in range(60):
		if Input.is_key_pressed(KEY_SHIFT):
			if not _ignore_save:
				_ignore_save = true
				_saved.clear()
				print("[UILayout] 启动 1 秒内检测到 Shift：忽略存档 ✓")
			return
		await get_tree().process_frame

# ---------- 注册 ----------

# 面板注册。extras = 跟随主件一起移动的附加件（例如抽卡面板的按钮组 ✓ 相对偏移保持不变 ✓）
func register(id: String, control: Control, label: String, extras: Array = [], resizable: bool = true) -> void:
	if control == null or id == "" or _panels.has(id):
		return
	_panels[id] = {
		"control": control,
		"extras": extras,
		"offsets": [],
		"default": Rect2(),      # 懒捕获 ✓
		"label": label,
		"resizable": resizable,   # 天赋窗口 = false ✓（用户：保持原本的可拖动即可 ✓）
	}
	# ⚠️ 这两行必须留在 register 里 ✗ —— 曾经被误挪到 `is_resizable` 的 return 之后 → **死代码** ✓
	#   后果：玩家的存档重启后**永远不会被应用** ✗（自检 UI13 的「新实例读回」正是钉这个的 ✓）
	# ⚠️ 另一个坑：`resizable = false` 的面板（天赋窗口 ✓）**不参与存档/应用** ✗ ——
	#   否则它会一直停在存档里的旧矩形上 ✓（`reset()` 又跳过它 → 怎么都回不到新默认值 ✗ 真机表现为「改了 .tscn 却不生效」）
	if resizable and _saved.has(id):
		apply_rect(id, _saved[id])

func is_resizable(id: String) -> bool:
	return _panels.has(id) and bool(_panels[id].get("resizable", true))

func has(id: String) -> bool:
	return _panels.has(id)

func ids() -> Array:
	return _panels.keys()

func label_of(id: String) -> String:
	return "" if not _panels.has(id) else String(_panels[id]["label"])

func rect_of(id: String) -> Rect2:
	if not _panels.has(id):
		return Rect2()
	var c: Control = _panels[id]["control"]
	return Rect2(c.global_position, c.size)

# ---------- 应用 / 编辑 ----------

func apply_rect(id: String, r: Rect2) -> void:
	if not _panels.has(id):
		return
	var e: Dictionary = _panels[id]
	var c: Control = e["control"]
	if not is_instance_valid(c):
		return
	var old := Rect2(c.global_position, c.size)
	c.global_position = r.position
	c.size = Vector2(maxf(r.size.x, MIN_SIZE.x), maxf(r.size.y, MIN_SIZE.y))
	# extras 跟着走同样的位移 ✓（相对关系不变 ✓）
	var d := r.position - old.position
	var extras: Array = e["extras"]
	for i in range(extras.size()):
		var x = extras[i]
		if is_instance_valid(x):
			(x as Control).global_position += d

# 编辑层拖动 / 缩放时调用：delta 是位移；snap=false 时自由微调 ✓
func nudge(id: String, delta: Vector2, snap: bool = false) -> void:   # 默认**自由微调**（用户拍板取消 8px 吸附 ✓）
	var r := rect_of(id)
	var p := r.position + delta
	if snap:
		p = Vector2(roundf(p.x / SNAP) * SNAP, roundf(p.y / SNAP) * SNAP)
	apply_rect(id, Rect2(p, r.size))

func resize_to(id: String, size: Vector2, snap: bool = false) -> void:
	var r := rect_of(id)
	var s := size
	if snap:
		s = Vector2(roundf(s.x / SNAP) * SNAP, roundf(s.y / SNAP) * SNAP)
	s = Vector2(maxf(s.x, MIN_SIZE.x), maxf(s.y, MIN_SIZE.y))
	apply_rect(id, Rect2(r.position, s))

# ---------- 默认值 / 重置 ----------

# 懒捕获默认 rect（进编辑模式时调 ✓ 此时布局已算完 ✓）
func capture_defaults() -> void:
	for id in _panels.keys():
		var e: Dictionary = _panels[id]
		var c: Control = e["control"]
		if not is_instance_valid(c):
			continue
		if e["default"] == Rect2():        # 只在没记过时记 ✓
			e["default"] = Rect2(c.global_position, c.size)
			var offs: Array = []
			for x in e["extras"]:
				offs.append((x as Control).global_position - c.global_position if is_instance_valid(x) else Vector2.ZERO)
			e["offsets"] = offs

func reset() -> void:
	for id in _panels.keys():
		var e: Dictionary = _panels[id]
		if e["default"] == Rect2():
			continue
		if not bool(e.get("resizable", true)):
			continue     # 天赋窗口：不参与重置 ✓（保持原本的可拖动 ✓）
		var c: Control = e["control"]
		if not is_instance_valid(c):
			continue
		apply_rect(id, e["default"])
		var extras: Array = e["extras"]
		var offs: Array = e["offsets"]
		for i in range(extras.size()):
			if is_instance_valid(extras[i]) and i < offs.size():
				(extras[i] as Control).global_position = c.global_position + offs[i]
	print("[UILayout] 已重置为默认布局 ✓")

# ---------- 存档 ----------

func save() -> void:
	save_to(active_path)

# 指定路径保存（自检用 ✓ 也行拿来导出布局给朋友 ✓）
func save_to(path: String) -> int:
	var cf := ConfigFile.new()
	for id in _panels.keys():
		if not bool(_panels[id].get("resizable", true)):
			continue     # 不可缩放的面板不写存档 ✓（它由自己的拖动逻辑管 ✓）
		cf.set_value("layout", id, rect_of(id))
	var err := cf.save(path)
	print("[UILayout] 保存布局 ", path, " err=", err, " 面板数=", _panels.size())
	if err == OK:
		active_path = path
	elif path == PATH:
		# user:// 写不进去（受限环境）→ 退到项目内 ✓ 至少本机开发时不丢 ✓
		var err2 := cf.save(FALLBACK_PATH)
		print("[UILayout] user:// 写不了（err=", err, "）→ 退到 ", FALLBACK_PATH, " err=", err2)
		if err2 == OK:
			active_path = FALLBACK_PATH
	return err

func _load_from_disk() -> void:
	if load_from(PATH) == 0:
		return
	load_from(FALLBACK_PATH)

# 指定路径读取；返回读到的面板数（自检用 ✓）
func load_from(path: String) -> int:
	var cf := ConfigFile.new()
	if cf.load(path) != OK:
		return 0
	active_path = path
	for id in cf.get_section_keys("layout"):
		var v = cf.get_value("layout", id)
		if v is Rect2:
			_saved[String(id)] = v
	print("[UILayout] 读到已保存布局：", path, " → ", _saved.keys())
	return _saved.size()

func loaded_count() -> int:
	return _saved.size()

# 清掉存档（自检 / 截图要拍「默认布局」时用 ✓）：删两个路径的文件 + 清内存 + 回到默认 ✓
func clear_save() -> void:
	_saved.clear()
	for p in [PATH, FALLBACK_PATH]:
		var abs := ProjectSettings.globalize_path(p)
		if FileAccess.file_exists(abs):
			DirAccess.remove_absolute(abs)
	active_path = PATH
	reset()

# ---------- 编辑模式 ----------

func _on_edit_requested(open: bool) -> void:
	set_editing(open)

func set_editing(on: bool) -> void:
	if editing == on:
		return
	editing = on
	if editing:
		capture_defaults()
		# ⚠️ 输入派发是「后入树的节点先拿到」✗ → 把自己移到最后一个子节点 ✓ 编辑时才吃得到 _unhandled_input ✓
		var p := get_parent()
		if p != null:
			p.move_child(self, p.get_child_count() - 1)
	overlay.set_editing(editing)
	print("[UILayout] 编辑模式 ", ("开" if editing else "关"), " 面板数=", _panels.size())
