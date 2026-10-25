# scenes/ui/card_tip.gd
# 【天赋详情浮窗 —— 抽卡 4 选一 与 天赋页共用】
#
# 【U9·用户拍板】它必须与**抽卡 5 选 1 的卡面一样大、信息一样多** ✓
#   → 尺寸 = `UITheme.CARD_W × CARD_H` ✓ 版式照抄卡面：品质色边框 + 顶部大图 + 卡名 + 品质字母 + 标签行 + 效果文本 ✓
class_name CardTip
extends PanelContainer

const STATE_OWNED := 0        # 已拥有（在天赋格里）
const STATE_REMOVED := 1      # 已收容（移除的卡：效果仍在，不占格）
const STATE_LOCKED := 2       # 未解锁（天赋池里画红 ⊘ ✓ **悬停不弹详情** ✓）
const STATE_AVAILABLE := 3    # 已解锁未拥有（可抽到）

var last_card_id: String = ""   # 自检用：最近一次填的是哪张卡
var _box: VBoxContainer = null
var _face_tex: TextureRect = null
var _face_ph: ColorRect = null
var _title: Label = null
var _meta: Label = null
var _desc: Label = null

func _ready() -> void:
	custom_minimum_size = Vector2(UITheme.CARD_W, UITheme.CARD_H)   # 与 5 选 1 卡面同尺寸 ✓
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE   # 绝不吃鼠标（否则 hover 会抖 ✓）
	add_theme_stylebox_override("panel", UITheme.card_border(0))     # 颜色在 fill() 里按品质设 ✓
	_box = VBoxContainer.new()
	_box.name = "Box"
	_box.add_theme_constant_override("separation", 4)
	_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_box)
	_face_tex = TextureRect.new()
	_face_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_face_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_face_tex.custom_minimum_size = Vector2(0, UITheme.CARD_FACE_H)
	_face_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_face_tex)
	_face_ph = ColorRect.new()
	_face_ph.custom_minimum_size = Vector2(0, UITheme.CARD_FACE_H)
	_face_ph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_face_ph)
	_title = _mk(16)
	_meta = _mk(13)
	_desc = _mk(12)
	_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# ⚠️ 自动换行的 Label 在容器里拿不到确定宽度（会算出很高的最小高度 ✗）→ 给显式宽度 ✓
	_desc.custom_minimum_size = Vector2(UITheme.CARD_W - 20.0, 0.0)
	_desc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_desc.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_box.add_child(_title)
	_box.add_child(_meta)
	_box.add_child(_desc)

func _mk(size: int) -> Label:
	var lb := Label.new()
	lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lb.add_theme_font_size_override("font_size", size)
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lb

# 填入一张卡（state 决定状态文字）—— 唯一的数据入口 ✓
func fill(card: CardData, state: int = STATE_AVAILABLE) -> void:
	if card == null:
		last_card_id = ""
		visible = false
		return
	last_card_id = card.id
	var rarity: int = int(card.rarity)
	add_theme_stylebox_override("panel", UITheme.card_border(rarity))
	_title.text = card.card_name
	_title.add_theme_color_override("font_color", UITheme.rarity_color(rarity))
	_meta.text = UITheme.rarity_name(rarity) + "  ·  " + _tag_text(card, state)
	_meta.add_theme_color_override("font_color", UITheme.TEXT_DIM)
	# 【批 6.31】**先显示表格「效果」列原文** ✓（用户 2026-10-25：效果前面的字是写给玩家看的 ✓）
	#   再显示「效果描述」列 ✓ —— 两段都空才显示占位 ✓
	var _parts: Array = []
	var _eff := String(card.source_effects_text).strip_edges()
	if not _eff.is_empty():
		_parts.append(_eff)
	var _flavor := String(card.effect_text).strip_edges()
	if not _flavor.is_empty():
		_parts.append(_flavor)
	_desc.text = "\n\n".join(_parts) if not _parts.is_empty() else "（无效果说明）"
	_desc.add_theme_color_override("font_color", UITheme.TEXT)
	if card.icon != null:
		_face_tex.texture = card.icon
		_face_tex.visible = true
		_face_ph.visible = false
	else:
		_face_tex.visible = false
		_face_ph.visible = true
		_face_ph.color = UITheme.rarity_color(rarity) * Color(1, 1, 1, 0.25)
	visible = true

# 标签行（与 5 选 1 卡面同款 ✓）再补一个「状态」✓
func _tag_text(card: CardData, state: int) -> String:
	var parts: Array = []
	parts.append(card.series.series_name if card.series != null else "无系列")
	if not card.is_occupying:
		parts.append("不占天赋格")
	match state:
		STATE_OWNED: parts.append("已拥有")
		STATE_REMOVED: parts.append("已收容")
		STATE_LOCKED: parts.append("未解锁")
		_: parts.append("可抽取")
	return " / ".join(parts)

# 摆放：**鼠标（格子）右侧** ✓ 右边放不下翻到左侧 ✓ 并夹在屏幕内 ✓
func show_for(card: CardData, anchor: Control, state: int = STATE_AVAILABLE) -> void:
	fill(card, state)
	if anchor == null or not is_instance_valid(anchor):
		return
	var r := anchor.get_global_rect()
	var vp := get_viewport_rect()
	var w: float = maxf(size.x, custom_minimum_size.x)
	var h: float = maxf(size.y, custom_minimum_size.y)
	var x: float = r.position.x + r.size.x + 12.0
	if x + w > vp.size.x - 8.0:
		x = maxf(8.0, r.position.x - w - 12.0)
	var y: float = clampf(r.position.y, 8.0, maxf(8.0, vp.size.y - h - 8.0))
	global_position = Vector2(x, y)

func hide_tip() -> void:
	visible = false

func shown_card_id() -> String:
	return last_card_id if visible else ""

# 明确访问器（自检 / 调试用）—— 别去数子节点顺序 ✓
func title_text() -> String:
	return "" if _title == null else _title.text

func meta_text() -> String:
	return "" if _meta == null else _meta.text

func desc_text() -> String:
	return "" if _desc == null else _desc.text
