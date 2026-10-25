# addons/unit_editor/unit_editor_core.gd
# 【单位编辑器 · 纯逻辑层】（第十六刀批 7）
#
# ⚠️ **本文件不许引用任何编辑器 API** ✗（不 import EditorPlugin / EditorInterface / UndoRedo ✓）。
#   两个理由 ✓：
#     ① 面板可以在编辑器里跑 ✓，而**无头自检跑不了编辑器** ✗ —— 逻辑放这里，自检就能直接加载断言 ✓；
#     ② 与项目那条纪律同源：「**UI 不含核心逻辑**」✓（面板只负责摆控件与显示 ✓）。
#
# 【边界】只读写 `data/units/**` ✓；不改任何 `scripts/` ✗；不碰 `data/skills|auras|enemies` ✗。
extends RefCounted

const UNITS_DIR := "res://data/units"
# 子类扫描的目录（效果 / 卡效果 / 技能 ✓）
const SCAN_DIRS := ["res://scripts/effects", "res://scripts/cards", "res://scripts/skills", "res://scripts/stats"]
const SKILLS_DIR := "res://data/skills"
const AURAS_DIR := "res://data/auras"

enum Kind { SOLDIER, TOWER, ENEMY, HERO, BASE }

const KIND_LABEL := {
	Kind.SOLDIER: "兵",
	Kind.TOWER: "塔",
	Kind.ENEMY: "怪",
	Kind.HERO: "英雄",
	Kind.BASE: "基地",
}

static func kind_label(kind: int) -> String:
	return String(KIND_LABEL.get(kind, "?"))

# 每种模板用哪个白板类 ✓（子类优先 ✓：有独有字段的才建子类 —— 与项目里那套判据一致 ✓）
static func make(kind: int, id: String, display_name: String) -> UnitData:
	var d: UnitData = null
	match kind:
		Kind.SOLDIER:
			d = load("res://scripts/units/soldier_data.gd").new()
		Kind.TOWER:
			d = load("res://scripts/units/tower_data.gd").new()
		Kind.ENEMY:
			d = load("res://scripts/enemies/enemy_data.gd").new()
		Kind.HERO:
			d = load("res://scripts/heroes/hero_data.gd").new()
		_:
			d = UnitData.new()
	if d == null:
		return null
	d.id = id
	d.unit_name = display_name
	match kind:
		Kind.SOLDIER:
			d.unit_type = UnitData.UnitType.SOLDIER
			d.max_hp = 200.0
			d.attack = 15.0
			d.attack_range = 60.0
		Kind.TOWER:
			d.unit_type = UnitData.UnitType.TOWER
			d.max_hp = 400.0
			d.attack = 25.0
			d.attack_range = 280.0
			d.production_mode = UnitData.ProductionMode.PLACE
		Kind.ENEMY:
			d.unit_type = UnitData.UnitType.SOLDIER
			d.faction = UnitData.Faction.ENEMY
			d.max_hp = 120.0
			d.attack = 12.0
		Kind.HERO:
			d.unit_type = UnitData.UnitType.HERO
		Kind.BASE:
			d.unit_type = UnitData.UnitType.BASE
			d.max_hp = 3200.0
	return d

# 反查：这个白板属于哪一类 ✓（给列表分组用 ✓）
static func classify(d: UnitData) -> int:
	if d == null:
		return -1
	if d is HeroData:
		return Kind.HERO
	if d is EnemyData:
		return Kind.ENEMY
	if d is SoldierData:
		return Kind.SOLDIER
	if d is TowerData:
		return Kind.TOWER
	return Kind.BASE

# 列出现有白板 ✓（按类型再按 id 排序 ✓ 面板左栏直接用 ✓）
static func list_units() -> Array:
	var out: Array = []
	var dir := DirAccess.open(UNITS_DIR)
	if dir == null:
		return out
	for f in dir.get_files():
		if not f.ends_with(".tres"):
			continue
		var p := UNITS_DIR + "/" + f
		var r = ResourceLoader.load(p)
		if r == null or not (r is UnitData):
			continue
		var d := r as UnitData
		out.append({"path": p, "id": String(d.id), "name": String(d.unit_name), "kind": classify(d)})
	out.sort_custom(func(a, b): return [a["kind"], a["id"]] < [b["kind"], b["id"]])
	return out

# 下拉候选（技能 / 光环 ✓）
static func scan_choices(dir_path: String) -> Array:
	var out: Array = []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return out
	for f in dir.get_files():
		if f.ends_with(".tres"):
			out.append(dir_path + "/" + f)
	out.sort()
	return out

# ---------- 校验（每一条都来自这十六刀里**实测踩过的坑** ✓）----------
static func validate(d: UnitData, self_path: String = "") -> Array:
	var issues: Array = []
	if d == null:
		return ["白板为空"]
	# ① id 必填 + 不重名（重名会让天赋卡 / 索引错位 ✓）
	if String(d.id).strip_edges() == "":
		issues.append("id 为空（天赋卡与索引都靠它 ✓）")
	for e in list_units():
		if String(e["id"]) == String(d.id) and String(e["path"]) != self_path:
			issues.append("id 与已有白板重名：" + String(e["path"]))
	# ② 类型与脚本类必须匹配（SoldierData 却填 TOWER 会让生产/放置走错分支 ✓）
	var k := classify(d)
	if k == Kind.SOLDIER and int(d.unit_type) != int(UnitData.UnitType.SOLDIER) and int(d.faction) == int(UnitData.Faction.FRIENDLY):
		issues.append("SoldierData 的 unit_type 不是 SOLDIER（生产面板会认错 ✓）")
	if k == Kind.TOWER and int(d.unit_type) != int(UnitData.UnitType.TOWER):
		issues.append("TowerData 的 unit_type 不是 TOWER（建造面板会认错 ✓）")
	# ③ **技能槽位撞车**（实测踩过：两把技能 slot_index 都是 1 → 技能书里只留下一把 ✓）
	var slots: Dictionary = {}
	for s in d.skills:
		if s == null:
			issues.append("skills 里有空项 ✓")
			continue
		var si: int = int(s.slot_index)
		if slots.has(si):
			issues.append("技能槽位撞车：槽 %d 有「%s」和「%s」—— 技能书里只会留下一把 ✓" % [si, String(slots[si]), String(s.skill_name)])
		else:
			slots[si] = String(s.skill_name)
	# ④ builds 指向已删除的白板
	for b in d.builds:
		if b == null:
			issues.append("builds 里有空项 ✓")
	# ⑤ 远射程却站得极近（可疑配置 ✓ `standing_distance` 拆出来后要提醒 ✓）
	if k == Kind.ENEMY:
		var sd: float = float(d.get("standing_distance"))
		if float(d.attack_range) >= 200.0 and sd > 0.0 and sd < 40.0:
			issues.append("射程 %.0f 却只站在 %.0f 处 —— 确认是不是想要的「站近打远」✓" % [d.attack_range, sd])
	# ⑥ 兵/塔的造价必须为正（生产队列会一直不出兵 ✓）
	var cost = d.get("build_cost")
	if cost != null and int(cost) <= 0:
		issues.append("build_cost <= 0（生产 / 建造会卡住 ✓）")
	return issues

# ---------- 读写 ----------
# 【批 24】给「新建」找一个**不重名**的路径 ✓（`new_card.tres` → `new_card_2.tres` → …）
#   ⚠️ 旧实现路径写死 ✗ → 建第二个时**覆盖掉第一个** ✗
static func unique_new_path(dir: String, base: String) -> String:
	var p := dir + "/" + base + ".tres"
	if not FileAccess.file_exists(p):
		return p
	var n := 2
	while n < 10000:
		p = "%s/%s_%d.tres" % [dir, base, n]
		if not FileAccess.file_exists(p):
			return p
		n += 1
	return dir + "/" + base + "_overflow.tres"

# 【批 25-C】给单位新建一个**独立的**空白技能文件 ✓ 并挂进它的技能列表 ✓
#   War3 语义 ✓：单位的技能是「**共享定义的引用**」✓ 不是内联副本 ✗ ——
#   所以这里先落一个 `data/skills/new_skill_N.tres` ✓ 再把**同一个对象**放进数组 ✓
#   （`ResourceSaver.save` 会给对象设上 `resource_path` ✓ → 父资源序列化成 `ExtResource` ✓ = 共享 ✓）
#   → 之后去「技能库」页选中它 ✓ 就能改任意参数/加效果 ✓ 单位那边自动跟着变 ✓
static func create_linked_skill(unit: UnitData) -> String:
	if unit == null:
		return ""
	var path := unique_new_path(SKILLS_DIR, "new_skill")
	var sk: SkillData = make_skill("new_skill")
	if sk == null:
		return ""
	if not save_unit(sk, path):
		return ""
	# ★★ **必须显式接管路径** ✗ —— `ResourceSaver.save()` 并**不会**给新资源设 `resource_path` ✓（实测：
	#   用户测出来单位文件里写的是 `skill_name = "new_skill"` ✗ = **内联副本** ✓ 不是 `ExtResource` 引用 ✗）
	#   → 设了路径之后，父资源序列化时才会写成 `ExtResource(...)` ✓ = **共享引用** ✓（War3 语义 ✓ 改一处全生效 ✓）
	sk.take_over_path(path)
	if String(sk.resource_path) == "":
		push_error("[单位编辑器] 技能接管路径失败 ✗ → 保存后会变成内联副本：%s" % path)
		return ""
	var arr := array_of(unit, "skills")
	var fresh: Array = _writable(arr)
	fresh.append(sk)
	if not array_set(unit, "skills", fresh):
		return ""
	return path

# 【批 28-A】**静态**查「谁引用了这个文件」✓（不是运行时 ✓ 只是所有 .tres 里的 ext_resource 路径 ✓）
#   用于技能页显示「被哪些单位/卡引用」✓ —— War3 也显示 used-by ✓（编辑器是静态数据工具 ✓ 这不算查看器 ✓）
static func find_referencers(res_path: String) -> Array:
	var out: Array = []
	if res_path == "":
		return out
	for dir in [UNITS_DIR, CARDS_DIR, SKILLS_DIR]:
		var da := DirAccess.open(dir)
		if da == null:
			continue
		for f in da.get_files():
			if not String(f).ends_with(".tres"):
				continue
			var full: String = dir + "/" + String(f)
			if full == res_path:
				continue
			var txt := FileAccess.get_file_as_string(full)
			if txt.find(res_path) >= 0:
				out.append(full)
	return out

# ---------- 【批 30-A】面板自检（把「探针」变成面板里的一个按钮 ✓）----------
#   背景：面板是 `@tool` 插件 ✗ 我在开发环境跑不起来 ✗ → 只能靠用户截图发现问题 ✗
#   → 给面板一个「自检」按钮 ✓：一键把覆盖情况 + 当前对象的全部字段值打到 Output ✓ 用户复制给我就能定位 ✓
const AUDIT_CLASSES := ["res://scripts/units/unit_data.gd", "res://scripts/heroes/hero_data.gd",
	"res://scripts/skills/skill_data.gd", "res://scripts/cards/card_data.gd", "res://scripts/cards/series_data.gd",
	"res://scripts/cards/card_effect.gd", "res://scripts/cards/stat_modifier_effect.gd",
	"res://scripts/effects/growth_effect.gd", "res://scripts/effects/action_effect.gd",
	"res://scripts/effects/damage_effect.gd", "res://scripts/effects/gold_effect.gd",
	"res://scripts/effects/projectile_effect.gd", "res://scripts/effects/summon_effect.gd",
	"res://scripts/effects/sustained_aoe_effect.gd", "res://scripts/effects/sustained_aura_effect.gd",
	"res://scripts/effects/sustained_direction_effect.gd", "res://scripts/effects/transform_effect.gd",
	"res://scripts/effects/conditional_effect.gd", "res://scripts/effects/aura_data.gd",
	"res://scripts/combat/damage_modifier.gd", "res://scripts/enemies/enemy_data.gd"]

# 三路覆盖审计 ✓（字段中文化 / 枚举中文化 / War3 分组 ✓）
# 四套枚举中文表统一查询 ✓ 查不到返回 ""（面板 / 审计共用 ✓ 避免两处判断不一致 ✗）
static func any_enum_label(nm: String, v: int) -> String:
	if nm in ["stat_type", "primary_attr", "growth_stat_type"]:
		return StatBlock.stat_display_name(v)
	var fb1 := "%s(%d)" % [nm, v]
	var fb2 := "%s:%d" % [nm, v]
	for t in [cond_enum_label(nm, v), card_enum_label(nm, v), skill_enum_label(nm, v), enum_label(nm, v)]:
		var s := String(t)
		if s != fb1 and s != fb2 and s != nm and not s.begins_with(nm + ":") and not s.begins_with(nm + "("):
			return s
	return ""

static func audit_all() -> Dictionary:
	var field_missing: Array = []
	var enum_missing: Array = []
	var group_missing: Array = []
	for p in AUDIT_CLASSES:
		if not ResourceLoader.exists(p):
			continue
		var sc = load(p)
		if sc == null or not (sc is GDScript):
			continue
		# ⚠️ 用 `get_script_property_list()` ✓ 不实例化 ✗（实测：GrowthEffect.new() 会失败 ✓ → 旧检查静默跳过了它 ✗）
		var inst = (sc as GDScript).new()
		var props: Array = []
		if inst != null:
			props = inst.get_property_list()
		else:
			props = (sc as GDScript).get_script_property_list()
		for pr in props:
			var usage: int = int(pr["usage"])
			if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
				continue
			var nm := String(pr["name"])
			if nm.begins_with("_") or nm.find("/") >= 0:
				continue
			if nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			if field_label(nm) == nm:
				if not field_missing.has(nm):
					field_missing.append(nm)
			if int(pr["type"]) == TYPE_INT and int(pr["hint"]) == PROPERTY_HINT_ENUM:
				var names := String(pr["hint_string"]).split(",")
				for i in range(names.size()):
					var fb1 := "%s(%d)" % [nm, i]
					var fb2 := "%s:%d" % [nm, i]
					var l1 := enum_label(nm, i)
					var l2 := card_enum_label(nm, i)
					var l3 := skill_enum_label(nm, i)
					var l4 := cond_enum_label(nm, i)
					if l1 == fb1 and l2 == fb1 and l3 == fb1 and l4 == fb1 and l1 == fb2:
						var key := "%s=%s" % [nm, names[i]]
						if not enum_missing.has(key):
							enum_missing.append(key)
	# 分组覆盖（单位 / 技能 / 天赋卡三页 ✓）
	for pair in [["unit", "res://scripts/units/unit_data.gd"], ["unit", "res://scripts/heroes/hero_data.gd"], ["skill", "res://scripts/skills/skill_data.gd"], ["card", "res://scripts/cards/card_data.gd"]]:
		if not ResourceLoader.exists(String(pair[1])):
			continue
		var gs: Array = groups_for(String(pair[0]))
		var g_inst = (load(String(pair[1])) as GDScript).new()
		var g_props: Array = []
		if g_inst != null:
			g_props = g_inst.get_property_list()
		else:
			g_props = (load(String(pair[1])) as GDScript).get_script_property_list()
		for pr2 in g_props:
			var u2: int = int(pr2["usage"])
			if u2 & PROPERTY_USAGE_STORAGE == 0 or u2 & PROPERTY_USAGE_EDITOR == 0:
				continue
			var n2 := String(pr2["name"])
			if n2.begins_with("_") or n2.find("/") >= 0:
				continue
			if n2 in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			if group_of(String(pair[0]), n2) >= gs.size():
				var gkey := String(pair[0]) + ":" + n2
				if not group_missing.has(gkey):
					group_missing.append(gkey)
	return {"field_missing": field_missing, "enum_missing": enum_missing, "group_missing": group_missing}

# 当前对象的**全部字段值** + 常见非法值 ✓（用户复制给我就能远程定位 ✓）
static func audit_resource(res: Resource) -> Array:
	var out: Array = []
	if res == null:
		return out
	for pr in res.get_property_list():
		var usage: int = int(pr["usage"])
		if usage & PROPERTY_USAGE_STORAGE == 0 or usage & PROPERTY_USAGE_EDITOR == 0:
			continue
		var nm := String(pr["name"])
		if nm.begins_with("_") or nm.find("/") >= 0:
			continue
		if nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
			continue
		var v = res.get(nm)
		var warn := ""
		match nm:
			"cooldown", "cost":
				if typeof(v) in [TYPE_FLOAT, TYPE_INT] and float(v) < 0.0:
					warn = "  ⚠ 不能为负"
			"max_hp", "range", "attack_range", "radius", "build_radius":
				if typeof(v) in [TYPE_FLOAT, TYPE_INT] and float(v) <= 0.0:
					warn = "  ⚠ 必须 > 0"
		# 【批 30-B】枚举字段显示**中文名 + 原值** ✓（原来只打裸数字 `兵种定位 = 1` ✗ 用户看不出是什么 ✗）
		var shown := str(v)
		if int(pr["type"]) == TYPE_INT and int(pr["hint"]) == PROPERTY_HINT_ENUM:
			var lbl := any_enum_label(nm, int(v))
			if lbl != "":
				shown = "%s（原值 %d）" % [lbl, int(v)]
		out.append("%s = %s%s" % [field_label(nm), shown, warn])
	return out

# 【已拆出 · 2026-10-25】天赋表导入器（原 350-1504 行）→ tools/talent_importer.gd（TalentImporter ✓）

static func save_unit(d: Resource, path: String) -> bool:      # 单位 / 技能共用 ✓（都是 .tres ✓）
	if d == null or path.strip_edges() == "":
		return false
	var err := ResourceSaver.save(d, path)
	if err != OK:
		push_error("[单位编辑器] 保存失败 err=%d → %s" % [err, path])
		return false
	return true

# 把某张白板挂进基地的 builds（省得手改 .tres ✓）返 false = 已经有了 ✓
static func attach_to_base(base_path: String, unit_path: String) -> bool:
	var r = ResourceLoader.load(base_path)
	if r == null or not (r is UnitData):
		return false
	var base := r as UnitData
	var unit = ResourceLoader.load(unit_path)
	if unit == null:
		return false
	for b in base.builds:
		if b == unit:
			return false
	base.builds.append(unit)
	return ResourceSaver.save(base, base_path) == OK

# ================= 中文化（批 7-C 步骤 ①）==========
#
# 【三层来源，依次回退 ✓】**绝不静默隐藏字段** ✗ ——
#   ① 是 StatType 的 → 走项目**已有的唯一来源** `StatBlock.stat_display_name()` ✓（不另造措辞 ✗）；
#   ② 表里有 → 用表里的中文 ✓；
#   ③ 都没有 → **回退显示原名** ✓（白板以后加字段，你在面板上至少能看见它 ✓）。
const FIELD_TO_STAT := {
	"max_hp": StatBlock.StatType.MAX_HP,
	"attack": StatBlock.StatType.ATTACK,
	"defense": StatBlock.StatType.DEFENSE,
	"move_speed": StatBlock.StatType.MOVE_SPEED,
	"attack_speed": StatBlock.StatType.ATTACK_SPEED,
	"attack_range": StatBlock.StatType.ATTACK_RANGE,
	"hp_regen_percent": StatBlock.StatType.HP_REGEN,
}

const FIELD_LABEL := {
	"id": "唯一 ID",
	"unit_name": "名称",
	"unit_type": "单位类型",
	"faction": "阵营",
	"model_scene": "外观场景",
	"icon": "图标",
	"passive_effects": "出厂被动",
	"conditional_effects": "条件效果（阶段 / 狂暴 ✓）",
	"auras": "光环",
	"damage_modifiers": "伤害修正（对 Boss / 暴击 / 穿透 / 反伤 ✓）",
	"skills": "技能",
	"auto_cast_skills": "冷却好自动施放",
	"builds": "可建造 / 可生产",
	"production_mode": "生产方式",
	"build_cost": "花费",
	"build_time": "建造时间",
	"build_radius": "占地半径",
	"aggro_radius": "索敌半径",
	"role": "兵种定位",
	"standing_distance": "站位距离",
	"upgrade_to": "升级目标",
	"upgrade_cost": "升级费用",
	"sell_ratio": "拆除退款比例",
	"tier": "档次",
	"gold_drop": "击杀金币",
	"exp_drop": "击杀经验",
	"pick_radius": "点选半径",
	# 【批 15 补充】审计扫出来的「回退成英文」字段 ✓
	"strength": "力量",
	"agility": "敏捷",
	"intelligence": "智力",
	"str_growth": "力量成长（每级）",
	"agi_growth": "敏捷成长（每级）",
	"int_growth": "智力成长（每级）",
	"xp_base": "升级所需经验（1 级）",
	"xp_growth": "升级经验成长",
	"display_name": "显示名",
	"series_count": "系列计数",
	"unlock_series_count": "需要该系列张数",
	"value": "数值",
	"target_unit_id": "指定单位 id（空 = 不限）",
	"aura_name": "光环名",
	"leash_radius": "追击半径（超出就回头）",
	"is_flying": "飞行单位",
	"random_affix_count": "随机词缀数量",
	# 【批 26-D】Z146 固化探针抓到的两个 ✓（之前只扫 data/ 实例所以漏了 ✓）
	"tags": "标签",
	"affix_pool": "词缀池",
	# 【批 29】GrowthEffect 的三个字段（用户截图抓到的英文 ✗）
	"growth_stat_type": "成长属性",
	"growth_value": "成长数值",
	"growth_retroactive": "补算已获得的升级",
	# 【批 34-D】白字百分比开关（`基础X+50%` ✓ 勾上 = 改白字 / 不勾 = 改绿字 ✓）
	"apply_to_base": "作用到白字（不勾 = 绿字）",
	# 【批 34-I】层数表达式
	"per_layer_value": "每层额外加多少（层数表达式）",
	# 【批 34-Q】计数器
	"counter_name": "计数器名（荣光/旧部/…）",
	# 【批 16】效果 / 动作类字段（截图里显示英文的那些 ✓）
	"stat_type": "属性",
	"pool": "数值池",
	"value_type": "数值类型",
	"target_scope": "作用范围",
	"target_type": "作用目标",
	"description": "描述",
	"amount": "数值",
	"use_defense": "走攻防差（否则无视防御）",
	"skill_name": "技能名",
	"cooldown": "冷却（秒）",
	"cost": "升级花费",
	"target_filter": "作用于哪一边",
	"target_mode": "施放方式",
	"range": "半径 / 距离",
	"duration": "持续秒数",
	"max_level": "最高等级",
	"power_per_level": "每级数值加成",
	"cd_per_level": "每级冷却缩减",
	"slot_index": "技能槽位",
	"gold_mode": "加金币方式",
	"gold_amount": "加多少（定值）",
	"gold_percent": "加多少（百分比）",
	# 【批 22】面板会显示的所有类的字段（探针扫出来 47 个漏翻 ✓ 一个不漏 ✓）
	"actions": "动作效果列表",
	"base_count": "初始数量",
	"card_name": "卡名",
	"clear_on_max": "满层时的清空策略",
	"cond": "条件",
	"cond_param": "条件参数",
	"count_per_level": "每级数量",
	"effect_text": "效果描述（显示给玩家）",
	"source_effects_text": "效果（表格原文，玩家可见）",
	"effects": "效果列表",
	"evolution_target": "进化目标卡 ID",
	"faction_filter": "生效阵营",
	"friend_only": "只对己方",
	"granted_skills": "授予技能列表",
	"hit_radius": "命中半径",
	"is_occupying": "占据格位",
	"kind": "类型",
	"length": "长度 / 持续秒数",
	"max_range": "最大距离",
	"max_stacks": "最多层数",
	"mode": "模式",
	"on_max_actions": "满层时执行的动作",
	"on_max_modifier_duration": "满层修正持续（秒）",
	"on_max_modifiers": "满层时附加的属性修正",
	"payload": "携带数据",
	"radius": "半径",
	"rarity": "稀有度",
	"rearm_on_reset": "重置后可再次触发",
	"reset_event": "重置时机",
	"reset_param": "重置参数（秒）",
	"scene": "场景",
	"scope": "作用范围",
	"series": "所属系列",
	"series_name": "系列名",
	"skill_grant": "授予方式",
	"skill_mode": "技能模式",
	"spawn_radius": "生成半径",
	"spawn_scene": "生成场景",
	"speed": "速度",
	"target_data": "目标数据",
	"texture": "贴图",
	"tick_interval": "结算间隔（秒）",
	"trigger": "触发条件",
	"trigger_param": "触发参数",
	"unit_data": "单位数据",
	"unlock_condition": "解锁条件（说明给玩家）",
	# 【批 34-F】结构化解锁规则 ✓（11 种 Kind ✓ 决定「进池等抽」还是「直接给」✓）
	"unlock_rule": "解锁规则（结构化）",
	# 【批 34-F】卡片词条 + 随机获得卡动作的字段
	"source": "从哪挑卡（天赋库/自己/队友）",
	"count": "获得张数",
	"tag_filter": "词条过滤（如 武功秘籍）",
	"name_filter": "名字包含过滤（如 绝世）",
	"rarity_mode": "稀有度模式（不限/按权重）",
	"sp_weight": "SP 权重（0.85）",
	"ex_weight": "EX 权重（0.15）",
	"exclude_owned": "排除已拥有",
	"exclude_entry": "排除入口卡",
	"talent_cap_bonus": "获得时天赋上限 +N",
	# 【批 34-G】动态概率（「有（武道造诣×2）%概率」✓）
	# 【批 34-H】加入天赋池动作
	"card_ids": "卡 id 列表",
	"random_one": "只随机加一个",
	"chance_counter": "概率计数器名（如 武道造诣）",
	"chance_per_point": "每点计数器增加的概率（0.02 = 2%）",
	"chance": "触发概率（0 = 必触发）",
	# 【批 34-T】临时 buff / 冷却
	"buff_duration": "临时效果持续秒数（0 = 永久）",
	# 【批 34-V】免死（濒死不死的回血比例 ✓ 不是复活 ✗）
	"near_death_heal": "免死回血比例（0 = 不启用；0.4 = 回 40% 最大生命）",
	"unlock_series": "解锁所需系列",
	"width": "宽度",
}

static func field_label(nm: String) -> String:
	if FIELD_TO_STAT.has(nm):
		return StatBlock.stat_display_name(int(FIELD_TO_STAT[nm]))
	if FIELD_LABEL.has(nm):
		return String(FIELD_LABEL[nm])
	return nm      # ⚠️ 回退原名 ✓ 不隐藏 ✗

# 枚举值也中文化 ✓（老项目这里是半中文化 ✗ 我们做全 ✓）


const ENUM_LABEL := {
	"unit_type": {UnitData.UnitType.SOLDIER: "兵", UnitData.UnitType.TOWER: "塔",
		UnitData.UnitType.HERO: "英雄", 3: "基地"},
	"faction": {0: "友方", 1: "敌方"},
	"production_mode": {0: "入队生产", 1: "放置建造"},
	"role": {0: "步兵（近战）", 1: "弓箭手（远程）", 2: "牧师（治疗）"},
	# 【批 15】审计扫出来的枚举（一个不漏 ✓）
	"rarity": {0: "R", 1: "SR", 2: "SSR", 3: "UR", 4: "SP", 5: "EX"},
	"skill_grant": {0: "加空槽", 1: "替换该槽", 2: "被动·不显示", 3: "被动·占格但不响应按键"},
	"pool": {0: "固定值池", 1: "加成值池"},
	"value_type": {0: "固定值", 1: "百分比"},
	"target_scope": {0: "全队", 1: "自己"},
	"target_type": {0: "所有单位", 1: "英雄", 2: "兵", 3: "塔", 4: "基地"},
	"faction_filter": {0: "己方", 1: "敌方", 2: "不限"},
	# 【批 22 补】DamageModifier（伤害修正）的三个枚举 —— 上一轮探针漏报 ✗ 用户截图抓到的 ✓
	"kind": {0: "伤害倍率（×(1+数值)）", 1: "固定加伤", 2: "穿透（先削目标防御）", 3: "暴击率加点", 4: "暴击伤害加点", 5: "反伤比例"},
	"scope": {0: "挂在出手方", 1: "挂在受击方"},
	"cond": {0: "无条件", 1: "目标是 Boss", 2: "目标是敌方", 3: "目标是建筑", 4: "仅技能伤害", 5: "仅普攻", 6: "出手方血量低于条件参数"},
	"skill_mode": {0: "替换技能栏", 1: "追加技能"},
	"tier": {0: "普通", 1: "精英", 2: "Boss"},
}

static func enum_label(nm: String, value: int) -> String:
	# ★ `stat_type` 直接用**项目既有的属性中文名** ✓（力量 / 敏捷 / 攻击 … ✓ 不另造 ✗）
	# ⚠️ `primary_attr` 用的**也是** StatType 枚举 ✓（英雄的主属性 ✓）→ 与 stat_type 同一条 ✓
	# ⚠️ `growth_stat_type` 是 GrowthEffect 的属性枚举 ✓（用户截图 `Str:9` ✗ 就是这个没接上 ✓）
	if nm in ["stat_type", "primary_attr", "growth_stat_type"]:
		return StatBlock.stat_display_name(value)
	if ENUM_LABEL.has(nm):
		var m: Dictionary = ENUM_LABEL[nm]
		if m.has(value):
			return String(m[value])
	return "%s(%d)" % [nm, value]

# ================= 技能 / 光环 增删（步骤 ②）==========
# 【顺手堵住那个坑】新增时**自动挑空槽位** ✓ —— 「技能槽位撞车」在源头就不发生 ✓（校验器那条留作双保险 ✓）
static func next_free_slot(d: Resource) -> int:
	var used: Dictionary = {}
	for s in d.skills:
		if s != null:
			used[int(s.slot_index)] = true
	for i in range(12):
		if not used.has(i):
			return i
	return 11

static func list_of(d: Resource, field: String) -> Array:
	if d == null:
		return []
	var v = d.get(field)
	return [] if v == null else (v as Array)

static func add_ref(d: UnitData, field: String, path: String) -> bool:
	if d == null:
		return false
	var res = ResourceLoader.load(path)
	if res == null:
		return false
	if field == "skills":
		var sk = res as SkillData
		if sk == null:
			return false
		sk = sk.duplicate()
		sk.slot_index = next_free_slot(d)      # ★ 自动空槽 ✓
		var arr: Array[SkillData] = d.skills
		arr.append(sk)
		d.skills = arr
		return true
	if field == "auras":
		var au = res as AuraData
		if au == null:
			return false
		var arr2: Array[AuraData] = d.auras
		arr2.append(au.duplicate())
		d.auras = arr2
		return true
	return false

static func remove_ref(d: UnitData, field: String, index: int) -> bool:
	var arr := list_of(d, field)
	if index < 0 or index >= arr.size():
		return false
	if field == "skills":
		var a: Array[SkillData] = []
		for i in range(arr.size()):
			if i != index:
				a.append(arr[i])
		d.skills = a
		return true
	if field == "auras":
		var b: Array[AuraData] = []
		for i in range(arr.size()):
			if i != index:
				b.append(arr[i])
		d.auras = b
		return true
	return false

static func move_ref(d: UnitData, field: String, index: int, delta: int) -> bool:
	var arr := list_of(d, field)
	var j: int = index + delta
	if index < 0 or index >= arr.size() or j < 0 or j >= arr.size():
		return false
	var tmp = arr[index]
	arr[index] = arr[j]
	arr[j] = tmp
	return true

# ================= 列表管理（步骤 ③）==========
# 复制为新单位 ✓ 返回**新白板**（保存由调用方做 ✓ —— 本环境存盘受限 ✓ 但逻辑可自检 ✓）
static func clone_unit(src_path: String, new_id: String, new_name: String) -> UnitData:
	var r = ResourceLoader.load(src_path)
	if r == null or not (r is UnitData):
		return null
	var copy := (r as UnitData).duplicate() as UnitData
	copy.id = new_id
	copy.unit_name = new_name
	return copy

# 有没有被别的白板的 builds 引用 ✓（删除前的保护 ✓ —— 删掉被引用的白板会让基地生产面板缺项 ✓）
static func is_referenced(path: String) -> bool:
	var target = ResourceLoader.load(path)
	if target == null:
		return false
	for e in list_units():
		var p := String(e["path"])
		if p == path:
			continue
		var r = ResourceLoader.load(p)
		if r == null or not (r is UnitData):
			continue
		for b in (r as UnitData).builds:
			if b == target:
				return true
	return false

# 删除白板：**被引用就拒绝** ✓（保护 ✓；真删也要调用方二次确认 ✓）
static func delete_unit(path: String) -> bool:
	if not path.begins_with(UNITS_DIR + "/"):
		return false                       # 只许删这个目录里的 ✓
	if not FileAccess.file_exists(path):
		return false
	if is_referenced(path):
		return false                       # ★ 被 builds 引用 ✓ 拒绝
	return DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK

# ================= 通用资源 / 数组编辑（批 7-D）==========
#
# 【把「技能 / 光环」那套推广到**所有**字段】✗ 不再有「去 Inspector 改」这类提示 ✓。
#   · 单资源字段（外观场景 / 图标 / 升级目标 …）→ 面板用 `EditorResourcePicker` ✓
#   · 数组字段（出厂被动 / 条件效果 / 光环 / 伤害修正 / 技能 / 可建造）→ 通用列表编辑器 ✓
#     每行：摘要 + 展开子表单（递归同一套自动表单 ✓）+ 删除 + 上移下移 ✓；「+ 添加」可**新建**或**从已有资源选** ✓
#   ⚠️ 本文件仍然**不引用编辑器 API** ✓（`ProjectSettings.get_global_class_list()` 是引擎 API ✓ 不是编辑器 API ✓）
static func array_of(d: Resource, field: String) -> Array:
	if d == null:
		return []
	var v = d.get(field)
	return [] if v == null else (v as Array)

# ⚠️ **就地改**（`clear()` + 逐个 `append` ✓），不要 `d.set(field, 新的无类型数组)` ✗：
#   后者依赖 Godot 把无类型数组**转成** `Array[T]` ✓ —— 实测在 `CardData.effects` 上**转不过去** ✗
#   （`remove_index` 直接返回 false ✓ Z117 抓到的 ✓）。数组是引用类型 ✓ → 就地改**不触发转换** ✓ 对所有白板都稳 ✓
# 【批 20 根修·第二轮】新建一个**真正可写**的同类型数组 ✓
#   教训链（每一步都是被探针打回来的 ✗）：
#   ① `Array.duplicate()` → 只读标记一起复制 ✗
#   ② `Array([], TYPE_OBJECT, "", 类名字符串)` → **脚本类**必须给**脚本对象**（第 4 参）✗ → `set()` 静默失败 ✗
#   ③ 正确：把**原数组的类型描述**原样搬过去 ✓（builtin + class_name + **script** ✓）
# 空的**同类型**数组（类型描述原样搬 ✓ 但没有内容 ✓）
static func _empty_typed_like(a: Array) -> Array:
	return Array([], a.get_typed_builtin(), a.get_typed_class_name(), a.get_typed_script())

# 【批 6.5】**能不能 append** ✓ —— 先判类型 ✓ 免得 Godot 的 TypedArray 在控制台刷 ERROR ✗
#   两种类型化数组 ✓：对象数组（`get_typed_script` ✓）/ 内建类型数组（`get_typed_builtin` ✓）
static func _can_append(target: Array, item) -> bool:
	if target == null:
		return false
	if not target.is_typed():
		return true
	var want_script = target.get_typed_script()
	if want_script != null:
		return item != null and is_instance_of(item, want_script)
	var want_builtin: int = target.get_typed_builtin()
	if want_builtin == 0:   # 0 = TYPE_NIL ✓ 无内建约束 ✓
		return true
	return typeof(item) == want_builtin

static func _writable(a: Array) -> Array:
	var out: Array = Array([], a.get_typed_builtin(), a.get_typed_class_name(), a.get_typed_script())
	for e in a:
		out.append(e)
	return out

static func array_set(d: Resource, field: String, arr: Array) -> bool:
	if d == null:
		return false
	var cur = d.get(field)
	if cur == null or not (cur is Array):
		return false
	var a := cur as Array
	# ⚠️ `arr` 常常**就是** `cur` 自己（调用方从 `array_of()` 拿到再传回来 ✓）→ 必须先**拷一份** ✗，
	#   否则 `clear()` 会把要写回的内容一起清掉 ✓（实测：Z107/Z113/Z114 一起变红 ✓）
	var keep: Array = []
	for e in arr:
		keep.append(e)
	# ★★ **只读数组**（用户实测 `ERROR: Array is in read-only state` ✗）：
	#   Godot 里资源属性的**空类型化数组**（`actions = []`）从 `get()` 拿到的是**只读的** ✗ →
	#   → `clear()` / `append()` 全部失败 ✓ → 表现为「新建没反应」✓
	#   （`effects` 有 2 项所以能改 ✓ —— 这就是用户说「只有添加效果有效」的真因 ✓）
	if a.is_read_only():
		# ⚠️ 旧写法用 `a.duplicate()` ✗ —— **只读标记会一起复制** ✗ → 副本照样只读 ✓→ 必须**新建** ✓
		# ⚠️ 也不能用 `_writable(a)` ✗ —— 那会**先把旧内容拷进去** ✓ 再追加 `keep`（旧内容 ✗）→ **重复一份** ✗
		#   （Z145 实测：1 项变成 3 项 ✗）→ 必须从**空**的同类型数组开始 ✓
		var typed: Array = _empty_typed_like(a)
		for e in keep:
			typed.append(e)
		d.set(field, typed)
		return true
	a.clear()
	for e in keep:
		a.append(e)
	return true

# 通用删除 / 移动（不再只支持 skills / auras ✓）
static func remove_index(d: Resource, field: String, index: int) -> bool:
	var arr := array_of(d, field)
	if index < 0 or index >= arr.size():
		return false
	var fresh: Array = _writable(arr)      # ⚠️ 只读数组上 remove_at 会失败 ✗
	fresh.remove_at(index)
	return array_set(d, field, fresh)

static func move_index(d: Resource, field: String, index: int, delta: int) -> bool:
	var arr := array_of(d, field)
	var j: int = index + delta
	if index < 0 or index >= arr.size() or j < 0 or j >= arr.size():
		return false
	var fresh: Array = _writable(arr)      # ⚠️ 只读数组上不能写元素 ✗
	var tmp = fresh[index]
	fresh[index] = fresh[j]
	fresh[j] = tmp
	return array_set(d, field, fresh)

# 把「已有资源」加进数组（**不重复** ✓ 同一份资源在一个数组里只出现一次 ✓）
static func add_existing(d: Resource, field: String, path: String) -> bool:
	var res = ResourceLoader.load(path)
	if res == null:
		return false
	var arr := array_of(d, field)
	# ⚠️ 不用 `arr.has(res)` ✗：TypedArray 的 has 会做元素类型校验 ✓ 类型不符会**打错误日志** ✗ → 逐项比较 ✓
	for i in range(arr.size()):
		if arr[i] == res:
			return false
	# ★★ 【批 26-G】**按字段语义决定「引用」还是「副本」** ✓（War3 同款 ✓）：
	#   · **定义类字段**（技能 skills / 授予技能 granted_skills / 可建造 builds）→ **共享引用** ✓
	#     理由：同一个技能挂给多个单位 ✓ 改一处全生效 ✓（War3 的 ability 就是引用 ✓）
	#   · **效果类字段**（effects / conditional_effects / auras / damage_modifiers / actions）→ **副本** ✓
	#     理由：在面板里改这条数值时**不能**污染库文件 ✓（用户实测过共享引用的坑 ✗ `ExtResource(buff_def_5.tres)` ✗）
	var shared := field in ["skills", "granted_skills", "builds"]
	var item: Resource = res if shared else (res.duplicate(true) if res is Resource else res)
	var copy: Resource = item
	var fresh: Array = _writable(arr)      # ⚠️ 同上 ✓
	# 【批 6.5 · 2026-10-24】**先做类型检查** ✓ 再 append ✓
	#   为什么 ✗：Godot 4 的 TypedArray 对类型不符的 `push_back` 会**先打一条 ERROR 再拒绝** ✗
	#   （Z123 故意把 ActionEffect 塞进 Array[CardEffect] 验证这个拒绝 ✓ → 每次自检都刷两条 ERROR ✗）
	#   先判类型 ✓ → 直接返回 false ✓ → 行为完全一样 ✓ 但**控制台干净** ✓
	if not _can_append(fresh, copy):
		return false
	var n0: int = fresh.size()
	fresh.append(copy)
	# ⚠️ **类型化数组会静默拒绝**类型不符的追加 ✗（Z123 抓过：动作效果塞进 Array[CardEffect] ✓）
	#   → 数量没涨就是失败 ✓ 不能返回 true 假装成功 ✗
	if fresh.size() == n0:
		return false
	# 【批 26-G】**共享字段必须真的有 resource_path** ✗ —— 否则保存时会写成**内联副本** ✗（用户实测过 ✓：
	#   单位文件里出现 `skill_name = "new_skill"` ✗ 而不是 ExtResource ✗ → 「看似关联其实两份数据」✗）
	if shared and String(copy.resource_path) == "":
		push_error("[单位编辑器] %s 是共享字段，但加入的对象没有 resource_path ✗ → 会变成内联副本：%s" % [field, path])
	if not array_set(d, field, fresh):
		return false
	return true

# 新建一个子资源（按脚本路径 ✓）并加进数组 ✓（例如新建一条条件效果 / 伤害修正 ✓）
static func add_new(d: Resource, field: String, script_path: String) -> Resource:
	var sc = load(script_path)
	if sc == null or not (sc is GDScript):
		return null
	var obj = (sc as GDScript).new()
	if obj == null or not (obj is Resource):
		return null
	# ⚠️ 不要在**只读数组**上 append ✗（空类型化数组从资源 get 出来可能是只读的 ✓ 用户实测报错过 ✗）
	#   → 在**副本**上 append ✓ 再整体写回 ✓（array_set 内部也处理只读 ✓）
	var arr := array_of(d, field)
	var fresh: Array = _writable(arr)      # ⚠️ 不能用 arr.duplicate() ✗（只读会一起复制 ✓）
	var n0: int = fresh.size()
	fresh.append(obj)
	if fresh.size() == n0:                  # 被类型化数组拒绝 ✓ 必须如实报失败 ✗
		return null
	if not array_set(d, field, fresh):
		return null
	return obj as Resource

# 列出某个基类的**所有后代类**（新建菜单用 ✓ —— 不是只有直接子类 ✗）
# ⚠️ 首版只比 `base == 基类名` ✓ → 「CardEffect 只列出 2 个」✗（实测 ✓）：
#   因为大多数效果是**隔代继承**（`CardEffect → ActionEffect → DamageEffect` ✓）→ 必须**沿继承链向上追** ✓。
# 判据：`ProjectSettings.get_global_class_list()` 是 GDScript 的 class_name 注册表 ✓（引擎 API ✓ 不是编辑器 API ✓）
# 类名 → 脚本路径（「新建本类」用：有些字段的元素类**没有子类** ✗，例如 ConditionalEffect ✓）
#   没有它的话，`+ 新建` 在条件效果这类字段上就是**空的** ✓（用户点了没反应 ✗）
static func class_script_path(cname: String) -> String:
	for c in ProjectSettings.get_global_class_list():
		if String(c.get("class", "")) == cname:
			return String(c.get("path", ""))
	return ""

static func subclasses_of(base_class_name: String) -> Array:
	var wants: PackedStringArray = base_class_name.split(",")
	var reg: Dictionary = {}          # 类名 → {base, path}
	for c in ProjectSettings.get_global_class_list():
		var cname := String(c.get("class", ""))
		if cname == "":
			continue
		reg[cname] = {"base": String(c.get("base", "")), "path": String(c.get("path", ""))}
	var out: Array = []
	var seen: Dictionary = {}
	for cname in reg.keys():
		var cur := String(reg[cname]["base"])
		var guard := 0
		while cur != "" and guard < 16:      # 沿继承链往上找 ✓（深度上限防环 ✓）
			if wants.has(cur):
				var rp := String(reg[cname]["path"])
				if not seen.has(rp):
					seen[rp] = true
					out.append({"name": String(cname), "path": rp})
				break
			cur = String(reg.get(cur, {}).get("base", ""))
			guard += 1
	# ② **目录扫描**（关键的一腿 ✓）：大部分效果脚本**没有 class_name** ✗ → 不在注册表里 ✓
	#    靠 `GDScript.get_base_script()` **沿继承链上溯** ✓（实测：只有这一腿能把效果子类找全 ✓）
	for dir_path in SCAN_DIRS:
		var d := DirAccess.open(dir_path)
		if d == null:
			continue
		for f in d.get_files():
			if not f.ends_with(".gd"):
				continue
			var p2: String = String(dir_path) + "/" + String(f)
			if seen.has(p2):
				continue
			var sc = load(p2)
			if not (sc is GDScript):
				continue
			var b: Script = (sc as GDScript).get_base_script()
			var g2 := 0
			while b != null and g2 < 16:
				if wants.has(String(b.get_global_name())):
					seen[p2] = true
					out.append({"name": f.get_basename(), "path": p2})
					break
				# ★ 第三条腿（实测加上它才找全 ✓）：`get_global_name()` 在无编辑器环境里**不可靠** ✗，
				#   改用**基类脚本的文件名**做纯字符串比对 ✓（`action_effect.gd` ↔ `ActionEffect` ✓ 稳且不依赖反射 ✓）
				if wants.has(_snake_to_pascal(b.resource_path.get_file().get_basename())):
					seen[p2] = true
					out.append({"name": f.get_basename(), "path": p2})
					break
				b = b.get_base_script()
				g2 += 1
	out.sort_custom(func(a, b): return String(a["name"]) < String(b["name"]))
	return out

# 数组字段的元素基类名（决定「+ 新建」列出哪些子类 ✓；空串 = 该字段不做新建 ✓）
# ---------- 【批 23】War3 式字段分组 ✓ ----------
# 分组顺序抄自用户雪月编辑器里的 `UnitMetaData.slk`（category 列 ✓ 实测单元 combat 66 / stats 72 / abil 4 …）✓
# 说明：**只做静态分组** ✓ 不引入任何运行时信息 ✗（用户原话：编辑器不是查看器 ✓）
const GROUPS := {
	"unit": [
		["基本信息", ["id", "unit_name", "unit_type", "faction", "icon", "model_scene"]],
		["战斗（攻击 / 护甲 / 攻速 / 射程）", ["attack", "defense", "attack_speed", "attack_range"]],
		["状态（生命 / 回复 / 移速）", ["max_hp", "hp_regen_percent", "move_speed"]],
		["主属性（英雄专用）", ["primary_attr", "strength", "agility", "intelligence", "str_growth", "agi_growth", "int_growth", "xp_base", "xp_growth"]],
		["技能（War3 abil）", ["skills", "auto_cast_skills"]],
		["被动 / 条件效果 / 光环 / 伤害修正", ["passive_effects", "conditional_effects", "auras", "damage_modifiers"]],
		["生产 / 建造（War3 tech）", ["builds", "production_mode"]],
	],
	"skill": [
		["基本信息", ["slot_index", "skill_name", "display_name", "icon"]],
		["施法（目标 / 方式 / 距离 / 持续）", ["target_filter", "target_mode", "range", "duration"]],
		["冷却与花费", ["cooldown", "cost"]],
		["数值成长", ["power_per_level", "cd_per_level", "max_level"]],
		["效果（War3 abil）", ["effects", "actions", "damage_modifiers"]],
	],
	"card": [
		["基本信息（War3 物品页口径）", ["id", "card_name", "series", "rarity", "is_occupying", "icon"]],
		["文本", ["effect_text", "source_effects_text"]],
		["效果（抽到就生效 ✓）", ["effects"]],
		["条件效果 / 光环 / 伤害修正 / 动作", ["conditional_effects", "auras", "damage_modifiers", "actions"]],
		["授予技能", ["skill_grant", "granted_skills"]],
		["解锁与进化", ["unlock_condition", "unlock_rule", "tags", "evolution_target", "series_count", "unlock_series", "unlock_series_count"]],
	],
}

static func groups_for(mode: String) -> Array:
	return GROUPS.get(mode, [])

# 字段属于第几组（未登记的进最后一组「其他」✓ 不会丢 ✗）
static func group_of(mode: String, field: String) -> int:
	var gs: Array = GROUPS.get(mode, [])
	for i in range(gs.size()):
		if field in gs[i][1]:
			return i
	return gs.size()

# 第几组的标题（越界 = 其他 ✓）
static func group_label_of(mode: String, idx: int) -> String:
	var gs: Array = GROUPS.get(mode, [])
	if idx >= 0 and idx < gs.size():
		return String(gs[idx][0])
	return "其他"

const ARRAY_BASE := {
	"skills": "SkillData",
	"auras": "AuraData",
	"damage_modifiers": "DamageModifier",
	# ⚠️ 实测：效果脚本的直接基类是 **ActionEffect** ✓（中间层 ✓）→ 所以允许登记**多个可接受基类**（逗号分隔 ✓）
	"passive_effects": "CardEffect",
	"conditional_effects": "ConditionalEffect",
	# ⚠️ **必须登记技能自己的两个数组** ✗ —— 首版漏了这两条 ✓，
	#   结果是「技能里没法加效果」✗（面板显示「暂时没有可新建的子类」✓）—— 用户点出来的就是这个 ✓。
	#   补上之后：一个技能可以挂**多个效果** ✓（例如「+攻击」与「-敌方护甲」两条并存 ✓）。
	# ⚠️ **两条链是不同的** ✗（实测：`ActionEffect extends Resource` ✓ **不是** `CardEffect` ✓）→
	#   `effects` 的候选只能是 `CardEffect` 的后代 ✓、`actions` 的只能是 `ActionEffect` 的后代 ✓；
	#   混在一起写会让「+ 新建」列出**加不进去**的候选 ✗（类型化数组会静默拒绝 ✓ 现在会被 `add_new` 如实报失败 ✓）
	"effects": "CardEffect",
	"actions": "ActionEffect",
	"builds": "UnitData",
	# 天赋卡（批 9）用到的两个 ✓
	"granted_skills": "SkillData",
}

# 效果类字段「从已有资源选」时去哪个目录 ✓（没有该目录时面板自动跳过这一半 ✓）
const ARRAY_DIR := {
	"skills": SKILLS_DIR,
	"auras": AURAS_DIR,
	"damage_modifiers": "res://data/damage_modifiers",
	"passive_effects": "res://data/effects",
	"conditional_effects": "res://data/conditions",
	"builds": UNITS_DIR,
	"granted_skills": SKILLS_DIR,
	# 效果库（批 11 新建 ✓）：技能 / 天赋的「从库添加」就有东西可挑了 ✓
	"effects": "res://data/effects",
	"actions": "res://data/effects",
}


# `action_effect` → `ActionEffect`（纯字符串 ✓ 供子类扫描第三条腿用 ✓）
static func _snake_to_pascal(s: String) -> String:
	var out := ""
	var up := true
	for i in range(s.length()):
		var ch := s.substr(i, 1)
		if ch == "_":
			up = true
			continue
		out += ch.to_upper() if up else ch
		up = false
	return out

# ================= 资源库通用化（批 8：技能库页要复用 ✓）==========
# 列出某个目录下、属于某个基类的所有 .tres ✓（单位库 = data/units + UnitData ✓ 技能库 = data/skills + SkillData ✓）
static func list_resources(dir_path: String, base_class_name: String) -> Array:
	var out: Array = []
	var d := DirAccess.open(dir_path)
	if d == null:
		return out
	for f in d.get_files():
		if not f.ends_with(".tres"):
			continue
		var p := dir_path + "/" + f
		var r = ResourceLoader.load(p)
		if r == null:
			continue
		if not _is_a(r, base_class_name):
			continue
		out.append({"path": p, "id": _display_name_of(r), "name": _display_name_cn(r)})
	out.sort_custom(func(a, b): return String(a["name"]) < String(b["name"]))
	return out

# 从库候选是否适合这个字段 ✓（`effects` 只该看到 CardEffect ✓、`actions` 只该看到 ActionEffect ✓）
#   → 否则用户会在 effects 的库里看到「加金币」✓ 加进去必然失败 ✗（虽会打印失败日志 ✓ 但体验差 ✗）
static func choice_fits(path: String, base_class_name: String) -> bool:
	if base_class_name == "":
		return true
	var r = ResourceLoader.load(path)
	if r == null:
		return false
	for want in base_class_name.split(","):
		if _is_a(r, String(want)):
			return true
	return false

static func _is_a(r: Resource, base_class_name: String) -> bool:
	var sc = r.get_script()
	var g3 := 0
	while sc != null and g3 < 16:
		if String(sc.get_global_name()) == base_class_name:
			return true
		if _snake_to_pascal(String(sc.resource_path.get_file().get_basename())) == base_class_name:
			return true
		sc = sc.get_base_script()
		g3 += 1
	return false

static func _display_name_of(r: Resource) -> String:
	for k in ["skill_name", "id", "aura_name", "card_name"]:
		var v = r.get(k)
		if v != null and String(v) != "":
			return String(v)
	return r.resource_path.get_file().get_basename()

static func _display_name_cn(r: Resource) -> String:
	# `display_name` 放最前 ✓（技能的中文名 ✓ 批 10 新加 ✓）
	# `description` 也当名字用 ✓（效果 / 动作这类没有名字的资源 ✓ 靠它显示「攻击 +10」✓）
	for k in ["display_name", "unit_name", "card_name", "aura_name", "skill_name", "description"]:
		var v = r.get(k)
		if v != null and String(v) != "":
			return String(v)
	return r.resource_path.get_file().get_basename()

# 复制 / 删除**任意**资源（单位库和技能库共用 ✓）
static func clone_resource(src_path: String, new_path: String) -> Resource:
	var r = ResourceLoader.load(src_path)
	if r == null:
		return null
	var cp := (r as Resource).duplicate() as Resource
	if new_path != "":
		var main_key := "skill_name" if cp.get("skill_name") != null else ("id" if cp.get("id") != null else "")
		if main_key != "":
			cp.set(main_key, new_path.get_file().get_basename())
	return cp

static func delete_resource(path: String, allow_dir: String) -> bool:
	if not path.begins_with(allow_dir + "/"):
		return false
	if not FileAccess.file_exists(path):
		return false
	return DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) == OK

# 技能字段的中文名（面板显示用 ✓ 与单位字段同一张表的口径 ✓）
const SKILL_LABEL := {
	"skill_name": "技能名",
	"slot_index": "技能槽位（0–11）",
	"cooldown": "冷却（秒）",
	"cost": "升级花费（技能点）",
	"target_filter": "作用于哪一边",
	"target_mode": "施放方式",
	"range": "施放距离 / 半径",
	"effects": "即时效果（写进容器 ✓）",
	"actions": "动作效果（投射物 / AOE / 召唤… ✓）",
	"duration": "持续秒数",
	"icon": "图标",
	"max_level": "最高等级",
	"power_per_level": "每级数值加成",
	"cd_per_level": "每级冷却缩减",
	"description": "描述",
	"amount": "伤害 / 数值",
	"use_defense": "是否走攻防差",
}

# 条件效果的五种语义 + 两个枚举的中文名（批 12）——没有这些，编辑器里只会显示 mode(0) ✗
const COND_LABEL := {
	"mode": "条件语义",
	"trigger": "触发时机",
	"trigger_param": "阈值（血量比例 / 秒数 / 次数）",
	"max_stacks": "上限层数（CHARGE）",
	"clear_on_max": "到上限后",
	"on_max_actions": "到上限时的动作",
	"on_max_modifiers": "到上限时的临时修正",
	"on_max_modifier_duration": "修正持续（0 = 只作用于这一击）",
	"reset_event": "复位时机",
	"reset_param": "复位间隔（秒）",
	"rearm_on_reset": "复位后能再触发上限",
	"actions": "触发时执行的动作（加金币 / 伤害 / 召唤…）",
	"gold_mode": "加金币方式",
	"gold_amount": "加多少金币（定值）",
	"gold_percent": "加多少金币（当前金币的百分比）",
}

const COND_ENUM := {
	"mode": {0: "按来源（默认）", 1: "触发一次·永久", 2: "条件满足才生效", 3: "每 N 次叠一层", 4: "每次叠一层·到上限触发"},
	"clear_on_max": {0: "清空层数（可反复触发）", 1: "保留层数（只触发一次）"},
	"reset_event": {0: "不复位", 1: "波次开始时", 2: "波次结束时", 3: "每过 N 秒"},
	"gold_mode": {0: "定值", 1: "按当前金币百分比"},
}

# 触发时机的中文名（连续值 2 个 + 事件类 6 个 ✓ 顺序与 EffectCondition.TriggerType 一致 ✓）
const TRIGGER_CN := {
	0: "血量低于（%）",
	1: "存活超过（秒）",
	2: "波次开始时",
	3: "波次结束时",
	4: "击杀时",
	5: "英雄升级后",
	6: "释放技能后",
	7: "造成伤害时",
}

static func cond_label(nm: String) -> String:
	if COND_LABEL.has(nm):
		return String(COND_LABEL[nm])
	if nm == "effects":
		return "效果（写进容器）"
	if FIELD_LABEL.has(nm):
		return String(FIELD_LABEL[nm])
	return nm

static func cond_enum_label(nm: String, value: int) -> String:
	if nm == "trigger":
		return String(TRIGGER_CN.get(value, "触发" + str(value)))
	if COND_ENUM.has(nm):
		var m2: Dictionary = COND_ENUM[nm]
		if m2.has(value):
			return String(m2[value])
	return enum_label(nm, value)

const SKILL_ENUM := {
	"target_filter": {0: "自己 / 己方", 1: "友军", 2: "敌人"},
	"target_mode": {0: "自身", 1: "单体目标", 2: "指定点", 3: "方向"},
}

static func skill_label(nm: String) -> String:
	if FIELD_LABEL.has(nm):
		return String(FIELD_LABEL[nm])
	if SKILL_LABEL.has(nm):
		return String(SKILL_LABEL[nm])
	if FIELD_TO_STAT.has(nm):
		return StatBlock.stat_display_name(int(FIELD_TO_STAT[nm]))
	return nm      # ⚠️ 回退原名 ✓ 不静默隐藏 ✗

static func skill_enum_label(nm: String, value: int) -> String:
	if SKILL_ENUM.has(nm):
		var m: Dictionary = SKILL_ENUM[nm]
		if m.has(value):
			return String(m[value])
	return enum_label(nm, value)
# 新建一张空白技能白板 ✓（技能库页的「新建技能」用 ✓）
static func make_skill(nm: String) -> SkillData:
	var sc = load("res://scripts/skills/skill_data.gd")
	if sc == null:
		return null
	var s: SkillData = (sc as GDScript).new()
	s.skill_name = nm
	return s


# ================= 天赋库（批 9）==========
const CARDS_DIR := "res://data/cards"

static func make_card(nm: String) -> CardData:
	var sc = load("res://scripts/cards/card_data.gd")
	if sc == null:
		return null
	var c: CardData = (sc as GDScript).new()
	c.id = nm
	c.card_name = nm
	return c

static func list_cards() -> Array:
	return list_resources(CARDS_DIR, "CardData")

# 天赋卡字段的中文名 ✓（与技能/单位同一口径 ✓）
const CARD_LABEL := {
	"card_name": "卡名",
	"series": "所属系列",
	"rarity": "稀有度",
	"is_occupying": "占格",
	"effect_text": "效果描述（显示给玩家）",
	"source_effects_text": "效果（表格原文，玩家可见）",
	"effects": "效果（抽到就生效 ✓ 可挂多条 ✓）",
	"conditional_effects": "条件效果（阶段 / 残血狂暴 ✓）",
	"skill_grant": "技能授予方式",
	"granted_skills": "授予的技能",
	"auras": "光环",
	"damage_modifiers": "伤害修正（对 Boss / 暴击 / 穿透 / 反伤 ✓）",
	"actions": "动作效果",
	"unlock_condition": "解锁条件（描述）",
	"evolution_target": "进化目标卡 ID",
}

const CARD_ENUM := {
	"rarity": {0: "R", 1: "SR", 2: "SSR"},
	"skill_grant": {0: "追加到空位", 1: "替换", 2: "不授予"},
}

static func card_label(nm: String) -> String:
	if CARD_LABEL.has(nm):
		return String(CARD_LABEL[nm])
	if SKILL_LABEL.has(nm):
		return String(SKILL_LABEL[nm])
	if FIELD_LABEL.has(nm):
		return String(FIELD_LABEL[nm])
	if FIELD_TO_STAT.has(nm):
		return StatBlock.stat_display_name(int(FIELD_TO_STAT[nm]))
	return nm

static func rarity_name_of(c: CardData) -> String:
	return card_enum_label("rarity", int(c.rarity))

static func card_enum_label(nm: String, value: int) -> String:
	if CARD_ENUM.has(nm):
		var m: Dictionary = CARD_ENUM[nm]
		if m.has(value):
			return String(m[value])
	if nm == "is_occupying":
		return "占 1 格" if value != 0 else "不占格"
	return skill_enum_label(nm, value)

# ================= 下拉 / 列表的显示名（批 10）==========
# 用户点名：「下拉菜单写成名字 ✓ 没名字就用 id 顶着 ✓」+「效果的下拉一点开要能看见力量/敏捷/攻击 ✓」

# 资源路径 → **人话名字** ✓（三层回退：中文名 → id/唯一名 → 文件名 ✓ 绝不空 ✗）
static func display_name_of(r: Resource) -> String:
	var cn := _display_name_cn(r)
	if cn != "":
		return cn
	var idv := _display_name_of(r)
	return idv

static func choice_label(path: String) -> String:
	var r = ResourceLoader.load(path)
	if r == null:
		return path.get_file().get_basename()
	var cn := _display_name_cn(r)
	var stem := path.get_file().get_basename()
	if cn != "" and cn != stem:
		return cn
	var idv := _display_name_of(r)
	return idv if idv != "" else stem

# 效果 / 动作**类的**中文名 ✓（`stat_modifier_effect` → 「属性修改（力量/敏捷/攻击…）」✓）
const CLASS_CN := {
	"stat_modifier_effect": "属性修改（力量 / 敏捷 / 攻击 …）",
	"growth_effect": "成长（升级成长值）",
	"damage_effect": "伤害",
	"sustained_aoe_effect": "持续范围伤害",
	"sustained_aura_effect": "持续光环",
	"summon_effect": "召唤",
	"projectile_effect": "投射物",
	"transform_effect": "变身",
	"action_effect": "动作（基类）",
	"card_effect": "效果（基类）",
	"damage_modifier": "伤害修正",
	"gold_effect": "加金币",
}

static func class_label(stem: String) -> String:
	var k := stem.to_lower()
	if CLASS_CN.has(k):
		return String(CLASS_CN[k])
	return stem      # ⚠️ 没有中文名就显示文件名 ✓ 不隐藏 ✗
# 一行摘要（列表里显示什么 ✓）
static func summarize_res(item) -> String:
	if item == null:
		return "（空）"
	if item is SkillData:
		# 【批 26-F】优先显示**中文显示名** ✓（`display_name` 空才退回内部名 `skill_name` ✓ —— 技能名本身不强制中文 ✓ 用户说过 ✓）
		var sk_dn := String(item.display_name)
		var sk_nm := String(item.skill_name)
		var sk_show := sk_dn if sk_dn != "" else sk_nm
		return "槽 %d · %s（冷却 %.1f 秒）" % [int(item.slot_index), sk_show, float(item.cooldown)]
	# 【批 28-B】单位页四组的**中文摘要** ✓（以前只会显示类名 ✗ 看不出是哪条 ✓）
	if item is ConditionalEffect:
		return "条件效果：%s（%s）" % [cond_enum_label("trigger", item.trigger), cond_enum_label("mode", item.mode)]
	if item is StatModifierEffect:
		var sm_d := String(item.description)
		if sm_d != "":
			return sm_d
		return "%s %s%.0f" % [StatBlock.stat_display_name(item.stat_type), ("+" if item.value >= 0.0 else ""), item.value]
	if item is AuraData:
		return "%s（半径 %.0f）" % [String(item.aura_name), float(item.range)]
	if item is DamageModifier:
		return item.describe()
	if item is UnitData:
		return "%s (%s)" % [String(item.unit_name), String(item.id)]
	if item is Resource:
		var n = item.get("skill_name")
		if n != null and String(n) != "":
			return String(n)
		var d2 = item.get("description")
		if d2 != null and String(d2) != "":
			return String(d2).left(28)
		# 【批 16】效果 / 动作行：显示**中文类名** ✓（`stat_modifier_effect.gd` ✗ 只剩文件名没有意义 ✗）
		if item.get_script() != null:
			var stem := String(item.get_script().resource_path.get_file().get_basename())
			var cn := class_label(stem)
			if cn != stem:
				return cn
			return stem
		return "资源"
	return str(item)
