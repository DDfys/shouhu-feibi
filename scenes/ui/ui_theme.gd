# scenes/ui/ui_theme.gd
# 【UI 主题与美术插口 —— 唯一收口】第十五刀 U1
#
# 改颜色 / 改尺寸 / 换图，**只改这个文件** ✓ 其它 UI 脚本一律从这里取，不再各写一份常量。
#
# ---------- 美术插口总表（用户要求：插口留好并注明在哪）----------
#   ① 头像        → `PORTRAIT_TEXTURE`（本文件；留空则用「色块 + 角色名」占位）
#   ② 菜单/按钮图标 → `ICON_*` 常量（本文件；留空则按钮显示文字）
#   ③ 卡片大图     → `CardData.icon`（卡数据里已有，draw_panel / talent_panel 读它）
#   ④ 英雄/塔/兵头像 → `UnitData.icon`（塔兵白板继承 UnitData，同一字段）
#   ⑤ 技能格图标   → `SkillData.icon`
#   ⑥ 被动格图标   → `AuraData.icon`
#   ⑦ 品质色边框   → `rarity_color()`（本文件；R/SR/SSR/UR/SP/EX 一张表）
#   ③④⑤⑥ 是**项目早就有**的字段（数据里换图即可），① ② ⑦ 由本文件提供 ✓
#
# 【基准分辨率】1920×1080（project.godot 的 viewport_width/height）✓
#   所有 UI 一律用**锚点**定位（不写死绝对坐标），换分辨率不会错位 ✓
class_name UITheme
extends RefCounted

# ---------- 配色（照老项目 IronEmpire 的 ui_kit 口径，一眼能认）----------
const BG := Color(0.055, 0.07, 0.09, 0.90)          # 面板底
const BG_SOLID := Color(0.075, 0.09, 0.115, 0.97)   # 不透明面板底
const BORDER := Color(0.30, 0.40, 0.50, 0.85)       # 面板描边
const BORDER_SOFT := Color(0.20, 0.27, 0.34, 0.80)
const EMPTY_BORDER := Color(0.17, 0.19, 0.23, 0.90)   # 空格子描边（天赋页空位 / 未获得 ✓）
const TEXT := Color(0.90, 0.94, 0.98)              # 主文字
const TEXT_DIM := Color(0.62, 0.68, 0.76)          # 次要文字
const ACCENT := Color("4fc3f7")                     # 强调（蓝）
const GOLD := Color("ffd45e")                       # 金币/价值
const GREEN := Color("7ee081")                      # **增量正数**（+20 这种绿字）
const RED := Color("ff5ea8")                        # 危险/负数

# ---------- 尺寸（1920×1080 基准，全部按锚点使用）----------
const TOP_H := 46.0            # 顶栏高度
const PORTRAIT_W := 110.0      # 单位面板头像宽（用户要求：**竖长条** ✓ 参考图1 就是这样）
const PORTRAIT_H := 250.0      # 头像高 → 110×250 竖长条 ✓
const PAD := 8.0               # 面板内边距
# ---------- 三块主面板的位置与尺寸（U4，按用户截图换算到 1920×1080）----------
#   红框 = 单位属性面板（底部中间，往上放大）  → 700 × 300，贴底留 8 ✓
# 【U9 按用户截图校准】属性面板 ≈680×270、指令区 ≈610×270，两者同顶同底、中间留 ~10px 缝 ✓
#   （属性面板居中：960±340 → 620..1300；指令区右对齐：1920-610=1310 → 缝 10px ✓）
const UNIT_PANEL_W := 680.0
const UNIT_PANEL_H := 270.0
#   绿框 = 技能 / 指令区（右下角，常驻）      → 625 × 390 ✓
const COMMAND_W := 610.0
const COMMAND_H := 270.0      # **与属性面板同一条水平线** ✓（用户截图 ✓）
const BOTTOM_GAP := 8.0       # 底部留一丝空位（不紧贴屏幕最下 ✓ 用户要求 ✓）
#   黄框 = 日志（最左、垂直中偏下，放大）    → 328 × 546 ✓
const LOG_W := 328.0
const LOG_H := 546.0
const LOG_TOP := -161.0        # 相对屏幕中线的上边（= 379 - 540）✓
const LOG_BOTTOM := 385.0      # 下边（= 925 - 540）✓
const LOG_LINES := 14          # 日志最多留几行（超了顶掉最老的）

# ---------- 卡牌（U3：抽卡 5 选一 / 天赋网格共用一套尺寸，照老项目 IronEmpire 的 card_ui 口径）----------
const CARD_W := 196.0          # 抽卡候选卡宽（老项目 196 ✓）
const CARD_H := 330.0          # 候选卡高（老项目 330 ✓）
const CARD_FACE_H := 110.0     # 卡面大图高（老项目 110 ✓）
const CELL := 56.0             # 天赋网格单格边长（老项目 56 ✓）
const CELL_BASE := 68.0        # U6：天赋格基准边长（= 旧值 96 × 0.7，用户要求缩小 30% ✓；实际边长由 _fit_grid 均分铺满决定 ✓）
const CELL_GAP := 6.0          # 格间距（老项目 6 ✓）
const GRID_COLUMNS := 10       # 天赋网格列数（老项目 10 列 ✓，行数随卡池自适应 → 无上限 ✓）
const BAN_GLYPH := "⊘"         # 未解锁/不可用格里的红圈禁止符号（参考图3/图4 ✓）

# 卡牌边框样式（品质色）。**抽卡卡与天赋格都用它** → 改品质色只需改 rarity_color() ✓
static func card_border(rarity: int, width: int = 3) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = BG_SOLID
	sb.border_color = rarity_color(rarity)
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 8.0
	sb.content_margin_right = 8.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	return sb

# ---------- 美术插口 ① 头像 ----------
# 例：const PORTRAIT_TEXTURE := "res://assets/portraits/hero.png"
const PORTRAIT_TEXTURE := ""
const PORTRAIT_PLACEHOLDER := Color(0.11, 0.13, 0.16, 0.95)   # 头像占位色（中性深灰，不抢眼 ✓）

# ---------- 美术插口 ③ 面板底图（U4：用户要求「准备好 UI 贴图接口等日后美术」）----------
# 三块主面板各自的底图：留空 → 用上面的纯色底（现在的样子）✓ 给了图 → 面板直接贴它 ✓
#   · UNIT_PANEL_TEXTURE    —— 单位属性面板（红框）底图
#   · COMMAND_PANEL_TEXTURE —— 技能 / 指令区（绿框）底图**与技能格底图**
#   · LOG_PANEL_TEXTURE     —— 日志面板（黄框）底图
const UNIT_PANEL_TEXTURE := ""
const COMMAND_PANEL_TEXTURE := ""
const LOG_PANEL_TEXTURE := ""
const SKILL_CELL_TEXTURE := ""      # 技能格底图（留空 → 用主题默认按钮样式 ✓）

# 统一的「面板底」：有贴图就贴图，没贴图就纯色 + 描边 ✓（三块面板都调它 → 换图只改上面的常量 ✓）
static func apply_panel_bg(p: Control, texture_path: String = "", tint := BG) -> void:
	var tex := load_texture(texture_path)
	if tex != null:
		var tr := TextureRect.new()
		tr.texture = tex
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_SCALE
		tr.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tr.show_behind_parent = true
		p.add_child(tr)
		return
	# ⚠️ 只在 `PanelContainer` 上设样式是**不够**的 ✗ —— 我们后来把面板换成**固定尺寸的 `Panel`**（见下），
	#   因为 `PanelContainer` 会被内容**撑大** ✗（选中单位 → 内容出现 → 面板变宽 → 压到旁边的指令区 ✓ 用户报的就是这个 ✓）
	if p is PanelContainer or p is Panel:
		var sb := StyleBoxFlat.new()
		sb.bg_color = tint
		sb.border_color = BORDER_SOFT
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(4)
		p.add_theme_stylebox_override("panel", sb)

# ---------- 美术插口 ② 菜单/按钮图标（留空 → 按钮显示文字）----------
const ICON_QUIT := ""          # 顶栏「退出游戏」
const ICON_PREP := ""          # 顶栏「准备（立即开波）」
const ICON_BUILD := ""         # 指令区「建造」页签
const ICON_SKILL := ""         # 指令区「技能」页签

# ---------- 美术插口 ⑦ 品质色（图2 的卡框颜色）----------
static func rarity_color(r: int) -> Color:
	match r:
		CardData.Rarity.R:
			return Color(0.55, 0.75, 0.95)      # 蓝
		CardData.Rarity.SR:
			return Color(0.78, 0.55, 0.95)      # 紫
		CardData.Rarity.SSR:
			return Color(0.98, 0.83, 0.35)      # 金
		CardData.Rarity.UR:
			return Color(1.0, 0.55, 0.35)       # 橙红
		CardData.Rarity.SP:
			return Color(1.0, 0.35, 0.65)       # 玫红
		CardData.Rarity.EX:
			return Color(0.45, 1.0, 0.85)       # 青
	return TEXT

static func rarity_name(r: int) -> String:
	return CardData.Rarity.keys()[clampi(r, 0, CardData.Rarity.size() - 1)]

# ---------- 小工具（面板底 / 描边 / 分隔线）----------
static func panel_bg(color := BG) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.border_color = BORDER_SOFT
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	p.add_theme_stylebox_override("panel", sb)
	return p

# 技能格底图（`SKILL_CELL_TEXTURE`）：给了图就用 StyleBoxTexture，没给返回 null（调用方用默认样式 ✓）
static func skill_cell_style() -> StyleBoxTexture:
	var tex := load_texture(SKILL_CELL_TEXTURE)
	if tex == null:
		return null
	var sb := StyleBoxTexture.new()
	sb.texture = tex
	sb.expand_margins_to_fit()
	return sb

static func load_texture(path: String) -> Texture2D:
	if path == "" or not ResourceLoader.exists(path):
		return null
	return load(path) as Texture2D
