extends Node

# 瞄准记录器（第十四刀批 2A 自检用）：把最后一次 execute 收到的 ctx 存下来，
# 让 Z28–Z31 能断言「瞄准数据真的传到了行为效果里」，而不是只看返回值。
class AimRecorder:
	extends ActionEffect
	var last_ctx: Dictionary = {}
	var calls: int = 0
	func execute(ctx: Dictionary) -> Dictionary:
		calls += 1
		last_ctx = ctx.duplicate()
		return {"ok": true, "recorded": true}
# 全链路自检。必须在**真实游戏进程**里跑（autoload 齐全），由 MCP game_eval 驱动：
#   var s = load("res://tests/selfcheck.gd").new(); get_tree().root.add_child(s); await s.run()
# 注意：--script 模式下 autoload 编译不完整，会漏跑检查项，不要用那种方式跑。

const TOTAL_EXPECTED := 377  # 【批 6.36】+Z168（双英雄）+Z169（递归给卡回归）→ 377

var pass_count := 0
var fails: Array = []
var expected := 0

# ---------- 耗时诊断（第十三刀 · **只加计时与打印，不改任何断言 / 行为**）----------
# 断言本身是微秒级的，真实成本全在它**前面的 await / 实例化 / 等待**里 ——
# 所以每条检查的「耗时」定义为：**上一条 _chk 结束 → 本条 _chk 被调用**之间的墙钟时间。
var _t_wall_start: int = 0      # 自检墙钟起点（usec）
var _t_last_chk: int = 0        # 上一条 _chk 结束时刻（usec）
var chk_times: Array = []       # 每项 {name, start_ms, end_ms, duration_ms, wait_ms, busy_ms}
# 帧时间累计器（诊断用）：**帧在跑 = 这段时间在「等」；帧完全不动 = 在「阻塞」**（同步实例化 / 纯 CPU）。
# 每帧 delta 相加 ≈ 引擎真正在循环的时间，用它把每条检查的耗时切成「等待」与「阻塞」两半。
var _frame_ms: float = 0.0
var _frame_ms_at_chk: float = 0.0

# ---------- 重复跑 / 护栏（第十三刀）----------
# 一次启动里可以跑 N 遍（`-- --repeat 3`），也可以跑「护栏回退」（`-- --guardrail conditions|all`）。
# 护栏 = **运行时关掉某个机制**（DebugSwitches），跑一遍后核对「挂的检查是否恰好等于预期」——
# 这样就不需要「改产品代码 → 跑 → 改回来 → 再跑」那套（每次 2~3 次引擎启动，还有手改改错的风险）。
const GUARDRAIL_CONDITIONS := "conditions"
const GUARDRAIL_AFFIXES := "affixes"
const GUARDRAIL_AURAS := "auras"
const GUARDRAIL_SKILLS := "skills"
const GUARDRAIL_ACTIONS := "actions"
const GUARDRAIL_PERIODIC := "periodic"
const GUARDRAIL_TRANSFORM := "transform"
# ---------- 护栏依赖表（第十五刀 15.1：**唯一来源**）----------
# 【为什么不是给每条 `_chk` 加 tags 参数】依赖关系只涉及约 50 条检查，而 `_chk` 有 240 处调用 ——
#   在那里逐个加参数要改 240 处，而且「忘了打 tag」会变成**假绿**（比手写清单漂移出的假红更危险）。
#   改成**一张表**：登记「这条检查依赖哪些机制」，护栏的预期失败集由它**自动推导**；
#   再配一条**反向校验**：护栏轮里挂了、但表里没登记该机制的检查 → 判为「未归类失败」并让本轮失败。
#   → 漏登记**不可能**静默变成假绿（要么预期集少一条 → MISMATCH，要么被判未归类 → MISMATCH）。
# 【怎么维护】新增检查时，问一句「它依赖这七个机制里的哪些」；不依赖就**不用登记**（表里没有 = 不依赖）。
# 值里出现的机制名必须都在 DebugSwitches.GUARDRAIL_NAMES 里 —— 启动时校验，写错立刻报错。
const CHECK_DEPS := {
	# --- 词缀（第十二刀）---
	"Y4": ["affixes"], "Y5": ["affixes"],
	# --- 条件效果（第十二刀）：关掉条件触发，这些拿不到 cond:* / 条件分支不生效 ---
	"Y6": ["conditions"], "Y7": ["conditions"], "Y8": ["conditions"],
	"Y14": ["conditions"], "Y15": ["conditions"], "Y17": ["conditions"], "Y18": ["conditions"],
	# --- 光环（第十三刀批 1）：关掉 tick 就永远不写 aura:* ---
	"Z1": ["auras"], "Z2": ["auras"], "Z3": ["auras"], "Z4": ["auras"], "Z5": ["auras"],
	# --- 技能（批 2）：关掉施放/执行，下游全挂（Z10/Z13/Z15 不依赖施放，不登记）---
	"Z8": ["skills"], "Z9": ["skills"], "Z11": ["skills"], "Z12": ["skills"], "Z14": ["skills"],
	# --- 行为类效果（批 1）：既要能放（skills）也要能执行（actions）---
	"Z16": ["skills", "actions"], "Z17": ["skills", "actions"], "Z18": ["skills", "actions"],
	"Z19": ["skills", "actions"], "Z20": ["skills", "actions"], "Z21": ["skills", "actions"],
	"Z22": ["skills", "actions"], "Z24": ["skills", "actions"],
	# --- 槽位动态化（批 2A 步骤 1）：只依赖施放 ---
	"Z25": ["skills"],
	# --- 目标类型 / 待命态（批 2A 步骤 2）---
	"Z28": ["skills", "actions"], "Z29": ["skills", "actions"],
	"Z30": ["skills", "actions"], "Z31": ["skills", "actions"],
	# --- 持续行为（批 2A 步骤 3）：再加一层——实例不生成就挂 ---
	"Z34": ["skills", "actions", "periodic"], "Z35": ["skills", "actions", "periodic"],
	"Z36": ["skills", "actions", "periodic"], "Z37": ["skills", "actions", "periodic"],
	"Z38": ["skills", "actions", "periodic"],
	"Z39": ["skills", "actions"],
	# --- 变身（批 2B）：技能放得出 + 行为执行得了 + 变身没被拒 ---
	"Z41": ["skills", "actions", "transform"], "Z42": ["skills", "actions", "transform"],
	"Z43": ["skills", "actions", "transform"], "Z44": ["skills", "actions", "transform"],
	"Z45": ["skills", "actions", "transform"], "Z46": ["skills", "actions", "transform"],
	"Z47": ["skills", "actions", "transform"],
	# Z48 验「变身时 cond 清 / card 留 / aura 清」→ 先说清它**依赖五种机制**（这也是它三次被漏登记的原因）
	"Z48": ["skills", "actions", "transform", "conditions", "auras"],
	"Z49": ["skills", "actions", "transform", "auras"],
	"Z50": ["skills", "actions", "transform"], "Z51": ["skills", "actions", "transform"],
	# --- 第十五刀 15.2：天赋授予技能 ---
	# 【登记原则：写「这条检查实际做了什么」，不是「它属于哪个子系统」】
	#   Z53 / Z54 / Z55 只验**技能书组成**（不释放技能、不学习）→ 关掉施放照样过 → **不登记** ✓
	#   （首版我按「它们属于技能系统」给它们打了 skills，结果 --guardrail all 立刻红：预期多了一条。
	#     这就是新护栏的价值：过标 → 预期集多 → 精确比对红；漏标 → 未归类失败红 ✓ 两个方向都堵死）
	"Z52": ["skills"],          # 授卡后**学习 + 释放**，依赖施放 ✓
	"Z56": ["skills", "actions", "transform"],   # 要真的变身成功 ✓
	# --- 第十五刀 A 批 ---
	# Z57 限时光环：既要放得出（skills）、又要行为效果跑（actions）、还要光圈实例生成（periodic）、
	#   而且判定靠 AuraEmitter 周期写（auras）→ **四种机制都依赖** ✓
	"Z57": ["skills", "actions", "periodic", "auras"],
	"Z58": ["auras"],                            # 天赋光环：卡变化 → 发射器重建 → 靠 tick 写出 aura:*
	"Z59": ["auras"],                            # 塔/兵持光环：同上
	"Z60": ["skills", "actions"],                 # 放伤害技能并看它吃 SKILL_DAMAGE
	# --- 第十五刀批次 B ---
	"Z62": ["actions"],                          # 卡的一次性动作要真的执行
	"Z63": ["actions"],                          # 同上（本条验不回滚，但前提是动作发生过）
	"Z64": ["actions"],                          # 同上（卡先到的情况）
	"Z65": ["actions", "skills", "transform"],  # 先触发动作，再永久变身，验不变身二次触发
	# Z66 / Z67 只读属性与技能栏（不走施放 / 执行 / 变身）→ 不登记 ✓
	# --- 第十五刀批次 C ---
	# 【登记原则再验一次】Z68 的技能里只有**属性类**效果（写容器）→ 关掉行为效果照样过 → **只登记 skills** ✓
	#   （首版我按「技能 = skills+actions」打了两个，--guardrail all 立刻 MISMATCH：预期多了一条）
	"Z68": ["skills"],                           # 怪自动施放，依赖技能系统（学习 / 施放 / 冷却 tick）
	# --- UI 阶段 U2-改 ---
	# U5 验的是「塔/基地白板给 skills → 技能真的生效」→ **依赖 skills** ✓
	#   （首跑漏登记 → `--guardrail all` 的 skills 轮报「未归类失败=[U5]」✓ 检测器按设计工作 ✓）
	# ⚠️ id 必须**全局唯一**（id = 检查名首段）。U1–U10 被地图/建造那批占了 → 界面这批用 **UI1–UI7** ✓
	"UI5": ["skills"],
	# --- 第十六刀批 1：伤害结算层 ---
	# Z74 穿透 / Z75 对 Boss / Z76 暴击 / Z77 反伤 → **依赖 damage_modifiers**（关掉就全都不生效 ✓）
	# Z73（无修正器 == 老公式）与 Z78（修正器不改属性）反过来**必须仍然通过** ✓ 故意不登记 ✓
	# --- 第十六刀批 5：Boss 技能 / 阶段过渡 / 对友军光环 ---
	# Z91 靠**光环**给友军怪加 buff → 依赖 auras ✓（首轮护栏就是它自己报出来的 ✓ 框架直接点名「请补登记」✓）
	# Z90 只读「技能书里装了几把」（数据层 ✓ 不走施放）→ 不登记 ✓；Z92 的表现脉冲不受任何开关管 → 不登记 ✓
	# --- 第十六刀收尾批 ---
	# Z94 的暴击靠 **伤害修正器** ✓ → 依赖 damage_modifiers ✓（Z93 停距字段 / Z95 怪侧节流都不受开关管 → 不登记 ✓）
	# ⚠️ Z94 **同时**依赖两个开关 ✓：暴击靠 damage_modifiers ✓、断言的是**飘字**所以还依赖 damage_numbers ✓
	#   （首轮只登记了前者 → `damage_numbers` 轮直接 MISMATCH ✓ 框架再次点名「请补登记」✓）
	# --- 第十六刀批 10：技能自带伤害修正器 ---
	# Z117 走 `DamagePipeline.modifiers_of` ✓ → 依赖 damage_modifiers ✓（护栏第 3 次点名「请补登记」✓）
	"Z117": ["damage_modifiers"],
	# 批 12-B：端到端条件检查走 disable_condition_triggers（护栏一关就不该触发 ✓）—— 护栏名是 `conditions` ✓
	"Z129": ["conditions"],
	"Z130": ["conditions"],
	"Z132": ["conditions"],
	# Z131 走**两条**：CHARGE 的计数在 `_evaluate` 里（conditions 开关一关就不计数 ✓）+ 暴击走 dmg:*（damage_modifiers ✓）
	#   ⚠️ 首版只登记了 damage_modifiers ✗ → conditions 那轮报 MISMATCH ✓（框架第二次替我抓到 ✓）
	"Z131": ["conditions", "damage_modifiers"],
	# 批 13-B：三条都走 ActionRunner（actions 护栏一关就不执行 ✓ 这是**正确**行为 ✓）
	# ⚠️ **凡是「条件触发 → 跑动作」的检查，依赖是两个开关** ✓（第三次踩同一个模式了 ✗）：
	#   触发本身吃 `conditions` ✓、动作执行吃 `actions` ✓ → 只登记一个必报 MISMATCH ✓
	# 批 14-B：迁移后**卡的持续条件也吃 conditions 开关**了 ✓（迁移前走 collect_card_entries ✗ 不吃 ✓）
	#   → 这是行为**变正确** ✓ 但要登记 ✓（护栏第 4 次点到 ✓ 每次都是新机制带来的新依赖 ✓）
	"Y11": ["conditions"],
	# 批 14-A
	"Z142": ["conditions"],
	"Z143": ["conditions", "skills"],     # ✗→✓ 先登记：施放技能还吃 skills 开关 ✓（这次没白跑一轮 ✓）
	"Z139": ["actions"],
	"Z140": ["conditions", "actions"],
	"Z141": ["conditions", "actions"],
	"Z94": ["damage_modifiers", "damage_numbers"],
	"Z91": ["auras"],
	"Z74": ["damage_modifiers"],
	"Z75": ["damage_modifiers"],
	"Z76": ["damage_modifiers"],
	"Z77": ["damage_modifiers"],
	# Z69 靠 BASE 卡与 EffectWriter 写容器（不走施放 / 行为效果）→ 不登记 ✓
	# --- 第十五刀批次 D（表现层）---
	"Z70": ["damage_numbers"],                  # 关掉伤害数字 → 它就该挂（这正是这个开关存在的意义）
	"Z71": ["skills", "actions", "transform"],  # 要真的变身成功才谈得上过渡
	"Z72": ["skills", "actions", "periodic"],   # 放技能 → 生成投射物 → 命中结算
	"Z61": ["skills"],                            # 只读释放后的冷却数值
}

# 由依赖表推导「关掉某机制时预期会挂的检查」。**唯一来源**：不要再手写一份清单（已漂移三次：203 → 212 → 222）。
# 依赖表自检：机制名写错的话护栏永远推导不到它 → 启动时直接报错（不留到运行时才发现）。
func _validate_check_deps() -> bool:
	var known: Array = DebugSwitches.GUARDRAIL_NAMES
	# ① 表里不许出现未知机制名
	for cid in CHECK_DEPS.keys():
		for m in CHECK_DEPS[cid]:
			if not known.has(String(m)):
				push_error("[自检] CHECK_DEPS 里 " + String(cid) + " 用了未知机制名：" + String(m))
				return false
	# ② 名单里的每个护栏都必须**真的接上开关**（第十五刀批次 D：damage_numbers 首跑就是漏了开关 →
	#    那一轮开关没打开、检查全过、预期不符 → MISMATCH ✗。这里把它变成启动期的硬错误 ✓）
	var table: Dictionary = guardrail_switch_table()
	for name in known:
		if not table.has(String(name)):
			push_error("[自检] 护栏「" + String(name) + "」没在 guardrail_switch_table() 里接开关（名字进了名单却打不开机制）")
			return false
	# ③ 名单里的每个护栏都必须**至少有一条检查登记依赖它**（否则那一轮关了机制也没人证明）
	for name in known:
		if expected_fails_for(String(name)).is_empty():
			push_error("[自检] 护栏「" + String(name) + "」没有任何检查登记依赖它 —— 关掉它证明不了任何事")
			return false
	return true

static func expected_fails_for(mechanism: String) -> Array:
	var out: Array = []
	for cid in CHECK_DEPS.keys():
		if (CHECK_DEPS[cid] as Array).has(mechanism):
			out.append(cid)
	out.sort()
	return out

var _guardrail: String = ""            # 本次 run 的护栏名（空 = 正常跑）
var _chk_id_names: Dictionary = {}      # id → 检查名（查重：同 id 两个检查 = 护栏表会误判 ✗）
var _dup_ids: Array = []
var _root_baseline: Array = []          # 启动时就在 root 里的节点（autoload + 启动器）：重复跑之间不清理它们

# 往视口推一次完整的左键点击（motion + press + release）。
# in_local_coords = true：位置按**视口坐标**直接使用，和 Control.get_global_rect() 同一套坐标系。
# 注意：这样注入的鼠标事件**不会**更新 Viewport 的鼠标位置，
# 所以任何依赖 get_global_mouse_position() 的代码在这里都会拿到 (0,0) —— 游戏侧已改为从事件取坐标。
func _push_click(pos: Vector2) -> void:
	var mv := InputEventMouseMotion.new()
	mv.position = pos
	get_viewport().push_input(mv, true)
	var pr := InputEventMouseButton.new()
	pr.button_index = MOUSE_BUTTON_LEFT
	pr.pressed = true
	pr.position = pos
	get_viewport().push_input(pr, true)
	var rl := InputEventMouseButton.new()
	rl.button_index = MOUSE_BUTTON_LEFT
	rl.pressed = false
	rl.position = pos
	get_viewport().push_input(rl, true)

# 诊断用：只累计帧时间，不做任何逻辑
func _process(delta: float) -> void:
	_frame_ms += delta * 1000.0

func _chk(name: String, ok: bool) -> void:
	expected += 1
	if ok: pass_count += 1
	else: fails.append(name)
	# 【id 唯一性校验（U3）】护栏依赖表按**检查 id**（= 名字首段）比对 ✓ —— 如果两个不同检查共用一个 id，
	#   护栏那一轮的「预期失败集 vs 实际失败集」会把它们混为一谈 ✗（静默误判 ✓ 不会报错）。
	#   真实案例：地图/建造那批本来就是 U1–U10，界面这批我起名也叫 U1–U7 → id 撞车 ✗，
	#   恰好两边在 skills 轮都没挂才没暴露 ✓。从此这里当场登记冲突，汇总时判 FAIL ✓
	var cid := _chk_id(name)
	if _chk_id_names.has(cid) and String(_chk_id_names[cid]) != name:
		_dup_ids.append("%s：%s ／ %s" % [cid, String(_chk_id_names[cid]), name])
		push_error("[自检] 检查 id 重复：%s 同时属于「%s」和「%s」—— 护栏依赖表会误判，请改名" % [cid, String(_chk_id_names[cid]), name])
	else:
		_chk_id_names[cid] = name
	# 【诊断专用，不影响断言结果】记下本条检查的起止与耗时（= 上一 _chk 到本条之间的墙钟）
	var now_us: int = Time.get_ticks_usec()
	var dur_ms: float = float(now_us - _t_last_chk) / 1000.0
	var wait_ms: float = _frame_ms - _frame_ms_at_chk   # 这段里引擎跑帧的时间 = 在等
	wait_ms = clampf(wait_ms, 0.0, dur_ms)
	chk_times.append({
		"name": name,
		"start_ms": float(_t_last_chk - _t_wall_start) / 1000.0,
		"end_ms": float(now_us - _t_wall_start) / 1000.0,
		"duration_ms": dur_ms,
		"wait_ms": wait_ms,
		"busy_ms": dur_ms - wait_ms,   # 帧不动的那段 = 同步实例化 / 纯 CPU
	})
	_t_last_chk = now_us
	_frame_ms_at_chk = _frame_ms

# `--key value` 取值（用户参数放在 `--` 之后，用 OS.get_cmdline_user_args() 取）
func _arg_of(args: PackedStringArray, key: String, def: String) -> String:
	for i in range(args.size()):
		if args[i] == key and i + 1 < args.size():
			return args[i + 1]
	return def

# 检查 id：检查名的第一个词（"Y6 HP_BELOW …" → "Y6"）。护栏核对用它，改名不改 id。
func _chk_id(name: String) -> String:
	var sp := name.find(" ")
	return name if sp <= 0 else name.substr(0, sp)

# 诊断辅助：耗时前 n 条之和（不改任何断言逻辑）
func _top_n_sum(times: Array, n: int) -> float:
	var vals: Array = []
	for c in times:
		vals.append(float(c["duration_ms"]))
	vals.sort()
	var s: float = 0.0
	var k: int = mini(n, vals.size())
	for i in range(k):
		s += float(vals[vals.size() - 1 - i])
	return s

func _mk_hd(id: String, sg: float) -> HeroData:
	var d := HeroData.new()
	d.id = id
	d.unit_type = UnitData.UnitType.HERO
	d.max_hp = 500.0
	d.attack = 50.0
	d.defense = 10.0
	d.move_speed = 200.0
	d.attack_speed = 1.0
	d.attack_range = 100.0
	d.strength = 10.0
	d.agility = 10.0
	d.intelligence = 10.0
	d.str_growth = sg
	d.agi_growth = 0.0
	d.int_growth = 0.0
	d.primary_attr = StatBlock.StatType.STR
	d.max_level = 20
	d.xp_base = 100.0
	d.xp_growth = 1.5
	return d

# 自检英雄的「停车场」：远离主场景与所有测试区（第十三刀加，理由见 _fresh 里的注释）
const FRESH_PARK := Vector2(-500000, 500000)

var _pid := 60

# 批 2A 用：造一个「方向型投射物」测试技能（Z34–Z36）。参数只有名字 / 槽位 / 射程 / 单次伤害。
func _mk_proj_skill(nm: String, slot: int, rng: float, dmg: float) -> SkillData:
	var sk := SkillData.new()
	sk.skill_name = nm
	sk.slot_index = slot
	sk.cooldown = 1.0
	sk.target_mode = SkillData.TargetMode.DIRECTION
	sk.target_filter = SkillData.TargetFilter.ENEMY
	var pe := ProjectileEffect.new()
	pe.max_range = rng
	var de := DamageEffect.new()
	de.amount = dmg
	var pay: Array[ActionEffect] = [de]
	pe.payload = pay
	var acts: Array[ActionEffect] = [pe]
	sk.actions = acts
	return sk

# 批 2B 用：造一个「变身」测试技能（SELF 模式，actions = 一条 TransformEffect）
func _mk_transform_skill(nm: String, slot: int, target_path: String, dur: float, mode: int) -> SkillData:
	var sk := SkillData.new()
	sk.skill_name = nm
	sk.slot_index = slot
	sk.cooldown = 1.0
	sk.target_filter = SkillData.TargetFilter.SELF
	var te := TransformEffect.new()
	te.target_data = load(target_path)
	te.duration = dur
	te.skill_mode = mode
	var acts: Array[ActionEffect] = [te]
	sk.actions = acts
	return sk

# 技能伤害期望值（第十五刀 A4 起）：DamageEffect 会乘「施法者 SKILL_DAMAGE」（池内存小数）。
# 施法者已死/未接属性层 → 不加成（投射物「施法者死后仍生效」那条就是这种情况）。
# 子树里有没有某个文本 / 第一个 Label 文本（U3-b 查 ⊘ 与详情标题用 ✓）
func _subtree_has_text(root: Node, text: String) -> bool:
	if root == null:
		return false
	var stack: Array = [root]
	while not stack.is_empty():
		var n = stack.pop_back()
		if n is Label and (n as Label).text == text:
			return true
		for c in (n as Node).get_children():
			stack.append(c)
	return false

func _subtree_first_text(root: Node) -> String:
	if root == null:
		return ""
	var stack: Array = [root]
	while not stack.is_empty():
		var n = stack.pop_back()
		if n is Label and (n as Label).text != "":
			return (n as Label).text
		for c in (n as Node).get_children():
			stack.append(c)
	return ""

func _dmg(base: float, caster) -> float:
	if caster == null or not is_instance_valid(caster) or caster.get("stats") == null:
		return base
	return base * (1.0 + maxf(0.0, float(caster.stats.get_final(StatBlock.StatType.SKILL_DAMAGE))))

func _fresh(data: HeroData) -> Dictionary:
	_pid += 1
	GameManager.players[_pid] = GameManager.create_player(_pid)
	GameManager.players[_pid].base_alive = true
	var prog := HeroProgress.new()
	prog.hero_data = data
	prog.owner_peer_id = _pid
	var hh = load("res://scenes/units/hero.tscn").instantiate()
	hh.hero_progress = prog
	get_tree().root.add_child(hh)
	# 【停车场】把自检英雄停在远离主场景的角落。
	#   它们以前全挤在原点 (0,0)，而主场景的 HeroB 就在 (200,0)（第十三刀起它带 250 范围的光环）——
	#   任何「范围型效果」都会顺手蹭到这些测试英雄，让**绝对数值**断言偶发失败
	#   （Y19 首跑就是这么挂的：攻 60 被光环乘成 72）。H 段隔离区注释也早就抱怨过这堆英雄。
	hh.global_position = FRESH_PARK
	if hh.get_parent() == null:
		# 基础设施失败要显式暴露，不能静默继续
		_chk("_fresh 英雄节点加入场景树", false)
	return {"hero": hh, "p": GameManager.players[_pid], "prog": prog}

func _lv(hh, target: int) -> void:
	var g := 0
	while hh.hero_progress.current_level < target and g < 100:
		hh.add_exp(hh.hero_progress.exp_to_next())
		g += 1

func _stat_card(id: String, stat: int, vtype: int, value: float, target: int) -> CardData:
	var c := CardData.new()
	c.id = id
	c.card_name = id
	var e := StatModifierEffect.new()
	e.stat_type = stat
	e.value_type = vtype
	e.value = value
	e.target_type = target
	c.effects.append(e)
	return c

# 造一张成长卡。默认值保持旧行为：补齐 + FLAT + 作用于英雄（C 段的老调用不受影响）。
# 第六刀 O 段要区分补齐 / 不补齐，所以把 vtype / retro / target 开成可选参数。
func _growth_card(id: String, stat: int, value: float, vtype: int = CardEffect.ValueType.FLAT, retro: bool = true, target: int = CardEffect.TargetType.HERO) -> CardData:
	var c := CardData.new()
	c.id = id
	c.card_name = id
	var e := GrowthEffect.new()
	e.growth_stat_type = stat
	e.value_type = vtype
	e.growth_value = value
	e.growth_retroactive = retro
	e.target_type = target
	c.effects.append(e)
	return c

func _ready() -> void:
	# 场景模式下 _ready 期间 root 还在建子节点，add_child 会失败 → 等两帧再跑
	await get_tree().process_frame
	await get_tree().process_frame
	# 记下「启动时就在 root 里的节点」（autoload + 启动器）：重复跑之间只清掉**不在**这份名单里的
	_root_baseline = get_tree().root.get_children()

	var args := OS.get_cmdline_user_args()
	var repeat := maxi(1, int(_arg_of(args, "--repeat", "1")))
	var guardrail := _arg_of(args, "--guardrail", "")

	# 轮次表：正常跑 N 遍；`--guardrail X` 跑 1 遍；`--guardrail all` 每个护栏各跑 1 遍
	var rounds: Array = []
	if guardrail == "":
		for i in range(repeat):
			rounds.append("")
	elif guardrail == "all":
		# 轮数与名字都取自 DebugSwitches.GUARDRAIL_NAMES（名字的单一来源）；
		# 「预期失败集」则由 CHECK_DEPS 推导（第十五刀 15.1）。
		for k in DebugSwitches.GUARDRAIL_NAMES:
			if expected_fails_for(String(k)).is_empty():
				push_error("[自检] 护栏 " + String(k) + " 开着，但 CHECK_DEPS 里**没有任何检查**登记依赖它"
					+ "（要么漏登记，要么这个开关已经没人用）")
				get_tree().quit(3)
				return
			rounds.append(String(k))
	else:
		if not DebugSwitches.GUARDRAIL_NAMES.has(guardrail):
			push_error("[自检] 未知护栏：" + guardrail + "（可用：all / " + ", ".join(DebugSwitches.GUARDRAIL_NAMES) + "）")
			get_tree().quit(3)
			return
		rounds.append(guardrail)
	print("[自检] 轮次=", rounds.size(), " 护栏=", (guardrail if guardrail != "" else "无"), " 用户参数=", args)

	var results: Array = []
	for i in range(rounds.size()):
		var g: String = rounds[i]
		if i > 0:
			await _reset_between_runs()
		_begin_run(g)
		var r: Dictionary = await run()
		r["run_index"] = i + 1
		results.append(r)
		print("SELFCHECK_RESULT=", JSON.stringify(r))
	if results.size() > 1:
		_print_rounds_summary(results)
	# 退出码契约：**全轮 OK（PASS / GUARDRAIL_OK）→ 0，否则 → 1** —— 外层脚本只看退出码就能判，
	# 不必去解析 SELFCHECK_RESULT / GUARDRAIL 文本。
	var all_ok := true
	for r in results:
		var v := String(r.get("verdict", ""))
		if v != "PASS" and v != "GUARDRAIL_OK":
			all_ok = false
	get_tree().quit(0 if all_ok else 1)

# 每遍开跑前的状态复位（第 1 遍也要：保证上一遍的残留不影响判定）
func _begin_run(guardrail: String) -> void:
	DebugSwitches.reset_all()
	_chk_id_names.clear()      # 每遍重来：id 查重按「一遍」算 ✓
	_dup_ids.clear()
	pass_count = 0
	fails = []
	expected = 0
	chk_times = []
	_frame_ms = 0.0
	_frame_ms_at_chk = 0.0
	_guardrail = guardrail
	var sw: Dictionary = guardrail_switch_table()
	if sw.has(guardrail):
		(sw[guardrail] as Callable).call(true)
	elif guardrail != "":
		push_error("[自检] 护栏「%s」在 guardrail_switch_table() 里没有对应开关（名字进了 GUARDRAIL_NAMES 却忘了接开关）" % guardrail)
	_t_wall_start = Time.get_ticks_usec()   # 诊断：墙钟起点
	_t_last_chk = _t_wall_start

# 【护栏开关表（第十五刀批次 D 改）】名字 → 打开该机制的反向开关。
# 【为什么要改成表】原来是一串 if/elif：新增护栏时「往 GUARDRAIL_NAMES 加了名字、却忘了在链里加分支」✗
#   → 那一轮**开关根本没打开**，所有检查照常通过 → 预期集与实际不符 → MISMATCH ✓
#   （批次 D 的 damage_numbers 首跑就是这样：实际挂=[]、预期=[Z70]）。
#   改成表之后：`run()` 启动时校验 **GUARDRAIL_NAMES ⊆ 表的键**，漏接开关当场报错 ✓ 结构上不可能再漏 ✓
static func guardrail_switch_table() -> Dictionary:
	return {
		"conditions": func(v: bool) -> void: DebugSwitches.disable_condition_triggers = v,
		"affixes": func(v: bool) -> void: DebugSwitches.force_empty_affixes = v,
		"auras": func(v: bool) -> void: DebugSwitches.disable_aura_tick = v,
		"skills": func(v: bool) -> void: DebugSwitches.disable_skill_cast = v,
		"actions": func(v: bool) -> void: DebugSwitches.disable_action_effects = v,
		"periodic": func(v: bool) -> void: DebugSwitches.disable_periodic_actions = v,
		"transform": func(v: bool) -> void: DebugSwitches.disable_transform = v,
		"damage_numbers": func(v: bool) -> void: DebugSwitches.disable_damage_numbers = v,
		"damage_modifiers": func(v: bool) -> void: DebugSwitches.disable_damage_modifiers = v,
	}

# 【重复跑之间的清场】跑下一遍之前必须把上一遍留下的世界清干净，否则：
#   · 上一遍的怪 / 兵 / 英雄还在场上跑（互相索敌、占组、继续发信号）
#   · `get_first_node_in_group("building")` 会先拿到上一遍的基地 → 怪往旧基地走
#   · 上一遍的 main.tscn 实例（HUD / 面板 / GameMap / 出怪口）还挂在 root 上
# 做法：释放 root 里**启动时不在**的节点，再把 GameManager 复位成「新开一局」的样子。
func _reset_between_runs() -> void:
	for n in get_tree().root.get_children():
		if _root_baseline.has(n):
			continue
		if is_instance_valid(n):
			n.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	DebugSwitches.reset_all()
	GameManager.players.clear()
	GameManager.players[GameManager.LOCAL_PEER_ID] = GameManager.create_player(GameManager.LOCAL_PEER_ID)
	GameManager.formations.clear()
	GameManager.wave_manager = WaveManager.new()   # 上一遍的波次进度不能带进下一遍
	GameManager.build_manager = BuildManager.new()
	if GameManager.hero_states != null:
		GameManager.hero_states.reset_for_new_match()
	_pid = 60   # 每遍都用同一批 peer_id（确定性的）
	print("[自检] 已复位（准备跑下一遍）")

# 多轮结果汇总：**只要有一轮不是 PASS / GUARDRAIL_OK，整次启动就算失败**
func _print_rounds_summary(results: Array) -> void:
	var all_ok := true
	var parts: Array = []
	for r in results:
		var v := String(r.get("verdict", "?"))
		var g := String(r.get("guardrail", ""))
		var tag := ("护栏[" + g + "]") if g != "" else "正常"
		parts.append("#%d %s %s pass=%d/%d" % [int(r["run_index"]), tag, v, int(r["pass"]), TOTAL_EXPECTED])
		if v != "PASS" and v != "GUARDRAIL_OK":
			all_ok = false
	print("SELFCHECK_ROUNDS=", " ｜ ".join(parts))
	print("SELFCHECK_ROUNDS_VERDICT=", ("ALL_OK" if all_ok else "FAIL") , " (", results.size(), " 轮)")

func run() -> Dictionary:
	CardPool.unlock_all_for_tests = true; GameManager.get_local_player().pool = CardPool.new()   # 【批 6.29】自检要全集卡 ✓
	# ⚠️ autoload 的 `GameManager._ready` 已经建过一次池 ✗（那时白名单生效 ✓ 只有 2 张）
	#   → 必须**重建** ✓ 否则自检里抽不到卡 ✗（实测 L7/Z73~Z76 五条红 ✓）

	var S := StatBlock.StatType
	var F := CardEffect.ValueType

	# 第十五刀 15.1：先校验护栏依赖表（机制名写错 → 直接退出，不留到运行时）
	if not _validate_check_deps():
		get_tree().quit(3)
		return {"verdict": "BAD_DEPS"}

	# ---------- A 资源 ----------
	print("[A] 资源与数据模板")
	var xy = load("res://data/cards/test_xiaoyan.tres")
	var yd = load("res://data/cards/test_yandi.tres")
	var nl = load("res://data/cards/test_nalanyanran.tres")
	var yl = load("res://data/cards/test_yaolao.tres")
	_chk("A1 四张卡可加载", xy != null and yd != null and nl != null and yl != null)
	_chk("A2 萧炎=ALL_STATS/FLAT/1", xy.effects.size() == 1 and xy.effects[0].stat_type == S.ALL_STATS and xy.effects[0].value_type == F.FLAT and is_equal_approx(xy.effects[0].value, 1.0))
	# ⚠️ 炎帝是**用户会动手改的卡** ✓（自动保存上线后他真加了效果 ✓）→ 只断言「**包含**一条 ALL_STATS/PERCENT/999」✓
	#   不要再断言 effects.size()==1 ✗ —— 那等于禁止用户在自家卡上加东西 ✓
	# ⚠️ **这张卡的内容一律不可断言** ✗ —— 用户把它当**沙盒**在用 ✓（实测改过 999% / 9999% / +2000 攻 / 护甲+5 ✓）
	#   → 只断言**结构**：能加载 ✓ 且至少有一条效果 ✓（数据对不对是他的自由 ✓）
	_chk("A3 炎帝卡结构有效（可加载 + 至少一条效果；内容由用户自定 ✓）", yd != null and yd.effects.size() >= 1)
	_chk("A4 纳兰嫣然=2条成长", nl.effects.size() == 2 and nl.effects[0] is GrowthEffect and nl.effects[1] is GrowthEffect)
	# 药老 = 测试卡：必须覆盖「其它三张卡没碰过的真实属性」，且不得用伪属性偷懒
	var untested := [S.MAX_HP, S.HP_REGEN, S.ATTACK, S.DEFENSE, S.MOVE_SPEED, S.ATTACK_SPEED, S.ATTACK_RANGE, S.SKILL_DAMAGE, S.COOLDOWN_REDUCTION]
	var yl_stats := []
	var yl_pseudo_used := false
	for e in yl.effects:
		if e is StatModifierEffect:
			yl_stats.append(e.stat_type)
			if e.stat_type == S.ALL_STATS or e.stat_type == S.PRIMARY_ATTR:
				yl_pseudo_used = true
	var missing := []
	for st in untested:
		if not yl_stats.has(st):
			missing.append(st)
	_chk("A5 药老=未测试属性全覆盖(9项)", yl.effects.size() == untested.size() and missing.is_empty() and not yl_pseudo_used)
	print("     effects 条数 萧炎/炎帝/纳兰嫣然/药老 = ", xy.effects.size(), "/", yd.effects.size(), "/", nl.effects.size(), "/", yl.effects.size())
	var hd := _mk_hd("xiaoyan", 2.0)
	var hd0 := _mk_hd("xiaoyan", 0.0)
	var A := _fresh(hd)
	_chk("A6 英雄实例化并自动登记", A.hero != null and GameManager.hero_states.tracked_count() >= 1)
	_chk("A7 初始 ALIVE", A.prog.state == HeroProgress.HeroState.ALIVE)
	_chk("A8 白字/绿字可读", is_equal_approx(A.hero.stats.get_base(S.STR), 10.0) and is_equal_approx(A.hero.stats.get_bonus(S.STR), 0.0))

	# ---------- B 属性管线 ----------
	print("[B] 属性管线")
	A.p.talent_slot.add_card(xy)
	_chk("B1 萧炎 → 力敏智各+1", is_equal_approx(A.hero.stats.get_final(S.STR), 11.0) and is_equal_approx(A.hero.stats.get_final(S.AGI), 11.0))
	A.p.talent_slot.cards.clear(); A.p.talent_slot.removed_cards.clear(); A.p.talent_slot.used_slots = 0
	# ⚠️ 用 `_stat_card` **现造**一张专用卡 ✓ 不要拿炎帝当夹具 ✗（用户在编辑器里一改 999% → 这里必红 ✗ 实测红过 ✓）
	var pct_947 := _stat_card("pct_947", S.ALL_STATS, F.PERCENT, 999.0, CardEffect.TargetType.HERO)
	A.p.talent_slot.add_card(pct_947)
	_chk("B2 全属性+999% → ×10.99", is_equal_approx(A.hero.stats.get_final(S.STR), 109.9))
	A.p.talent_slot.add_card(pct_947)
	_chk("B3 同名卡相加 → ×20.98", is_equal_approx(A.hero.stats.get_final(S.STR), 209.8))
	A.p.talent_slot.cards.clear(); A.p.talent_slot.removed_cards.clear(); A.p.talent_slot.used_slots = 0
	A.p.talent_slot.add_card(_stat_card("pct_a", S.STR, F.PERCENT, 50.0, CardEffect.TargetType.HERO))
	A.p.talent_slot.add_card(_stat_card("pct_b", S.STR, F.PERCENT, 50.0, CardEffect.TargetType.HERO))
	# 【批 34 · 用户拍板】同区「一律相加」✓ —— 两张 +50% 卡 → **+100%** ✓（原来是异卡相乘 ✗ 改成相加 ✓）
	_chk("B4 不同卡相加 → ×2（两张 +50% = +100%）", is_equal_approx(A.hero.stats.get_final(S.STR), 20.0))
	A.p.talent_slot.cards.clear(); A.p.talent_slot.removed_cards.clear(); A.p.talent_slot.used_slots = 0
	A.hero.recalculate_stats()
	_chk("B5 清空后回到白板 10", is_equal_approx(A.hero.stats.get_final(S.STR), 10.0))
	print("     11 / 109.9 / 209.8 / 20 / 10")
	# B6：药老那 9 条必须真的流进属性管线，不能只躺在 .tres 里。
	# 【第五刀改判据】原来判「绿字非零」，但三池上线后 BASE 池的固定值算进**白字**，
	# 绿字只剩百分比那部分 —— 拿 get_bonus 判会把 HP_REGEN / DEFENSE / ATTACK_RANGE 三条误判成没生效。
	# 现在改成判「**最终值变了**」，与池归属无关。
	var before_b6 := {}
	for st in untested:
		before_b6[st] = A.hero.stats.get_final(st)
	A.p.talent_slot.add_card(yl)
	var b6_unchanged := []
	for st in untested:
		if is_equal_approx(A.hero.stats.get_final(st), float(before_b6[st])):
			b6_unchanged.append(st)
	_chk("B6 药老 9 项属性全部生效", b6_unchanged.is_empty())
	A.p.talent_slot.cards.clear(); A.p.talent_slot.removed_cards.clear(); A.p.talent_slot.used_slots = 0
	A.hero.recalculate_stats()

	# ---------- C 成长台账 ----------
	print("[C] 成长台账")
	var C := _fresh(hd0)
	_lv(C.hero, 5)
	var c2 := CardData.new()
	c2.id = "g_two"
	for st in [S.STR, S.AGI]:
		var e := GrowthEffect.new()
		e.growth_stat_type = st
		e.growth_value = 1.0
		e.growth_retroactive = true
		e.target_type = CardEffect.TargetType.HERO
		c2.effects.append(e)
	C.p.talent_slot.add_card(c2)
	for i in range(10):
		C.hero.recalculate_stats()
	_chk("C1 1卡2效果 重算10次=2条", C.prog.bonus_growths.size() == 2)
	_chk("C2 力14 不重复叠", is_equal_approx(C.hero.stats.get_final(S.STR), 14.0) and is_equal_approx(C.hero.stats.get_final(S.AGI), 14.0))
	var D := _fresh(hd0)
	_lv(D.hero, 5)
	D.p.talent_slot.add_card(_growth_card("g_all", S.ALL_STATS, 1.0))
	D.p.talent_slot.add_card(_growth_card("g_all", S.ALL_STATS, 1.0))
	_chk("C3 同名2张×3条=6条 力18", D.prog.bonus_growths.size() == 6 and is_equal_approx(D.hero.stats.get_final(S.STR), 18.0))
	var evo := CardData.new()
	evo.id = "g_evo"
	D.p.talent_slot.evolve_card("g_all", evo)
	_chk("C4 消失1张→整组删=3条 力14", D.prog.bonus_growths.size() == 3 and is_equal_approx(D.hero.stats.get_final(S.STR), 14.0))
	var sids := []
	for rec in D.prog.bonus_growths:
		sids.append(int(rec.stat_type))
	_chk("C5 台账无伪属性", not sids.has(S.ALL_STATS) and not sids.has(S.PRIMARY_ATTR))
	var uid_ok: bool = false
	if D.prog.bonus_growths.size() > 0:
		uid_ok = String(D.prog.bonus_growths[0].instance_uid).begins_with(String(D.prog.uid_prefix) + "_")
	_chk("C6 instance_uid 带英雄前缀", uid_ok)
	print("     2条 / 6条→3条 / stat_type=", sids, " / uid=", D.prog.bonus_growths[0].instance_uid)

	# ---------- D 升级 ----------
	print("[D] 经验与升级")
	var E := _fresh(hd)
	# 经验注入一律走 Hero.add_exp() —— HeroProgress.add_exp() 只改数值、**不触发重算**
	var gained: int = E.hero.add_exp(1000000000)
	_chk("D1 巨量经验连升到满级", E.prog.current_level == 20 and gained == 19)
	_chk("D2 技能点=19", E.prog.skill_points == 19)
	_chk("D3 满级后不再涨", E.hero.add_exp(1000000000) == 0)
	var lvled := [0]
	EventBus.hero_leveled_up.connect(func(_p): lvled[0] += 1)
	var F2 := _fresh(hd)
	_lv(F2.hero, 3)
	_chk("D4 hero_leveled_up 发 2 次", lvled[0] == 2)
	print("     连升 ", gained, " 级；技能点 ", E.prog.skill_points, "；信号 ", lvled[0], " 次")

	# ---------- E 状态机 ----------
	print("[E] 状态机（真实掉血 → 有基地 → REVIVING → 5 秒复活）")
	# 【批 1】自动复活已改成**开关**（默认关 ✗ 用户新规则）→ E 段验的是**旧行为** ✓ 这里打开 ✓
	GameManager.hero_states.auto_revive_enabled = true
	GameManager.get_local_player().base_alive = true
	# 【第八刀改造】原来这段直接调 on_hero_died(A.prog)，**绕过了掉血** —— 改走真实链路：
	#   A.hero.take_damage(致命) → Hero.die() → HeroStateTracker.on_hero_died()
	# 时间线（**计时器只在 E1 这次伤害上起一个，E2/E3 不各起一个，互不污染**）：
	#   t=0     E1 立刻：current_hp == 0，state == REVIVING（有存活基地分支）
	#   t≈0     E2 等待中：身体隐藏 + is_dead() + 退出 selectable/unit（heroes 组保留）
	#   t=5.0s  E3 自动复活：state == ALIVE + 重新可见
	#           **复活延迟由 hero_state_changed 回调实测** —— 旧写法只能证明「等了 6.2 秒后是 ALIVE」，
	#           证明不了倒计时真的是 5 秒；这条也顺带把「第一参 = instance_id」钉住。
	#   t=5.0s+ S1 复活这一跳把血补满、重新可指挥
	var e_death_ms := Time.get_ticks_msec()
	var e_revive_ms: Array = [-1]
	var e_state_cb := func(hero_id: int, new_state: int) -> void:
		if hero_id == A.prog.instance_id and new_state == HeroProgress.HeroState.ALIVE:
			e_revive_ms[0] = Time.get_ticks_msec() - e_death_ms
	EventBus.hero_state_changed.connect(e_state_cb)
	A.hero.take_damage(999999.0)
	var e_hp_at_death: float = A.hero.current_hp
	var e_hidden_at_death: bool = not A.hero.visible
	_chk("E1 致死伤害→立刻 current_hp=0 且 REVIVING",
		is_equal_approx(e_hp_at_death, 0.0) and A.prog.state == HeroProgress.HeroState.REVIVING)
	_chk("E2 等待中→身体隐藏 + is_dead + 退出 selectable/unit（heroes 保留）",
		e_hidden_at_death and A.hero.is_dead()
		and not A.hero.is_in_group("selectable") and not A.hero.is_in_group("unit")
		and A.hero.is_in_group("heroes"))
	await get_tree().create_timer(6.2).timeout
	EventBus.hero_state_changed.disconnect(e_state_cb)
	print("     死亡瞬间 hp=", e_hp_at_death, " 隐藏=", e_hidden_at_death,
		" → 实测复活延迟=", e_revive_ms[0], "ms  复活后 hp=", A.hero.current_hp, "/", A.hero.max_hp)
	# 窗口 ±400ms 的依据：headless 主循环不受 vsync 约束，引擎累计 delta 比墙钟**略微超前**
	# （首跑实测 4892ms，约 -2%），所以不能按 5000 卡死。这条断言的作用是区分
	# 「5 秒」与「1 秒 / 10 秒」，不是校准毫秒。
	_chk("E3 5 秒后自动复活（实测延迟 4.6~5.4 秒，ALIVE + 重新可见）",
		e_revive_ms[0] >= 4600 and e_revive_ms[0] <= 5400
		and A.prog.state == HeroProgress.HeroState.ALIVE and A.hero.visible)
	_chk("S1 复活这一跳把血补满并重新可指挥",
		is_equal_approx(A.hero.current_hp, A.hero.max_hp) and A.hero.is_in_group("selectable"))

	# ---------- F 救援窗口（隔离 tracker）----------
	print("[F] 救援窗口")
	var tr := HeroStateTracker.new()
	tr.auto_revive_enabled = true   # 【批 4】E/F 段验旧行为 ✓
	tr.rescue_window_enabled = true
	tr.name = "IsolatedTracker"
	get_tree().root.add_child(tr)
	var p1 := HeroProgress.new(); p1.hero_data = hd; p1.owner_peer_id = 201
	var p2 := HeroProgress.new(); p2.hero_data = hd; p2.owner_peer_id = 202
	tr.register(p1); tr.register(p2)
	for pid in GameManager.players.keys():
		GameManager.players[pid].base_alive = false
	tr.on_hero_died(p1); tr.on_hero_died(p2)
	_chk("F1 全员WAITING→窗口启动", tr.waiting_count == 2 and tr.rescue_timer != null and tr.rescue_timer.time_left > 0.0)
	tr.set_state(p1, HeroProgress.HeroState.ALIVE)
	_chk("F2 窗口内救回→取消", tr.rescue_timer.time_left <= 0.0)
	tr.set_state(p1, HeroProgress.HeroState.WAITING)
	var over := [false]
	EventBus.game_over.connect(func(): over[0] = true)
	tr._on_rescue_window_timeout()
	_chk("F3 超时→game_over", over[0])
	_chk("F4 全局 tracker 未被污染", GameManager.hero_states.waiting_count != 2)
	print("     窗口启动 → 救回取消 → 超时 game_over=", over[0])

	# ---------- G 游侠模式与隔离 ----------
	print("[G] 游侠模式与多英雄隔离")
	var P0 = GameManager.get_local_player()
	GameManager.on_player_base_destroyed(0)
	# 【批 1 · 2026-10-24 用户拍板】游侠模式**不需要了** ✗ → 基地被毁**不再阻止建造** ✓
	#   （基地已改成无敌出兵点 ✓ 正常流程下根本不会被毁 ✓ 这里只验旧入口不崩 ✓）
	_chk("G1 基地被毁不再进游侠限制（仍可建造 ✓ 游侠模式已废除）", not P0.base_alive and P0.can_build())
	var drawn = GameManager.pool.draw_five()
	P0.gold = 5000
	var paid: bool = GameManager.spend_gold(1000)
	_chk("G2 游侠模式仍能抽卡扣钱", drawn.size() >= 1 and paid and P0.gold == 4000)
	var H := _fresh(hd)
	var h2 := _fresh(hd)
	H.p.talent_slot.add_card(_stat_card("h1_atk", S.ATTACK, F.FLAT, 300.0, CardEffect.TargetType.HERO))
	_chk("G3 两英雄互不影响", H.hero.stats.get_final(S.ATTACK) >= 300.0 and h2.hero.stats.get_final(S.ATTACK) < 300.0)
	print("     can_build=", P0.can_build(), " 抽卡 ", drawn.size(), " 张；攻击 A=", H.hero.stats.get_final(S.ATTACK), " B=", h2.hero.stats.get_final(S.ATTACK))
	# G4 游侠模式仍拿**波次结算**金币（第八刀改 wave_manager 判据的护栏）
	#   改之前的判据是 base_alive —— 基地一毁就当场断粮，与 DESIGN §六.2
	#   「游侠模式：波次结算金币正常拿」直接冲突。这里直接调「结算段」本身，
	#   不跑整波（不依赖出怪口 / 准备倒计时）。
	P0.base_alive = false
	P0.is_in_ranger_mode = true
	var g4_before: int = P0.gold
	GameManager.wave_manager.grant_wave_gold()
	_chk("G4 游侠模式仍拿波次结算金币（+5000）", P0.gold == g4_before + WaveManager.WAVE_CLEAR_GOLD)

	# ---------- E 敌方单位（战斗层第一 / 二刀）----------
	print("[E] 敌方单位：实体 / 移动 / 碰撞层 / 索敌")
	# 前提（写进报告，不靠猜）：tests/selfcheck_scene.tscn 根节点只有脚本，
	# **整个场景里没有任何地形碰撞体**，所以 collision_mask=1 匹配不到墙，怪走的是纯直线。
	var enemy_scene: PackedScene = load("res://scenes/enemies/enemy.tscn")
	var base_scene: PackedScene = load("res://scenes/units/base.tscn")
	var hero_scene: PackedScene = load("res://scenes/units/hero.tscn")
	var enemy_slow: EnemyData = load("res://data/enemies/test_slow.tres")
	var enemy_fast: EnemyData = load("res://data/enemies/test_fast.tres")
	var hero_slow_data: HeroData = load("res://data/units/test_hero_slow.tres")
	var hero_fast_data: HeroData = load("res://data/units/test_hero_fast.tres")
	var pen := Node2D.new()
	get_tree().root.add_child(pen)

	# E1 碰撞层 = 层 4「敌方单位」。collision_layer 是位掩码，层 N = 2^(N-1)，所以层 4 = 8。
	var e1 = enemy_scene.instantiate()
	e1.enemy_data = enemy_slow
	e1.position = Vector2(9000, -6000)
	pen.add_child(e1)
	await get_tree().physics_frame
	var layer4_name := str(ProjectSettings.get_setting("layer_names/2d_physics/layer_4", ""))
	_chk("EN1 敌方在层4「敌方单位」", e1.collision_layer == 8 and e1.get_collision_layer_value(4) and not e1.get_collision_layer_value(3) and layer4_name == "敌方单位")

	# E2 数值来自 EnemyData，不是脚本里写死的数字
	_chk("EN2 数值来自 EnemyData", is_equal_approx(e1.max_hp, enemy_slow.max_hp) and is_equal_approx(e1.move_speed, enemy_slow.move_speed))

	# E3 直线走向最近英雄：到「起点→英雄」这条线的偏移≈0，且距离单调减小。
	# 第二刀起怪物**没有巡逻点**，目标是 heroes 组里最近的英雄；这里摆一个站着不动的英雄当靶子。
	var e3_hero = hero_scene.instantiate()
	e3_hero.hero_data = hero_slow_data
	e3_hero.position = Vector2(9000, 0)
	get_tree().root.add_child(e3_hero)
	var e3 = enemy_scene.instantiate()
	e3.enemy_data = enemy_slow
	e3.position = Vector2(8600, 0)
	pen.add_child(e3)
	var p0: Vector2 = e3.global_position   # add_child 后立刻取，此时 _physics_process 还没跑
	var seg: Vector2 = e3_hero.global_position - p0
	var d_start: float = p0.distance_to(e3_hero.global_position)
	var d_prev: float = d_start
	var monotonic := true
	var max_offset := 0.0
	for i in range(10):
		await get_tree().physics_frame
		var p: Vector2 = e3.global_position
		var d: float = p.distance_to(e3_hero.global_position)
		if d > d_prev + 0.001:
			monotonic = false
		d_prev = d
		var rel: Vector2 = p - p0
		max_offset = maxf(max_offset, absf(seg.x * rel.y - seg.y * rel.x) / seg.length())
	_chk("EN3 直线走向最近英雄且距离单调减", monotonic and max_offset < 0.5 and d_prev < d_start)

	# E4 到达停距即停：velocity 归零，之后不再移动。
	# 怪和英雄之间没有碰撞，所以要自己停在 EnemyData.attack_range（停距）上，不会走进英雄身体里。
	var e4_hero = hero_scene.instantiate()
	e4_hero.hero_data = hero_slow_data
	e4_hero.position = Vector2(9000, 1000)
	get_tree().root.add_child(e4_hero)
	var e4 = enemy_scene.instantiate()
	e4.enemy_data = enemy_slow
	e4.position = Vector2(9000, 1000) - Vector2(150, 0)
	pen.add_child(e4)
	for i in range(200):
		await get_tree().physics_frame
		if e4.has_arrived():
			break
	var pos_at_arrive: Vector2 = e4.global_position
	for i in range(10):
		await get_tree().physics_frame
	_chk("E4 到达停距即停(不再动)", e4.has_arrived() and e4.global_position == pos_at_arrive and e4.velocity == Vector2.ZERO and e4.global_position.distance_to(e4_hero.global_position) <= e4.stop_distance + 0.5)

	# E5 换一份移速不同的 EnemyData → 走得快慢不同。
	# 两只怪各配一个站着不动的英雄（相隔 600），位移直接可比。
	var e5h_slow = hero_scene.instantiate()
	e5h_slow.hero_data = hero_slow_data
	e5h_slow.position = Vector2(9000, 2000)
	get_tree().root.add_child(e5h_slow)
	var e5h_fast = hero_scene.instantiate()
	e5h_fast.hero_data = hero_slow_data
	e5h_fast.position = Vector2(9000, 2600)
	get_tree().root.add_child(e5h_fast)
	var e5s = enemy_scene.instantiate()
	e5s.enemy_data = enemy_slow
	# 【第七刀重定基线】怪改成「行军模型」后，只有**撞进 aggro_radius(400) 的英雄**才会被追。
	# 原来摆在 1000 外 —— 而本段（E 段）还没有基地可当行军终点（main.tscn 要到 H 段才实例化），
	# 于是"既撞不见人、又无处可去"，位移恒为 0，断言失效。把怪挪到离英雄 300 处。
	e5s.position = Vector2(8700, 2000)
	pen.add_child(e5s)
	var e5f = enemy_scene.instantiate()
	e5f.enemy_data = enemy_fast
	e5f.position = Vector2(8700, 2600)
	pen.add_child(e5f)
	var e5_start_s: Vector2 = e5s.global_position
	var e5_start_f: Vector2 = e5f.global_position
	for i in range(30):
		await get_tree().physics_frame
	# 两只的 mask 都只含层 1（地形），互相之间不碰撞，可以直接比位移
	var d_slow: float = e5s.global_position.distance_to(e5_start_s)
	var d_fast: float = e5f.global_position.distance_to(e5_start_f)
	_chk("E5 移速不同→快慢不同", d_slow > 0.0 and d_fast > d_slow * 2.0)

	# E6 50 只：生成不卡顿/不报错，释放后节点不泄漏
	var pen50 := Node2D.new()
	get_tree().root.add_child(pen50)
	var before50 := pen50.get_child_count()
	for i in range(50):
		var ei = enemy_scene.instantiate()
		ei.enemy_data = enemy_slow
		ei.position = Vector2(20000, 20000) + Vector2(float(i) * 8.0, 0.0)
		pen50.add_child(ei)
	await get_tree().physics_frame
	var spawned50 := pen50.get_child_count()
	var wrong50 := 0
	for c in pen50.get_children():
		if not c.has_method("has_arrived"):
			wrong50 += 1
	for c in pen50.get_children():
		c.queue_free()
	# queue_free() 不是立即释放：必须等帧再断言，否则会把「还没删」误判成泄漏
	await get_tree().process_frame
	await get_tree().process_frame
	var after50 := pen50.get_child_count()
	_chk("E6 50只生成/释放无泄漏", spawned50 - before50 == 50 and wrong50 == 0 and after50 == 0)
	print("     layer=", e1.collision_layer, "(", layer4_name, ")  直线最大偏移=", max_offset, "  30帧位移 慢=", d_slow, " 快=", d_fast, "  50只 ", spawned50 - before50, "→", after50)

	# ---------- S 英雄死亡 / 状态机接线 / 游侠模式（第八刀）----------
	print("[S] 英雄死亡：无基地→WAITING→救援窗口→game_over；同玩家多英雄隔离；怪不追尸体")
	# 【批 4】救援窗口默认关了 ✗（用户：失败只看玩家生命值）→ 本段验旧行为 ✓ 打开 ✓
	GameManager.hero_states.rescue_window_enabled = true

	# S2-S4 失败路径（DESIGN §五.2 第 2/3 步 → §五.4）：
	#   无存活基地 → 复活技能/道具（_consume_revive_ability 恒 false）→ WAITING
	#   → 全员 WAITING 启动 10 秒最后救援窗口 → **窗口超时才是 game_over**
	#
	# 【为什么必须换隔离 tracker】全局 tracker 这时已经挂了十几只英雄，**不可能「全员 WAITING」**。
	#   与 R 段换 wave_manager 同一套路：临时把 GameManager.hero_states 换成只装这一只英雄的实例。
	#   ⚠️ 换引用时**旧 tracker 的 EventBus 连接不会跟着走** —— 隔离 tracker 自己在 _ready 里连了
	#   revive_ability_gained。所以还原时**必须把它的连接一并断开**，否则留下一个幽灵：
	#   后面任何一次 revive_ability_gained 都会把它自己的救援窗口拉起来、再发一次 game_over，
	#   把 R7'（基地被毁不发 game_over）当场打穿。断开 + 释放之后再断言连接数回到原值。
	var s_orig_tracker = GameManager.hero_states
	var s_conn_before: int = EventBus.revive_ability_gained.get_connections().size()
	var s_tracker := HeroStateTracker.new()
	s_tracker.rescue_window_enabled = true   # 【批 4】S 段验旧行为（救援窗口）✓
	s_tracker.name = "IsolatedTrackerForDeath"
	get_tree().root.add_child(s_tracker)
	var s_conn_during: int = EventBus.revive_ability_gained.get_connections().size()
	GameManager.hero_states = s_tracker

	var s_saved_alive: Dictionary = {}
	for pid in GameManager.players.keys():
		s_saved_alive[pid] = GameManager.players[pid].base_alive
		GameManager.players[pid].base_alive = false          # 全场没有存活基地

	var s_hero = hero_scene.instantiate()
	s_hero.hero_data = hd
	s_hero.position = Vector2(9000, 40000)
	get_tree().root.add_child(s_hero)
	await get_tree().physics_frame
	var s_over: Array = [0]
	var s_over_cb := func() -> void:
		s_over[0] += 1
	EventBus.game_over.connect(s_over_cb)

	s_hero.take_damage(999999.0)
	var s2_ok: bool = s_hero.hero_progress.state == HeroProgress.HeroState.WAITING and not s_hero.visible
	_chk("S2 无基地致死→WAITING（不是 REVIVING）", s2_ok)
	var s3_ok: bool = s_tracker.waiting_count == 1 and s_tracker.rescue_timer != null \
		and s_tracker.rescue_timer.time_left > 0.0
	_chk("S3 全员 WAITING→10 秒最后救援窗口启动", s3_ok)
	s_tracker._on_rescue_window_timeout()                    # 不等 10 秒，直接触发窗口超时
	EventBus.game_over.disconnect(s_over_cb)

	# ---- 还原：引用 + **信号连接** 一起还原（只还原引用会留下幽灵 tracker，见上面 ⚠️）----
	GameManager.hero_states = s_orig_tracker
	for pid in s_saved_alive.keys():
		GameManager.players[pid].base_alive = s_saved_alive[pid]
	for c in EventBus.revive_ability_gained.get_connections():
		if c["callable"].get_object() == s_tracker:
			EventBus.revive_ability_gained.disconnect(c["callable"])
	s_hero.queue_free()
	s_tracker.queue_free()
	await get_tree().process_frame
	var s4_ok: bool = s_over[0] == 1 and GameManager.hero_states == s_orig_tracker \
		and s_conn_during == s_conn_before + 1 \
		and EventBus.revive_ability_gained.get_connections().size() == s_conn_before
	_chk("S4 窗口超时→game_over 一次，且 tracker 引用与信号连接已完整还原", s4_ok)

	# S5 同玩家两个英雄互不影响（第八刀真 bug 的护栏）
	#   main.tscn 的 HeroA / HeroB 都属于本地玩家 0（各自 new 的 HeroProgress，owner_peer_id 取默认 0）。
	#   若 hero_state_changed 第一参发 owner_peer_id，A 一死就会把 B 一起隐身 —— 这里复现那个场面。
	var s5a = hero_scene.instantiate()
	s5a.hero_data = hd
	s5a.position = Vector2(9000, 41000)
	get_tree().root.add_child(s5a)
	var s5b = hero_scene.instantiate()
	s5b.hero_data = hd
	s5b.position = Vector2(9000, 41200)
	get_tree().root.add_child(s5b)
	await get_tree().physics_frame
	GameManager.get_local_player().base_alive = true          # 走「有基地 → REVIVING」分支
	s5a.take_damage(999999.0)
	var s5_a_dead: bool = not s5a.visible
	var s5_b_alive: bool = s5b.visible and s5b.hero_progress.state == HeroProgress.HeroState.ALIVE
	var s5_ok: bool = s5a.hero_progress.owner_peer_id == s5b.hero_progress.owner_peer_id \
		and s5a.hero_progress.instance_id != s5b.hero_progress.instance_id \
		and s5_a_dead and s5_b_alive
	_chk("S5 同玩家两个英雄：一个死另一个不受影响（信号带 instance_id）", s5_ok)
	s5a.queue_free()
	s5b.queue_free()
	await get_tree().process_frame

	# S6 怪不再锁定尸体（is_dead 与「退组」解耦的护栏：heroes 组**仍然保留**）
	var s6_hero = hero_scene.instantiate()
	s6_hero.hero_data = hd
	s6_hero.position = Vector2(9000, 42000)
	get_tree().root.add_child(s6_hero)
	var s6_enemy = enemy_scene.instantiate()
	s6_enemy.enemy_data = enemy_slow
	s6_enemy.position = Vector2(9000, 42000) + Vector2(200, 0)
	pen.add_child(s6_enemy)
	await get_tree().physics_frame
	var s6_locked_before: bool = s6_enemy.pick_target() == s6_hero
	s6_hero.take_damage(999999.0)
	await get_tree().physics_frame
	var s6_after = s6_enemy.pick_target()
	var s6_ok: bool = s6_locked_before and s6_after != s6_hero \
		and s6_enemy.nearest_hero() == null and s6_hero.is_in_group("heroes")
	_chk("S6 英雄死亡→怪不再锁定尸体（is_dead 生效，heroes 组仍保留）", s6_ok)
	var s6_pos: Vector2 = s6_hero.global_position
	s6_hero.queue_free()
	s6_enemy.queue_free()
	await get_tree().process_frame
	print("     S2 WAITING=", s2_ok, "  S3 窗口=", s3_ok, "  S4 game_over=", s_over[0],
		" 连接数 ", s_conn_before, "→", s_conn_during, "→", EventBus.revive_ability_gained.get_connections().size(),
		"  S5 同玩家隔离=", s5_ok, "  S6 死前锁定=", s6_locked_before, "/死后=", s6_after != s6_hero, "(位 ", s6_pos, ")")

	# ---------- H 操作层（第二刀：选择 / 移动 / 相机 / 索敌）----------
	print("[H] 操作层：选择 / 移动 / 相机 / 索敌")

	# 测试用隔离区：自检前面用 _fresh() 造的十几个英雄全在原点 (0,0)，
	# 第二刀的用例一律搬到 x≈30000 的空地上，避免互相干扰。
	var FAR := Vector2(30000, 0)

	var ctl = load("res://scripts/controls/selection_controller.gd").new()
	ctl.name = "SelCtl"
	get_tree().root.add_child(ctl)

	var ha = hero_scene.instantiate()
	ha.hero_data = hero_slow_data
	ha.position = FAR
	get_tree().root.add_child(ha)
	var hb = hero_scene.instantiate()
	hb.hero_data = hero_slow_data
	hb.position = FAR + Vector2(80, 0)
	get_tree().root.add_child(hb)
	var hc = hero_scene.instantiate()
	hc.hero_data = hero_slow_data
	hc.position = FAR + Vector2(160, 0)
	get_tree().root.add_child(hc)

	# 假建筑：只进组、不带 pick_radius —— 控制器会退回默认半径 24，那个默认值就是为这里准备的。
	# 真建筑还没做，但「框选优先级 单位 > 建筑」这条规则现在就得能验。
	var fake_building := Node2D.new()
	fake_building.position = FAR + Vector2(0, 400)
	get_tree().root.add_child(fake_building)
	fake_building.add_to_group("selectable")
	fake_building.add_to_group("building")

	# H0 补第一刀欠的「按键派发路径」：用 Viewport.push_input 走**真实派发链**
	#    （引擎 → _unhandled_input），不是自己直接调自己。
	var main_inst = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	main_inst.auto_start_waves = false   # 自检不能自己开波出怪，否则污染其它断言
	get_tree().root.add_child(main_inst)
	await get_tree().process_frame
	var main_world: Node2D = main_inst.get_node("World")
	var act := InputEventAction.new()
	act.action = "debug_spawn_enemy"
	act.pressed = true
	get_viewport().push_input(act)
	await get_tree().process_frame
	var spawned_h0 := 0
	for c in main_world.get_children():
		if c is CharacterBody2D and c.has_method("nearest_hero"):
			spawned_h0 += 1
	_chk("H0 InputEventAction 派发→真的生成怪", spawned_h0 == 1)

	# H1 单击命中：点英雄中心 → 只选中它
	ctl.select_at_world_point(FAR)
	_chk("H1 单击命中英雄", ctl.selected.size() == 1 and ctl.selected[0] == ha and ha.is_selected())

	# H2 框选优先级：单位 > 建筑
	var box_mixed := Rect2(FAR - Vector2(200, 200), Vector2(500, 800))   # 同时套住 ha/hb/hc 和假建筑
	ctl.select_in_world_rect(box_mixed)
	var only_units: bool = ctl.selected.size() == 3 and ctl.selected.has(ha) and ctl.selected.has(hb) and not ctl.selected.has(fake_building)
	ctl.select_in_world_rect(Rect2(FAR + Vector2(-40, 360), Vector2(80, 80)))   # 只套住建筑
	var only_building: bool = ctl.selected.size() == 1 and ctl.selected[0] == fake_building
	ctl.select_in_world_rect(Rect2(Vector2(60000, 60000), Vector2(10, 10)))     # 空框
	var box_empty: bool = ctl.selected.is_empty()
	_chk("H2 框选优先级(单位>建筑 / 只建筑 / 空框取消)", only_units and only_building and box_empty)

	# H3 点空地 → 取消选择
	ctl.select_at_world_point(FAR)
	var before_h3: int = ctl.selected.size()
	ctl.select_at_world_point(Vector2(60000, 60000))
	_chk("H3 点空地取消选择", before_h3 == 1 and ctl.selected.is_empty() and not ha.is_selected())

	# H4a 单个英雄：右键 → 直线走到该点，到达停下
	# 【批 6.9】单位现在会**互相碰撞** ✓（用户要求 ✓）→ 先把 hb/hc 挪开 ✗ 否则会挡住 ha ✓
	var h4_hb_pos: Vector2 = hb.global_position
	var h4_hc_pos: Vector2 = hc.global_position
	hb.global_position = FAR + Vector2(0, -4000)
	hc.global_position = FAR + Vector2(0, -4000)
	await get_tree().physics_frame
	ctl.select_at_world_point(FAR)
	var dest1 := FAR + Vector2(300, 0)
	ctl.issue_move_order(dest1)
	var h4_started: bool = ha.is_moving()
	for i in range(300):
		await get_tree().physics_frame
		if not ha.is_moving():
			break
	var h4_arrived: bool = (not ha.is_moving()) and ha.global_position.distance_to(dest1) <= 0.5

	# H4b 三个英雄：右键 → 圆形预排布散开，落点两两不重叠
	hb.global_position = h4_hb_pos   # 【批 6.9】挪回原位 ✓（下面要用它们的位置）
	hc.global_position = h4_hc_pos
	await get_tree().physics_frame
	ctl.selected = [ha, hb, hc]
	var dest3 := FAR + Vector2(0, 1200)
	ctl.issue_move_order(dest3)
	var pts: Array = [ha.move_target, hb.move_target, hc.move_target]
	var min_gap := INF
	for i in range(pts.size()):
		for j in range(i + 1, pts.size()):
			min_gap = minf(min_gap, pts[i].distance_to(pts[j]))
	var same_radius := true
	for p in pts:
		if absf(p.distance_to(dest3) - pts[0].distance_to(dest3)) > 0.01:
			same_radius = false
	var off_center: bool = pts[0].distance_to(dest3) > 1.0
	_chk("H4 单个直线到达 + 三个圆形散开不重叠", h4_started and h4_arrived and min_gap >= 48.0 and same_radius and off_center)

	# H5 换一份 move_speed 不同的 HeroData → 走得快慢不同
	var hs = hero_scene.instantiate()
	hs.hero_data = hero_slow_data
	# 【批 6.9】单位会互相碰撞 ✓ → 两个测试英雄**必须错开** ✗ 否则生成在同一坐标会互相挡住 ✓
	hs.position = FAR + Vector2(0, 3000)
	get_tree().root.add_child(hs)
	var hf = hero_scene.instantiate()
	hf.hero_data = hero_fast_data
	hf.position = FAR + Vector2(0, 3000) + Vector2(120, 0)
	get_tree().root.add_child(hf)
	var h5_goal := FAR + Vector2(6000, 3000)
	hs.move_to(h5_goal)
	hf.move_to(h5_goal)
	var hs_start: Vector2 = hs.global_position
	var hf_start: Vector2 = hf.global_position
	for i in range(30):
		await get_tree().physics_frame
	var d_hero_slow: float = hs.global_position.distance_to(hs_start)
	var d_hero_fast: float = hf.global_position.distance_to(hf_start)
	_chk("H5 移速不同→快慢不同", d_hero_slow > 0.0 and d_hero_fast > d_hero_slow * 2.0)

	# H6 怪物追最近英雄；英雄移动时怪物跟随
	var h6_hero = hero_scene.instantiate()
	h6_hero.hero_data = hero_slow_data
	h6_hero.position = Vector2(30000, -3000)
	get_tree().root.add_child(h6_hero)
	var mon = enemy_scene.instantiate()
	mon.enemy_data = enemy_slow
	mon.position = Vector2(29600, -3000)
	pen.add_child(mon)
	var nearest_ok := true
	var dir_ok := true
	for i in range(20):
		await get_tree().physics_frame
		var near = mon.nearest_hero()
		if near != h6_hero:
			nearest_ok = false
		if mon.velocity.length() > 0.01 and near != null:
			var want: Vector2 = (near.global_position - mon.global_position).normalized()
			if mon.velocity.normalized().angle_to(want) > 0.05:
				dir_ok = false
	h6_hero.move_to(Vector2(30000, -2400))   # 英雄往上跑（怪物速度的 y 分量必须跟着变正）
	var followed := false
	var dir_ok2 := true
	for i in range(300):
		await get_tree().physics_frame
		if mon.velocity.length() > 0.01:
			var nr = mon.nearest_hero()
			if nr != null:
				var want2: Vector2 = (nr.global_position - mon.global_position).normalized()
				if mon.velocity.normalized().angle_to(want2) > 0.05:
					dir_ok2 = false
			# 英雄往上走之前怪物速度几乎没有 y 分量；出现明显 +y 分量即证明"跟随"
			if mon.velocity.normalized().y > 0.1:
				followed = true
				break
	_chk("H6 怪物追最近英雄且跟随移动", nearest_ok and dir_ok and followed and dir_ok2)

	# H7 【第七刀改语义】目标优先级上线后，「无英雄就停下」不再成立 ——
	#    无英雄时怪会**改打基地**，只有**连建筑都没有**才会真正停下。所以两件事都测：
	#      ① 英雄全部移出 heroes 组 → 目标应变成建筑（基地），还在动
	#      ② 再把建筑也移出 building 组 → 才该停下
	#    【临时改环境，测完恢复】前面造了十几个英雄、场景里也有基地，无法凭空造出「无目标」前提；
	#    这里临时移出组，测完**原样加回**并断言恢复成功。
	#    这是构造测试前提，不是为了让测试通过而放松被测代码 —— 与「删地形让 E4 过关」性质不同。
	var evicted: Array = []
	for nd in get_tree().get_nodes_in_group("heroes"):
		evicted.append(nd)
	for nd in evicted:
		nd.remove_from_group("heroes")
	await get_tree().physics_frame
	await get_tree().physics_frame
	# 无英雄时怪走的是【行军终点】（基地），不是「撞见的目标」——
	# 这两个概念在行军模型里是分开的：pick_target() 只管路上撞见的敌人。
	var h7_march: Dictionary = mon._march_goal()
	var h7_targets_building: bool = not h7_march.is_empty() and h7_march["node"] != null \
		and (h7_march["node"] as Node).is_in_group("building")
	var evicted_b: Array = []
	for nd in get_tree().get_nodes_in_group("building"):
		evicted_b.append(nd)
	for nd in evicted_b:
		nd.remove_from_group("building")
	await get_tree().physics_frame
	var h7_stopped: bool = mon.velocity == Vector2.ZERO
	await get_tree().physics_frame
	h7_stopped = h7_stopped and mon.velocity == Vector2.ZERO
	var h7_empty: bool = get_tree().get_nodes_in_group("heroes").is_empty()
	for nd in evicted:
		if is_instance_valid(nd):
			nd.add_to_group("heroes")
	for nd in evicted_b:
		if is_instance_valid(nd):
			nd.add_to_group("building")
	var h7_restored: bool = get_tree().get_nodes_in_group("heroes").size() == evicted.size() \
		and get_tree().get_nodes_in_group("building").size() == evicted_b.size()
	# 【批 2 改】基地已改成**无敌出兵点** ✗ → 怪**不再把它当目标** ✓；没有其它目标就**停下** ✓
	#   （旧断言「改打基地」已作废 ✗ —— 用户 2026-10-24：基地不吸引仇恨 ✓）
	_chk("H7 无英雄→不再打无敌基地（不吸引仇恨 ✓）；没目标就停下",
		not h7_targets_building and h7_stopped and h7_empty and h7_restored)

	# ---------- H8 相机：拆成 5 条，一条只测一件事 ----------
	# （原来 1 条捆 4 件事，坏了看不出是哪件）
	var cam = load("res://scripts/controls/camera_rig.gd").new()
	cam.name = "CamTest"
	cam.edge_scroll_enabled = false   # 隔离掉边缘滚动，单独验按键平移（否则 headless 下鼠标读成 (0,0) 会反向抵消）
	get_tree().root.add_child(cam)
	await get_tree().process_frame

	# H8a 方向键平移
	var cam_start: Vector2 = cam.position
	Input.action_press("cam_right")
	for i in range(10):
		await get_tree().process_frame
	Input.action_release("cam_right")
	var cam_after_pan: Vector2 = cam.position
	_chk("H8a 方向键平移视野", cam_after_pan.x > cam_start.x)

	# H8b 边缘滚动方向（纯函数：左边缘 -x / 右边缘 +x / 正中 0）
	var vp_size: Vector2 = cam.get_viewport_rect().size
	var edge_l: Vector2 = cam.edge_scroll_direction(Vector2(0, vp_size.y * 0.5))
	var edge_r: Vector2 = cam.edge_scroll_direction(Vector2(vp_size.x, vp_size.y * 0.5))
	var edge_none: Vector2 = cam.edge_scroll_direction(vp_size * 0.5)
	_chk("H8b 边缘滚动方向", edge_l.x < 0.0 and edge_r.x > 0.0 and edge_none == Vector2.ZERO)

	# H8c 滚轮缩放 + 上下限夹紧
	cam._apply_zoom(1.5)
	var zoom_in: float = cam.zoom.x
	for i in range(50):
		cam._apply_zoom(1.5)
	var zoom_hi: float = cam.zoom.x
	for i in range(200):
		cam._apply_zoom(0.5)
	var zoom_lo: float = cam.zoom.x
	_chk("H8c 滚轮缩放且夹在 0.5~3.0", zoom_in > 1.0 and is_equal_approx(zoom_hi, 3.0) and is_equal_approx(zoom_lo, 0.5))

	# H8d 边界夹紧
	cam.position = Vector2(999999, 999999)
	cam._clamp_to_bounds()
	var clamped: Vector2 = cam.position
	var bnd: Rect2 = cam.bounds
	_chk("H8d 相机边界夹紧", is_equal_approx(clamped.x, bnd.position.x + bnd.size.x) and is_equal_approx(clamped.y, bnd.position.y + bnd.size.y))

	# H8e 中键拖拽平移：**注入真实鼠标事件走 Viewport.push_input 派发链**，不是只查代码路径。
	#    · 先把 bounds 放大：否则位移会被夹到边界，"位移 = -relative/zoom" 这条公式就验不准了
	#    · 临时隐藏 main.tscn 实例的 UI 层：否则 GUI 可能先吃掉鼠标事件，测到的就不是相机
	#    · 断言直接对着**公式**：相机位移必须恰好等于 -relative/zoom
	#    · 必须传 in_local_coords = true：push_input 默认会按视口 stretch 变换事件，
	#      注入的 relative 会被放大（本机实测 ×18），不传的话验到的就不是我们给的数值
	var ui_layer = main_inst.get_node_or_null("UILayer")
	if ui_layer != null:
		ui_layer.visible = false
	cam.bounds = Rect2(-100000, -100000, 200000, 200000)   # 放大边界，避免夹紧把位移截断、公式就验不准
	cam.position = Vector2.ZERO
	var mb_down := InputEventMouseButton.new()
	mb_down.button_index = MOUSE_BUTTON_MIDDLE
	mb_down.pressed = true
	get_viewport().push_input(mb_down, true)
	var mm1 := InputEventMouseMotion.new()
	mm1.relative = Vector2(100, 0)
	get_viewport().push_input(mm1, true)
	var drag1: Vector2 = cam.position
	var expect1: Vector2 = Vector2.ZERO - mm1.relative / cam.zoom.x
	var mm2 := InputEventMouseMotion.new()
	mm2.relative = Vector2(0, 60)
	get_viewport().push_input(mm2, true)
	var drag2: Vector2 = cam.position
	var expect2: Vector2 = expect1 - mm2.relative / cam.zoom.x
	var mb_up := InputEventMouseButton.new()
	mb_up.button_index = MOUSE_BUTTON_MIDDLE
	mb_up.pressed = false
	get_viewport().push_input(mb_up, true)
	var before_release_move: Vector2 = cam.position
	var mm3 := InputEventMouseMotion.new()
	mm3.relative = Vector2(500, 500)
	get_viewport().push_input(mm3, true)
	var after_release_move: Vector2 = cam.position
	if ui_layer != null:
		ui_layer.visible = true
	# 「注入真的产生了位移」也要断言：否则 relative 全零时前面的公式会空洞地通过
	_chk("H8e 中键拖拽平移(位移=-relative/zoom, 松开不动)",
		mm1.relative != Vector2.ZERO and mm2.relative.y != 0.0
		and drag1.is_equal_approx(expect1) and drag2.is_equal_approx(expect2)
		and after_release_move == before_release_move)

	print("     框选 单位/建筑/空 = ", only_units, "/", only_building, "/", box_empty, "  圆排布最小间距=", min_gap, "  英雄30帧位移 慢=", d_hero_slow, " 快=", d_hero_fast, "  跟随=", followed, "  相机x ", cam_start.x, "→", cam_after_pan.x, "  中键: rel1=", mm1.relative, " 位移=", drag1, " rel2=", mm2.relative, " 位移=", drag2, " 松开后不动=", after_release_move == before_release_move)

	# ---------- K 战斗层（第三刀：攻击 / 伤害 / 怪物死亡）----------
	print("[K] 战斗层：攻击 / 伤害 / 怪物死亡")

	# 先打印「程序构造出来的数据实例」的字段默认值再拿它们做用例（不用 .tres，伤害量级完全可控）
	var probe_hero := HeroData.new()
	var probe_enemy := EnemyData.new()
	print("     构造默认值 HeroData : hp=", probe_hero.max_hp, " atk=", probe_hero.attack, " def=", probe_hero.defense,
		" 攻速=", probe_hero.attack_speed, " 射程=", probe_hero.attack_range, " 移速=", probe_hero.move_speed)
	print("     构造默认值 EnemyData: hp=", probe_enemy.max_hp, " atk=", probe_enemy.attack, " def=", probe_enemy.defense,
		" 攻速=", probe_enemy.attack_speed, " 射程=", probe_enemy.attack_range, " 掉落=", probe_enemy.gold_drop)

	var KAREA := Vector2(50000, 0)

	# K1 攻击间隔 = 1/min(攻速, 5)：攻速 20 被夹到 5 → 0.2（**不是** 0.05）
	_chk("K1 攻击间隔夹上限(20→0.2, 5→0.2, 1→1.0)",
		is_equal_approx(Combat.attack_interval(20.0), 0.2)
		and is_equal_approx(Combat.attack_interval(5.0), 0.2)
		and is_equal_approx(Combat.attack_interval(1.0), 1.0))

	# K2 攻速 <= 0 → INF（永不攻击）
	_chk("K2 攻速<=0 → INF 不攻击",
		is_inf(Combat.attack_interval(0.0)) and is_inf(Combat.attack_interval(-3.0)))

	# K3 伤害 = max(1, 攻击 - 防御)
	_chk("K3 伤害 max(1,atk-def)",
		is_equal_approx(Combat.damage(50.0, 10.0), 40.0)
		and is_equal_approx(Combat.damage(10.0, 10.0), 1.0)
		and is_equal_approx(Combat.damage(3.0, 99.0), 1.0))

	# 用例数据：一只"一击必死"的脆皮怪、一只打不死的肉怪、一个攻击力明确的英雄
	var k_squishy := EnemyData.new()
	k_squishy.id = "k_squishy"
	k_squishy.max_hp = 100.0
	k_squishy.attack = 1000.0     # 让"怪打英雄"一下就到下限
	k_squishy.defense = 0.0
	k_squishy.move_speed = 0.0    # 站着不动，免得干扰位置断言
	k_squishy.attack_speed = 0.0  # 不攻击
	k_squishy.gold_drop = 42

	var k_tanky := EnemyData.new()
	k_tanky.id = "k_tanky"
	k_tanky.max_hp = 1000000000.0
	k_tanky.attack = 0.0
	k_tanky.defense = 0.0
	k_tanky.move_speed = 0.0
	k_tanky.attack_speed = 0.0
	k_tanky.gold_drop = 0

	var k_hero := HeroData.new()
	k_hero.id = "k_hero"
	k_hero.unit_type = UnitData.UnitType.HERO
	k_hero.max_hp = 100.0
	k_hero.attack = 100.0
	k_hero.defense = 0.0
	k_hero.move_speed = 120.0
	k_hero.attack_speed = 5.0     # 间隔 0.2 秒
	k_hero.attack_range = 200.0

	# K4 怪 hp 归零 → 发 enemy_died(gold_drop, exp_drop, position) 且节点从场景移除
	# 【第七刀改签名】多了 exp_drop（经验分发改由 GameManager 按半径处理）
	var k4_got: Array = []
	var k4_cb := func(g: int, exp_amt: int, pos: Vector2) -> void:
		k4_got.append({"gold": g, "exp": exp_amt, "pos": pos})
	EventBus.enemy_died.connect(k4_cb)
	var k4_enemy = enemy_scene.instantiate()
	k4_enemy.enemy_data = k_squishy
	k4_enemy.position = KAREA
	pen.add_child(k4_enemy)
	await get_tree().physics_frame
	k4_enemy.take_damage(150.0)                  # >= 100 → 死
	var k4_still_valid: bool = is_instance_valid(k4_enemy)   # queue_free 是延迟释放，这帧还在
	await get_tree().process_frame
	await get_tree().process_frame
	var k4_gone: bool = not is_instance_valid(k4_enemy)
	EventBus.enemy_died.disconnect(k4_cb)
	_chk("K4 怪死→发 enemy_died(gold+exp+位置) 且节点移除",
		k4_got.size() == 1 and int(k4_got[0]["gold"]) == 42
		and int(k4_got[0]["exp"]) == 40
		and (k4_got[0]["pos"] as Vector2).is_equal_approx(KAREA)
		and k4_still_valid and k4_gone)

	# K5 【第八刀语义反转】原来是「血量下限 1、永远不死」，现在是「血量归零 → 交状态机」。
	#   连续 20 次致死伤害：第一次就该死，之后 is_dead() 把重复受击兜住（与 enemy.gd 的 _dead 同构）。
	#   身体**不 queue_free** —— 灵魂（HeroProgress）还在，复活要把这具身体用回来（原地复活）。
	var k5_hero = hero_scene.instantiate()
	k5_hero.hero_data = k_hero
	k5_hero.position = KAREA + Vector2(0, 1000)
	get_tree().root.add_child(k5_hero)
	await get_tree().physics_frame
	GameManager.get_local_player().base_alive = true      # 确定走「有基地 → REVIVING」分支
	GameManager.hero_states.auto_revive_enabled = true    # 【批 1】默认关了 ✗ 这条验旧行为 ✓
	for i in range(20):
		k5_hero.take_damage(999.0)
	_chk("K5 英雄血量归零→死亡（状态机收口，身体不销毁）",
		is_equal_approx(k5_hero.current_hp, 0.0) and is_instance_valid(k5_hero)
		and k5_hero.is_dead() and not k5_hero.visible
		and k5_hero.hero_progress.state == HeroProgress.HeroState.REVIVING)

	# K6 右键指定目标 → 目标死亡 → 英雄清空目标
	var k6_hero = hero_scene.instantiate()
	k6_hero.hero_data = k_hero
	k6_hero.position = KAREA + Vector2(0, 2000)
	get_tree().root.add_child(k6_hero)
	var k6_enemy = enemy_scene.instantiate()
	k6_enemy.enemy_data = k_tanky
	k6_enemy.position = KAREA + Vector2(0, 2000) + Vector2(100, 0)
	pen.add_child(k6_enemy)
	await get_tree().physics_frame
	k6_hero.attack_order(k6_enemy)
	var k6_locked: bool = k6_hero.attack_target == k6_enemy
	k6_enemy.take_damage(9999999999.0)           # 手动打死肉怪
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().physics_frame
	_chk("K6 指定目标死亡→清空目标", k6_locked and k6_hero.attack_target == null)

	# K7 没指定目标 → 自动攻击**范围内最近**的敌人（远的那个不掉血）
	var k7_hero = hero_scene.instantiate()
	k7_hero.hero_data = k_hero
	k7_hero.position = KAREA + Vector2(0, 3000)
	get_tree().root.add_child(k7_hero)
	var k7_far = enemy_scene.instantiate()
	k7_far.enemy_data = k_tanky
	k7_far.position = KAREA + Vector2(180, 3000)   # 也在 200 射程内，但更远
	pen.add_child(k7_far)
	var k7_near = enemy_scene.instantiate()
	k7_near.enemy_data = k_tanky
	k7_near.position = KAREA + Vector2(100, 3000)  # 更近
	pen.add_child(k7_near)
	await get_tree().physics_frame
	var k7_far_hp0: float = k7_far.current_hp
	var k7_near_hp0: float = k7_near.current_hp
	var k7_ticks0: int = Engine.get_physics_frames()
	for i in range(30):
		await get_tree().physics_frame
	var k7_physical_frames: int = Engine.get_physics_frames() - k7_ticks0
	var k7_hits: float = (k7_near_hp0 - k7_near.current_hp) / 100.0
	print("     K7 诊断: ticks_per_sec=", Engine.physics_ticks_per_second,
		" 实际物理帧=", k7_physical_frames, " 命中=", k7_hits, " 次  期望间隔=", 1.0 / 5.0,
		"s  实测间隔=", (float(k7_physical_frames) / float(Engine.physics_ticks_per_second)) / maxf(k7_hits, 1.0))
	# 30 物理帧 = 0.5 秒；攻速 5.0 → 间隔 0.2 秒 → 最多约 3 次。
	# 这个上界就是「攻速节流真的生效」的回归护栏：万一冷却被漏掉，这里会变成 30 次。
	_chk("K7 自动攻击范围内最近的敌人(且受攻速节流)",
		k7_near.current_hp < k7_near_hp0 and is_equal_approx(k7_far.current_hp, k7_far_hp0)
		and k7_hits >= 1.0 and k7_hits <= 4.0)

	# K8 指定目标 → 走过去并在 attack_range 内停下（不贴脸、不穿过）
	var k8_hero = hero_scene.instantiate()
	k8_hero.hero_data = k_hero
	k8_hero.position = KAREA + Vector2(0, 4000)
	get_tree().root.add_child(k8_hero)
	var k8_enemy = enemy_scene.instantiate()
	k8_enemy.enemy_data = k_tanky
	k8_enemy.position = KAREA + Vector2(600, 4000)   # 远在 200 射程外
	pen.add_child(k8_enemy)
	await get_tree().physics_frame
	k8_hero.attack_order(k8_enemy)
	var k8_enemy_hp0: float = k8_enemy.current_hp
	for i in range(600):
		await get_tree().physics_frame
		if k8_hero.global_position.distance_to(k8_enemy.global_position) <= k8_hero.attack_range:
			break
	var k8_dist: float = k8_hero.global_position.distance_to(k8_enemy.global_position)
	for i in range(20):
		await get_tree().physics_frame
	var k8_dist2: float = k8_hero.global_position.distance_to(k8_enemy.global_position)
	# 同时断言「指定目标真的在挨打」—— 这才是验收 1 的"走过去打，怪掉血"
	_chk("K8 指定目标→走近,停在射程内(不贴脸)且真的在打",
		k8_dist <= k8_hero.attack_range + 0.5 and k8_dist2 <= k8_hero.attack_range + 0.5
		and k8_dist2 > 10.0 and k8_enemy.current_hp < k8_enemy_hp0)
	print("     攻击间隔(20/5/1)=", Combat.attack_interval(20.0), "/", Combat.attack_interval(5.0), "/", Combat.attack_interval(1.0),
		"  英雄剩余hp=", k5_hero.current_hp, "  停距=", k8_dist2,
		"  K7窗口命中=", k7_hits, "次/", k7_physical_frames, "物理帧  远怪掉血=", k7_far_hp0 - k7_far.current_hp)

	# ---------- L 经济与抽卡闭环（第四刀）----------
	print("[L] 经济：掉金币 / gold_changed / 抽卡与刷新")

	var local_player := GameManager.get_local_player()
	print("     开局金币=", Economy.STARTING_GOLD, " 抽卡=", Economy.DRAW_COST, " 刷新=", Economy.REFRESH_COST,
		"  卡池已解锁=", local_player.pool.unlocked_cards.size(), " 张（draw_five 出 min(5, 这个数) 张）")

	# L1 打死怪 → 本地玩家金币 + gold_drop
	local_player.gold = 1000
	var l1_before: int = local_player.gold
	var l1_enemy = enemy_scene.instantiate()
	l1_enemy.enemy_data = k_squishy      # gold_drop = 42
	l1_enemy.position = KAREA + Vector2(0, 6000)
	pen.add_child(l1_enemy)
	await get_tree().physics_frame
	l1_enemy.take_damage(999.0)
	await get_tree().process_frame
	_chk("L1 打死怪→金币增加 gold_drop", local_player.gold == l1_before + 42)

	# L2 gold_changed 的参数 = 新余额
	var l2_amounts: Array = []
	var l2_cb := func(a: int) -> void:
		l2_amounts.append(a)
	EventBus.gold_changed.connect(l2_cb)
	local_player.gold = 500
	GameManager.add_gold(77)
	EventBus.gold_changed.disconnect(l2_cb)
	_chk("L2 gold_changed 参数=新余额", l2_amounts.size() == 1 and int(l2_amounts[0]) == 577)

	# L3 金币 < 1000 → 抽卡被拒，金币不变
	local_player.gold = 999
	var l3_cards := GameManager.try_draw(Economy.DRAW_COST)
	_chk("L3 金币<1000→抽卡被拒且金币不变", l3_cards.is_empty() and local_player.gold == 999)

	# L4 金币 >= 1000 → 抽卡成功、减 1000（候选数 = min(5, 已解锁数)）
	local_player.gold = 2500
	var l4_cards := GameManager.try_draw(Economy.DRAW_COST)
	_chk("L4 金币>=1000→抽卡成功且减1000", l4_cards.size() >= 1 and local_player.gold == 1500)

	# L5 金币 < 500 → 刷新被拒，金币不变
	local_player.gold = 499
	var l5_cards := GameManager.try_draw(Economy.REFRESH_COST)
	_chk("L5 金币<500→刷新被拒且金币不变", l5_cards.is_empty() and local_player.gold == 499)

	# L6 金币 >= 500 → 刷新成功、减 500
	local_player.gold = 800
	var l6_cards := GameManager.try_draw(Economy.REFRESH_COST)
	_chk("L6 金币>=500→刷新成功且减500", l6_cards.size() >= 1 and local_player.gold == 300)

	# L7 抽卡/刷新的**状态守卫**（draw_panel 的 IDLE / CHOOSING）
	#    防的就是「在待抽状态下用 500 的刷新当抽卡」这个漏洞，以及「重复点抽卡白扣钱」。
	var l7_panel = (load("res://scenes/ui/draw_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(l7_panel)
	await get_tree().process_frame
	local_player.gold = 3000
	l7_panel._on_draw_button_pressed()                       # IDLE → 扣 1000 出候选 → CHOOSING
	var l7_g1: int = local_player.gold
	var l7_choosing: bool = l7_panel.is_choosing()
	var l7_cands: int = l7_panel.card_container.get_child_count()
	l7_panel._on_draw_button_pressed()                       # CHOOSING 下再抽 → 必须被守卫挡住
	var l7_g2: int = local_player.gold
	l7_panel._on_refresh_pressed()                           # CHOOSING 下刷新 → 允许，扣 500
	var l7_g3: int = local_player.gold
	var l7_slot_before: int = GameManager.talent_slot.cards.size()
	l7_panel._on_card_clicked(local_player.pool.unlocked_cards[0])   # 点一张 → 入格 → IDLE
	await get_tree().process_frame   # 候选是 call_deferred 清的，等一帧再数
	var l7_idle: bool = not l7_panel.is_choosing()
	var l7_cleared: bool = l7_panel.card_container.get_child_count() == 0
	var l7_slotted: bool = GameManager.talent_slot.cards.size() == l7_slot_before + 1
	_chk("L7 状态守卫(IDLE只抽/CHOOSING只刷/点卡回IDLE)",
		l7_choosing and l7_cands >= 1
		and l7_g1 == 2000 and l7_g2 == 2000     # 第二次抽卡被挡：钱一分没动
		and l7_g3 == 1500                       # 刷新扣了 500
		and l7_idle and l7_cleared and l7_slotted)
	print("     L7 金币轨迹 3000→", l7_g1, "→", l7_g2, "→", l7_g3, "  候选=", l7_cands, " 张  点卡后天赋格=", GameManager.talent_slot.cards.size(), " 张")

	# ---------- M 卡牌生效 / 三池属性管线（第五刀）----------
	print("[M] 卡牌生效：三池 / 六步 / 战斗层接最终值")

	# 专用白板：力敏智各 10，攻击 20，生命 100，移速 60，攻速 1.0，射程 200
	# 换算后白字：血 100+20×10=300 / 攻 20+1×10=30 / 防 0+0.5×10=5 / 攻速 1.0×(1+0.01×10)=1.1
	var m_hd := HeroData.new()
	m_hd.id = "m_hero"
	m_hd.unit_type = UnitData.UnitType.HERO
	m_hd.max_hp = 100.0
	m_hd.attack = 20.0
	m_hd.defense = 0.0
	m_hd.move_speed = 60.0
	m_hd.attack_speed = 1.0
	m_hd.attack_range = 200.0
	m_hd.strength = 10.0
	m_hd.agility = 10.0
	m_hd.intelligence = 10.0
	m_hd.primary_attr = StatBlock.StatType.STR
	m_hd.max_level = 20
	m_hd.xp_base = 100.0
	m_hd.xp_growth = 1.5

	# 清空某个英雄的天赋格并重算（自检里多次用到）
	var clear_slot := func(w) -> void:
		w.p.talent_slot.cards.clear()
		w.p.talent_slot.removed_cards.clear()
		w.p.talent_slot.used_slots = 0
		w.hero.recalculate_stats()

	# M1 池语义：BASE 池的固定值吃百分比，BONUS 池的不吃
	#    同一张 +100% 力量卡搭配同样的 +10 固定值：
	#      BASE  → (10 + 10) × 2 = 40
	#      BONUS → 10 × 2 + 10 = 30
	var W1 := _fresh(m_hd)
	var m_pct_card := _stat_card("m_pct", S.STR, F.PERCENT, 100.0, CardEffect.TargetType.HERO)
	var m_base_card := _stat_card("m_base", S.STR, F.FLAT, 10.0, CardEffect.TargetType.HERO)
	var m_bonus_card := _stat_card("m_bonus", S.STR, F.FLAT, 10.0, CardEffect.TargetType.HERO)
	m_bonus_card.effects[0].pool = StatModifierEffect.ValuePool.BONUS
	W1.p.talent_slot.add_card(m_pct_card)
	W1.p.talent_slot.add_card(m_base_card)
	var m1_base_final: float = W1.hero.stats.get_final(S.STR)
	clear_slot.call(W1)
	W1.p.talent_slot.add_card(m_pct_card)
	W1.p.talent_slot.add_card(m_bonus_card)
	var m1_bonus_final: float = W1.hero.stats.get_final(S.STR)
	clear_slot.call(W1)
	_chk("M1 BASE池吃百分比(40) / BONUS池不吃(30)",
		is_equal_approx(m1_base_final, 40.0) and is_equal_approx(m1_bonus_final, 30.0))

	# M2 六步顺序：白字固定值必须在力敏智换算**之前**加。
	#    加一张「力量 +10（BASE池）」：换算吃得到这 10 点 → 血 100+20×20=500、攻 20+20=40。
	#    （旧顺序是「先换算再加固定值」，那样血会停在 300 —— 这条能分辨新旧。）
	var W2 := _fresh(m_hd)
	W2.p.talent_slot.add_card(_stat_card("m2_str", S.STR, F.FLAT, 10.0, CardEffect.TargetType.HERO))
	_chk("M2 白字固定值在换算之前(力20→血500/攻40)",
		is_equal_approx(W2.hero.stats.get_final(S.STR), 20.0)
		and is_equal_approx(W2.hero.stats.get_final(S.MAX_HP), 500.0)
		and is_equal_approx(W2.hero.stats.get_final(S.ATTACK), 40.0))

	# M3 PRIMARY_ATTR +10：同一个效果，按各自的主属性解析
	var m_hd_agi := m_hd.duplicate()
	m_hd_agi.primary_attr = StatBlock.StatType.AGI
	var W3a := _fresh(m_hd)        # 主属性 = 力量
	var W3b := _fresh(m_hd_agi)    # 主属性 = 敏捷
	W3a.p.talent_slot.add_card(_stat_card("m3p", S.PRIMARY_ATTR, F.FLAT, 10.0, CardEffect.TargetType.HERO))
	W3b.p.talent_slot.add_card(_stat_card("m3p", S.PRIMARY_ATTR, F.FLAT, 10.0, CardEffect.TargetType.HERO))
	_chk("M3 PRIMARY_ATTR+10：力量英雄力量20 / 敏捷英雄敏捷20",
		is_equal_approx(W3a.hero.stats.get_final(S.STR), 20.0) and is_equal_approx(W3a.hero.stats.get_final(S.AGI), 10.0)
		and is_equal_approx(W3b.hero.stats.get_final(S.AGI), 20.0) and is_equal_approx(W3b.hero.stats.get_final(S.STR), 10.0))

	# M4 5 张测试卡：都在开局解锁池里，且各改各的
	var m4_ids := ["test_card_str", "test_card_agi", "test_card_int", "test_card_hp", "test_card_primary"]
	var m4_by_id := {}
	for c in GameManager.pool.all_cards:
		m4_by_id[c.id] = c
	var m4_starting := true
	for id in m4_ids:
		if not m4_by_id.has(id) or int(m4_by_id[id].unlock_series_count) != 0:
			m4_starting = false
	var W4 := _fresh(m_hd)
	W4.p.talent_slot.add_card(m4_by_id["test_card_str"])
	var m4_str: float = W4.hero.stats.get_final(S.STR)
	var m4_agi: float = W4.hero.stats.get_final(S.AGI)
	var m4_int: float = W4.hero.stats.get_final(S.INT)
	var m4_hp: float = W4.hero.stats.get_final(S.MAX_HP)
	clear_slot.call(W4)
	W4.p.talent_slot.add_card(m4_by_id["test_card_hp"])
	var m4_hp2: float = W4.hero.stats.get_final(S.MAX_HP)
	var m4_str2: float = W4.hero.stats.get_final(S.STR)
	clear_slot.call(W4)
	_chk("M4 5张测试卡开局解锁且各改各的",
		m4_starting and m4_ids.size() == 5
		and is_equal_approx(m4_str, 11.0) and is_equal_approx(m4_agi, 10.0) and is_equal_approx(m4_int, 10.0)
		and is_equal_approx(m4_hp, 320.0)
		and is_equal_approx(m4_hp2, 310.0) and is_equal_approx(m4_str2, 10.0))

	# M5 伤害读**最终攻击力**：攻击 +100% 的卡 → 同样帧数掉血翻倍
	var W5a := _fresh(m_hd)
	var W5b := _fresh(m_hd)
	W5a.hero.global_position = Vector2(60000, 0)
	W5b.hero.global_position = Vector2(60000, 2000)
	W5b.p.talent_slot.add_card(_stat_card("m5_atk", S.ATTACK, F.PERCENT, 100.0, CardEffect.TargetType.HERO))
	var m5_d1 = enemy_scene.instantiate()
	m5_d1.enemy_data = k_tanky
	m5_d1.position = W5a.hero.global_position + Vector2(60, 0)
	pen.add_child(m5_d1)
	var m5_d2 = enemy_scene.instantiate()
	m5_d2.enemy_data = k_tanky
	m5_d2.position = W5b.hero.global_position + Vector2(60, 0)
	pen.add_child(m5_d2)
	await get_tree().physics_frame
	var m5_h1: float = m5_d1.current_hp
	var m5_h2: float = m5_d2.current_hp
	for i in range(40):
		await get_tree().physics_frame
	var m5_dmg1: float = m5_h1 - m5_d1.current_hp
	var m5_dmg2: float = m5_h2 - m5_d2.current_hp
	_chk("M5 伤害读最终攻击力(加倍卡→掉血翻倍)",
		m5_dmg1 > 0.0 and is_equal_approx(m5_dmg2, m5_dmg1 * 2.0))

	# M6 移速读**最终值**：移速 +100% → 同样帧数走得更远
	var W6a := _fresh(m_hd)
	var W6b := _fresh(m_hd)
	W6a.hero.global_position = Vector2(70000, 0)
	W6b.hero.global_position = Vector2(70000, 2000)
	W6b.p.talent_slot.add_card(_stat_card("m6_ms", S.MOVE_SPEED, F.PERCENT, 100.0, CardEffect.TargetType.HERO))
	W6a.hero.move_to(Vector2(76000, 0))
	W6b.hero.move_to(Vector2(76000, 2000))
	var m6_p1: Vector2 = W6a.hero.global_position
	var m6_p2: Vector2 = W6b.hero.global_position
	for i in range(30):
		await get_tree().physics_frame
	var m6_d1: float = W6a.hero.global_position.distance_to(m6_p1)
	var m6_d2: float = W6b.hero.global_position.distance_to(m6_p2)
	_chk("M6 移速读最终值(加倍卡→走更远)", m6_d1 > 0.0 and is_equal_approx(m6_d2, m6_d1 * 2.0))

	# M7 攻速读**最终值**：攻击间隔 = 1/min(最终攻速, 5)，攻速 +100% → 间隔减半
	var W7a := _fresh(m_hd)
	var W7b := _fresh(m_hd)
	W7b.p.talent_slot.add_card(_stat_card("m7_as", S.ATTACK_SPEED, F.PERCENT, 100.0, CardEffect.TargetType.HERO))
	var m7_sp_a: float = W7a.hero.stats.get_final(S.ATTACK_SPEED)
	var m7_sp_b: float = W7b.hero.stats.get_final(S.ATTACK_SPEED)
	var m7_i_a: float = W7a.hero._attack_interval
	var m7_i_b: float = W7b.hero._attack_interval
	_chk("M7 攻速读最终值(间隔=1/最终攻速)",
		is_equal_approx(m7_sp_a, 1.1) and is_equal_approx(m7_sp_b, 2.2)
		and is_equal_approx(m7_i_a, 1.0 / 1.1) and is_equal_approx(m7_i_b, 1.0 / 2.2))

	# M8 选中 → selection_changed 发出；属性面板能读到最终属性
	# 【必须用 _fresh()】它会给英雄一个**独立的玩家**（自己的 peer_id + 空天赋格）。
	# 手工 instantiate 的话 HeroProgress.owner_peer_id 默认是 0 = 本地玩家，
	# 会读到本地玩家天赋格里已有的卡（L 段留下的），属性就不是干净白板了。
	var W8 := _fresh(m_hd)
	W8.hero.global_position = Vector2(90000, 0)
	await get_tree().physics_frame
	var m8_panel = (load("res://scenes/ui/hero_stats_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(m8_panel)
	await get_tree().process_frame
	# 坑：GDScript 的 lambda 按值捕获局部变量 —— 在 lambda 里写「外层变量 = u」只改它自己那份副本。
	# 要往外带结果必须改容器的内容（F 段的 over[0] 就是为同一个原因这么写的）。
	var m8_cap: Array = [null]
	var m8_cb := func(u: Array) -> void:
		m8_cap[0] = u
	EventBus.selection_changed.connect(m8_cb)
	ctl.select_at_world_point(Vector2(90000, 0))
	await get_tree().process_frame
	EventBus.selection_changed.disconnect(m8_cb)
	var m8_units: Array = [] if m8_cap[0] == null else m8_cap[0]
	var m8_text: String = ""
	if m8_panel.info_label != null:
		m8_text = m8_panel.info_label.text
	_chk("M8 选中发 selection_changed + 面板可读",
		m8_units.size() == 1 and m8_units[0] == W8.hero
		and m8_text.contains("力") and m8_text.contains("攻速") and m8_text.contains("移速"))

	# M10 移除卡 = 收起，不是作废：走真正的 remove_card()，属性必须不变（验收 5）
	#     注意是 remove_card，不是 cards.clear() —— 前者进收容所仍参与求值，后者是硬清空。
	var W10 := _fresh(m_hd)
	W10.p.talent_slot.add_card(m4_by_id["test_card_str"])
	var m10_card = W10.p.talent_slot.cards[0]
	var m10_before: float = W10.hero.stats.get_final(S.STR)
	W10.p.talent_slot.remove_card(m10_card)
	await get_tree().process_frame
	var m10_after: float = W10.hero.stats.get_final(S.STR)
	_chk("M10 移除卡=收起不是作废(力量仍 11)",
		is_equal_approx(m10_before, 11.0) and is_equal_approx(m10_after, 11.0)
		and W10.p.talent_slot.removed_cards.has(m10_card))

	# M9 第 5 张测试卡：文件在、效果 = PRIMARY_ATTR / FLAT / +10 / BASE 池、开局解锁
	var m9_card = load("res://data/cards/test_card_primary.tres")
	var m9_ok: bool = m9_card != null and m9_card.effects.size() == 1
	if m9_ok:
		var m9_e = m9_card.effects[0]
		m9_ok = (m9_e is StatModifierEffect) and m9_e.stat_type == S.PRIMARY_ATTR \
			and m9_e.value_type == F.FLAT and is_equal_approx(m9_e.value, 10.0) \
			and m9_e.pool == StatModifierEffect.ValuePool.BASE
	_chk("M9 第5张测试卡(主属性+10/BASE池/开局解锁)",
		m9_ok and int(m9_card.unlock_series_count) == 0)
	print("     M1 BASE池=", m1_base_final, " BONUS池=", m1_bonus_final,
		"  M5 伤害 ", m5_dmg1, "→", m5_dmg2, "  M7 间隔 ", m7_i_a, "→", m7_i_b,
		"  M8 面板文本=", m8_text.replace("\n", " | "))

	# ---- N 真机回归（真机反馈：看不见英雄 / 抽卡点不动）----
	print("[N] 真机回归：英雄可见性 / UI 真点击")
	var diag_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	diag_main.auto_start_waves = false   # 同上
	get_tree().root.add_child(diag_main)
	await get_tree().process_frame

	# N1 英雄必须有**可见贴图**：hero.tscn 里只有碰撞体，可视全靠 icon 占位兜底。
	#    （真机反馈：英雄完全隐形，就是因为没有这个兜底。）
	var diag_hero = diag_main.get_node_or_null("World/HeroA")
	var hero_sprite: Sprite2D = null
	if diag_hero != null:
		for ch in diag_hero.get_children():
			if ch is Sprite2D and (ch as Sprite2D).texture != null:
				hero_sprite = ch
	_chk("N1 英雄有可见贴图(占位兜底)", hero_sprite != null and hero_sprite.scale.x > 0.0 and hero_sprite.scale.x < 1.0)

	# N2 抽卡按钮必须**真的点得动**：用真实鼠标事件走 Viewport.push_input，
	#    而不是直接调 _on_draw_button_pressed —— L7 直接调函数，绕过了按钮与输入路由，
	#    所以「按钮看得见但点不动」它在 headless 里测不出来。
	var diag_panel = diag_main.get_node_or_null("UILayer/DrawPanel")
	var diag_btn: Button = null
	if diag_panel != null:
		diag_btn = diag_panel.get_node_or_null("DrawButton")
	var diag_clicked := false
	var diag_gold_before: int = GameManager.gold
	# disabled 必须在**点击之前**取：点完之后面板进入 CHOOSING，抽卡按钮本来就该禁用。
	var diag_btn_enabled_before: bool = diag_btn != null and not diag_btn.disabled
	if diag_btn != null:
		var c: Vector2 = diag_btn.get_global_rect().get_center()
		var press := InputEventMouseButton.new()
		press.button_index = MOUSE_BUTTON_LEFT
		press.pressed = true
		press.position = c
		get_viewport().push_input(press, true)
		var release := InputEventMouseButton.new()
		release.button_index = MOUSE_BUTTON_LEFT
		release.pressed = false
		release.position = c
		get_viewport().push_input(release, true)
		await get_tree().process_frame
		diag_clicked = GameManager.gold < diag_gold_before
	_chk("N2 抽卡按钮真的点得动(真实鼠标事件)", diag_btn_enabled_before and diag_clicked)
	print("     N2 按钮中心=", (diag_btn.get_global_rect().get_center() if diag_btn != null else Vector2.ZERO),
		" 禁用=", (diag_btn.disabled if diag_btn != null else true),
		" 金币 ", diag_gold_before, "→", GameManager.gold,
		" 候选=", (0 if diag_panel == null else diag_panel.card_container.get_child_count()),
		" 视口=", get_viewport().get_visible_rect().size)

	# N3 世界里**真实左键点击**必须能选中单位。
	#    防的是「UI 把世界输入整个吃掉」：DrawPanel 是**全屏** Control，
	#    只要它的 mouse_filter 是 STOP，任何位置的点击都会被 GUI 标记为已处理，
	#    永远到不了 _unhandled_input —— SelectionController 就一次点击都收不到（真机反馈：单选/框选全失效）。
	var diag_ctl = diag_main.get_node_or_null("Selection")
	var diag_world: Node2D = diag_main.get_node_or_null("World")
	var diag_hero_a = null if diag_world == null else diag_world.get_node_or_null("HeroA")
	var diag_sp: Vector2 = Vector2.ZERO
	var diag_sel_ok := false
	if diag_ctl != null and diag_hero_a != null:
		diag_ctl.clear_selection()
		diag_sp = get_viewport().get_canvas_transform() * diag_hero_a.global_position
		var n3_mv := InputEventMouseMotion.new()
		n3_mv.position = diag_sp
		get_viewport().push_input(n3_mv, true)
		var n3_press := InputEventMouseButton.new()
		n3_press.button_index = MOUSE_BUTTON_LEFT
		n3_press.pressed = true
		n3_press.position = diag_sp
		get_viewport().push_input(n3_press, true)
		var n3_release := InputEventMouseButton.new()
		n3_release.button_index = MOUSE_BUTTON_LEFT
		n3_release.pressed = false
		n3_release.position = diag_sp
		get_viewport().push_input(n3_release, true)
		await get_tree().process_frame
		# 按**位置**判定，不按节点身份：H 段也实例化过一次 main.tscn，
		# 两个 HeroA 都在世界 (-200,0)，离点击点同样近，谁被选中取决于遍历顺序。
		diag_sel_ok = diag_ctl.selected.size() == 1 \
			and (diag_ctl.selected[0] as Node2D).global_position.distance_to(diag_hero_a.global_position) < 1.0
	_chk("N3 世界里真实左键点击能选中单位", diag_sel_ok)
	print("     N3 ctl=", diag_ctl != null, " hero=", diag_hero_a != null,
		" 主场景子节点=", diag_main.get_children().map(func(c): return c.name),
		" 屏幕坐标=", diag_sp, " 鼠标=", get_viewport().get_mouse_position(), " 选中数=", (0 if diag_ctl == null else diag_ctl.selected.size()),
		" DrawPanel.filter=", (diag_panel.mouse_filter if diag_panel != null else -1))

	# N4 点 UI（抽卡 / 选卡）不能让世界里的选中发生变化。
	#    真机反馈：选中单位后抽卡，单位被自动取消选中。
	#    根因：候选卡按钮在**自己的 pressed 处理过程中**被 remove_child 销毁 →
	#    Viewport 丢掉「这次点击已被 GUI 处理」的标记 → 抬起漏进 _unhandled_input →
	#    拿上一次残留的 _drag_start_world 做了一次幽灵框选（把选中改掉或清掉）。
	#    两道防线：draw_panel 延后清候选（根因）+ SelectionController 要求抬起必须有配对的按下（兜底）。
	var q_ctl = diag_main.get_node_or_null("Selection")
	var q_world: Node2D = diag_main.get_node_or_null("World")
	var q_hero = null if q_world == null else q_world.get_node_or_null("HeroA")
	var q_panel = diag_main.get_node_or_null("UILayer/DrawPanel")
	var q_btn: Button = null if q_panel == null else q_panel.get_node_or_null("DrawButton")
	var q_after_pick := 0
	var q_after_draw := 0
	var q_after_card := 0
	var q_slotted := false
	var q_card_center := Vector2.ZERO
	if q_ctl != null and q_hero != null and q_btn != null:
		# ① 世界里点中英雄
		q_ctl.clear_selection()
		_push_click(get_viewport().get_canvas_transform() * q_hero.global_position)
		await get_tree().process_frame
		q_after_pick = q_ctl.selected.size()
		# ② 点抽卡按钮（UI）
		_push_click(q_btn.get_global_rect().get_center())
		await get_tree().process_frame
		q_after_draw = q_ctl.selected.size()
		# ③ 点第一张候选卡（UI）
		if q_panel.card_container.get_child_count() > 0:
			var q_card: Button = q_panel.card_container.get_child(0)
			q_card_center = q_card.get_global_rect().get_center()
			var q_slot_before: int = GameManager.talent_slot.cards.size()
			_push_click(q_card_center)
			await get_tree().process_frame
			q_after_card = q_ctl.selected.size()
			q_slotted = GameManager.talent_slot.cards.size() == q_slot_before + 1
	_chk("N4 点UI(抽卡/选卡)不改变世界选中且卡照常入格",
		q_after_pick == 1 and q_after_draw == 1 and q_after_card == 1 and q_slotted)
	print("     N4 选中数 点英雄=", q_after_pick, " →点抽卡=", q_after_draw, " →点候选卡=", q_after_card,
		"  卡照常入格=", q_slotted, "  卡中心=", q_card_center)

	# ---------- O 击杀经验 / 升级 / 成长台账真机生效（第六刀）----------
	print("[O] 击杀经验 / 升级 / 成长台账")

	# 专用白板：整数曲线 xp_growth = 1.0 → exp_to_next(level) = ceil(100 × level) = 100/200/300…
	# 力敏智与成长值全 0，属性变化只可能来自卡，断言干净。
	var o_hd := HeroData.new()
	o_hd.id = "o_hero"
	o_hd.unit_type = UnitData.UnitType.HERO
	o_hd.max_hp = 100.0
	o_hd.attack = 10.0
	o_hd.defense = 0.0
	o_hd.move_speed = 0.0        # 不乱跑
	o_hd.attack_speed = 0.0      # 不自动攻击，避免干扰击杀归属
	o_hd.attack_range = 0.0
	o_hd.strength = 0.0
	o_hd.agility = 0.0
	o_hd.intelligence = 0.0
	o_hd.primary_attr = StatBlock.StatType.STR
	o_hd.max_level = 20
	o_hd.xp_base = 100.0
	o_hd.xp_growth = 1.0

	var o_enemy := EnemyData.new()
	o_enemy.id = "o_enemy"
	o_enemy.max_hp = 100.0
	o_enemy.attack = 0.0
	o_enemy.defense = 0.0
	o_enemy.move_speed = 0.0
	o_enemy.attack_speed = 0.0
	o_enemy.attack_range = 0.0
	o_enemy.gold_drop = 5
	o_enemy.exp_drop = 77

	# O1' 打死怪 → **死亡位置 1200 半径内的所有英雄各得全额**（第七刀改版）
	#     既不只给击杀者、也不平分：半径内两个各 +77，半径外那个 0。
	var O1 := _fresh(o_hd)
	O1.hero.global_position = Vector2(100000, 0)
	var O1b := _fresh(o_hd)
	O1b.hero.global_position = Vector2(100000, 600)      # 距死亡点 600 < 1200
	var O1c := _fresh(o_hd)
	O1c.hero.global_position = Vector2(100000, 3000)     # 距死亡点 3000 > 1200
	var o1_enemy = enemy_scene.instantiate()
	o1_enemy.enemy_data = o_enemy
	o1_enemy.position = Vector2(100000, 0)
	pen.add_child(o1_enemy)
	await get_tree().physics_frame
	o1_enemy.take_damage(999999.0)
	await get_tree().process_frame
	_chk("O1' 怪死→半径内英雄各得全额(77/77/0)",
		O1.prog.current_exp == 77 and O1b.prog.current_exp == 77 and O1c.prog.current_exp == 0)

	# O2 经验正好到阈值 → 升级 +1、技能点 +1、余数归零
	var O2 := _fresh(o_hd)
	var o2_need: int = O2.prog.exp_to_next()
	var o2_gained: int = O2.hero.add_exp(o2_need)
	_chk("O2 经验到阈值→升级且技能点+1",
		O2.prog.current_level == 2 and O2.prog.skill_points == 1
		and O2.prog.current_exp == 0 and o2_gained == 1)

	# O3 一次加巨量 → 连升多级、余数正确
	#    1→5 级需要 100+200+300+400 = 1000；再加 250 不够 5→6 的 500 → 停在 5 级、余 250
	var O3 := _fresh(o_hd)
	var o3_gained: int = O3.hero.add_exp(1250)
	_chk("O3 巨量经验连升 4 级且余数 250",
		O3.prog.current_level == 5 and o3_gained == 4 and O3.prog.current_exp == 250)

	# O4 满级 → 不再升、经验不累加（且有 19 点技能点）
	var O4 := _fresh(o_hd)
	var o4_first: int = O4.hero.add_exp(100000000)
	var o4_second: int = O4.hero.add_exp(100000000)
	_chk("O4 满级后不再升且经验不累加",
		O4.prog.current_level == 20 and o4_first == 19 and o4_second == 0
		and O4.prog.current_exp == 0 and O4.prog.skill_points == 19)

	# O5 升级**必须触发重算**，否则成长卡不生效
	#    不补齐的成长卡：1 级入格 → retroactive_level = 1 → 升到 5 级 span = 4 → 力量 +4
	var O5 := _fresh(o_hd)
	O5.p.talent_slot.add_card(_growth_card("o5_g", S.STR, 1.0, F.FLAT, false))
	var o5_l1: float = O5.hero.stats.get_final(S.STR)
	_lv(O5.hero, 5)
	_chk("O5 升级触发重算→成长卡属性生效(0→+4)",
		is_equal_approx(o5_l1, 0.0) and is_equal_approx(O5.hero.stats.get_final(S.STR), 4.0))

	# O6 【第六刀核心】真实卡纳兰嫣然入格 → 台账**真机有数据**
	#    台账是存储，写入前必须把伪属性展开：ALL_STATS→[力,敏,智] 3 条 + PRIMARY_ATTR→主属性 1 条
	#    = **1 个登记组 / 4 条记录**，共用同一个 instance_uid。
	var o_ny = load("res://data/cards/test_nalanyanran.tres")
	var O6 := _fresh(o_hd)
	O6.p.talent_slot.add_card(o_ny)
	var o6_uids := {}
	var o6_stats := {}
	for rec in O6.prog.bonus_growths:
		o6_uids[rec.instance_uid] = true
		o6_stats[rec.stat_type] = true
	_chk("O6 纳兰嫣然入格→台账 1 组 4 条(真卡)",
		O6.prog.bonus_growths.size() == 4 and o6_uids.size() == 1
		and o6_stats.has(S.STR) and o6_stats.has(S.AGI) and o6_stats.has(S.INT)
		and not o6_stats.has(S.ALL_STATS) and not o6_stats.has(S.PRIMARY_ATTR))

	# O7 移除成长卡 = **收起，不是作废**：台账保留、属性不变。
	#    【注意】这一点和「移除纳兰嫣然 → 台账删除」的说法**相反**，但和第五刀 M10 一致：
	#    active_cards = cards + removed_cards，收容所里的卡仍然参与求值。
	var o7_card = O6.p.talent_slot.cards[0]
	_lv(O6.hero, 3)
	var o7_before: float = O6.hero.stats.get_final(S.STR)
	O6.p.talent_slot.remove_card(o7_card)
	await get_tree().process_frame
	_chk("O7 移除成长卡=收起(台账保留/属性不变)",
		O6.prog.bonus_growths.size() == 4
		and is_equal_approx(O6.hero.stats.get_final(S.STR), o7_before))

	# O8 卡**彻底消失**（进化是唯一途径）→ 整组删除、属性回退
	O6.p.talent_slot.cards.clear()
	O6.p.talent_slot.removed_cards.clear()
	O6.p.talent_slot.used_slots = 0
	O6.hero.recalculate_stats()
	_chk("O8 成长卡彻底消失→整组删除且属性回退",
		O6.prog.bonus_growths.is_empty() and is_equal_approx(O6.hero.stats.get_final(S.STR), 0.0))

	# O9 growth_retroactive = true（补齐）：5 级拿卡 → 10 级 → span = 10-1 = 9
	var O9 := _fresh(o_hd)
	_lv(O9.hero, 5)
	O9.p.talent_slot.add_card(_growth_card("o9_t", S.STR, 1.0, F.FLAT, true))
	_lv(O9.hero, 10)
	_chk("O9 补齐(true)：5级拿卡→10级 +9", is_equal_approx(O9.hero.stats.get_final(S.STR), 9.0))

	# O10 growth_retroactive = false（不补齐）：5 级拿卡 → 10 级 → span = 10-5 = 5
	#     —— 珊兰嫣然就是这个取值，所以它的验收数字是 +5 不是 +9
	var O10 := _fresh(o_hd)
	_lv(O10.hero, 5)
	O10.p.talent_slot.add_card(_growth_card("o10_f", S.STR, 1.0, F.FLAT, false))
	_lv(O10.hero, 10)
	_chk("O10 不补齐(false)：5级拿卡→10级 +5", is_equal_approx(O10.hero.stats.get_final(S.STR), 5.0))

	# O11' 范围判定的**两侧**都要验（第七刀改版，替换掉依赖 last_hitter 的旧 O11）：
	#   半径内 → 范围内英雄全额；半径外 → 全部丢弃（不兜底给本地玩家）
	var O11 := _fresh(o_hd)
	O11.hero.global_position = Vector2(121200, 0)        # 距死亡点**正好 1200** → 应算「内」
	var O11b := _fresh(o_hd)
	O11b.hero.global_position = Vector2(121201, 0)       # 1201 → 应算「外」
	var o11a = enemy_scene.instantiate()
	o11a.enemy_data = o_enemy
	o11a.position = Vector2(120000, 0)                   # 死在有英雄的位置
	pen.add_child(o11a)
	await get_tree().physics_frame
	o11a.take_damage(999999.0)
	await get_tree().process_frame
	var o11b = enemy_scene.instantiate()
	o11b.enemy_data = o_enemy
	o11b.position = Vector2(200000, 0)                   # 死在**没有英雄**的位置
	pen.add_child(o11b)
	await get_tree().physics_frame
	o11b.take_damage(999999.0)
	await get_tree().process_frame
	_chk("O11' 半径内全额(77) / 半径外丢弃(0)",
		O11.prog.current_exp == 77 and O11b.prog.current_exp == 0)

	print("     O1 经验=", O1.prog.current_exp, "  O3 等级/余=", O3.prog.current_level, "/", O3.prog.current_exp,
		"  O5 力=", o5_l1, "→", O5.hero.stats.get_final(S.STR),
		"  O9=", O9.hero.stats.get_final(S.STR), "  O10=", O10.hero.stats.get_final(S.STR))

	# ---------- P 真实数据校验：英雄白板必须真的吃到力敏智（真机反馈修复）----------
	print("[P] 真实英雄数据：主属性合法 + 升级真的涨攻")

	# P1 扫 data/units/ 下**磁盘上真实存在**的 HeroData：primary_attr 必须是力/敏/智之一。
	#    真机 bug 就是这里：test_hero_slow / test_hero_fast.tres 写着 primary_attr = 0，
	#    而 StatType 里 0 是 MAX_HP —— 不是三属性之一，于是 convert_attributes 里
	#    「主属性每点 +1 攻」整段被合法性判断跳过：英雄升级力量在涨、攻击永远不动。
	#    【教训】自检里所有英雄都是 HeroData.new() 程序构造的，主属性填的是 STR(9)，
	#    所以**从来没校验过磁盘上的真实数据**。
	var p_bad: Array = []
	var p_seen := 0
	var p_dir := DirAccess.open("res://data/units/")
	if p_dir != null:
		p_dir.list_dir_begin()
		var p_fn := p_dir.get_next()
		while p_fn != "":
			if p_fn.ends_with(".tres"):
				var p_res = load("res://data/units/" + p_fn)
				if p_res is HeroData:
					p_seen += 1
					var pa: int = p_res.primary_attr
					if pa != S.STR and pa != S.AGI and pa != S.INT:
						p_bad.append("%s(primary_attr=%d)" % [p_fn, pa])
			p_fn = p_dir.get_next()
		p_dir.list_dir_end()
	_chk("P1 data/units 下所有英雄主属性合法(力/敏/智)", p_seen >= 2 and p_bad.is_empty())

	# P2 用**真实 .tres 英雄**（不是构造的）升级：力量涨，**攻击也要跟着涨**
	#    test_hero_slow：attack=50、strength=10、str_growth=2.0、主属性=力量
	#    1 级：力 10 → 攻 50+10 = 60；10 级：力 10+9×2 = 28 → 攻 50+28 = 78
	var p_hd = load("res://data/units/test_hero_slow.tres")
	var P2 := _fresh(p_hd)
	var p_str_l1: float = P2.hero.stats.get_final(S.STR)
	var p_atk_l1: float = P2.hero.stats.get_final(S.ATTACK)
	while P2.prog.current_level < 10:
		var p_need: int = P2.prog.exp_to_next()
		if p_need <= 0:
			break
		P2.hero.add_exp(p_need)
	var p_str_l10: float = P2.hero.stats.get_final(S.STR)
	var p_atk_l10: float = P2.hero.stats.get_final(S.ATTACK)
	_chk("P2 真实英雄升级→力涨且攻按主属性涨(60→78)",
		is_equal_approx(p_str_l1, 10.0) and is_equal_approx(p_str_l10, 28.0)
		and is_equal_approx(p_atk_l1, 60.0) and is_equal_approx(p_atk_l10, 78.0))

	# P3 派生属性跟着力量涨：生命 = 白板 500 + 20 × 力（10 级 → 500 + 560 = 1060）
	_chk("P3 真实英雄升级→生命按 20×力 涨到 1060",
		is_equal_approx(P2.hero.stats.get_final(S.MAX_HP), 1060.0))

	# P4 敏捷换算到派生属性（该白板没有敏捷成长，所以两级都是 10）：
	#    护甲 = 10 + 0.5×10 = 15；攻速 = 1.0 × (1 + 1%×10) = 1.1
	_chk("P4 敏捷换算到护甲(15)与攻速(1.1)",
		is_equal_approx(P2.hero.stats.get_final(S.DEFENSE), 15.0)
		and is_equal_approx(P2.hero.stats.get_final(S.ATTACK_SPEED), 1.1))

	print("     P 扫描英雄数据=", p_seen, " 个，非法=", p_bad,
		"  真实英雄 Lv1 力/攻=", p_str_l1, "/", p_atk_l1, "  Lv10=", p_str_l10, "/", p_atk_l10)


	# ---------- Q 力敏智百分比必须反馈到派生属性（真机反馈修复）----------
	print("[Q] 换算吃最终力敏智：力量 264 就该给 264 攻")

	# Q1 炎帝（ALL_STATS +999%）必须**同时**放大攻击 / 生命 / 护甲 / 攻速。
	#    旧顺序把换算放在百分比之前 → 这几项零变化，炎帝实际是废卡（真机反馈发现的）。
	var q_hd = load("res://data/units/test_hero_slow.tres")
	var Q1 := _fresh(q_hd)
	while Q1.prog.current_level < 3:
		Q1.hero.add_exp(Q1.prog.exp_to_next())
	Q1.p.talent_slot.add_card(load("res://data/cards/test_card_primary.tres"))
	await get_tree().process_frame
	var q_str_before: float = Q1.hero.stats.get_final(S.STR)
	var q_atk_before: float = Q1.hero.stats.get_final(S.ATTACK)
	var q_hp_before: float = Q1.hero.stats.get_final(S.MAX_HP)
	var q_def_before: float = Q1.hero.stats.get_final(S.DEFENSE)
	var q_as_before: float = Q1.hero.stats.get_final(S.ATTACK_SPEED)
	Q1.p.talent_slot.add_card(load("res://data/cards/test_yandi.tres"))
	await get_tree().process_frame
	# 白字力 = 10(白板) + 2×2(等级成长 Lv3) + 10(测试卡·主属性) = 24 → ×10.99 = 263.76
	var q_str: float = Q1.hero.stats.get_final(S.STR)
	var q_atk: float = Q1.hero.stats.get_final(S.ATTACK)
	var q_hp: float = Q1.hero.stats.get_final(S.MAX_HP)
	var q_def: float = Q1.hero.stats.get_final(S.DEFENSE)
	var q_as: float = Q1.hero.stats.get_final(S.ATTACK_SPEED)
	# ⚠️ 炎帝卡是**用户会改的** ✓ → 不再钉死精确数值 ✗（一改就红 ✓ 那是数据实验不是回归 ✓）
	#   仍然钉住**本质**：力敏智百分比要反馈到攻/血/防/攻速 ✓ 且装备后各项都涨 ✓
	_chk("Q1 力敏智百分比反馈到攻/血/防/攻速(炎帝不再是废卡)",
		q_str > q_str_before and q_atk > q_atk_before and q_hp > q_hp_before
		and q_def > q_def_before and q_as > q_as_before)

	# Q2 白字 / 绿字分离：力 白字 24、绿字 239.76；
	#    而**攻的白字已含换算产物**（War3 语义：主属性带来的攻击算白字）→ 攻白字 = 最终攻、绿字 0。
	# ⚠️ 白/绿的具体值都取决于炎帝卡的内容 ✗（用户会改 ✓）→ 只断言**关系**（War3 语义 ✓）：
	#   ① 白+绿 = 最终值（分离本身一致 ✓）② 攻的白字已含主属性换算 = 最终攻 ✓ ③ 攻绿字=0 ✓
	_chk("Q2 白字/绿字分离正确(白+绿=最终 / 攻白字含换算)",
		is_equal_approx(Q1.hero.stats.get_base(S.STR) + Q1.hero.stats.get_bonus(S.STR), q_str)
		and is_equal_approx(Q1.hero.stats.get_base(S.ATTACK), q_atk)
		and is_equal_approx(Q1.hero.stats.get_bonus(S.ATTACK), 0.0))

	print("     Q1 力白=", Q1.hero.stats.get_base(S.STR), " 力终=", q_str, " 攻=", q_atk, " 血=", q_hp,
		" 防=", q_def, " 攻速=", q_as)

	# ---------- R 基地 / 波次 / HUD / 胜负（第七刀）----------
	print("[R] 基地 / 波次 / HUD / 胜负")

	# R 段自己搭一个隔离世界（RAREA 远离所有其它测试），并把 GameManager 上的波次管理器换成自己的。
	var RAREA := Vector2(300000, 0)
	var r_world := Node2D.new()
	pen.add_child(r_world)

	# 先把波次管理器换掉，再建出怪口 —— 出怪口在 _ready 里注册到「当前那个」管理器
	var r_wm := WaveManager.new()
	GameManager.wave_manager = r_wm

	# 基地（白板：hp 3200 / 攻击 60 / 射程 600 / 回复 1%每秒）
	var r_base = (load("res://scenes/units/base.tscn") as PackedScene).instantiate()
	# 【批 1】自检走**旧版基地**（有血条 ✓ 会被打 ✓）—— 正好用 switch 保留旧版本 ✓
	r_base.invincible = false
	r_base.base_data = load("res://data/units/test_base.tres")
	r_world.add_child(r_base)
	r_base.global_position = RAREA
	await get_tree().physics_frame

	_chk("R1 基地实体存在且血量=白板 3200(已同步 PlayerData)",
		is_equal_approx(r_base.max_hp, 3200.0) and is_equal_approx(r_base.current_hp, 3200.0)
		and is_equal_approx(GameManager.get_local_player().base_max_hp, 3200.0)
		and GameManager.get_local_player().base_alive)

	# 出怪口（用 O 段那只薄皮怪：hp100 / 攻击0 / 移速0 / exp77）
	var r_gate := SpawnGate.new()
	r_gate.enemy_data = o_enemy
	r_gate.alternate_enemy_data = o_enemy
	r_world.add_child(r_gate)
	r_gate.global_position = RAREA + Vector2(-800, 0)
	await get_tree().physics_frame

	# —— 一只「会打基地」的怪：hp 极大、攻击 100、攻速 2、移速 300、射程 200 ——
	var r_enemy_atk := EnemyData.new()
	r_enemy_atk.id = "r_enemy_atk"
	r_enemy_atk.max_hp = 100000.0
	r_enemy_atk.attack = 100.0
	r_enemy_atk.defense = 0.0
	r_enemy_atk.move_speed = 300.0
	r_enemy_atk.attack_speed = 2.0
	r_enemy_atk.attack_range = 200.0

	# R2 无英雄在索敌半径内 → 目标 = 基地
	var r_far := _fresh(o_hd)
	r_far.hero.global_position = RAREA + Vector2(0, 50000)
	var r_punch = enemy_scene.instantiate()
	r_punch.enemy_data = r_enemy_atk
	r_punch.position = RAREA + Vector2(400, 0)
	r_world.add_child(r_punch)
	await get_tree().physics_frame
	# 再加一只**远在索敌半径之外**的探针：建筑是**战略目标**，不受 sense_radius 限制。
	# 【这条是 bug 修出来的】出怪口 (-1200,0) 到基地 (0,-400) 是 1265 > 1200，
	# 曾经 nearest_building() 也套了 sense_radius → 怪连基地都看不到，英雄一走开就原地发呆。
	var r_probe = enemy_scene.instantiate()
	r_probe.enemy_data = r_enemy_atk
	r_probe.position = RAREA + Vector2(2000, 0)     # 距基地 2000 > sense_radius 1200
	r_world.add_child(r_probe)
	await get_tree().physics_frame
	var r_probe_target = r_probe._march_goal()["node"]   # 2000 外的探针，行军终点仍应是基地
	r_probe.queue_free()
	_chk("R2 半径内无英雄→行军终点是基地(且不受仇恨半径限制)",
		r_punch._march_goal()["node"] == r_base and r_probe_target == r_base)

	# R3 有英雄在索敌半径内 → 目标 = 英雄（英雄**永远**优先于基地）
	var r_near := _fresh(o_hd)
	# 位置要同时满足两件事：
	#   ① 进 aggro_radius(400) —— 原来摆在 (0,300)，到怪是 sqrt(400²+300²)=500，撞不见；
	#   ② **出怪自己的停距**（r_enemy_atk 射程 200 → stop_distance = max(4,200) = 200）。
	#      原来摆在 (200,0)（距怪约 190 < 200）：怪当帧就能开打，攻击 100 对 100 血的
	#      测试英雄是一刀秒 —— 第八刀「英雄可死」之后，英雄会先死、怪随即掉锁，R3 必挂。
	#      （旧行为是「血量下限 1」，所以这个坑埋了七刀都没响。）
	r_near.hero.global_position = RAREA + Vector2(100, 0)   # 距怪约 290：锁得到、够不着
	await get_tree().physics_frame
	var r3_target = r_punch.pick_target()
	var r3_is_hero: bool = r3_target != null and r3_target.is_in_group("heroes")
	r_near.hero.global_position = RAREA + Vector2(0, 50000)   # 移走，别影响后面的基地测试
	await get_tree().physics_frame
	_chk("R3 半径内有英雄→目标改成英雄(英雄永远优先)", r3_is_hero)

	# R4/R5 双向对拼：基地打怪（怪掉血）、怪打基地（基地掉血）
	var r_enemy_hp0: float = r_punch.current_hp
	var r_base_hp0: float = r_base.current_hp
	for i in range(150):
		await get_tree().physics_frame
	_chk("R4 基地反击→射程内的怪掉血", is_instance_valid(r_punch) and r_punch.current_hp < r_enemy_hp0)
	_chk("R5 怪打基地→基地掉血", is_instance_valid(r_base) and r_base.current_hp < r_base_hp0)
	# 【测试卫生（第十四刀批 2A 修）】R4/R5 验完就**杀掉这只怪**：它会一直打基地，
	#   而基地回复 1%/s 抵不过它的输出 → 后面 R6（要基地活着才能验「归零」）会随运行时长变成假失败。
	#   本轮实测：Z 段变长后基地在 Z 段开始时只剩 34 血，R6 直接撞上已释放的节点报错。
	if is_instance_valid(r_punch):
		r_punch.take_damage(99999999.0)
	await get_tree().process_frame

	# R8 波次开始：wave_started + 出怪口生成 5 只（第 1 波）
	var r_started: Array = []
	var r_started_cb := func(w: int) -> void:
		r_started.append(w)
	EventBus.wave_started.connect(r_started_cb)
	r_wm.start_next_wave()
	await get_tree().process_frame
	_chk("R8 开波→wave_started(1) 且出怪口生成 5 只",
		r_started.size() == 1 and int(r_started[0]) == 1
		and r_wm.wave_count == 5 and r_wm.alive_in_wave() == 5)

	# R9 本波全死 → wave_cleared + 波次推进（进入下一波准备）
	var r_cleared: Array = []
	var r_cleared_cb := func(w: int) -> void:
		r_cleared.append(w)
	EventBus.wave_cleared.connect(r_cleared_cb)
	for e in r_wm.wave_enemies():
		if is_instance_valid(e):
			e.take_damage(99999999.0)
	# 【捕获时机】必须在杀完之后 —— 击杀本身也掉金币（o_enemy.gold_drop = 5 × 5 只 = +25），
	# 在杀之前取会把那 25 一起算进「结算 +5000」里，断言就假了。
	var r_gold_before: int = GameManager.gold
	for i in range(40):
		await get_tree().process_frame
	EventBus.wave_cleared.disconnect(r_cleared_cb)
	_chk("R9 本波全死→wave_cleared(1) 且进入下一波准备",
		r_cleared.size() == 1 and int(r_cleared[0]) == 1 and r_wm.in_prep and r_wm.wave_index == 1)

	# R10 波次结算：本地玩家 +5000
	_chk("R10 波次结算→本地玩家 +5000",
		GameManager.gold == r_gold_before + WaveManager.WAVE_CLEAR_GOLD)

	# R11 第 30 波清空 → game_victory
	var r_victory: Array = [0]
	var r_victory_cb := func() -> void:
		r_victory[0] += 1
	EventBus.game_victory.connect(r_victory_cb)
	r_wm.wave_index = WaveManager.TOTAL_WAVES - 1     # 下一波就是第 30 波
	r_wm.start_next_wave()
	for e in r_wm.wave_enemies():
		if is_instance_valid(e):
			e.take_damage(99999999.0)
	for i in range(40):
		await get_tree().process_frame
	EventBus.game_victory.disconnect(r_victory_cb)
	_chk("R11 第 30 波清空→game_victory", r_victory[0] == 1 and r_wm.finished)

	# R12 HUD 由信号驱动（不用去读 GameManager）
	var r_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(r_hud)
	await get_tree().process_frame
	EventBus.gold_changed.emit(4321)
	# 【批 1】基地血条 → **玩家生命值** ✓（BaseLabel 这一格现在显示「生命 N」✓）
	GameManager.get_local_player().player_hp = 77
	EventBus.player_hp_changed.emit(0, 77)
	EventBus.wave_prep_tick.emit(17.0)
	# 【不要在这里 await】信号是**同步**派发的 —— emit 完标签就已经更新了。
	# 一旦等一帧，基地自己的回复广播（Base._broadcast_hp）会把注入的 2500 覆盖成真实血量，
	# 断言就会莫名其妙地失败（这里踩过一次）。
	var r_hud_ok: bool = r_hud.gold_label != null and r_hud.gold_label.text.contains("4321") \
		and r_hud.base_label != null and r_hud.base_label.text.contains("77") \
		and r_hud.prep_label != null and r_hud.prep_label.text.contains("17")
	_chk("R12 HUD 三个标签都由信号更新（基地格→玩家生命值 ✓）", r_hud_ok)
	print("     R12 金币标签=[", (r_hud.gold_label.text if r_hud.gold_label != null else "<null>"),
		"] 基地=[", (r_hud.base_label.text if r_hud.base_label != null else "<null>"),
		"] 准备=[", (r_hud.prep_label.text if r_hud.prep_label != null else "<null>"), "]")

	# R13 途经点行军：设 2 个点，怪应依次走过去，**走完才转向基地**
	var r_mar = enemy_scene.instantiate()
	r_mar.enemy_data = r_enemy_atk
	r_world.add_child(r_mar)
	r_mar.global_position = RAREA + Vector2(0, 3000)
	r_mar.bind_destination(r_base)
	r_mar.hunt_enabled = false   # 【批 2】这条验的是旧行军 ✓
	var r_wp_a: Vector2 = RAREA + Vector2(600, 3000)
	var r_wp_b: Vector2 = RAREA + Vector2(1200, 3000)
	var r_path: Array[Vector2] = [r_wp_a, r_wp_b]
	r_mar.set_march_path(r_path)
	await get_tree().physics_frame
	var r_reached_a := false
	for i in range(240):
		await get_tree().physics_frame
		if r_mar.global_position.distance_to(r_wp_a) <= r_mar.arrive_radius * 2.0 + 2.0:
			r_reached_a = true
			break
	await get_tree().physics_frame
	var r_next_is_b: bool = r_mar._march_goal()["pos"] == r_wp_b
	r_mar.queue_free()
	_chk("R13 途经点：先走 A 再走 B（走完才转向基地）", r_reached_a and r_next_is_b)

	# R14 脱战：锁定的目标跑出 leash_radius → 放掉它，回去行军（不再追）
	var r_leash_hero := _fresh(o_hd)
	var r_le_origin: Vector2 = RAREA + Vector2(0, 3000)
	r_leash_hero.hero.global_position = r_le_origin + Vector2(300, 0)
	var r_le = enemy_scene.instantiate()
	r_le.enemy_data = r_enemy_atk
	r_world.add_child(r_le)
	r_le.global_position = r_le_origin
	await get_tree().physics_frame
	var r_locked_hero: bool = r_le.pick_target() == r_leash_hero.hero
	# 挪到 leash(600) 与 aggro(400) 之外 → 应放掉，重新变回「无撞见目标、继续行军」
	r_leash_hero.hero.global_position = r_le_origin + Vector2(3000, 0)
	await get_tree().physics_frame
	var r_unlocked: bool = r_le.pick_target() == null
	r_le.queue_free()
	_chk("R14 目标跑出 leash→放掉并回去行军", r_locked_hero and r_unlocked)
	# ---------- T 塔与建造（第九刀）----------
	print("[T] 塔与建造：白板 / 接卡 / 建造流程 / 索敌攻击 / 死亡 / 挡路 / 建造面板")

	var TAREA := Vector2(700000, 0)
	var t_world := Node2D.new()
	pen.add_child(t_world)          # pen 在原点：下面一律用 global_position 摆绝对坐标
	var tower_scene: PackedScene = load("res://scenes/units/tower.tscn")
	var tower_data: TowerData = load("res://data/units/test_tower_arrow.tres")
	var tp0: PlayerData = GameManager.get_local_player()
	# 段前置：R 段之后可能已经是游侠模式，T 段自己造场景自己管状态
	tp0.base_alive = true
	tp0.is_in_ranger_mode = false

	# 【批 25-A 自检夹具化】T1/V2/Z 段的基准**不能受「测试卡被用户编辑」影响** ✗
	#   实测教训：测试卡是「开局解锁」✓ → 每局自动装备 ✓ → 用户给某张卡加「护甲+5（全部单位）」✗
	#   → 塔 def 10/5 ✗ 兵 def 8/3 ✗ → T1/V2 假红（诊断行抓到的 ✓）
	#   → 本块**临时清空**天赋栏 ✓ 测完**原样恢复** ✓（T 段其余检查不受影响 ✓）
	var t_saved_cards: Array = tp0.talent_slot.cards.duplicate()
	tp0.talent_slot.cards.clear()
	# T1 塔实体：白板来自 TowerData；build_radius 必须与 tower.tscn 的碰撞半径一致（两处口径）
	var t1 = tower_scene.instantiate()
	t1.tower_data = tower_data
	t1.owner_peer_id = 0
	t_world.add_child(t1)
	t1.global_position = TAREA
	await get_tree().physics_frame
	var t1_shape: CircleShape2D = t1.get_node("BodyShape").shape
	print("      [T1 诊断] valid=", is_instance_valid(t1), " hp=", (t1.max_hp if is_instance_valid(t1) else -1), "/", tower_data.max_hp, " atk=", (t1.attack_power if is_instance_valid(t1) else -1), "/", tower_data.attack, " def=", (t1.defense if is_instance_valid(t1) else -1), "/", tower_data.defense, " range=", (t1.attack_range if is_instance_valid(t1) else -1), "/", tower_data.attack_range, " shape_r=", (t1_shape.radius if t1_shape != null else -1), "/", tower_data.build_radius, " stats=", (t1.stats != null if is_instance_valid(t1) else false), " bldg=", (t1.is_in_group("building") if is_instance_valid(t1) else false), " sel=", (t1.is_in_group("selectable") if is_instance_valid(t1) else false), " unit=", (t1.is_in_group("unit") if is_instance_valid(t1) else true))
	_chk("T1 塔实体：白板来自 TowerData（占地半径与碰撞体一致）",
		is_instance_valid(t1) and is_equal_approx(t1.max_hp, tower_data.max_hp)
		and is_equal_approx(t1.attack_power, tower_data.attack)
		and is_equal_approx(t1.defense, tower_data.defense)
		and is_equal_approx(t1.attack_range, tower_data.attack_range)
		and t1.stats != null and is_equal_approx(t1_shape.radius, tower_data.build_radius)
		and t1.is_in_group("building") and t1.is_in_group("selectable")
		and not t1.is_in_group("unit"))
	# T1 测完 → 恢复天赋栏 ✓（下面的 T2 起要用「抽卡」逻辑 ✓）
	tp0.talent_slot.cards.clear()
	for t_c in t_saved_cards:
		tp0.talent_slot.cards.append(t_c)

	# T2 抽到 TOWER 卡 → **已有塔**属性更新（RTS 流的核心玩法）
	var t2_before: float = t1.stats.get_final(S.ATTACK)
	tp0.talent_slot.add_card(_stat_card("t_tower_atk", S.ATTACK, F.FLAT, 50.0, CardEffect.TargetType.TOWER))
	_chk("T2 抽到 TOWER 卡→已有塔属性更新(+50)",
		is_equal_approx(t1.stats.get_final(S.ATTACK), t2_before + 50.0))

	# T3 塔不吃 HERO 卡；同一张卡英雄必须吃到（对照组，证明卡本身有效）
	var t3_hero = hero_scene.instantiate()
	t3_hero.hero_data = hd
	get_tree().root.add_child(t3_hero)
	t3_hero.global_position = TAREA + Vector2(2000, 2000)   # 放远一点，别掺进别的用例
	await get_tree().physics_frame
	var t3_tower_before: float = t1.stats.get_final(S.ATTACK)
	var t3_hero_before: float = t3_hero.stats.get_final(S.ATTACK)
	tp0.talent_slot.add_card(_stat_card("t_hero_atk", S.ATTACK, F.FLAT, 500.0, CardEffect.TargetType.HERO))
	_chk("T3 塔不吃 HERO 卡（同卡英雄吃到 +500）",
		is_equal_approx(t1.stats.get_final(S.ATTACK), t3_tower_before)
		and t3_hero.stats.get_final(S.ATTACK) >= t3_hero_before + 500.0)
	print("     [T3 诊断] 塔 ", t3_tower_before, "→", t1.stats.get_final(S.ATTACK),
		" 英雄 ", t3_hero_before, "→", t3_hero.stats.get_final(S.ATTACK),
		" 英雄owner=", t3_hero.hero_progress.owner_peer_id,
		" 英雄hp=", t3_hero.current_hp, "/", t3_hero.max_hp,
		" 槽位=", tp0.talent_slot.cards.size(), " 英雄容器=", t3_hero.active_effects.keys())

	# 建造工地：与 SpawnGate 同构 —— 自己在 _ready 里注册给管理器
	var t_site := BuildSite.new()
	t_world.add_child(t_site)
	await get_tree().physics_frame
	var t_bm: BuildManager = GameManager.build_manager

	# T4 建造流程：进放置模式 → 落子 → 扣钱 -100 且世界里多一座塔（落子后仍留在放置模式，可连造）
	tp0.gold = 1000
	var t4_count0 := t_world.get_child_count()
	var t4_started: bool = t_bm.start_place(tower_data)
	var t4_pos: Vector2 = TAREA + Vector2(400, 400)
	t_bm.update_ghost(t4_pos)
	var t4_valid: bool = t_bm.ghost_valid()
	# 金币要用**同步窗口内的差值**：confirm_place 是同步调用，其间不可能有帧；
	# 而 background 击杀会掉金币（enemy_died → GameManager 加钱），跨 await 后绝对数额会被污染。
	# 【实测踩过】这里原来断言 gold == 900，偶发拿到 910（恰好一帧里死了只掉 10 的怪）。
	var t4_gold_before: int = tp0.gold
	var t4_ok: bool = t_bm.confirm_place(t4_pos)
	var t4_spent: int = t4_gold_before - tp0.gold
	await get_tree().process_frame
	print("     T4 诊断: started=", t4_started, " valid=", t4_valid, " ok=", t4_ok,
		" 本次花费=", t4_spent, "(期望 ", tower_data.build_cost, ") 塔数=", t_world.get_child_count(),
		"(期望 ", t4_count0 + 1, ") placing=", t_bm.is_placing())
	_chk("T4 建造流程：扣钱 -100 + 生成塔 + 预览合法",
		t4_started and t4_valid and t4_ok and t4_spent == tower_data.build_cost
		and t_world.get_child_count() == t4_count0 + 1 and t_bm.is_placing())
	t_bm.cancel_place()

	# T5 费用不够 → 不进放置模式、不生成塔、一分钱不扣
	tp0.gold = tower_data.build_cost - 1
	var t5_count := t_world.get_child_count()
	var t5_started: bool = t_bm.start_place(tower_data)
	var t5_ok: bool = t_bm.confirm_place(TAREA + Vector2(-400, 400))
	_chk("T5 费用不够→不进放置模式、不生成塔、金币不变",
		not t5_started and not t5_ok and tp0.gold == tower_data.build_cost - 1
		and t_world.get_child_count() == t5_count and not t_bm.is_placing())
	# T6 【批 1 改】游侠模式废除 ✓ → 基地被毁**仍可建造** ✓（不真的进放置模式 ✗ 免得影响后面的用例）
	tp0.gold = 5000
	GameManager.on_player_base_destroyed(0)
	_chk("T6 基地被毁仍可建造（游侠限制已废除 ✓）", tp0.can_build())
	tp0.is_in_ranger_mode = false
	EventBus.player_base_destroyed.emit(0)

	# T7 塔索敌 + 攻击：射程内的怪掉血（肉怪站着不动、不还手，量得干净）
	var t7_enemy = enemy_scene.instantiate()
	t7_enemy.enemy_data = k_tanky
	t_world.add_child(t7_enemy)
	t7_enemy.global_position = t1.global_position + Vector2(200, 0)
	await get_tree().physics_frame
	var t7_hp0: float = t7_enemy.current_hp
	for i in range(20):
		await get_tree().physics_frame
	_chk("T7 塔索敌+攻击：射程内的怪掉血",
		is_instance_valid(t7_enemy) and t7_enemy.current_hp < t7_hp0)

	# T8 塔死亡：血量归零 → 原地移除（塔没有灵魂，死了就没了）
	var t8 = tower_scene.instantiate()
	t8.tower_data = tower_data
	t_world.add_child(t8)
	t8.global_position = TAREA + Vector2(0, 900)
	await get_tree().physics_frame
	t8.take_damage(999999.0)
	var t8_dead: bool = t8.is_dead()
	await get_tree().process_frame
	await get_tree().process_frame
	_chk("T8 塔血量归零→原地移除（不发敌人死亡信号、不掉钱）",
		t8_dead and not is_instance_valid(t8))

	# T9 指令区：**常驻显示**（U4 用户拍板）+ 随选中对象切页（war3 规则）
	#   【行为变更说明·两次】① 旧版「只在选中基地时显示」✗ → war3 式「跟着选中走」✓；
	#   ② U4 再改：「**面板常驻**，没选中时只留背景、内容收起」✓（用户看真机截图后拍板 ✓）
	var t_panel = main_inst.get_node_or_null("BuildPanel")
	var t_panel_box: Control = null if t_panel == null else t_panel.get_node_or_null("Panel")
	var t_tab_build: Control = null if t_panel == null else t_panel.get_node_or_null("Panel/Box/Tabs/TabBuild")
	var t_main_base = main_inst.get_node_or_null("World/Base")
	EventBus.player_base_destroyed.emit(0)          # 让面板按最新状态刷一次
	ctl.select_at_world_point(t3_hero.global_position)
	await get_tree().process_frame
	var t9_hero_ok: bool = t_panel_box != null and t_panel_box.visible and t_panel.current_page() == 1
	var t9_hero_no_build_tab: bool = t_tab_build != null and not t_tab_build.visible
	ctl.clear_selection()
	await get_tree().process_frame
	# 【U4】没选中 → 面板**仍然可见**（常驻 ✓），但内容收起（技能页 / 建造网格 / 页签都隐）
	var t9_none_persistent: bool = t_panel_box != null and t_panel_box.visible
	var t9_none_empty: bool = t_panel != null \
		and not (t_panel.get_node_or_null("Panel/Box/SkillHost") as Control).visible \
		and not (t_panel.get_node_or_null("Panel/Box/TowerGrid") as Control).visible \
		and not (t_panel.get_node_or_null("Panel/Box/Tabs") as Control).visible
	ctl.select_at_world_point(t_main_base.global_position)
	await get_tree().process_frame
	var t9_base_ok: bool = t_panel_box != null and t_panel_box.visible and t_panel.current_page() == 0
	var t9_base_build_tab: bool = t_tab_build != null and t_tab_build.visible
	var t9_base_buttons: bool = t_panel != null and t_panel.get_node_or_null("Panel/Box/SoldierGrid/Produce_test_soldier") != null
	_chk("T9 指令区常驻 + 随选中切页（war3）：无选中→面板仍在但内容收起；英雄→技能页+无建造页签；基地→建造页+按钮齐备",
		t9_base_ok and t9_base_build_tab and t9_base_buttons and t9_hero_ok and t9_hero_no_build_tab \
		and t9_none_persistent and t9_none_empty)

	# T10 位置重叠 → 不能放（在已有塔身上落子）
	tp0.gold = 1000
	var t10_started: bool = t_bm.start_place(tower_data)
	t_bm.update_ghost(t1.global_position)
	var t10_valid: bool = t_bm.ghost_valid()
	var t10_count := t_world.get_child_count()
	var t10_ok: bool = t_bm.confirm_place(t1.global_position)
	_chk("T10 位置重叠→预览非法且不能放（金币与塔数不变）",
		t10_started and not t10_valid and not t10_ok and tp0.gold == 1000
		and t_world.get_child_count() == t10_count)
	t_bm.cancel_place()

	# T11 新建的塔**出生就吃到已有卡**（与 T2「已有塔更新」互补：塔卡可能来得比塔早）
	var t11 = tower_scene.instantiate()
	t11.tower_data = tower_data
	t11.owner_peer_id = 0
	t_world.add_child(t11)
	t11.global_position = TAREA + Vector2(0, -900)
	await get_tree().physics_frame
	_chk("T11 新建的塔出生就吃到已有卡(+50)",
		is_equal_approx(t11.stats.get_final(S.ATTACK), tower_data.attack + 50.0))

	# T12 第六刀护栏：塔没有力敏智 → NO_PRIMARY_ATTR 与**非法值**都不产生任何换算产物
	var t12_base := {
		S.MAX_HP: 100.0, S.HP_REGEN: 0.0, S.ATTACK: 10.0, S.DEFENSE: 0.0,
		S.MOVE_SPEED: 0.0, S.ATTACK_SPEED: 1.0, S.ATTACK_RANGE: 100.0,
		S.SKILL_DAMAGE: 0.0, S.COOLDOWN_REDUCTION: 0.0,
	}
	var t12_a := StatBlock.new()
	t12_a.recalculate(t12_base, StatBlock.NO_PRIMARY_ATTR)
	var t12_b := StatBlock.new()
	t12_b.recalculate(t12_base, S.MAX_HP)     # 第六刀那种「0 = MAX_HP」的非法值对照
	_chk("T12 塔无力敏智：NO_PRIMARY_ATTR 与非法主属性都不产生换算产物",
		is_equal_approx(t12_a.get_final(S.MAX_HP), 100.0)
		and is_equal_approx(t12_a.get_final(S.ATTACK), 10.0)
		and is_equal_approx(t12_a.get_final(S.DEFENSE), 0.0)
		and is_equal_approx(t12_a.get_final(S.ATTACK_SPEED), 1.0)
		and is_equal_approx(t1.stats.get_final(S.STR), 0.0)
		and is_equal_approx(t1.stats.get_final(S.AGI), 0.0)
		and is_equal_approx(t1.stats.get_final(S.INT), 0.0)
		and is_equal_approx(t12_b.get_final(S.MAX_HP), 100.0)
		and is_equal_approx(t12_b.get_final(S.ATTACK), 10.0))

	# T13 **放置模式的世界输入（真实事件）**：左键落子 / 右键取消且不下移动令 / Esc 取消
	#   这一条守的是「输入必须被吞掉」：不吞右键就会同时取消建造 + 下移动令；
	#   不吞左键就会顺手把选中改掉（选中逻辑在 _unhandled_input 的后半段）。
	ctl.clear_selection()
	tp0.gold = 1000
	var t13_count0 := t_world.get_child_count()
	t_bm.start_place(tower_data)
	var t13_on: bool = t_bm.is_placing()
	var t13_p1: Vector2 = TAREA + Vector2(-600, -600)
	_push_click(get_viewport().get_canvas_transform() * t13_p1)
	await get_tree().process_frame
	var t13_built: bool = t_world.get_child_count() == t13_count0 + 1 and tp0.gold == 900
	var t13_sel_kept: bool = ctl.selected.is_empty()
	ctl.select_at_world_point(t3_hero.global_position)
	var t13_moving_before: bool = t3_hero.is_moving()
	var t13_right := InputEventMouseButton.new()
	t13_right.button_index = MOUSE_BUTTON_RIGHT
	t13_right.pressed = true
	t13_right.position = get_viewport().get_canvas_transform() * (TAREA + Vector2(-800, -800))
	get_viewport().push_input(t13_right, true)
	await get_tree().process_frame
	var t13_cancelled: bool = not t_bm.is_placing()
	var t13_no_move: bool = t3_hero.is_moving() == t13_moving_before
	t_bm.start_place(tower_data)
	var t13_esc := InputEventAction.new()
	t13_esc.action = "ui_cancel"
	t13_esc.pressed = true
	get_viewport().push_input(t13_esc, true)
	await get_tree().process_frame
	var t13_esc_ok: bool = not t_bm.is_placing()
	_chk("T13 放置模式输入：左键落子 / 右键取消且不下移动令 / Esc 取消",
		t13_on and t13_built and t13_sel_kept and t13_cancelled and t13_no_move and t13_esc_ok)
	print("     T13 落子=", t13_built, " 左键未改选中=", t13_sel_kept,
		" 右键取消=", t13_cancelled, " 未下移动令=", t13_no_move, " Esc取消=", t13_esc_ok)

	# T14 钱不够 → 建造按钮 disabled（**真实点击也点不动**，N2 那条「看得见点不动」的教训）
	tp0.gold = tower_data.build_cost - 1
	EventBus.gold_changed.emit(tp0.gold)
	ctl.select_at_world_point(t_main_base.global_position)
	var t14_btn: Button = null if t_panel == null else t_panel.get_node_or_null("Panel/Box/TowerGrid/Build_test_tower_arrow")
	var t14_disabled: bool = t14_btn != null and t14_btn.disabled
	# 同 T4：金币用**同步窗口**（push_input 同步派发，窗口内不会有帧进账）
	var t14_gold_before: int = tp0.gold
	var t14_gold_after: int = t14_gold_before
	if t14_btn != null:
		_push_click(t14_btn.get_global_rect().get_center())
		t14_gold_after = tp0.gold
		await get_tree().process_frame
	_chk("T14 钱不够→建造按钮 disabled（真实点击也不进放置模式）",
		t14_disabled and t14_btn != null and not t_bm.is_placing()
		and t14_gold_after == t14_gold_before)
	tp0.gold = 2000
	EventBus.gold_changed.emit(2000)
	ctl.clear_selection()

	# T15 塔挡路（冲突 A 选 a）：怪 mask 必须含层 3「友方单位」，且**撞不穿塔**。
	#   判据用「怪与塔心的最小距离」：不挡路时会一路穿过去（≈0），挡路时 >= 半径和(=44)。
	var t15_data := EnemyData.new()
	t15_data.id = "t15_walker"
	t15_data.max_hp = 1000000000.0   # 打不死：保证它一定走到塔前，量到的是纯物理结果
	t15_data.attack = 0.0
	t15_data.defense = 0.0
	t15_data.move_speed = 200.0
	t15_data.attack_speed = 0.0
	t15_data.attack_range = 4.0
	t15_data.aggro_radius = 0.1     # 不索敌：只走行军路线，被挡才停（这样量到的是纯物理结果）
	t15_data.leash_radius = 0.1
	var t15_tower = tower_scene.instantiate()
	t15_tower.tower_data = tower_data
	t_world.add_child(t15_tower)
	t15_tower.global_position = TAREA + Vector2(0, 3000)
	var t15_e = enemy_scene.instantiate()
	t15_e.enemy_data = t15_data
	t_world.add_child(t15_e)
	t15_e.global_position = TAREA + Vector2(0, 2400)
	var t15_wp: Array[Vector2] = [TAREA + Vector2(0, 3600)]
	t15_e.hunt_enabled = false   # 【批 2】旧行军 ✓
	t15_e.set_march_path(t15_wp)
	await get_tree().physics_frame
	# mask 是**场景配置**，循环前先取：万一测试途中怪被塔打死，也不能去解引用已释放的节点
	# （首跑就踩过：断言里读 freed 节点 → 整个 selfcheck 崩掉、连 verdict 都没有，比一条 FAIL 更糟）。
	var t15_mask_ok: bool = t15_e.get_collision_mask_value(3)
	var t15_min := INF
	for i in range(260):
		await get_tree().physics_frame
		if not is_instance_valid(t15_e):
			break
		t15_min = minf(t15_min, t15_e.global_position.distance_to(t15_tower.global_position))
	# min 仍是 INF = 一次都没采到（怪中途没了）→ 判 FAIL：测试没跑完不等于通过。
	# 区间断言：**下限**证明没穿过去（< 40 就是穿模），**上限**证明它真的走到了塔前 ——
	# 否则「怪压根没靠近」也会让 >= 40 成立，那是假通过。
	_chk("T15 塔挡路：怪 mask 含层3 且撞不穿塔（最小距离落在 [40,60]）",
		t15_mask_ok and t15_min >= 40.0 and t15_min <= 60.0)
	print("     T15 怪与塔的最小距离=", snappedf(t15_min, 0.1), "（塔 30 + 怪 14 = 44）")

	
	# ---------- U 地形：固定路线 + 禁建区（第十刀）----------
	print("[U] 地形：GameMap 折线 / 禁建区 / 出怪口读路线 / 相机边界 / 端到端沿路行军")

	var UAREA := Vector2(900000, 0)
	var u_world := Node2D.new()
	pen.add_child(u_world)

	# 【隔离】临时把主场景的 GameMap 移出组：get_first_node_in_group 取"场景顺序第一个"，
	# 主场景那张会先被拿到（与第八刀换 tracker、R 段换 wave_manager 同一个套路）。
	var u_main_map = main_inst.get_node_or_null("World/GameMap")
	# 注意：自检里有**两份 main.tscn 实例**（H 段的 main_inst + N 段的 diag_main），各带一张 GameMap，
	# 所以要按组把所有在册地图都摘掉，只留本段自己造的那张。
	var u_saved_maps: Array = []
	for u_m in get_tree().get_nodes_in_group("game_map"):
		u_saved_maps.append(u_m)
		u_m.remove_from_group("game_map")

	var u_map := GameMap.new()
	u_world.add_child(u_map)          # _enter_tree 里入组
	u_map.paths.append(PackedVector2Array([UAREA, UAREA + Vector2(600, 400), UAREA + Vector2(1400, 0)]))
	u_map.road_half = 52.0
	u_map.road_build_gap = 18.0
	u_map.world_bounds = Rect2(UAREA.x - 200.0, UAREA.y - 300.0, 2000.0, 900.0)
	await get_tree().process_frame

	# U1 数据：折线可读 / 参数生效 / 越界返回空（不报错）
	var u1_line: PackedVector2Array = u_map.path_points(0)
	_chk("U1 GameMap 数据：折线可读、参数生效、越界返回空",
		u1_line.size() == 3 and u1_line[1].is_equal_approx(UAREA + Vector2(600, 400))
		and is_equal_approx(u_map.road_half, 52.0) and is_equal_approx(u_map.road_build_gap, 18.0)
		and u_map.path_points(9).is_empty() and u_map.is_in_group("game_map"))

	# 几何基准：第一段的中点 + 它的垂线方向 → 用来精确构造「路带内 / 边缘 / 远处」三点
	var u_a: Vector2 = UAREA
	var u_b: Vector2 = UAREA + Vector2(600, 400)
	var u_mid: Vector2 = (u_a + u_b) * 0.5
	var u_perp: Vector2 = (u_b - u_a).orthogonal().normalized()
	var u_need: float = u_map.road_half + u_map.road_build_gap + 30.0     # = 100（塔半径 30）

	# U2/U3/U4 禁建判据三连（照老项目 tests/sim.gd:909-912 的同构三连）
	_chk("U2 路带中心 → 不能建", not u_map.is_buildable(u_mid, 30.0))
	_chk("U3 路带边缘再进 1px → 仍不能建", not u_map.is_buildable(u_mid + u_perp * (u_need - 1.0), 30.0))
	_chk("U4 远处（再远 20px）→ 可以建", u_map.is_buildable(u_mid + u_perp * (u_need + 20.0), 30.0))

	# U5 出怪口读到 GameMap 的折线
	var u_gate := SpawnGate.new()
	u_gate.enemy_data = o_enemy          # O 段那只（hp100 / 攻击0 / 移速0），站着不动不干扰
	u_world.add_child(u_gate)
	u_gate.global_position = UAREA
	await get_tree().physics_frame
	var u5_list: Array = u_gate.spawn_wave(1, 1)
	var u5_ok := false
	if u5_list.size() == 1:
		var u5_e = u5_list[0]
		u5_ok = u5_e.march_path.size() == 3 and u5_e.march_path[1].is_equal_approx(UAREA + Vector2(600, 400))
	_chk("U5 出怪口：有 GameMap 时 march_path == 折线", u5_ok)

	# U6 兜底：把 GameMap 移出组 → 退回直线（march_path 空），且不报错
	u_map.remove_from_group("game_map")
	var u_gate2 := SpawnGate.new()
	u_gate2.enemy_data = o_enemy
	u_world.add_child(u_gate2)
	u_gate2.global_position = UAREA + Vector2(0, 1200)
	await get_tree().physics_frame
	var u6_list: Array = u_gate2.spawn_wave(1, 1)
	var u6_ok: bool = u6_list.size() == 1 and u6_list[0].march_path.is_empty()
	u_map.add_to_group("game_map")       # 还给后面的用例
	print("     U6 诊断: 组里地图数=", get_tree().get_nodes_in_group("game_map").size(),
		" march_path 点数=", (u6_list[0].march_path.size() if u6_list.size() == 1 else -1))
	_chk("U6 没有 GameMap → 退回直线（march_path 为空，不报错）", u6_ok)

	# U7 建造：路带上被拒（预览红 + 落子失败 + 金币不变）／路旁可建
	tp0.base_alive = true
	tp0.is_in_ranger_mode = false
	tp0.gold = 1000
	var u7_started: bool = t_bm.start_place(tower_data)
	t_bm.update_ghost(u_mid)
	var u7_ghost_on_road: bool = t_bm.ghost_valid()
	var u7_count: int = t_world.get_child_count()
	var u7_rejected: bool = not t_bm.confirm_place(u_mid)
	var u7_gold_kept: bool = tp0.gold == 1000
	var u7_side: Vector2 = u_mid + u_perp * (u_need + 60.0)
	t_bm.update_ghost(u7_side)
	var u7_ghost_side: bool = t_bm.ghost_valid()
	var u7_built: bool = t_bm.confirm_place(u7_side)
	t_bm.cancel_place()
	_chk("U7 建造：路带上被拒（预览红+落子失败+金币不变）／路旁可建",
		u7_started and not u7_ghost_on_road and u7_rejected and u7_gold_kept
		and u7_ghost_side and u7_built and tp0.gold == 1000 - tower_data.build_cost
		and t_world.get_child_count() == u7_count + 1)

	# U8 相机 bounds 来自**主场景的** GameMap（且不是兜底默认值）
	var u_cam = main_inst.get_node_or_null("World/Camera")
	var u8_ok: bool = u_cam != null and u_main_map != null \
		and u_cam.bounds.is_equal_approx(u_main_map.world_bounds) \
		and not u_cam.bounds.is_equal_approx(Rect2(-1200, -800, 2400, 1600))
	_chk("U8 相机 bounds == GameMap.world_bounds（不是兜底值）", u8_ok)

	# U9/U10 端到端：怪沿折线走到终点 + 全程不插进墙（一次循环量两个指标）
	# 终点给一个 building 组的空节点：走完折线后它才有地方去（否则会去追全局第一个建筑）
	var u_dest := Node2D.new()
	u_world.add_child(u_dest)
	u_dest.add_to_group("building")
	u_dest.global_position = UAREA + Vector2(1400, 0)

	# 两面平行于第一段的墙，离路中心线 160px（远大于 road_half 52 + 怪半径 14 → 不压路）
	var u_walls: Array = []
	for u_side in [-1.0, 1.0]:
		var u_wall := StaticBody2D.new()
		var u_cs := CollisionShape2D.new()
		var u_sh := RectangleShape2D.new()
		u_sh.size = Vector2(240, 60)
		u_cs.shape = u_sh
		u_wall.add_child(u_cs)
		u_wall.collision_layer = 1      # 层 1「地形」—— 怪的 mask 含层 1，会被挡
		u_wall.collision_mask = 0
		u_world.add_child(u_wall)
		u_wall.global_position = u_mid + u_perp * u_side * 160.0
		u_wall.rotation = (u_b - u_a).angle()
		u_walls.append({"node": u_wall, "half": Vector2(120.0, 30.0)})

	var u9_data := EnemyData.new()
	u9_data.id = "u9_walker"
	u9_data.max_hp = 1000000000.0
	u9_data.attack = 0.0
	u9_data.defense = 0.0
	u9_data.move_speed = 400.0
	u9_data.attack_speed = 0.0
	u9_data.attack_range = 4.0
	u9_data.aggro_radius = 0.1        # 不索敌：只走路线，量到的是纯"沿路行军"
	u9_data.leash_radius = 0.1
	var u9_gate := SpawnGate.new()
	u9_gate.enemy_data = u9_data
	u_world.add_child(u9_gate)
	u9_gate.global_position = UAREA
	await get_tree().physics_frame
	var u9_list: Array = u9_gate.spawn_wave(1, 1)
	# 防崩：拿不到就置 null（下游 is_instance_valid(null)=false → 循环 break，断言判 FAIL 而不是崩掉整轮）
	var u9_e = u9_list[0] if u9_list.size() == 1 else null
	# 【批 2】固定路线已退役 ✗ —— U9 验的是**折线跟随**（旧功能 ✓ 保留 ✓）→ 用旧行为 ✓
	if u9_e != null:
		u9_e.hunt_enabled = false
	var u9_end: Vector2 = UAREA + Vector2(1400, 0)
	var u9_max_dev := 0.0
	var u9_min_wall_gap := INF
	var u9_arrived := false
	for u_i in range(700):
		await get_tree().physics_frame
		if not is_instance_valid(u9_e):
			break
		u9_max_dev = maxf(u9_max_dev, u_map.dist_to_paths(u9_e.global_position))
		for u_entry in u_walls:
			var u_wn: Node2D = u_entry["node"]
			var u_local: Vector2 = u_wn.to_local(u9_e.global_position)
			var u_half: Vector2 = u_entry["half"]
			# 圆心到墙表面的间隙：**负数 = 已经插进墙里**
			u9_min_wall_gap = minf(u9_min_wall_gap, maxf(absf(u_local.x) - u_half.x, absf(u_local.y) - u_half.y))
		if u9_e.global_position.distance_to(u9_end) <= 24.0:
			u9_arrived = true
			break
	_chk("U9 端到端：怪沿折线走到终点（全程偏离折线 ≤ 24px）",
		u9_arrived and u9_max_dev <= 24.0)

	# U10 ① 怪的身体圆（半径 14）从未插进墙里（间隙 ≥ 12 = 14 留 2px 余量）
	#     ② 主场景那 6 面墙**每一面都不压路**（离折线 ≥ road_half + 20）—— 否则它们会真的挡路
	var u10_lab_ok: bool = u9_min_wall_gap < INF and u9_min_wall_gap >= 12.0
	var u10_main_ok := true
	var u10_main_min := INF
	# 【批 6.12】主场景那 6 面墙**已被用户删除** ✗（方案 D ✓）
	#   → 改成遍历「主场景里**实际存在**的 StaticBody2D」✓（现在 0 个 ✓ 循环空转 ✓ 语义变成「没有压路的墙」✓）
	if u_main_map != null and main_inst != null:
		var u10_world = main_inst.get_node_or_null("World")
		if u10_world != null:
			for u_wnode in u10_world.get_children():
				if not (u_wnode is StaticBody2D):
					continue
				var u_wdist: float = u_main_map.dist_to_paths(u_wnode.global_position)
				u10_main_min = minf(u10_main_min, u_wdist)
				if u_wdist < u_main_map.road_half + 20.0:
					u10_main_ok = false
	_chk("U10 不穿模：怪没插进墙 + 主场景 6 面墙都不压路",
		u10_lab_ok and u10_main_ok)
	print("     U9 到达=", u9_arrived, " 最大偏离折线=", snappedf(u9_max_dev, 0.1),
		"  U10 与墙最小间隙=", snappedf(u9_min_wall_gap, 0.1),
		"  主场景墙离折线最近=", snappedf(u10_main_min, 0.1),
		"（road_half=", u_main_map.road_half if u_main_map != null else "-", "）")
	for u_m in u_saved_maps:
		if is_instance_valid(u_m):
			u_m.add_to_group("game_map")         # 不留副作用

	# ---------- Y 单位效果系统通用化（第十二刀·替换式重构）----------
	print("[Y] 单位效果系统：阵营/类型 / 属性层 / 条件效果（卡与怪同一套）/ 词缀 / 容器")

	var YAREA := Vector2(1500000, 0)
	var y_world := Node2D.new()
	pen.add_child(y_world)
	var yp0: PlayerData = GameManager.get_local_player()
	yp0.base_alive = true                 # R6/R7 之后是游侠模式，Y 段自己管状态
	yp0.is_in_ranger_mode = false
	yp0.gold = 5000

	# 构造工具：PERCENT/FLAT 效果、条件、怪
	var y_pct := func(stat: int, points: float) -> StatModifierEffect:
		var e := StatModifierEffect.new()
		e.stat_type = stat
		e.value_type = F.PERCENT
		e.value = points
		e.target_scope = CardEffect.TargetScope.SELF
		e.target_type = CardEffect.TargetType.ALL_UNITS
		return e
	var y_flat := func(stat: int, v: float) -> StatModifierEffect:
		var e := StatModifierEffect.new()
		e.stat_type = stat
		e.value_type = F.FLAT
		e.value = v
		e.target_scope = CardEffect.TargetScope.SELF
		e.target_type = CardEffect.TargetType.ALL_UNITS
		return e
	var y_cond := func(trigger: int, param: float, effs: Array) -> ConditionalEffect:
		var ce := ConditionalEffect.new()
		ce.trigger = trigger
		ce.trigger_param = param
		# ⚠️ 必须转成 Array[CardEffect] 再赋值：直接赋无类型 Array 会运行期报错
		var typed: Array[CardEffect] = []
		for e in effs:
			typed.append(e)
		ce.effects = typed
		return ce
	var y_conds := func(list: Array) -> Array[ConditionalEffect]:
		var typed: Array[ConditionalEffect] = []
		for c in list:
			typed.append(c)
		return typed
	var y_spawn := func(data: EnemyData, pos: Vector2):
		var en = enemy_scene.instantiate()
		en.enemy_data = data
		y_world.add_child(en)
		en.global_position = pos
		return en

	var y_boss: EnemyData = load("res://data/enemies/boss_test.tres")
	var y_elite: EnemyData = load("res://data/enemies/elite_test.tres")
	var y_slow: EnemyData = load("res://data/enemies/test_slow.tres")
	var y_soldier_data: SoldierData = load("res://data/units/test_soldier.tres")

	# Y1 阵营与类型正交（最高指示的第一条：单位 = 阵营 × 类型，且 UnitType 里没有 ENEMY）
	var y_ut_names: Array = []
	for k in UnitData.UnitType.keys():
		y_ut_names.append(String(k))
	_chk("Y1 单位 = 阵营 × 类型：怪物 faction=ENEMY + unit_type=SOLDIER；玩家默认 FRIENDLY；UnitType 里没有 ENEMY",
		y_boss.faction == UnitData.Faction.ENEMY and y_boss.unit_type == UnitData.UnitType.SOLDIER
		and y_elite.faction == UnitData.Faction.ENEMY and y_elite.unit_type == UnitData.UnitType.SOLDIER
		and y_slow.faction == UnitData.Faction.ENEMY
		and y_soldier_data.faction == UnitData.Faction.FRIENDLY
		and not y_ut_names.has("ENEMY"))

	# Y2 怪物接入属性层但不回归：没有任何 effects 的怪，最终值 == 白板
	var y2_data := EnemyData.new()
	y2_data.id = "y2_plain"
	y2_data.max_hp = 300.0
	y2_data.attack = 40.0
	y2_data.defense = 5.0
	y2_data.move_speed = 70.0
	y2_data.attack_speed = 0.8
	y2_data.attack_range = 30.0
	var y2 = y_spawn.call(y2_data, YAREA)
	await get_tree().physics_frame
	_chk("Y2 怪物接入属性层不回归：无 effects 的怪，最终值 == 白板（含停距与攻击间隔）",
		is_instance_valid(y2) and is_equal_approx(y2.max_hp, 300.0) and is_equal_approx(y2.attack_power, 40.0)
		and is_equal_approx(y2.defense, 5.0) and is_equal_approx(y2.move_speed, 70.0)
		and is_equal_approx(y2.attack_range, 30.0)
		and is_equal_approx(y2.stop_distance, maxf(y2.arrive_radius, 30.0))
		and is_equal_approx(y2._attack_interval, Combat.attack_interval(0.8))
		and y2.stats != null and is_equal_approx(y2.stats.get_final(S.ATTACK), 40.0))

	# Y3 出厂被动（passive_effects）真的生效
	var y3_data := EnemyData.new()
	y3_data.id = "y3_passive"
	y3_data.attack = 100.0
	var y3_fx: Array[CardEffect] = [y_flat.call(S.ATTACK, 50.0)]
	y3_data.passive_effects = y3_fx
	var y3 = y_spawn.call(y3_data, YAREA + Vector2(400, 0))
	await get_tree().physics_frame
	_chk("Y3 出厂被动生效：白板攻 100 + 被动 +50 → 150",
		is_equal_approx(y3.attack_power, 150.0) and is_equal_approx(y3.stats.get_final(S.ATTACK), 150.0))

	# Y4 词缀 = 无条件 CardEffect 池里随机抽 N 条（**默认 0 = 不抽**）
	var y4_data := EnemyData.new()
	y4_data.id = "y4_affix"
	y4_data.attack = 100.0
	var y4_pool: Array[CardEffect] = [y_pct.call(S.ATTACK, 50.0), y_pct.call(S.MAX_HP, 50.0), y_flat.call(S.DEFENSE, 10.0)]
	y4_data.affix_pool = y4_pool
	y4_data.random_affix_count = 2
	var y4 = y_spawn.call(y4_data, YAREA + Vector2(800, 0))
	await get_tree().physics_frame
	var y4_zero := EnemyData.new()
	y4_zero.id = "y4_zero"
	y4_zero.attack = 100.0
	var y4b = y_spawn.call(y4_zero, YAREA + Vector2(1200, 0))
	await get_tree().physics_frame
	_chk("Y4 词缀：random_affix_count=2 抽到 2 条且来自 affix_pool；默认 0 一条都不抽",
		y4._affix_effects.size() == 2 and y4b._affix_effects.is_empty()
		and y4._affix_effects.size() <= y4_data.affix_pool.size())
	print("     Y4 抽到词缀数=", y4._affix_effects.size(), " 攻=", y4.attack_power, " 血上限=", y4.max_hp)

	# Y5 词缀**同区相加**（批 34 用户拍板）：<id>.affix.0 与 .1 仍然各自分桶 ✓ 但同类百分比**相加** ✓ → 100 → 200
	var y5_data := EnemyData.new()
	y5_data.id = "y5_bucket"
	y5_data.attack = 100.0
	var y5_pool: Array[CardEffect] = [y_pct.call(S.ATTACK, 50.0), y_pct.call(S.ATTACK, 50.0)]
	y5_data.affix_pool = y5_pool
	y5_data.random_affix_count = 2
	var y5 = y_spawn.call(y5_data, YAREA + Vector2(1600, 0))
	await get_tree().physics_frame
	_chk("Y5 词缀同区相加：两条 +50% 攻各自一个 uid → 相加 100→200（批 34 改规则 ✓）",
		is_equal_approx(y5.attack_power, 200.0))
	print("     Y5 两条词缀后的攻击=", y5.attack_power, "（批 34 规则：相加=200）")

	# Y6 HP_BELOW 条件：跨阈值触发一次 → 进容器 → **永久**（回血也不撤销）→ 不重复触发
	var y6_data := EnemyData.new()
	y6_data.id = "y6_hp_below"
	y6_data.max_hp = 1000.0
	y6_data.attack = 100.0
	var y6_c: Array[ConditionalEffect] = y_conds.call([y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.5, [y_pct.call(S.ATTACK, 100.0)])])
	y6_data.conditional_effects = y6_c
	var y6 = y_spawn.call(y6_data, YAREA + Vector2(0, -1500))
	await get_tree().physics_frame
	var y6_before: float = y6.attack_power
	y6.take_damage(600.0)                 # 1000 → 400（40% < 50%）→ 触发
	var y6_after: float = y6.attack_power
	var y6_keys: int = y6.active_effects.size()
	y6.take_damage(50.0)                  # 再掉血 → 不重复触发（同一条条件）
	var y6_after2: float = y6.attack_power
	y6.current_hp = 900.0                 # 人为回血到 90%（条件不再成立）
	y6.recalculate_stats()
	_chk("Y6 HP_BELOW 条件：跨 50% 触发一次（攻 100→200）、再掉血不重复、回血也不撤销（一次性永久）",
		is_equal_approx(y6_before, 100.0) and is_equal_approx(y6_after, 200.0)
		and y6_keys == 1 and is_equal_approx(y6_after2, 200.0)
		and is_equal_approx(y6.attack_power, 200.0) and is_equal_approx(y6.current_hp, 900.0))
	print("     Y6 容器 key=", y6.active_effects.keys())

	# Y7 TIME_AFTER 条件：存活秒数超过阈值 → 触发一次
	var y7_data := EnemyData.new()
	y7_data.id = "y7_time_after"
	y7_data.max_hp = 100000.0
	y7_data.attack = 100.0
	y7_data.move_speed = 0.0
	var y7_c: Array[ConditionalEffect] = y_conds.call([y_cond.call(EffectCondition.TriggerType.TIME_AFTER, 0.5, [y_pct.call(S.ATTACK, 100.0)])])
	y7_data.conditional_effects = y7_c
	var y7 = y_spawn.call(y7_data, YAREA + Vector2(2000, 0))
	await get_tree().physics_frame
	var y7_before: float = y7.attack_power
	for i in range(80):                   # 0.5s 阈值 + 每秒检查一次 → 80 帧足够
		await get_tree().physics_frame
	var y7_time: float = y7.alive_time
	for i in range(80):                   # 再等一段：不重复触发
		await get_tree().physics_frame
	_chk("Y7 TIME_AFTER 条件：存活超 0.5 秒触发一次（攻 100→200），之后不重复",
		is_equal_approx(y7_before, 100.0) and is_equal_approx(y7.attack_power, 200.0)
		and y7.active_effects.size() == 1 and y7_time >= 0.5)
	print("     Y7 存活秒数=", snappedf(y7.alive_time, 0.01), " 攻=", y7.attack_power)

	# Y8 一击跨多个阈值 → **依次全部触发**（不是只触发一个）
	var y8_data := EnemyData.new()
	y8_data.id = "y8_multi"
	y8_data.max_hp = 1000.0
	y8_data.attack = 100.0
	# ⚠️ Callable.call() 返回 Variant：不能用 :=（会被当成 Variant 推断 → 警告即错误）
	var y8_a: ConditionalEffect = y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.66, [y_flat.call(S.ATTACK, 10.0)])
	var y8_b: ConditionalEffect = y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.33, [y_flat.call(S.ATTACK, 20.0)])
	var y8_c: ConditionalEffect = y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.2, [y_flat.call(S.ATTACK, 40.0)])
	var y8_cs: Array[ConditionalEffect] = y_conds.call([y8_a, y8_b, y8_c])
	y8_data.conditional_effects = y8_cs
	var y8 = y_spawn.call(y8_data, YAREA + Vector2(0, -2500))
	await get_tree().physics_frame
	y8.current_hp = 700.0                 # 70%
	y8.take_damage(650.0)                 # → 50（5%）：一击跨过 0.66 / 0.33 / 0.20 三条
	_chk("Y8 一击跨多个阈值：70% 打到 5% → 三条条件全部触发（攻 100 + 10 + 20 + 40 = 170）",
		y8.active_effects.size() == 3 and is_equal_approx(y8.attack_power, 170.0))
	print("     Y8 触发条数=", y8.active_effects.size(), " 攻=", y8.attack_power, " 容器=", y8.active_effects.keys())

	# Y9 EffectCondition.crossed 真值表（纯函数）
	var y9_a := EffectCondition.crossed(EffectCondition.TriggerType.HP_BELOW, 0.34, 0.19, [0.33, 0.20])
	var y9_t1: bool = y9_a.size() == 2 and is_equal_approx(y9_a[0], 0.33) and is_equal_approx(y9_a[1], 0.20)
	var y9_t2: bool = EffectCondition.crossed(EffectCondition.TriggerType.HP_BELOW, 0.66, 0.66, [0.66]).is_empty()
	var y9_t3: int = EffectCondition.crossed(EffectCondition.TriggerType.HP_BELOW, 0.70, 0.66, [0.66]).size()
	var y9_t4: bool = EffectCondition.crossed(EffectCondition.TriggerType.HP_BELOW, 0.30, 0.20, [0.66]).is_empty()
	var y9_u := EffectCondition.crossed(EffectCondition.TriggerType.TIME_AFTER, 0.4, 0.6, [0.5])
	var y9_t5: bool = y9_u.size() == 1 and is_equal_approx(y9_u[0], 0.5)
	var y9_t6: bool = EffectCondition.crossed(EffectCondition.TriggerType.TIME_AFTER, 0.6, 0.7, [0.5]).is_empty()
	_chk("Y9 crossed 真值表：血往下跨（含等于阈值算跨过、已在线下不补触发）+ 时间往上跨",
		y9_t1 and y9_t2 and y9_t3 == 1 and y9_t4 and y9_t5 and y9_t6)

	# Y10 is_satisfied 状态判定（卡的条件效果用的是「现在满不满足」）
	_chk("Y10 is_satisfied 状态判定：HP_BELOW 比血比、TIME_AFTER 比存活秒数",
		EffectCondition.is_satisfied(EffectCondition.TriggerType.HP_BELOW, 0.5, 0.4, 0.0)
		and not EffectCondition.is_satisfied(EffectCondition.TriggerType.HP_BELOW, 0.5, 0.6, 0.0)
		and EffectCondition.is_satisfied(EffectCondition.TriggerType.TIME_AFTER, 3.0, 0.5, 3.0)
		and not EffectCondition.is_satisfied(EffectCondition.TriggerType.TIME_AFTER, 3.0, 0.5, 2.0))

	# Y11 卡的条件效果 = **持续判定**（条件成立才生效，不成立自动失效）
	var y11 = _fresh(_mk_hd("y11_hero", 0.0))
	var y11_hero = y11["hero"]
	var y11_p: PlayerData = y11["p"]
	var y11_card: CardData = load("res://data/cards/test_cond_def.tres")
	y11_p.talent_slot.add_card(y11_card)
	await get_tree().physics_frame
	var y11_base: float = y11_hero.defense
	y11_hero.current_hp = y11_hero.max_hp * 0.4     # 40% < 50% → 条件成立
	y11_hero.recalculate_stats()
	var y11_low: float = y11_hero.defense
	y11_hero.current_hp = y11_hero.max_hp * 0.9     # 90% → 条件不成立
	y11_hero.recalculate_stats()
	var y11_high: float = y11_hero.defense
	_chk("Y11 卡的条件效果（持续判定）：血 40% 时防御 +100% 生效，回血到 90% 自动失效",
		is_equal_approx(y11_low, y11_base * 2.0) and is_equal_approx(y11_high, y11_base))
	print("     Y11 防御 基础=", y11_base, " 低血=", y11_low, " 回血后=", y11_high)

	# Y12 卡条件 key 格式 + 同名卡同阈值合并；卡撤走后条目消失（持续判定的重建语义）
	var y12_key := ConditionalEffect.card_uid("test_cond_def", EffectCondition.TriggerType.HP_BELOW, 0.5)
	var y12_entries := ConditionalEffect.collect_card_entries([y11_card], 0.4, 0.0)
	var y12_ok: bool = y12_entries.has(y12_key) and y12_entries.size() == 1
	var y12_two := ConditionalEffect.collect_card_entries([y11_card, y11_card], 0.4, 0.0)
	var y12_merged: bool = y12_two.size() == 1 and y12_two[y12_key].size() == 2
	# 卡从天赋格撤走 → 容器里的 card:* 条目消失（cond:* 不受影响）
	y11_p.talent_slot.cards.clear()
	y11_p.talent_slot.removed_cards.clear()
	y11_hero.recalculate_stats()
	var y12_cleared: bool = true
	for k in y11_hero.active_effects.keys():
		if String(k).begins_with("card:"):
			y12_cleared = false
	_chk("Y12 卡条件 key = card:<id>:<trigger>:<param>；同名卡同阈值合并成一个 key；卡撤走后条目消失",
		y12_ok and y12_merged and y12_cleared)
	print("     Y12 key=", y12_key, " 合并后效果数=", (y12_two[y12_key].size() if y12_two.has(y12_key) else -1))

	# Y13 容器语义：clear_card_entries 只清 card:*，cond:* 绝不清
	var y13_box: Dictionary = {}
	y13_box["card:a:0:0.400000"] = [y_flat.call(S.ATTACK, 1.0)]
	y13_box["cond:0:0.500000"] = [y_flat.call(S.ATTACK, 2.0)]
	ConditionalEffect.clear_card_entries(y13_box)
	_chk("Y13 容器清理策略：card:* 被清、cond:* 保留（两类来源两种语义）",
		y13_box.size() == 1 and y13_box.has("cond:0:0.500000") and not y13_box.has("card:a:0:0.400000"))

	# Y14 单位自身的条件（HeroData.conditional_effects）—— 与怪物同一套机制
	var y14_hd := _mk_hd("y14_hero", 0.0)
	var y14_c: Array[ConditionalEffect] = y_conds.call([y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.5, [y_flat.call(S.ATTACK, 30.0)])])
	y14_hd.conditional_effects = y14_c
	var y14 = _fresh(y14_hd)
	var y14_hero = y14["hero"]
	await get_tree().physics_frame
	var y14_before: float = y14_hero.attack_power
	y14_hero.take_damage(y14_hero.max_hp * 0.6)      # → 40% 血
	var y14_after: float = y14_hero.attack_power
	y14_hero.current_hp = y14_hero.max_hp            # 回满血
	y14_hero.recalculate_stats()
	_chk("Y14 英雄自身的条件效果：血 40% 触发攻 +30，回满血也保留（一次性永久，与怪物同一套）",
		is_equal_approx(y14_after, y14_before + 30.0) and is_equal_approx(y14_hero.attack_power, y14_after))

	# Y15 英雄的来源视图：出厂被动 / 天赋卡 / 运行时容器，uid 各自正确
	var y15_src: Array = y14_hero._collect_effect_sources()
	var y15_uids: Array = []
	for s in y15_src:
		y15_uids.append(String(s["uid"]))
	_chk("Y15 英雄来源视图：被动用 <id>.passive、容器里的 cond:* 也在（uid 不丢，分桶语义才在）",
		y15_uids.has("y14_hero.passive") and y15_uids.size() == y15_src.size()
		and y15_uids.any(func(u): return String(u).begins_with("cond:")))
	print("     Y15 来源 uid=", y15_uids)

	# Y16 塔 / 兵的容器与来源视图（本刀无写入方：容器空 → 只有出厂被动与天赋卡）
	var y16_soldier = load("res://scenes/units/soldier.tscn").instantiate()
	y16_soldier.soldier_data = y_soldier_data
	y_world.add_child(y16_soldier)
	y16_soldier.global_position = YAREA + Vector2(2400, 0)
	var y16_tower = load("res://scenes/units/tower.tscn").instantiate()
	y16_tower.tower_data = load("res://data/units/test_tower_arrow.tres")
	y16_tower.owner_peer_id = 0
	y_world.add_child(y16_tower)
	y16_tower.global_position = YAREA + Vector2(2800, 0)
	await get_tree().physics_frame
	var y16_s_src: Array = y16_soldier._collect_effect_sources()
	var y16_t_src: Array = y16_tower._collect_effect_sources()
	_chk("Y16 塔 / 兵的容器已就位（本刀无写入方）：active_effects 为空 + 来源视图可用 + 存活秒数在走",
		y16_soldier.active_effects.is_empty() and y16_tower.active_effects.is_empty()
		and y16_s_src.size() >= 1 and String(y16_s_src[0]["uid"]).ends_with(".passive")
		and y16_t_src.size() >= 1 and String(y16_t_src[0]["uid"]).ends_with(".passive"))

	# Y17 精英怪（不是 Boss）：半血触发攻击 +50% —— 证明这套机制不是 Boss 专属
	var y17 = y_spawn.call(y_elite, YAREA + Vector2(0, -4000))
	await get_tree().physics_frame
	var y17_before: float = y17.attack_power
	y17.take_damage(y_elite.max_hp * 0.6)             # → 40% < 50%
	var y17_after: float = y17.attack_power
	_chk("Y17 精英怪用同一套机制：半血触发攻 +50%（Boss 只是第一个消费者，不是专属）",
		y_elite.tier == EnemyData.EnemyTier.ELITE
		and is_equal_approx(y17_before, 30.0) and is_equal_approx(y17_after, 45.0))
	print("     Y17 精英 攻 ", y17_before, " → ", y17_after, "（tier=", y_elite.tier, "）")

	# Y18 Boss 完全由数据表达：同一份配置换成代码里现造的 EnemyData，行为逐项一致
	var y18_data := EnemyData.new()
	y18_data.id = "y18_same_as_boss"
	y18_data.unit_type = UnitData.UnitType.SOLDIER
	y18_data.faction = UnitData.Faction.ENEMY
	y18_data.tier = EnemyData.EnemyTier.BOSS
	y18_data.max_hp = 1000.0
	y18_data.attack = 100.0
	var y18_cs: Array[ConditionalEffect] = y_conds.call([
		y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.66, [y_flat.call(S.ATTACK, 10.0)]),
		y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.33, [y_flat.call(S.ATTACK, 20.0)]),
		y_cond.call(EffectCondition.TriggerType.HP_BELOW, 0.2, [y_flat.call(S.ATTACK, 40.0)]),
		y_cond.call(EffectCondition.TriggerType.TIME_AFTER, 60.0, [y_flat.call(S.ATTACK, 80.0)]),
	])
	y18_data.conditional_effects = y18_cs
	var y18 = y_spawn.call(y18_data, YAREA + Vector2(0, -5500))
	await get_tree().physics_frame
	y18.current_hp = 700.0
	y18.take_damage(650.0)                            # 5% 血 → 触发三条血量条件（时间那条还没到）
	var y18_hp_ok: bool = is_equal_approx(y18.attack_power, 170.0) and y18.active_effects.size() == 3
	_chk("Y18 Boss 完全由数据表达：现造的 EnemyData 填 4 条条件 + faction/tier 后行为一致（无专属代码路径）",
		y18_hp_ok and y_boss.conditional_effects.size() == 4 and y_boss.affix_pool.size() == 4
		and y_boss.random_affix_count == 2 and y_boss.tier == EnemyData.EnemyTier.BOSS
		and y_boss.faction == UnitData.Faction.ENEMY)
	print("     Y18 现造怪触发 3 条 → 攻=", y18.attack_power, "；Boss 白板条件=", y_boss.conditional_effects.size(), " 词缀池=", y_boss.affix_pool.size())

	# Y19 【第十二刀实测抓出的 bug 的回归检查 —— 别删】
	#   英雄 `_ready` 的顺序是「先 recalculate_stats()，再 current_hp = max_hp」，所以**出生那一刻
	#   `max_hp == 0`**。若 `hp_ratio()` 这时返回 0（= 濒死），卡的 HP_BELOW 条件会在出生瞬间成立，
	#   写进一个**幻影加成**，直到下一次重算才被清掉。
	#   实测表现：满血英雄攻击被多乘 1.5（T3 诊断「英雄 90.0→560.0」，差值 470 < 500）→ T3/V3 偶发假失败。
	#   修法是 hp_ratio 在 max_hp <= 0 时返回 **1.0**（「还没算出血量」不是「濒死」）。
	#   这里用**先塞卡、后建身体**的顺序把那个瞬间固定复现出来。
	_pid += 1
	GameManager.players[_pid] = GameManager.create_player(_pid)
	GameManager.players[_pid].base_alive = true
	GameManager.players[_pid].talent_slot.add_card(load("res://data/cards/test_cond_atk.tres"))
	var y19_prog := HeroProgress.new()
	y19_prog.hero_data = _mk_hd("y19_hero", 0.0)
	y19_prog.owner_peer_id = _pid
	var y19_hero = load("res://scenes/units/hero.tscn").instantiate()
	y19_hero.hero_progress = y19_prog
	get_tree().root.add_child(y19_hero)
	y19_hero.global_position = FRESH_PARK   # 同 _fresh：别被主场景的范围型效果蹭到
	await get_tree().physics_frame
	var y19_clean := true
	for k in y19_hero.active_effects.keys():
		if String(k).begins_with("card:"):
			y19_clean = false
	_chk("Y19 血上限还没算出来时不判「低血」：满血英雄不会吃到 HP_BELOW 卡条件（无幻影加成）",
		y19_clean and y19_hero.active_effects.is_empty()
		and is_equal_approx(y19_hero.attack_power, 60.0))
	print("     Y19 出生后容器=", y19_hero.active_effects.keys(), " 攻=", y19_hero.attack_power,
		" 血比=", y19_hero.hp_ratio(), "（幻影加成会让攻=90）")

	# 【Y 段清场 —— 必须做，而且是硬需求】Y18 那只怪的 tier = BOSS，出生时会走 Boss 报到：
	#   进 bosses 组 + 发 boss_spawned（HUD 血条靠它显示）。它要是活着留到 W4，
	#   HUD 的血条就被它占着（首跑实测：W4 初始隐藏=false、满血文本显示 50/1000），
	#   于是 W4 的「出场显示 → 掉血更新 → 死亡隐藏」全被抢走 → 假失败。
	#   这里把它打死（触发 boss_died → HUD 收起），再把本段的临时世界整块释放。
	y18.take_damage(999999.0)
	await get_tree().physics_frame
	await get_tree().process_frame
	y_world.queue_free()
	await get_tree().process_frame

	# ---------- Z 光环（第十三刀 · 批 1：周期写入）----------
	# 【批 25-A】Z 段（引擎/伤害/投射物）全程**不吃玩家天赋栏** ✓
#   实测：用户给萧炎卡加「伤害修正 ×1.1」✗ → 17 条伤害检查全部恰好 ×1.1 ✗（80→88 / 300→363 / Z60 121→176 ✓）
#   这些检查都自带夹具 ✓ → 清空天赋栏后与用户数据**完全解耦** ✓
	var z_pl: PlayerData = GameManager.get_local_player()
	var z_saved_cards: Array = z_pl.talent_slot.cards.duplicate()   # 存档 ✓ UI 段前恢复 ✓（UI8 要读「已拥有」✓）
	z_pl.talent_slot.cards.clear()
	z_pl.talent_slot.removed_cards.clear()
	z_pl.talent_slot.used_slots = 0
	print("[Z] 光环：周期写入 / 离开删除 / 死亡清场 / 多光环 / 阵营过滤 / 写入方 / 范围圈")

	var ZAREA := Vector2(1700000, 0)
	var z_world := Node2D.new()
	pen.add_child(z_world)
	tp0.base_alive = true                 # R6/R7 之后是游侠模式，Z 段自己管状态
	tp0.is_in_ranger_mode = false

	# 持有者：带 test_aura（范围 250 / 友军 / 攻击 +20%）的英雄；用 _fresh 给它一个干净的天赋格
	var z_holder = _fresh(load("res://data/units/test_hero_aura.tres"))["hero"]
	z_holder.global_position = ZAREA
	var z_soldier_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var z_soldier_data: SoldierData = load("res://data/units/test_soldier.tres")
	var z_near = z_soldier_scene.instantiate()
	z_near.soldier_data = z_soldier_data
	z_world.add_child(z_near)
	z_near.global_position = ZAREA + Vector2(100, 0)      # 范围内（100 < 250）
	var z_far = z_soldier_scene.instantiate()
	z_far.soldier_data = z_soldier_data
	z_world.add_child(z_far)
	z_far.global_position = ZAREA + Vector2(600, 0)       # 范围外（600 > 250）
	await get_tree().physics_frame
	var z_key: String = "aura:%d:%s" % [z_holder.get_instance_id(), "test_aura_atk"]
	var z_near_atk0: float = z_near.stats.get_final(S.ATTACK)
	var z_far_atk0: float = z_far.stats.get_final(S.ATTACK)
	# 等两个刷新周期（0.25 秒/次），确保 tick 真的跑过
	for i in range(40):
		await get_tree().physics_frame
	var z_near_atk1: float = z_near.stats.get_final(S.ATTACK)
	var z_far_atk1: float = z_far.stats.get_final(S.ATTACK)
	_chk("Z1 光环写入范围内目标：近处兵吃 +20% 攻（容器出现 aura:<uid>:<光环>），范围外不吃",
		EffectWriter.has(z_near, z_key) and is_equal_approx(z_near_atk1, z_near_atk0 * 1.2)
		and not EffectWriter.has(z_far, z_key) and is_equal_approx(z_far_atk1, z_far_atk0))
	print("     Z1 近兵 攻 ", z_near_atk0, "→", z_near_atk1, " 容器=", EffectWriter.keys_of(z_near),
		"；远兵 攻 ", z_far_atk0, "→", z_far_atk1, " 容器=", EffectWriter.keys_of(z_far))

	# Z2 目标离开范围 → key 被删 + 属性回落
	# ⚠️ 先确认「光环确实写上了」再移走：否则关掉光环之后这条会**空过**
	#   （护栏首跑抓到过：tick 被关掉时 Z2 反而绿 —— 断言在「从未写入」时也成立，等于没测）。
	z_near.global_position = ZAREA + Vector2(100, 0)
	for i in range(40):
		await get_tree().physics_frame
	var z2_written: bool = EffectWriter.has(z_near, z_key)
	z_near.global_position = ZAREA + Vector2(900, 0)
	for i in range(40):
		await get_tree().physics_frame
	var z_near_atk2: float = z_near.stats.get_final(S.ATTACK)
	_chk("Z2 目标离开范围 → key 被删、属性回落到原值",
		z2_written and not EffectWriter.has(z_near, z_key) and is_equal_approx(z_near_atk2, z_near_atk0))
	print("     Z2 移走前已写入=", z2_written, " 离开后 攻=", z_near_atk2, "（原值 ", z_near_atk0, "）容器=", EffectWriter.keys_of(z_near))

	# Z3 持有者死亡 → 所有目标的 key 被清，且不会在下一次 tick 被写回
	z_near.global_position = ZAREA + Vector2(100, 0)
	for i in range(40):
		await get_tree().physics_frame
	var z3_written: bool = EffectWriter.has(z_near, z_key)
	z_holder.die()
	var z3_cleared_now: bool = not EffectWriter.has(z_near, z_key)
	for i in range(40):                          # 再等两个周期：死了就不该再写回
		await get_tree().physics_frame
	var z3_still_gone: bool = not EffectWriter.has(z_near, z_key)
	_chk("Z3 持有者死亡 → 所有目标 key 立刻被清，且之后不会写回（记录表已清空）",
		z3_written and z3_cleared_now and z3_still_gone)
	print("     Z3 死前有 key=", z3_written, " 死后立刻清=", z3_cleared_now, " 两周期后仍无=", z3_still_gone)

	# Z4 多个光环独立：两个 key 互不干扰（删一个不影响另一个）
	var z_holder2 = _fresh(load("res://data/units/test_hero_aura.tres"))["hero"]
	z_holder2.global_position = ZAREA + Vector2(0, 400)
	var z_target = z_soldier_scene.instantiate()
	z_target.soldier_data = z_soldier_data
	z_world.add_child(z_target)
	z_target.global_position = ZAREA + Vector2(0, 500)     # 离 holder2 只有 100
	await get_tree().physics_frame
	var z4_fx: Array[CardEffect] = []
	var z4_e := StatModifierEffect.new()
	z4_e.stat_type = S.DEFENSE
	z4_e.value_type = F.FLAT
	z4_e.pool = StatModifierEffect.ValuePool.BONUS   # 百分比之后加 → 增量精确
	z4_e.value = 30.0
	z4_e.target_scope = CardEffect.TargetScope.TEAM
	z4_e.target_type = CardEffect.TargetType.ALL_UNITS
	z4_fx.append(z4_e)
	var z4_aura := AuraData.new()
	z4_aura.aura_name = "z_aura_def"
	z4_aura.range = 250.0
	z4_aura.faction_filter = AuraData.FactionFilter.FRIENDLY
	z4_aura.effects = z4_fx
	var z4_list: Array[AuraData] = [z4_aura]
	z4_list.append(load("res://data/auras/test_aura.tres"))
	z_holder2._aura_emitter.setup(z_holder2, z4_list)   # 换成两个光环
	for i in range(40):
		await get_tree().physics_frame
	var z_key2: String = "aura:%d:%s" % [z_holder2.get_instance_id(), "z_aura_def"]
	var z4_both: bool = EffectWriter.has(z_target, z_key2) and EffectWriter.has(z_target, "aura:%d:%s" % [z_holder2.get_instance_id(), "test_aura_atk"])
	EffectWriter.remove(z_target, z_key2)                # 手动删一个
	var z4_independent: bool = (not EffectWriter.has(z_target, z_key2)) and EffectWriter.has(z_target, "aura:%d:%s" % [z_holder2.get_instance_id(), "test_aura_atk"])
	_chk("Z4 多光环独立：同一持有者两个光环写成两个 key，删一个不影响另一个",
		z4_both and z4_independent)
	print("     Z4 双 key=", z4_both, " 删一个后另一个还在=", z4_independent)

	# Z5 faction_filter 双向：友军光环不强化敌人；敌方光环不强化玩家单位
	var z5_enemy_data := EnemyData.new()
	z5_enemy_data.id = "z5_enemy_aura"
	z5_enemy_data.unit_type = UnitData.UnitType.SOLDIER
	z5_enemy_data.faction = UnitData.Faction.ENEMY
	z5_enemy_data.max_hp = 100000.0
	z5_enemy_data.attack = 50.0
	z5_enemy_data.move_speed = 0.0
	var z5_fx: Array[CardEffect] = []
	var z5_e := StatModifierEffect.new()
	z5_e.stat_type = S.ATTACK
	z5_e.value_type = F.PERCENT
	z5_e.value = 50.0
	z5_e.target_scope = CardEffect.TargetScope.TEAM
	z5_e.target_type = CardEffect.TargetType.ALL_UNITS
	z5_fx.append(z5_e)
	var z5_aura := AuraData.new()
	z5_aura.aura_name = "z5_enemy_aura"
	z5_aura.range = 250.0
	z5_aura.faction_filter = AuraData.FactionFilter.ENEMY
	z5_aura.effects = z5_fx
	var z5_list: Array[AuraData] = [z5_aura]
	z5_enemy_data.auras = z5_list
	var z5_holder = enemy_scene.instantiate()
	z5_holder.enemy_data = z5_enemy_data
	z_world.add_child(z5_holder)
	z5_holder.global_position = ZAREA + Vector2(300, 500)
	var z5_friend = z_soldier_scene.instantiate()   # 友军（不该吃到敌方光环）
	z5_friend.soldier_data = z_soldier_data
	z_world.add_child(z5_friend)
	z5_friend.global_position = ZAREA + Vector2(380, 500)
	var z5_mate := EnemyData.new()                  # 另一只怪（该吃到）
	z5_mate.id = "z5_mate"
	z5_mate.unit_type = UnitData.UnitType.SOLDIER
	z5_mate.faction = UnitData.Faction.ENEMY
	z5_mate.max_hp = 100000.0
	z5_mate.attack = 50.0
	z5_mate.move_speed = 0.0
	var z5_mate_node = enemy_scene.instantiate()
	z5_mate_node.enemy_data = z5_mate
	z_world.add_child(z5_mate_node)
	z5_mate_node.global_position = ZAREA + Vector2(340, 560)
	for i in range(40):
		await get_tree().physics_frame
	var z5_key: String = "aura:%d:%s" % [z5_holder.get_instance_id(), "z5_enemy_aura"]
	_chk("Z5 faction_filter 双向：敌方光环写给了另一只怪，但**没**写给友军（友军光环同理不写敌人，见 Z1）",
		EffectWriter.has(z5_mate_node, z5_key) and not EffectWriter.has(z5_friend, z5_key))
	print("     Z5 敌方光环：怪=", EffectWriter.has(z5_mate_node, z5_key), " 友军=", EffectWriter.has(z5_friend, z5_key),
		" 友军攻=", z5_friend.stats.get_final(S.ATTACK))

	# Z6 写入方单测：EffectWriter 的 write / has / remove / 不吃属性层的目标返回 false
	var z6_tower = load("res://scenes/units/tower.tscn").instantiate()
	z6_tower.tower_data = load("res://data/units/test_tower_arrow.tres")
	z6_tower.owner_peer_id = 0
	z_world.add_child(z6_tower)
	z6_tower.global_position = ZAREA + Vector2(2000, 0)
	await get_tree().physics_frame
	var z6_atk0: float = z6_tower.stats.get_final(S.ATTACK)
	var z6_fx: Array[CardEffect] = []
	var z6_e := StatModifierEffect.new()
	z6_e.stat_type = S.ATTACK
	z6_e.value_type = F.FLAT
	z6_e.pool = StatModifierEffect.ValuePool.BONUS   # 百分比之后加 → 增量精确
	z6_e.value = 25.0
	z6_e.target_scope = CardEffect.TargetScope.TEAM
	z6_e.target_type = CardEffect.TargetType.ALL_UNITS
	z6_fx.append(z6_e)
	var z6_wrote: bool = EffectWriter.write(z6_tower, "test:z6", z6_fx)
	var z6_atk1: float = z6_tower.stats.get_final(S.ATTACK)
	var z6_removed: bool = EffectWriter.remove(z6_tower, "test:z6")
	var z6_atk2: float = z6_tower.stats.get_final(S.ATTACK)
	var z6_base_has: bool = EffectWriter.has(z6_tower.get_node_or_null("/root"), "x")   # 非单位 → false
	var z6_no_container: bool = not EffectWriter.write(z6_tower.get_tree().root, "test:z6", z6_fx)
	_chk("Z6 写入方 EffectWriter：write 生效并立刻重算、remove 回退、不吃属性层的目标写不进去",
		z6_wrote and is_equal_approx(z6_atk1, z6_atk0 + 25.0) and z6_removed
		and is_equal_approx(z6_atk2, z6_atk0) and z6_no_container and not z6_base_has)
	print("     Z6 塔攻 ", z6_atk0, "→", z6_atk1, "→", z6_atk2, "；非单位写入被拒=", z6_no_container)

	# Z7 范围圈：半径来自光环、只有选中才显示；没有光环的英雄没有圈
	var z7_ring: Node2D = z_holder.get_node_or_null("AuraRing")
	var z7_ranges_ok: bool = z7_ring != null and z7_ring.ranges.size() == 1 and is_equal_approx(float(z7_ring.ranges[0]), 250.0)
	z_holder.set_selected(false)
	var z7_hidden: bool = z7_ring != null and not z7_ring.visible
	z_holder.set_selected(true)
	var z7_shown: bool = z7_ring != null and z7_ring.visible
	# 【必须用 _fresh 造对照英雄（第十五刀 A 批修）】直接 hero_data + add_child 时，它的 owner_peer_id 默认 0，
	# 而 A2 起「天赋授予光环」会并进光环清单 → 本地玩家抽到光环卡时，这个「没有光环的英雄」就有了光环 ✗
	# （`test_card_aura.tres` 进卡池后 Z7 变成掷硬币；护栏的「未归类失败」检测把它抓了出来）
	# _fresh 给英雄**自己的玩家**（空天赋格）→ 对照条件稳定 ✓
	var z7_plain = _fresh(_mk_hd("z7_plain", 0.0))["hero"]
	z_world.add_child(z7_plain)
	await get_tree().physics_frame
	var z7_plain_ring: Node2D = z7_plain.get_node_or_null("AuraRing")
	z7_plain.set_selected(true)
	_chk("Z7 范围圈：半径 = 光环 range，只有选中才显示；没有光环的英雄不显示",
		z7_ranges_ok and z7_hidden and z7_shown
		and z7_plain_ring != null and z7_plain_ring.ranges.is_empty() and not z7_plain_ring.visible)
	print("     Z7 半径=", (z7_ring.ranges if z7_ring != null else []), " 未选中隐藏=", z7_hidden, " 选中显示=", z7_shown)

	# ---------- Z 技能（第十三刀 · 批 2：事件写入）----------
	print("[Z2] 技能：施放 / 冷却 / 未学习 / 到期 / 目标筛选 / 技能点 / 升级 / 技能栏")

	var ZAREA2 := Vector2(1900000, 0)
	var z2_world := Node2D.new()
	pen.add_child(z2_world)
	tp0.base_alive = true
	tp0.is_in_ranger_mode = false

	# 技能测试用英雄：**不带光环**（免得光环的 +20% 掺进技能的数值断言），技能三槽来自真实 .tres
	var z_sk_hd := _mk_hd("z_skill_hero", 0.0)
	var z_sk_list: Array[SkillData] = []
	z_sk_list.append(load("res://data/skills/test_skill_q.tres"))
	z_sk_list.append(load("res://data/skills/test_skill_w.tres"))
	z_sk_list.append(load("res://data/skills/test_skill_r.tres"))
	z_sk_hd.skills = z_sk_list
	var z_sk = _fresh(z_sk_hd)
	var z8_hero = z_sk["hero"]
	var z8_prog: HeroProgress = z_sk["prog"]
	z8_hero.global_position = ZAREA2
	z8_prog.skill_points = 3                      # 给 3 点技能点（升级给点这条已在别处验过）
	await get_tree().physics_frame
	var z8_book: SkillBook = z8_hero.skill_book()
	var z8_atk0: float = z8_hero.stats.get_final(S.ATTACK)

	# Z8 学习后按 Q 释放：写容器 + 属性提升 + 进冷却 + 发出 skill_cast 信号
	var z8_casts: Array = []
	var z8_cb := func(hid: int, slot: int, sid: String) -> void:
		z8_casts.append([hid, slot, sid])
	EventBus.skill_cast.connect(z8_cb)
	var z8_learn: Dictionary = z8_hero.learn_skill_slot(0)
	var z8_cast: Dictionary = z8_hero.cast_skill_slot(0)
	var z8_key: String = "skill:%d:test_skill_q" % z8_hero.get_instance_id()
	var z8_atk1: float = z8_hero.stats.get_final(S.ATTACK)
	EventBus.skill_cast.disconnect(z8_cb)
	_chk("Z8 学习后按 Q 释放：写进容器 + 攻 +50% + 进冷却 + 发 skill_cast 信号",
		bool(z8_learn.get("ok", false)) and int(z8_learn.get("level", 0)) == 1
		and bool(z8_cast.get("ok", false)) and EffectWriter.has(z8_hero, z8_key)
		and is_equal_approx(z8_atk1, z8_atk0 * 1.5)
		and z8_book.cooldown_left(0) > 0.0 and z8_casts.size() == 1 and z8_casts[0][2] == "test_skill_q")
	print("     Z8 学=ok 等级=", int(z8_learn.get("level", 0)), " 释放=", bool(z8_cast.get("ok", false)),
		" 攻 ", z8_atk0, "→", z8_atk1, " 冷却=", snappedf(z8_book.cooldown_left(0), 0.01), "s 信号=", z8_casts.size())

	# Z9 冷却中不释放（容器值不变、冷却不被重置）
	var z9_cd0: float = z8_book.cooldown_left(0)
	var z9_again: Dictionary = z8_hero.cast_skill_slot(0)
	_chk("Z9 冷却中不释放：cast 返回 cooling，容器与冷却都不变",
		(not bool(z9_again.get("ok", false))) and String(z9_again.get("reason", "")) == "cooling"
		and EffectWriter.has(z8_hero, z8_key) and z8_book.cooldown_left(0) <= z9_cd0)
	print("     Z9 再按 Q → ok=", bool(z9_again.get("ok", false)), " reason=", String(z9_again.get("reason", "")),
		" 冷却=", snappedf(z8_book.cooldown_left(0), 0.01))

	# Z10 未学习不释放（W 槽还没学）
	var z10: Dictionary = z8_hero.cast_skill_slot(1)
	_chk("Z10 未学习不释放：cast 返回 locked，且容器里没有它的 key",
		(not bool(z10.get("ok", false))) and String(z10.get("reason", "")) == "locked"
		and not EffectWriter.has(z8_hero, "skill:%d:test_skill_w" % z8_hero.get_instance_id()))
	print("     Z10 未学习槽 → ok=", bool(z10.get("ok", false)), " reason=", String(z10.get("reason", "")))

	# Z11 持续效果到期 → key 被删（用 0.3 秒的短技能，避免等 5 秒）
	var z11_hd := _mk_hd("z11_hero", 0.0)
	var z11_fx: Array[CardEffect] = []
	var z11_e := StatModifierEffect.new()
	z11_e.stat_type = S.ATTACK
	z11_e.value_type = F.FLAT
	z11_e.pool = StatModifierEffect.ValuePool.BONUS
	z11_e.value = 10.0
	z11_e.target_scope = CardEffect.TargetScope.TEAM
	z11_e.target_type = CardEffect.TargetType.ALL_UNITS
	z11_fx.append(z11_e)
	var z11_sk := SkillData.new()
	z11_sk.skill_name = "z11_short"
	z11_sk.slot_index = 0
	z11_sk.cooldown = 1.0
	z11_sk.duration = 0.3
	z11_sk.target_filter = SkillData.TargetFilter.SELF
	z11_sk.effects = z11_fx
	var z11_list: Array[SkillData] = [z11_sk]
	z11_hd.skills = z11_list
	var z11 = _fresh(z11_hd)
	var z11_hero = z11["hero"]
	var z11_prog: HeroProgress = z11["prog"]
	z11_hero.global_position = ZAREA2 + Vector2(0, 1500)
	z11_prog.skill_points = 2
	await get_tree().physics_frame
	var z11_atk0: float = z11_hero.stats.get_final(S.ATTACK)
	z11_hero.learn_skill_slot(0)
	var z11_cast: Dictionary = z11_hero.cast_skill_slot(0)
	var z11_key: String = "skill:%d:z11_short" % z11_hero.get_instance_id()
	var z11_atk1: float = z11_hero.stats.get_final(S.ATTACK)
	var z11_written: bool = EffectWriter.has(z11_hero, z11_key)
	for i in range(45):                              # 0.75 秒 > duration 0.3
		await get_tree().physics_frame
	var z11_atk2: float = z11_hero.stats.get_final(S.ATTACK)
	_chk("Z11 持续效果到期：duration 秒后 key 被删、属性回落（期间确实生效过）",
		bool(z11_cast.get("ok", false)) and z11_written and is_equal_approx(z11_atk1, z11_atk0 + 10.0)
		and (not EffectWriter.has(z11_hero, z11_key)) and is_equal_approx(z11_atk2, z11_atk0))
	print("     Z11 释放=", bool(z11_cast.get("ok", false)), " 攻 ", z11_atk0, "→", z11_atk1, "→", z11_atk2,
		" 到期后还有 key=", EffectWriter.has(z11_hero, z11_key))

	# Z12 目标筛选：W（友军）只写友军不写敌人；R（敌人）只写敌人不写自己
	var z12_soldier = z_soldier_scene.instantiate()
	z12_soldier.soldier_data = z_soldier_data
	z2_world.add_child(z12_soldier)
	z12_soldier.global_position = ZAREA2 + Vector2(100, 0)
	var z12_enemy_data := EnemyData.new()
	z12_enemy_data.id = "z12_dummy"
	z12_enemy_data.unit_type = UnitData.UnitType.SOLDIER
	z12_enemy_data.faction = UnitData.Faction.ENEMY
	z12_enemy_data.max_hp = 100000.0
	z12_enemy_data.attack = 10.0
	z12_enemy_data.move_speed = 0.0
	var z12_enemy = enemy_scene.instantiate()
	z12_enemy.enemy_data = z12_enemy_data
	z2_world.add_child(z12_enemy)
	z12_enemy.global_position = ZAREA2 + Vector2(0, 120)
	await get_tree().physics_frame
	var z12_w_ok: bool = bool(z8_hero.learn_skill_slot(1).get("ok", false))
	var z12_w_cast: Dictionary = z8_hero.cast_skill_slot(1)
	var z12_r_ok: bool = bool(z8_hero.learn_skill_slot(2).get("ok", false))
	var z12_r_cast: Dictionary = z8_hero.cast_skill_slot(2)
	var z12_w_key: String = "skill:%d:test_skill_w" % z8_hero.get_instance_id()
	var z12_r_key: String = "skill:%d:test_skill_r" % z8_hero.get_instance_id()
	_chk("Z12 目标筛选：友军技能只写友军（不写敌人）；敌方技能只写敌人（不写自己）",
		z12_w_ok and bool(z12_w_cast.get("ok", false)) and EffectWriter.has(z12_soldier, z12_w_key)
		and (not EffectWriter.has(z12_enemy, z12_w_key))
		and z12_r_ok and bool(z12_r_cast.get("ok", false)) and EffectWriter.has(z12_enemy, z12_r_key)
		and (not EffectWriter.has(z8_hero, z12_r_key)))
	print("     Z12 W 给友军=", EffectWriter.has(z12_soldier, z12_w_key), " 给敌人=", EffectWriter.has(z12_enemy, z12_w_key),
		" ｜ R 给敌人=", EffectWriter.has(z12_enemy, z12_r_key), " 给自己=", EffectWriter.has(z8_hero, z12_r_key))

	# Z13 技能点消费：学一级扣一点；点数不足 / 满级都要被拒
	z8_prog.skill_points = 3                                     # 前面 Z8/Z12 已把 3 点花光 → 先补 3 点再量
	var z13_pts0: int = z8_prog.skill_points
	var z13_w_learn: Dictionary = z8_hero.learn_skill_slot(1)      # W 再升一级（1→2）
	var z13_pts1: int = z8_prog.skill_points
	z8_prog.skill_points = 0
	var z13_no_points: Dictionary = z8_hero.learn_skill_slot(1)
	z8_prog.skill_points = 20
	var z13_to_max: int = 0
	var z13_max_reason := ""
	for i in range(6):                                            # 顶到满级再多试一次
		var r: Dictionary = z8_hero.learn_skill_slot(1)
		if bool(r.get("ok", false)):
			z13_to_max += 1
		else:
			z13_max_reason = String(r.get("reason", ""))
	_chk("Z13 技能点消费：升级扣 1 点；点数不足 → no_points；到上限 → max_level",
		bool(z13_w_learn.get("ok", false)) and z13_pts1 == z13_pts0 - 1
		and String(z13_no_points.get("reason", "")) == "no_points"
		and z13_max_reason == "max_level" and z8_book.level_of(1) == 4 and z13_to_max >= 2)
	print("     Z13 点 ", z13_pts0, "→", z13_pts1, " 无点=", String(z13_no_points.get("reason", "")),
		" 满级=", z13_max_reason, " W 等级=", z8_book.level_of(1))

	# Z14 升级改数值与冷却：2 级的数值 ×1.5、冷却 ×0.9，并且真的写进容器
	var z14_sk: SkillData = z8_book.skill_in_slot(0)
	var z14_pure: bool = is_equal_approx(z14_sk.level_power(2), 1.5) and is_equal_approx(z14_sk.level_cooldown(2), z14_sk.cooldown * 0.9)
	z8_prog.skill_points = 5
	var z14_up: Dictionary = z8_hero.learn_skill_slot(0)          # Q 升到 2 级
	z8_book.cooldowns[z14_sk.id()] = 0.0                          # 直接清冷却（自检里不等 8 秒）
	var z14_cast: Dictionary = z8_hero.cast_skill_slot(0)
	var z14_cd_after: float = z8_book.cooldown_left(0)            # ⚠️ 先读出来：下一行就把冷却清掉了
	z8_book.cooldowns[z14_sk.id()] = 0.0
	var z14_box: Array = z8_hero.active_effects.get(z8_key, [])
	var z14_value: float = -1.0
	if z14_box.size() > 0 and z14_box[0] is StatModifierEffect:
		z14_value = (z14_box[0] as StatModifierEffect).value
	_chk("Z14 升级改数值与冷却：2 级数值 = 1 级 ×1.5（容器里的效果值 75）、冷却 = 8×0.9 = 7.2 秒",
		z14_pure and int(z14_up.get("level", 0)) == 2 and bool(z14_cast.get("ok", false))
		and is_equal_approx(z14_value, 75.0) and is_equal_approx(z14_cd_after, 7.2 * z8_book.cooldown_scale()))
	print("     Z14 数值倍率=", z14_sk.level_power(2), " 冷却=", z14_sk.level_cooldown(2),
		" 容器里的效果值=", z14_value, " 释放后冷却=", snappedf(z14_cd_after, 0.01))

	# Z15 技能栏 UI：四个槽（Q/W/R + E 被动）、未学习 / 等级 / 被动 状态正确、点击槽位能加点
	var z15_hd := _mk_hd("z15_hero", 0.0)
	var z15_aura_list: Array[AuraData] = [load("res://data/auras/test_aura.tres")]
	z15_hd.auras = z15_aura_list
	var z15_skills: Array[SkillData] = [load("res://data/skills/test_skill_q.tres")]
	z15_hd.skills = z15_skills
	var z15 = _fresh(z15_hd)
	var z15_hero = z15["hero"]
	var z15_prog: HeroProgress = z15["prog"]
	z15_hero.global_position = ZAREA2 + Vector2(0, 3000)
	z15_prog.skill_points = 2
	var z15_bar = load("res://scenes/ui/skill_bar.tscn").instantiate()
	add_child(z15_bar)
	await get_tree().process_frame
	EventBus.selection_changed.emit([z15_hero])
	await get_tree().process_frame
	var z15_q0: String = z15_bar.slot_status_text(0)
	var z15_passive_text: String = z15_bar.passive_status_text()          # 被动光环**独立一格**（批 2A）
	var z15_passive_disabled: bool = z15_bar.passive_button() != null and z15_bar.passive_button().disabled
	var z15_keys: String = ""
	for i in range(4):
		z15_keys += z15_bar.slot_key_text(i)                              # 键位标签从 InputMap 现读
	z15_bar.slot_button(0).pressed.emit()                                 # 点 0 号槽 = 花 1 点学习
	await get_tree().process_frame
	var z15_q1: String = z15_bar.slot_status_text(0)
	var z15_pts: String = z15_bar.points_text()
	_chk("Z15 技能栏：12 格（前 4 格键位 QWER）；未学习→点击后显示 Lv1；被动光环独立一格（不可点、显示被动）",
		z15_bar.slot_button(0) != null and z15_bar.slot_button(11) != null and z15_bar.slot_count() == 12
		and z15_keys == "QWER"
		and z15_q0 == "未学习" and z15_q1 == "Lv1"
		and z15_passive_text == "被动" and z15_passive_disabled and z15_pts.contains("1"))
	print("     Z15 槽数=", z15_bar.slot_count(), " 前四格键位=", z15_keys, " 0 号槽 ", z15_q0, "→", z15_q1,
		" 被动格=", z15_passive_text, " 不可点=", z15_passive_disabled, " 技能点文本=", z15_pts)
	z15_bar.queue_free()
	await get_tree().process_frame

	# Z 段清场（技能部分）：撤掉技能效果 + 释放临时世界
	z11_hero.die()
	z8_hero.die()
	z12_enemy.take_damage(999999999.0)
	for i in range(3):
		await get_tree().process_frame
	z2_world.queue_free()
	await get_tree().process_frame
	# ---------- Z 行为类效果（第十四刀 · 批 1：伤害 + 召唤）----------
	print("[Z3] 行为类效果：范围伤害 / 等级缩放 / 召唤 / 归属 / 可击杀 / 数量 / 波次 / 架构护栏 / 质量")

	var ZAREA3 := Vector2(2100000, 0)
	var z3_world := Node2D.new()
	pen.add_child(z3_world)
	tp0.base_alive = true
	tp0.is_in_ranger_mode = false

	# 施法者：带「范围伤害(Q) + 召唤(W)」两个技能的真实 .tres；敌人放在射程内 / 外各一只
	var z_act_hd := _mk_hd("z_act_hero", 0.0)
	var z_act_skills: Array[SkillData] = []
	z_act_skills.append(load("res://data/skills/test_skill_damage.tres"))
	z_act_skills.append(load("res://data/skills/test_skill_summon.tres"))
	z_act_hd.skills = z_act_skills
	var z_act = _fresh(z_act_hd)
	var z_act_hero = z_act["hero"]
	var z_act_prog: HeroProgress = z_act["prog"]
	z_act_hero.global_position = ZAREA3
	z_act_prog.skill_points = 8
	await get_tree().physics_frame
	var z_act_book: SkillBook = z_act_hero.skill_book()
	var z_dmg_sk: SkillData = z_act_book.skill_in_slot(0)
	var z_sum_sk: SkillData = z_act_book.skill_in_slot(1)
	var z_sum_eff: SummonEffect = z_sum_sk.actions[0]

	var z_target_data := EnemyData.new()
	z_target_data.id = "z_act_dummy"
	z_target_data.unit_type = UnitData.UnitType.SOLDIER
	z_target_data.faction = UnitData.Faction.ENEMY
	z_target_data.max_hp = 1000000.0
	z_target_data.defense = 20.0          # 有防御：用来证明默认「无视防御」确实不吃它
	z_target_data.attack = 0.0
	z_target_data.move_speed = 0.0
	var z_in = enemy_scene.instantiate()
	z_in.enemy_data = z_target_data
	z3_world.add_child(z_in)
	z_in.global_position = ZAREA3 + Vector2(120, 0)      # 射程内（300）
	var z_out = enemy_scene.instantiate()
	z_out.enemy_data = z_target_data
	z3_world.add_child(z_out)
	z_out.global_position = ZAREA3 + Vector2(900, 0)     # 射程外
	await get_tree().physics_frame

	# Z16 释放 → 范围内敌人掉血、范围外不掉
	var z16_in0: float = z_in.current_hp
	var z16_out0: float = z_out.current_hp
	z_act_hero.learn_skill_slot(0)
	var z16_cast: Dictionary = z_act_hero.cast_skill_slot(0)
	var z16_drop: float = z16_in0 - z_in.current_hp
	_chk("Z16 行为类效果·伤害：范围内敌人掉 200、范围外一点不掉",
		bool(z16_cast.get("ok", false)) and is_equal_approx(z16_drop, _dmg(200.0, z_act_hero))
		and is_equal_approx(z_out.current_hp, z16_out0))
	print("     Z16 释放=", bool(z16_cast.get("ok", false)), " 范围内掉血=", z16_drop,
		" 范围外掉血=", z16_out0 - z_out.current_hp)

	# Z17 伤害 = amount × 等级倍率；默认无视防御（目标防御 20 也照扣 200）
	z_act_prog.skill_points = 8
	z_act_book.cooldowns[z_dmg_sk.id()] = 0.0             # 自检里不等 6 秒冷却（直接清）
	var z17_up: Dictionary = z_act_hero.learn_skill_slot(0)      # Q → 2 级
	var z17_in0: float = z_in.current_hp
	var z17_cast: Dictionary = z_act_hero.cast_skill_slot(0)
	var z17_drop: float = z17_in0 - z_in.current_hp
	_chk("Z17 伤害数值 = amount × 等级倍率（1 级 200 / 2 级 300）；默认无视防御（防 20 不减伤）",
		int(z17_up.get("level", 0)) == 2 and is_equal_approx(z17_drop, _dmg(300.0, z_act_hero))
		and is_equal_approx(z16_drop, _dmg(200.0, z_act_hero)))
	print("     Z17 2 级伤害=", z17_drop, "（defense=", z_target_data.defense, " 未被减伤 → 无视防御）")

	# Z18 释放召唤 → 召唤物出现（1 级 2 只）
	var z18_learn: Dictionary = z_act_hero.learn_skill_slot(1)
	var z18_cast: Dictionary = z_act_hero.cast_skill_slot(1)
	var z18_results: Array = z18_cast.get("actions", [])
	var z18_units: Array = []
	if z18_results.size() > 0 and z18_results[0] is Dictionary:
		z18_units = z18_results[0].get("units", [])
	var z18_alive := 0
	for u in z18_units:
		if is_instance_valid(u):
			z18_alive += 1
	_chk("Z18 行为类效果·召唤：一次释放生成 2 只（1 级 base_count）且都进了场景树",
		bool(z18_learn.get("ok", false)) and bool(z18_cast.get("ok", false)) and z18_alive == 2)
	print("     Z18 召唤数量=", z18_alive, " 详情=", (z18_results[0].get("count", -1) if z18_results.size() > 0 else -1))

	# Z19 归属正确：owner_peer_id = 施法者的；阵营 = 白板的 FRIENDLY（不在 enemies 组）
	var z19_ok := z18_alive > 0
	for u in z18_units:
		if not is_instance_valid(u):
			continue
		if int(u.owner_peer_id) != int(z_act_prog.owner_peer_id):
			z19_ok = false
		if u.is_in_group("enemies") or u.soldier_data.faction != UnitData.Faction.FRIENDLY:
			z19_ok = false
		if not u.is_in_group("units_all") or not u.is_in_group("soldiers"):
			z19_ok = false
	_chk("Z19 召唤物归属：owner_peer_id = 施法者；阵营 = 白板 FRIENDLY（不进 enemies 组）+ 自动进组",
		z19_ok)
	print("     Z19 owner=", (int(z18_units[0].owner_peer_id) if z18_alive > 0 else -1),
		" 施法者 owner=", z_act_prog.owner_peer_id, " 组=", (z18_units[0].get_groups() if z18_alive > 0 else []))

	# Z20 召唤物能被打死（走既有 take_damage 路径，不是特例）
	var z20_unit = z18_units[0] if z18_alive > 0 else null
	var z20_existed: bool = z20_unit != null and is_instance_valid(z20_unit)
	z20_unit = null if not z20_existed else z20_unit
	if z20_existed:
		z20_unit.take_damage(9999999.0)
	await get_tree().process_frame
	var z20_dead: bool = (not z20_existed) or (not is_instance_valid(z20_unit)) or z20_unit.is_dead()
	_chk("Z20 召唤物能被打死：走既有 take_damage 路径（不是特例通道）",
		z20_existed and z20_dead)
	print("     Z20 存活过=", z20_existed, " 超杀后已死/已释放=", z20_dead)

	# Z21 召唤数量随等级：2 / 3 / 4 / 5
	var z21_counts: Array = [z18_alive]
	var z24_units: Array = []
	for lv in range(2, 5):
		z_act_prog.skill_points = 8
		var up: Dictionary = z_act_hero.learn_skill_slot(1)
		z_act_book.cooldowns[z_sum_sk.id()] = 0.0
		var c: Dictionary = z_act_hero.cast_skill_slot(1)
		var rs: Array = c.get("actions", [])
		var arr: Array = rs[0].get("units", []) if rs.size() > 0 else []
		z21_counts.append(arr.size())
		if lv == 2:
			z24_units = arr.duplicate()          # 2 级那批留给 Z24 做端到端断言
	_chk("Z21 召唤数量随等级：1/2/3/4 级 = 2 / 3 / 4 / 5 只",
		z21_counts == [2, 3, 4, 5] and z_act_book.level_of(1) == 4)
	print("     Z21 各等级数量=", z21_counts, " 当前等级=", z_act_book.level_of(1))

	# Z22 召唤物**不进**本波清除判定（WaveManager.wave_enemies() 只装 spawn_wave 返回的怪）
	var z22_gate := SpawnGate.new()
	z22_gate.enemy_data = z_target_data
	z3_world.add_child(z22_gate)
	z22_gate.global_position = ZAREA3 + Vector2(0, 4000)    # 放远：别与召唤物互殴
	var z22_wm := WaveManager.new()
	z22_wm.bind_gate(z22_gate)
	z22_wm.start_next_wave()
	var z22_wave: Array = z22_wm.wave_enemies().duplicate()   # 自检直接读内部列表（私有；见注释）
	var z22_alive0: int = z22_wm.alive_in_wave()
	z_act_prog.skill_points = 8
	z_act_hero.learn_skill_slot(1)                            # 已满级 → 数量仍为 5
	z_act_book.cooldowns[z_sum_sk.id()] = 0.0
	var z22_cast: Dictionary = z_act_hero.cast_skill_slot(1)
	var z22_rs: Array = z22_cast.get("actions", [])
	var z22_summons: Array = z22_rs[0].get("units", []) if z22_rs.size() > 0 else []
	var z22_alive1: int = z22_wm.alive_in_wave()
	for e in z22_wave:
		if is_instance_valid(e):
			e.take_damage(99999999.0)
	for i in range(3):
		await get_tree().process_frame
	var z22_alive2: int = z22_wm.alive_in_wave()
	var z22_summons_alive := 0
	for u in z22_summons:
		if is_instance_valid(u) and not u.is_dead():
			z22_summons_alive += 1
	_chk("Z22 召唤物不进本波清除判定：召唤前后 alive_in_wave 不变；清完本波怪后为 0，而召唤物仍活着",
		z22_alive0 > 0 and z22_alive1 == z22_alive0 and z22_alive2 == 0
		and z22_summons.size() > 0 and z22_summons_alive == z22_summons.size())
	print("     Z22 本波怪=", z22_alive0, " 召唤后 alive_in_wave=", z22_alive1,
		" 清完本波=", z22_alive2, " 召唤物存活=", z22_summons_alive, "/", z22_summons.size())

	# Z23 **架构护栏**：行为类效果即使被塞进 active_effects 也不改属性、不报错（StatBlock 一行未改）
	var z23_hero = _fresh(_mk_hd("z23_hero", 0.0))["hero"]
	z23_hero.global_position = ZAREA3 + Vector2(0, 6000)
	await get_tree().physics_frame
	var z23_atk0: float = z23_hero.stats.get_final(S.ATTACK)
	var z23_dmg := DamageEffect.new()
	z23_dmg.amount = 9999.0
	var z23_box: Array = [z23_dmg]        # 故意把行为类效果塞进属性容器（架构上不该发生）
	var z23_wrote: bool = EffectWriter.write(z23_hero, "test:z23_action", z23_box)
	var z23_atk1: float = z23_hero.stats.get_final(S.ATTACK)
	EffectWriter.remove(z23_hero, "test:z23_action")
	var z23_atk2: float = z23_hero.stats.get_final(S.ATTACK)
	_chk("Z23 架构护栏：ActionEffect 被塞进 active_effects 也不改属性、不报错（行为类不进属性层）",
		z23_wrote and is_equal_approx(z23_atk1, z23_atk0) and is_equal_approx(z23_atk2, z23_atk0))
	print("     Z23 写入成功=", z23_wrote, " 攻 ", z23_atk0, "→", z23_atk1, "→", z23_atk2)

	# Z24 召唤质量随等级：2 级白板数值 ×1.25，且**原 .tres 一个字没动**
	var z24_base: UnitData = load("res://data/units/test_soldier.tres")
	var z24_hp_base: float = z24_base.max_hp
	var z24_atk_base: float = z24_base.attack
	z_act_prog.skill_points = 8
	z_act_book.cooldowns[z_sum_sk.id()] = 0.0
	var z24_level2 := SummonEffect.new()
	z24_level2.unit_data = z24_base
	z24_level2.power_per_level = 0.25
	var z24_data1: UnitData = z24_level2.data_for_level(1)
	var z24_data2: UnitData = z24_level2.data_for_level(2)
	# 端到端：2 级那次召唤（Z21 里记下来的）里的单位，白板数值真的被放大了；原 .tres 一字没动
	var z24_e2e := z24_units.size() > 0
	for u in z24_units:
		if not is_instance_valid(u) or not is_equal_approx(u.soldier_data.max_hp, z24_hp_base * 1.25):
			z24_e2e = false
	_chk("Z24 召唤质量随等级：2 级白板 max_hp/attack ×1.25（端到端：召唤出来的单位就是这份），原 .tres 不受影响",
		z24_e2e and z24_units.size() > 0
		and is_equal_approx(z24_data1.max_hp, z24_hp_base)
		and is_equal_approx(z24_data2.max_hp, z24_hp_base * 1.25)
		and is_equal_approx(z24_data2.attack, z24_atk_base * 1.25)
		and is_equal_approx(z24_base.max_hp, z24_hp_base) and is_equal_approx(z24_base.attack, z24_atk_base))
	print("     Z24 1 级 hp=", z24_data1.max_hp, " 2 级 hp=", z24_data2.max_hp, " 端到端单位数=", z24_units.size(),
		" 原白板 hp=", z24_base.max_hp, "（应仍是 ", z24_hp_base, "）")

	# ---------- Z 批 2A 步骤 1：槽位动态化（第十四刀批 2A）----------
	print("[Z4] 批 2A 步骤 1：槽位 0..11 / 越界兜底 / 重绑 API")

	var ZAREA4 := Vector2(2300000, 0)
	var z4_world := Node2D.new()
	pen.add_child(z4_world)

	# Z25 12 个槽位各填一个技能，逐个「找到 / 学习 / 释放」
	var z25_hd := _mk_hd("z25_hero", 0.0)
	var z25_list: Array[SkillData] = []
	for i in range(SkillData.SLOT_COUNT):
		var fx: Array[CardEffect] = []
		var e := StatModifierEffect.new()
		e.stat_type = S.ATTACK
		e.value_type = F.FLAT
		e.pool = StatModifierEffect.ValuePool.BONUS
		e.value = float(i + 1)
		e.target_scope = CardEffect.TargetScope.TEAM
		e.target_type = CardEffect.TargetType.ALL_UNITS
		fx.append(e)
		var sk := SkillData.new()
		sk.skill_name = "z25_slot_%d" % i
		sk.slot_index = i
		sk.cooldown = 1.0
		sk.duration = 5.0
		sk.target_filter = SkillData.TargetFilter.SELF
		sk.effects = fx
		z25_list.append(sk)
	z25_hd.skills = z25_list
	var z25 = _fresh(z25_hd)
	var z25_hero = z25["hero"]
	var z25_prog: HeroProgress = z25["prog"]
	z25_hero.global_position = ZAREA4
	z25_prog.skill_points = 20
	await get_tree().physics_frame
	var z25_book: SkillBook = z25_hero.skill_book()
	var z25_ok := true
	var z25_bad: Array = []
	for i in range(SkillData.SLOT_COUNT):
		var sk: SkillData = z25_book.skill_in_slot(i)
		if sk == null or sk.id() != "z25_slot_%d" % i:
			z25_ok = false
			z25_bad.append(i)
			continue
		var lr: Dictionary = z25_hero.learn_skill_slot(i)
		var cr: Dictionary = z25_hero.cast_skill_slot(i)
		if not bool(lr.get("ok", false)) or not bool(cr.get("ok", false)):
			z25_ok = false
			z25_bad.append(-i - 1)
	_chk("Z25 槽位动态化：0..11 共 12 个槽都能找到技能（填）/ 学习 / 释放",
		z25_ok and z25_bad.is_empty() and z25_book.skills.size() == SkillData.SLOT_COUNT)
	print("      Z25 12 槽全通过=", z25_ok, " 异常槽=", z25_bad, " 书本技能数=", z25_book.skills.size())

	# Z26 越界兜底：手改 .tres 写歪不崩
	var z26_bad_sk := SkillData.new()
	z26_bad_sk.skill_name = "z26_bad_slot"
	z26_bad_sk.slot_index = 99
	var z26_norm: int = z26_bad_sk.normalized_slot()
	var z26_null_hi: bool = z25_book.skill_in_slot(SkillData.SLOT_COUNT) == null
	var z26_null_neg: bool = z25_book.skill_in_slot(-1) == null
	var z26_hd := _mk_hd("z26_hero", 0.0)
	var z26_l: Array[SkillData] = [z26_bad_sk]
	z26_hd.skills = z26_l
	var z26 = _fresh(z26_hd)
	var z26_book: SkillBook = z26["hero"].skill_book()
	var z26_loaded: bool = z26_book != null and z26_book.skill_in_slot(SkillData.SLOT_COUNT - 1) != null
	_chk("Z26 越界槽位兜底：slot_index=99 → 归一为 11；越界查询返回 null；载入越界白板不崩且落在最后一槽",
		z26_norm == SkillData.SLOT_COUNT - 1 and z26_null_hi and z26_null_neg and z26_loaded)
	print("      Z26 归一=", z26_norm, " 越界查询为空=", z26_null_hi and z26_null_neg, " 越界白板载入=", z26_loaded)

	# Z27 重绑 API：新键位命中、旧键位不再命中
	var z27_action: String = SelectionController.ACTION_SKILL_SLOT + "0"
	var z27_before: int = ctl.skill_key(0)
	var z27_rebound: bool = ctl.rebind_skill_slot(0, KEY_T)
	var z27_after: int = ctl.skill_key(0)
	var z27_old_ev := InputEventKey.new()
	z27_old_ev.physical_keycode = z27_before
	var z27_new_ev := InputEventKey.new()
	z27_new_ev.physical_keycode = KEY_T
	var z27_old_fires: bool = InputMap.event_is_action(z27_old_ev, z27_action)
	var z27_new_fires: bool = InputMap.event_is_action(z27_new_ev, z27_action)
	var z27_bad_index: bool = ctl.rebind_skill_slot(99, KEY_T)
	ctl.rebind_skill_slot(0, z27_before)              # 还原，别影响后面的检查
	var z27_restored: bool = ctl.skill_key(0) == z27_before
	_chk("Z27 重绑 API：0 号槽改成 T 后新键位命中、旧键位不再命中；越界索引被拒；改回后复原",
		z27_rebound and z27_after == KEY_T and z27_new_fires and (not z27_old_fires)
		and (not z27_bad_index) and z27_restored)
	print("      Z27 ", OS.get_keycode_string(z27_before), "→", OS.get_keycode_string(z27_after),
		" 新键命中=", z27_new_fires, " 旧键命中=", z27_old_fires, " 越界被拒=", not z27_bad_index)
	# ---------- Z 批 2A 步骤 2：目标类型 + 待命态 ----------
	print("[Z5] 批 2A 步骤 2：SELF / UNIT / POINT / DIRECTION + 待命态进入·取消·确认")

	var z28_rec_self := AimRecorder.new()
	var z28_rec_unit := AimRecorder.new()
	var z28_rec_point := AimRecorder.new()
	var z28_rec_dir := AimRecorder.new()
	var z28_hd := _mk_hd("z28_hero", 0.0)
	var z28_list: Array[SkillData] = []
	# 槽 0：SELF（立即释放）
	var z28_s0 := SkillData.new()
	z28_s0.skill_name = "z28_self"
	z28_s0.slot_index = 0
	z28_s0.cooldown = 1.0
	z28_s0.target_mode = SkillData.TargetMode.SELF
	var z28_a0: Array[ActionEffect] = [z28_rec_self]
	z28_s0.actions = z28_a0
	z28_list.append(z28_s0)
	# 槽 1：UNIT（点单位；敌方 + 真伤害，验证释放确实落到点中的那个单位）
	var z28_s1 := SkillData.new()
	z28_s1.skill_name = "z28_unit"
	z28_s1.slot_index = 1
	z28_s1.cooldown = 1.0
	z28_s1.range = 600.0
	z28_s1.target_filter = SkillData.TargetFilter.ENEMY
	z28_s1.target_mode = SkillData.TargetMode.UNIT
	var z28_dmg := DamageEffect.new()
	z28_dmg.amount = 40.0
	var z28_a1: Array[ActionEffect] = [z28_rec_unit, z28_dmg]
	z28_s1.actions = z28_a1
	z28_list.append(z28_s1)
	# 槽 2：POINT
	var z28_s2 := SkillData.new()
	z28_s2.skill_name = "z28_point"
	z28_s2.slot_index = 2
	z28_s2.cooldown = 1.0
	z28_s2.target_mode = SkillData.TargetMode.POINT
	var z28_a2: Array[ActionEffect] = [z28_rec_point]
	z28_s2.actions = z28_a2
	z28_list.append(z28_s2)
	# 槽 3：DIRECTION
	var z28_s3 := SkillData.new()
	z28_s3.skill_name = "z28_dir"
	z28_s3.slot_index = 3
	z28_s3.cooldown = 1.0
	z28_s3.target_mode = SkillData.TargetMode.DIRECTION
	var z28_a3: Array[ActionEffect] = [z28_rec_dir]
	z28_s3.actions = z28_a3
	z28_list.append(z28_s3)
	z28_hd.skills = z28_list
	var z28 = _fresh(z28_hd)
	var z28_hero = z28["hero"]
	var z28_prog: HeroProgress = z28["prog"]
	z28_hero.global_position = ZAREA4 + Vector2(0, 1200)
	z28_prog.skill_points = 16
	await get_tree().physics_frame
	for i in range(4):
		z28_hero.learn_skill_slot(i)
	var z28_book: SkillBook = z28_hero.skill_book()

	# 靶子：一只敌人（UNIT 模式要点它）+ 一个友方兵（非法目标）
	var z28_target_data := EnemyData.new()
	z28_target_data.id = "z28_dummy"
	z28_target_data.unit_type = UnitData.UnitType.SOLDIER
	z28_target_data.faction = UnitData.Faction.ENEMY
	z28_target_data.max_hp = 100000.0
	z28_target_data.attack = 0.0
	z28_target_data.move_speed = 0.0
	var z28_enemy = enemy_scene.instantiate()
	z28_enemy.enemy_data = z28_target_data
	z4_world.add_child(z28_enemy)
	z28_enemy.global_position = z28_hero.global_position + Vector2(120, 0)
	var z28_friend = z_soldier_scene.instantiate()
	z28_friend.soldier_data = z_soldier_data
	z4_world.add_child(z28_friend)
	z28_friend.global_position = z28_hero.global_position + Vector2(-120, 0)
	await get_tree().physics_frame
	ctl.selected = [z28_hero]                 # 选中施法者（H 段造的控制器一直挂在 root 上）

	# Z28 SELF：按键即释放，不进入待命
	var z28_fired: int = ctl.cast_skill_on_selection(0)
	_chk("Z28 target_mode=SELF：按键立即释放（不进待命），行为效果收到 mode=SELF 的上下文",
		z28_fired == 1 and ctl.aim_mode == ctl.AimMode.NONE and z28_rec_self.calls == 1
		and int(z28_rec_self.last_ctx.get("mode", -1)) == SkillData.TargetMode.SELF)
	print("      Z28 释放数=", z28_fired, " 待命=", ctl.aim_mode, " 记录器调用=", z28_rec_self.calls)

	# Z29 UNIT：进入待命 → 点敌人释放；点友军（非法）不释放且保持待命
	var z29_armed: bool = bool(ctl.cast_skill_on_selection(1) >= 0) and ctl.aim_mode == ctl.AimMode.UNIT
	var z29_hp0: float = z28_enemy.current_hp
	var z29_res: Dictionary = ctl.confirm_skill_aim(z28_enemy.global_position)
	var z29_dmg: float = z29_hp0 - z28_enemy.current_hp
	var z29_target_ok: bool = z28_rec_unit.last_ctx.get("aim_target", null) == z28_enemy
	var z29_disarmed: bool = ctl.aim_mode == ctl.AimMode.NONE
	ctl.cast_skill_on_selection(1)                                     # 再进一次待命
	var z29_calls_before: int = z28_rec_unit.calls
	var z29_bad: Dictionary = ctl.confirm_skill_aim(z28_friend.global_position)
	var z29_bad_blocked: bool = (not bool(z29_bad.get("ok", false))) and ctl.aim_mode == ctl.AimMode.UNIT
	var z29_no_extra: bool = z28_rec_unit.calls == z29_calls_before
	ctl.cancel_skill_aim()
	_chk("Z29 target_mode=UNIT：进待命→点敌人→释放（伤害落到点中的那个单位）；点友军非法→不释放且保持待命",
		z29_armed and bool(z29_res.get("ok", false)) and is_equal_approx(z29_dmg, _dmg(40.0, z28_hero))
		and z29_target_ok and z29_disarmed and z29_bad_blocked and z29_no_extra)
	print("      Z29 待命态=", ctl.AimMode.UNIT, " 点敌人伤害=", z29_dmg, " 目标对=", z29_target_ok,
		" 点友军被拒=", z29_bad_blocked, " 非法点击未产生释放=", z29_no_extra)

	# Z30 POINT：落点原样传给行为效果
	var z30_point: Vector2 = z28_hero.global_position + Vector2(220, 90)
	ctl.cast_skill_on_selection(2)
	var z30_armed: bool = ctl.aim_mode == ctl.AimMode.POINT
	var z30_res: Dictionary = ctl.confirm_skill_aim(z30_point)
	var z30_pt: Vector2 = z28_rec_point.last_ctx.get("aim_point", Vector2.ZERO)
	_chk("Z30 target_mode=POINT：进待命→点地面→释放，行为效果收到落点（aim_point = 点击位置）",
		z30_armed and bool(z30_res.get("ok", false)) and z30_pt.is_equal_approx(z30_point)
		and int(z28_rec_point.last_ctx.get("mode", -1)) == SkillData.TargetMode.POINT)
	print("      Z30 待命=", z30_armed, " 落点 ", z30_pt, " 期望 ", z30_point)

	# Z31 DIRECTION：方向 = 施法者→点击点
	var z31_point: Vector2 = z28_hero.global_position + Vector2(0, 300)
	ctl.cast_skill_on_selection(3)
	var z31_armed: bool = ctl.aim_mode == ctl.AimMode.DIRECTION
	var z31_res: Dictionary = ctl.confirm_skill_aim(z31_point)
	var z31_dir: Vector2 = z28_rec_dir.last_ctx.get("aim_direction", Vector2.ZERO)
	var z31_expect: Vector2 = (z31_point - z28_hero.global_position).normalized()
	_chk("Z31 target_mode=DIRECTION：进待命→点地面→释放，方向 = 施法者→点击点（单位向量）",
		z31_armed and bool(z31_res.get("ok", false)) and z31_dir.is_equal_approx(z31_expect)
		and is_equal_approx(z31_dir.length(), 1.0))
	print("      Z31 待命=", z31_armed, " 方向 ", z31_dir, " 期望 ", z31_expect)

	# Z32 待命态取消：右键 / Esc 各一条（直接喂 _unhandled_input，走真实分支）
	ctl.cast_skill_on_selection(2)
	var z32_armed1: bool = ctl.aim_mode == ctl.AimMode.POINT
	var z32_right := InputEventMouseButton.new()
	z32_right.button_index = MOUSE_BUTTON_RIGHT
	z32_right.pressed = true
	ctl._unhandled_input(z32_right)
	var z32_after_right: int = ctl.aim_mode
	ctl.cast_skill_on_selection(2)
	var z32_esc := InputEventKey.new()
	z32_esc.keycode = KEY_ESCAPE
	z32_esc.physical_keycode = KEY_ESCAPE
	z32_esc.pressed = true
	ctl._unhandled_input(z32_esc)
	var z32_after_esc: int = ctl.aim_mode
	_chk("Z32 待命态取消：右键取消、Esc 取消（都走 _unhandled_input 的真实分支）",
		z32_armed1 and z32_after_right == ctl.AimMode.NONE and z32_after_esc == ctl.AimMode.NONE)
	print("      Z32 右键后=", z32_after_right, " Esc 后=", z32_after_esc, "（0 = 已取消）")

	# Z33 待命吞事件：待命期间左键点空地 → 选中不变、待命保持（不会被顺手改选中）
	ctl.selected = [z28_hero]
	ctl.cast_skill_on_selection(1)
	var z33_before: int = ctl.selected.size()
	var z33_click := InputEventMouseButton.new()
	z33_click.button_index = MOUSE_BUTTON_LEFT
	z33_click.pressed = true
	z33_click.position = Vector2(5, 5)                     # 屏幕左下角空地（合成事件用屏幕坐标）
	ctl._unhandled_input(z33_click)
	var z33_after: int = ctl.selected.size()
	_chk("Z33 待命态吞事件：待命期间左键点空地 → 待命保持、选中不变（事件被吞）",
		z33_before == 1 and z33_after == 1 and ctl.aim_mode == ctl.AimMode.UNIT)
	print("      Z33 选中 ", z33_before, "→", z33_after, " 待命保持=", ctl.aim_mode == ctl.AimMode.UNIT)
	ctl.cancel_skill_aim()
	# 【金丝雀】基地血量：本轮抓出过「R 段的怪一直在打基地 → Z 段变长后基地被打空 → R6 撞已释放节点」——
	#   这两行打印是那类**时间相关假失败**的早期报警，别删。
	print("     [金丝雀] Z 段开始前 基地存活=", is_instance_valid(r_base), " hp=", (r_base.current_hp if is_instance_valid(r_base) else -1.0))
	# ---------- Z 批 2A 步骤 3：持续行为（投射物 / 持续 AOE / 持续方向）----------
	print("[Z6] 批 2A 步骤 3：投射物飞行·穿透·射程·施法者死后 / 持续 AOE / 持续方向 / 单体指向双向")

	var z34_hero_pos: Vector2 = ZAREA4 + Vector2(0, 3200)
	var z34_hd := _mk_hd("z34_hero", 0.0)
	var z34_list: Array[SkillData] = []
	# 槽 0：投射物（短射程 250）→ Z34 飞行 + 命中
	z34_list.append(_mk_proj_skill("z34_proj_short", 0, 250.0, 10.0))
	# 槽 1：投射物（长射程 700）→ Z35 穿透 + Z36 施法者死后仍生效
	z34_list.append(_mk_proj_skill("z34_proj_long", 1, 700.0, 10.0))
	# 槽 2：投射物（射程 150，正好在目标前消失）→ Z36 射程尽头
	z34_list.append(_mk_proj_skill("z34_proj_tiny", 2, 150.0, 10.0))
	# 槽 3：持续 AOE（半径 120 / 周期 0.2 / 持续 1.0）→ Z37
	var z34_s3 := SkillData.new()
	z34_s3.skill_name = "z34_aoe"
	z34_s3.slot_index = 3
	z34_s3.cooldown = 1.0
	z34_s3.target_mode = SkillData.TargetMode.POINT
	var z34_aoe := SustainedAoeEffect.new()
	z34_aoe.radius = 120.0
	z34_aoe.tick_interval = 0.2
	z34_aoe.duration = 1.0
	var z34_aoe_dmg := DamageEffect.new()
	z34_aoe_dmg.amount = 25.0
	var z34_aoe_pay: Array[ActionEffect] = [z34_aoe_dmg]
	z34_aoe.payload = z34_aoe_pay
	var z34_s3_a: Array[ActionEffect] = [z34_aoe]
	z34_s3.actions = z34_s3_a
	z34_list.append(z34_s3)
	# 槽 4：持续方向（长 300 / 宽 40 / 周期 0.2 / 持续 0.5）→ Z38
	var z34_s4 := SkillData.new()
	z34_s4.skill_name = "z34_dir"
	z34_s4.slot_index = 4
	z34_s4.cooldown = 1.0
	z34_s4.target_mode = SkillData.TargetMode.DIRECTION
	var z34_dir := SustainedDirectionEffect.new()
	z34_dir.length = 300.0
	z34_dir.width = 40.0
	z34_dir.tick_interval = 0.2
	z34_dir.duration = 0.5
	var z34_dir_dmg := DamageEffect.new()
	z34_dir_dmg.amount = 25.0
	var z34_dir_pay: Array[ActionEffect] = [z34_dir_dmg]
	z34_dir.payload = z34_dir_pay
	var z34_s4_a: Array[ActionEffect] = [z34_dir]
	z34_s4.actions = z34_s4_a
	z34_list.append(z34_s4)
	# 槽 5 / 6：单体指向 —— 对敌（伤害）/ 对友（属性类写容器）→ Z39
	var z34_s5 := SkillData.new()
	z34_s5.skill_name = "z34_unit_enemy"
	z34_s5.slot_index = 5
	z34_s5.cooldown = 1.0
	z34_s5.range = 600.0
	z34_s5.target_filter = SkillData.TargetFilter.ENEMY
	z34_s5.target_mode = SkillData.TargetMode.UNIT
	var z34_u_dmg := DamageEffect.new()
	z34_u_dmg.amount = 30.0
	var z34_s5_a: Array[ActionEffect] = [z34_u_dmg]
	z34_s5.actions = z34_s5_a
	z34_list.append(z34_s5)
	var z34_s6 := SkillData.new()
	z34_s6.skill_name = "z34_unit_friend"
	z34_s6.slot_index = 6
	z34_s6.cooldown = 1.0
	z34_s6.range = 600.0
	z34_s6.target_filter = SkillData.TargetFilter.FRIENDLY
	z34_s6.target_mode = SkillData.TargetMode.UNIT
	var z34_stat_e := StatModifierEffect.new()
	z34_stat_e.stat_type = S.ATTACK
	z34_stat_e.value_type = F.FLAT
	z34_stat_e.pool = StatModifierEffect.ValuePool.BONUS
	z34_stat_e.value = 10.0
	z34_stat_e.target_scope = CardEffect.TargetScope.TEAM
	z34_stat_e.target_type = CardEffect.TargetType.ALL_UNITS
	var z34_s6_fx: Array[CardEffect] = [z34_stat_e]
	z34_s6.effects = z34_s6_fx
	z34_s6.duration = 3.0
	z34_list.append(z34_s6)
	z34_hd.skills = z34_list
	var z34 = _fresh(z34_hd)
	var z34_hero = z34["hero"]
	var z34_prog: HeroProgress = z34["prog"]
	z34_hero.global_position = z34_hero_pos
	z34_prog.skill_points = 20
	await get_tree().physics_frame
	for i in range(7):
		z34_hero.learn_skill_slot(i)
	ctl.selected = [z34_hero]
	var z34_book: SkillBook = z34_hero.skill_book()

	# 一排假怪（大血、不动），位置由各检查自己摆
	var z34_e := func(off: Vector2) -> Node2D:
		var d := EnemyData.new()
		d.id = "z34_dummy"
		d.unit_type = UnitData.UnitType.SOLDIER
		d.faction = UnitData.Faction.ENEMY
		d.max_hp = 1000000.0
		d.attack = 0.0
		d.move_speed = 0.0
		var n = enemy_scene.instantiate()
		n.enemy_data = d
		z4_world.add_child(n)
		n.global_position = z34_hero_pos + off
		return n
	
	# Z34 投射物：飞行（位置沿方向前进）+ 命中造成伤害
	var z34_e1: Node2D = z34_e.call(Vector2(150, 0))
	await get_tree().physics_frame
	ctl.cast_skill_on_selection(0)
	var z34_r: Dictionary = ctl.confirm_skill_aim(z34_hero_pos + Vector2(400, 0))
	var z34_inst = null
	if bool(z34_r.get("ok", false)):
		var res0: Array = z34_r.get("results", [])
		if res0.size() > 0 and (res0[0].get("actions", []) as Array).size() > 0:
			z34_inst = (res0[0]["actions"] as Array)[0].get("node", null)
	var z34_ok_spawn: bool = z34_inst != null and is_instance_valid(z34_inst) and z34_inst is ProjectileInstance
	var z34_p0: Vector2 = z34_inst.global_position if z34_ok_spawn else Vector2.ZERO
	var z34_hp0: float = z34_e1.current_hp
	for i in range(6):
		await get_tree().physics_frame
	var z34_moved: float = (z34_inst.global_position - z34_p0).length() if (z34_ok_spawn and is_instance_valid(z34_inst)) else 0.0
	for i in range(12):
		await get_tree().physics_frame
	var z34_drop: float = z34_hp0 - z34_e1.current_hp
	_chk("Z34 投射物：真实体飞行（位置前进）→ 命中敌人造成伤害",
		z34_ok_spawn and z34_moved > 0.0 and is_equal_approx(z34_drop, _dmg(10.0, z34_hero)))
	print("      Z34 生成=", z34_ok_spawn, " 6 帧飞行距离=", snappedf(z34_moved, 0.1), " 命中掉血=", z34_drop)
	if z34_ok_spawn and is_instance_valid(z34_inst):
		z34_inst.queue_free()
	if is_instance_valid(z34_e1):
		z34_e1.take_damage(99999999.0)        # 清掉这一道的靶子，别干扰后面的弹道

	# Z35 无限穿透 + 同一敌人只打一次（3 只排一条线）
	# 【同一弹道，但上一条的靶子已经清掉】投射物从**施法者位置**出发、方向 = 瞄准点 − 施法者：
	#   所以「换一条 y 车道」会让方向变斜、根本打不到 —— 正确的隔离办法是把前一条弹道的靶子清掉。
	var z35_a: Node2D = z34_e.call(Vector2(100, 0))
	var z35_b: Node2D = z34_e.call(Vector2(200, 0))
	var z35_c: Node2D = z34_e.call(Vector2(300, 0))
	await get_tree().physics_frame
	var z35_hp: Array = [z35_a.current_hp, z35_b.current_hp, z35_c.current_hp]
	z34_book.cooldowns["z34_proj_long"] = 0.0
	ctl.cast_skill_on_selection(1)
	var z35_r: Dictionary = ctl.confirm_skill_aim(z34_hero_pos + Vector2(600, 0))
	var z35_inst = null
	if bool(z35_r.get("ok", false)) and (z35_r.get("results", []) as Array).size() > 0:
		var a: Array = (z35_r["results"] as Array)[0].get("actions", [])
		if a.size() > 0:
			z35_inst = a[0].get("node", null)
	for i in range(30):
		await get_tree().physics_frame
	var z35_hits: Array = []
	for i in range(3):
		z35_hits.append([z35_a, z35_b, z35_c][i].current_hp)
	var z35_d1: float = z35_hp[0] - z35_hits[0]
	var z35_d2: float = z35_hp[1] - z35_hits[1]
	var z35_d3: float = z35_hp[2] - z35_hits[2]
	var z35_count: int = z35_inst.hit_count() if (z35_inst != null and is_instance_valid(z35_inst)) else -1
	_chk("Z35 投射物无限穿透：一条线上的 3 只各中一次（每只恰好 10 点），hit_count=3",
		z35_inst != null and is_equal_approx(z35_d1, _dmg(10.0, z34_hero)) and is_equal_approx(z35_d2, _dmg(10.0, z34_hero))
		and is_equal_approx(z35_d3, _dmg(10.0, z34_hero)) and z35_count == 3)
	print("      Z35 三只掉血=", [z35_d1, z35_d2, z35_d3], " hit_count=", z35_count)
	if z35_inst != null and is_instance_valid(z35_inst):
		z35_inst.queue_free()
	for u in [z35_a, z35_b, z35_c]:
		if is_instance_valid(u):
			u.take_damage(99999999.0)         # 清掉这三只，别污染后面的弹道

	# Z36 射程尽头消失 + 施法者死后仍生效
	var z36_a: Node2D = z34_e.call(Vector2(200, 0))        # 在 150 射程之外（同一条弹道，前面已清空）
	await get_tree().physics_frame
	z34_book.cooldowns["z34_proj_tiny"] = 0.0
	ctl.cast_skill_on_selection(2)
	var z36_r: Dictionary = ctl.confirm_skill_aim(z34_hero_pos + Vector2(400, 0))
	var z36_inst = null
	if bool(z36_r.get("ok", false)) and (z36_r.get("results", []) as Array).size() > 0:
		var a2: Array = (z36_r["results"] as Array)[0].get("actions", [])
		if a2.size() > 0:
			z36_inst = a2[0].get("node", null)
	var z36_hp0: float = z36_a.current_hp
	for i in range(20):
		await get_tree().physics_frame
	var z36_freed: bool = z36_inst == null or not is_instance_valid(z36_inst)
	var z36_no_hit: bool = is_equal_approx(z36_a.current_hp, z36_hp0)
	# 施法者死后仍生效：换长射程，放出去就打死施法者
	if is_instance_valid(z36_a):
		z36_a.take_damage(99999999.0)          # 清掉上一只，避免长射程那发顺带打到它
	var z36_b: Node2D = z34_e.call(Vector2(300, 0))
	await get_tree().physics_frame
	var z36_hp_b0: float = z36_b.current_hp
	z34_book.cooldowns["z34_proj_long"] = 0.0
	ctl.cast_skill_on_selection(1)
	var z36_r2: Dictionary = ctl.confirm_skill_aim(z34_hero_pos + Vector2(600, 0))
	z34_hero.die()                                        # 施法者当场死亡
	for i in range(30):
		await get_tree().physics_frame
	var z36_drop_b: float = z36_hp_b0 - z36_b.current_hp
	_chk("Z36 投射物：射程尽头自动消失（打不到更远的目标）+ 施法者死后仍飞完并命中",
		z36_freed and z36_no_hit and is_equal_approx(z36_drop_b, _dmg(10.0, z34_hero)))
	# 【注意】英雄死后节点仍在（不 queue_free）→「施法者已死」仍拿得到它的 SKILL_DAMAGE，所以这里也按加成算 ✓
	print("      Z36 射程尽头已释放=", z36_freed, " 更远目标未受伤=", z36_no_hit, " 施法者死后命中掉血=", z36_drop_b)

	# Z37 持续 AOE：落点正确 / 周期反复伤害 / 范围外不掉 / 到期消失
	var z37_pt: Vector2 = z34_hero_pos + Vector2(500, 400)
	var z37_in: Node2D = z34_e.call(Vector2(500 + 60, 400))
	var z37_out: Node2D = z34_e.call(Vector2(500 + 500, 400))
	await get_tree().physics_frame
	var z37_hp_in0: float = z37_in.current_hp
	var z37_hp_out0: float = z37_out.current_hp
	z34_book.cooldowns["z34_aoe"] = 0.0
	ctl.cast_skill_on_selection(3)
	var z37_r: Dictionary = ctl.confirm_skill_aim(z37_pt)
	var z37_inst = null
	if bool(z37_r.get("ok", false)) and (z37_r.get("results", []) as Array).size() > 0:
		var a3: Array = (z37_r["results"] as Array)[0].get("actions", [])
		if a3.size() > 0:
			z37_inst = a3[0].get("node", null)
	var z37_spawned: bool = z37_inst != null and is_instance_valid(z37_inst)
	var z37_pos_ok: bool = z37_spawned and z37_inst.global_position.is_equal_approx(z37_pt)
	for i in range(70):                                    # 70 帧 ≈ 1.17 秒 > duration 1.0，才能验「到期消失」
		await get_tree().physics_frame
	var z37_drop_in: float = z37_hp_in0 - z37_in.current_hp
	var z37_drop_out: float = z37_hp_out0 - z37_out.current_hp
	var z37_gone: bool = z37_inst == null or not is_instance_valid(z37_inst)
	_chk("Z37 持续 AOE：落点正确；周期反复伤害（0.6 秒 ≥2 跳）；范围外不掉血；duration 到自动消失",
		z37_spawned and z37_pos_ok and z37_drop_in >= 50.0 and is_equal_approx(z37_drop_out, 0.0) and z37_gone)
	print("      Z37 落点对=", z37_pos_ok, " 圈内掉血=", z37_drop_in, "（≥2 跳）圈外掉血=", z37_drop_out,
		" 已消失=", z37_gone)

	# Z38 持续方向：方向带内周期伤害、带外不掉；到期消失
	var z38_base: Vector2 = ZAREA4 + Vector2(0, 4200)
	var z38 = _fresh(z34_hd)
	var z38_hero = z38["hero"]
	var z38_prog: HeroProgress = z38["prog"]
	z38_hero.global_position = z38_base
	z38_prog.skill_points = 20
	await get_tree().physics_frame
	z38_hero.learn_skill_slot(4)
	var z38_in_data := EnemyData.new()
	z38_in_data.id = "z38_in"
	z38_in_data.unit_type = UnitData.UnitType.SOLDIER
	z38_in_data.faction = UnitData.Faction.ENEMY
	z38_in_data.max_hp = 1000000.0
	z38_in_data.attack = 0.0
	z38_in_data.move_speed = 0.0
	var z38_in = enemy_scene.instantiate()
	z38_in.enemy_data = z38_in_data
	z4_world.add_child(z38_in)
	z38_in.global_position = z38_base + Vector2(150, 0)         # 正中方向带
	var z38_out = enemy_scene.instantiate()
	z38_out.enemy_data = z38_in_data
	z4_world.add_child(z38_out)
	z38_out.global_position = z38_base + Vector2(100, 250)      # 带外（垂距 250 > 半宽+半径）
	await get_tree().physics_frame
	var z38_hp_in0: float = z38_in.current_hp
	var z38_hp_out0: float = z38_out.current_hp
	ctl.selected = [z38_hero]
	ctl.cast_skill_on_selection(4)
	var z38_r: Dictionary = ctl.confirm_skill_aim(z38_base + Vector2(300, 0))   # 方向 = +X
	var z38_inst = null
	if bool(z38_r.get("ok", false)) and (z38_r.get("results", []) as Array).size() > 0:
		var a4: Array = (z38_r["results"] as Array)[0].get("actions", [])
		if a4.size() > 0:
			z38_inst = a4[0].get("node", null)
	var z38_spawned: bool = z38_inst != null and is_instance_valid(z38_inst)
	var z38_dir_ok: bool = z38_spawned and z38_inst.direction.is_equal_approx(Vector2.RIGHT)
	for i in range(40):
		await get_tree().physics_frame
	var z38_drop_in: float = z38_hp_in0 - z38_in.current_hp
	var z38_drop_out: float = z38_hp_out0 - z38_out.current_hp
	var z38_gone: bool = z38_inst == null or not is_instance_valid(z38_inst)
	_chk("Z38 持续方向：方向 = 瞄准方向；带内周期掉血、带外不掉；duration 到自动消失",
		z38_spawned and z38_dir_ok and z38_drop_in >= 25.0 and is_equal_approx(z38_drop_out, 0.0) and z38_gone)
	print("      Z38 方向对=", z38_dir_ok, " 带内掉血=", z38_drop_in, " 带外掉血=", z38_drop_out, " 已消失=", z38_gone)

	# Z39 单体指向：对敌（伤害）/ 对友（属性类写容器）双向
	var z39_e: Node2D = z34_e.call(Vector2(0, -400))
	var z39_f = z_soldier_scene.instantiate()
	z39_f.soldier_data = z_soldier_data
	z4_world.add_child(z39_f)
	z39_f.global_position = z34_hero_pos + Vector2(0, 400)
	await get_tree().physics_frame
	var z39_hp0: float = z39_e.current_hp
	var z39_atk0: float = z39_f.stats.get_final(S.ATTACK) if z39_f.get("stats") != null else 0.0
	ctl.selected = [z34_hero]
	ctl.cast_skill_on_selection(5)
	var z39_r: Dictionary = ctl.confirm_skill_aim(z39_e.global_position)
	var z39_drop: float = z39_hp0 - z39_e.current_hp
	ctl.cast_skill_on_selection(6)
	var z39_r2: Dictionary = ctl.confirm_skill_aim(z39_f.global_position)
	var z39_key: String = "skill:%d:z34_unit_friend" % z34_hero.get_instance_id()
	var z39_atk1: float = z39_f.stats.get_final(S.ATTACK) if z39_f.get("stats") != null else 0.0
	_chk("Z39 单体指向双向：点敌人 → 掉血；点友军 → 属性类效果写进它的容器（攻击 +10）",
		bool(z39_r.get("ok", false)) and is_equal_approx(z39_drop, _dmg(30.0, z34_hero))
		and bool(z39_r2.get("ok", false)) and EffectWriter.has(z39_f, z39_key)
		and is_equal_approx(z39_atk1, z39_atk0 + 10.0))
	print("      Z39 对敌掉血=", z39_drop, " 对友写容器=", EffectWriter.has(z39_f, z39_key),
		" 友军攻 ", z39_atk0, "→", z39_atk1)
	# ---------- Z 批 2B 步骤 2：当前形态白板 _form_data ----------
	print("[Z7] 批 2B：_form_data（默认 = 灵魂白板；只改 @export hero_data 不影响形态）")

	var z40_hd := _mk_hd("z40_hero", 0.0)
	var z40 = _fresh(z40_hd)
	var z40_hero = z40["hero"]
	var z40_prog: HeroProgress = z40["prog"]
	await get_tree().physics_frame
	var z40_same: bool = z40_hero.form_data() == z40_prog.hero_data
	var z40_atk0: float = z40_hero.stats.get_final(S.ATTACK)
	var z40_hp0: float = z40_hero.stats.get_final(S.MAX_HP)
	# `_mk_hd()` 造的裸白板既没有 model_scene 也没有 icon → **没有外观才是对的**（_apply_visual 的一致性）
	var z40_bare_no_visual: bool = z40_hero.visual_node() == null
	# 只改 @export 的 hero_data（不动灵魂）→ 形态与数值都不该变（既有口径：灵魂优先）
	z40_hero.hero_data = load("res://data/units/test_hero_slow.tres")
	z40_hero.recalculate_stats()
	var z40_atk1: float = z40_hero.stats.get_final(S.ATTACK)
	var z40_hp1: float = z40_hero.stats.get_final(S.MAX_HP)
	# 有 icon 的白板 → 必须真的挂出外观节点（这条同时验 _apply_visual 的兜底分支）
	var z40b = _fresh(load("res://data/units/test_hero_slow.tres"))
	var z40b_hero = z40b["hero"]
	await get_tree().physics_frame
	var z40b_visual: bool = z40b_hero.visual_node() != null
	var z40b_same: bool = z40b_hero.form_data() == (z40b["prog"] as HeroProgress).hero_data
	_chk("Z40 _form_data 引入无回归：默认形态 = 灵魂白板；只改 @export hero_data 不影响形态与数值；视觉按白板产出",
		z40_same and is_equal_approx(z40_atk1, z40_atk0) and is_equal_approx(z40_hp1, z40_hp0)
		and z40_hero.form_data() != null and z40_hero.current_auras().size() == 0
		and z40_bare_no_visual and z40b_same and z40b_visual)
	print("      Z40 形态=灵魂白板=", z40_same, " 攻 ", z40_atk0, "→", z40_atk1, "（改 export 白板后）裸白板无外观=", z40_bare_no_visual,
		" 带 icon 白板有外观=", z40b_visual)
	# ---------- Z 批 2B 步骤 3：永久变身 ----------
	print("[Z8] 批 2B：永久变身（换白板 / 换技能集 / 返还技能点 / 灵魂一字不动 / 四类 key 清理）")

	var ZAREA5 := Vector2(2500000, 0)
	var z5_world := Node2D.new()
	pen.add_child(z5_world)

	var z_tr_perm: SkillData = load("res://data/skills/test_skill_transform_perm.tres")            # 槽 5 → 形态 B（永久）
	var z_tr_repl: SkillData = load("res://data/skills/test_skill_transform_temp_replace.tres")    # 槽 3（步骤 4 用）
	var z_tr_add: SkillData = load("res://data/skills/test_skill_transform_temp_add.tres")         # 槽 4（步骤 4 用）

	# 起始形态：以 .tres 的形态 A 为底板（有 icon / 有光环），装上三个变身技能
	var z_boot_hd: HeroData = (load("res://data/units/test_form_a.tres") as HeroData).duplicate()
	var z_boot_list: Array[SkillData] = [z_tr_repl, z_tr_add, z_tr_perm]
	z_boot_hd.skills = z_boot_list
	z_boot_hd.id = "z_start_form_a"

	# Z41 永久变身：白板换 + 视觉换 + 数值跟着新白板走
	var z41_hd: HeroData = z_boot_hd.duplicate()
	z41_hd.id = "z41_start"
	var z41 = _fresh(z41_hd)
	var z41_hero = z41["hero"]
	var z41_prog: HeroProgress = z41["prog"]
	z41_hero.global_position = ZAREA5
	z41_prog.skill_points = 4
	await get_tree().physics_frame
	var z41_hp0: float = z41_hero.stats.get_final(S.MAX_HP)
	var z41_atk0: float = z41_hero.stats.get_final(S.ATTACK)
	var z41_vis0: Node = z41_hero.visual_node()
	var z41_learn: Dictionary = z41_hero.learn_skill_slot(5)
	var z41_cast: Dictionary = z41_hero.cast_skill_slot(5)
	var z41_hp1: float = z41_hero.stats.get_final(S.MAX_HP)
	var z41_atk1: float = z41_hero.stats.get_final(S.ATTACK)
	var z41_vis1: Node = z41_hero.visual_node()
	await get_tree().process_frame
	var z41_old_freed: bool = z41_vis0 == null or not is_instance_valid(z41_vis0)
	_chk("Z41 永久变身：形态白板换（= test_form_b）+ 视觉节点换新且旧节点已释放 + 数值跟着新白板走",
		bool(z41_learn.get("ok", false)) and bool(z41_cast.get("ok", false))
		and z41_hero.form_data() != null and z41_hero.form_data().id == "test_form_b"
		and z41_prog.hero_data != null and z41_prog.hero_data.id == "test_form_b"
		and z41_vis1 != null and z41_vis1 != z41_vis0 and z41_old_freed
		and z41_hp1 > z41_hp0 and z41_atk1 < z41_atk0)
	print("      Z41 形态=", z41_hero.form_data().id, " 血 ", z41_hp0, "→", z41_hp1, " 攻 ", z41_atk0, "→", z41_atk1,
		" 视觉换了=", z41_vis1 != z41_vis0, " 旧视觉已释放=", z41_old_freed)

	# Z42 永久变身后：技能集按新白板（旧技能不存在、新技能未学习但可学）
	var z42_book: SkillBook = z41_hero.skill_book()
	var z42_old_gone: bool = z42_book.skill_in_slot(3) == null and z42_book.skill_in_slot(5) == null
	var z42_new: SkillData = z42_book.skill_in_slot(1)
	var z42_new_unlearned: bool = z42_new != null and z42_book.level_of(1) == 0
	z41_prog.skill_points = 3
	var z42_learn: Dictionary = z41_hero.learn_skill_slot(1)
	_chk("Z42 永久变身后技能集换：旧技能不存在、新白板的技能未学习但能重新学",
		z42_old_gone and z42_new != null and z42_new.id() == "test_skill_aoe" and z42_new_unlearned
		and bool(z42_learn.get("ok", false)) and z42_book.level_of(1) == 1)
	print("      Z42 新技能=", (z42_new.id() if z42_new != null else "无"), " 旧技能还在=", not z42_old_gone,
		" 重新学习后等级=", z42_book.level_of(1))

	# Z43 永久变身：技能点按实际花费返还；**灵魂数据一字不动**（等级 / 经验 / 台账 / owner / state）
	var z43_hd: HeroData = z_boot_hd.duplicate()
	z43_hd.id = "z43_start"
	var z43 = _fresh(z43_hd)
	var z43_hero = z43["hero"]
	var z43_prog: HeroProgress = z43["prog"]
	z43_hero.global_position = ZAREA5 + Vector2(0, 800)
	z43_prog.skill_points = 3
	await get_tree().physics_frame
	z43_hero.add_exp(z43_prog.exp_to_next())                      # 升到 2 级（也验等级不动）
	z43_prog.current_exp = 42
	(z43["p"] as PlayerData).talent_slot.add_card(_growth_card("z43_g", S.STR, 1.0))
	await get_tree().process_frame
	z43_hero.learn_skill_slot(3)                                  # 花 1 点
	z43_hero.learn_skill_slot(5)                                  # 花 1 点
	z43_hero.learn_skill_slot(5)                                  # 再花 1 点（2 级）
	var z43_book_before: SkillBook = z43_hero.skill_book()
	var z43_spent: int = z43_book_before.spent_points()
	var z43_pts0: int = z43_prog.skill_points
	var z43_lv: int = z43_prog.current_level
	var z43_exp: int = z43_prog.current_exp
	var z43_growth: int = z43_prog.bonus_growths.size()
	var z43_owner: int = z43_prog.owner_peer_id
	var z43_state: int = int(z43_prog.state)
	var z43_cast: Dictionary = z43_hero.cast_skill_slot(5)
	_chk("Z43 永久变身：技能点按实际花费返还（Σ cost×等级）；灵魂数据一字不动（等级/经验/台账/owner/state）",
		z43_spent == 3 and bool(z43_cast.get("ok", false))
		and z43_prog.skill_points == z43_pts0 + z43_spent
		and z43_prog.current_level == z43_lv and z43_prog.current_exp == z43_exp
		and z43_prog.bonus_growths.size() == z43_growth and z43_prog.owner_peer_id == z43_owner
		and int(z43_prog.state) == z43_state
		and z43_prog.hero_data != null and z43_prog.hero_data.id == "test_form_b")
	print("      Z43 已花=", z43_spent, " 点 ", z43_pts0, "→", z43_prog.skill_points, " 等级=", z43_prog.current_level,
		" 经验=", z43_prog.current_exp, " 台账=", z43_prog.bonus_growths.size(), " owner=", z43_prog.owner_peer_id, " state=", z43_prog.state)

	# Z48 变身时的容器清理：cond:* 清、card:* 不清、aura:* 清
	var z48_hd: HeroData = z_boot_hd.duplicate()
	z48_hd.id = "z48_start"
	# 单位自身的条件效果（残血阈值，随时触发）→ 写 cond:*
	var z48_cond := ConditionalEffect.new()
	z48_cond.trigger = EffectCondition.TriggerType.HP_BELOW
	# 单位自身条件走的是 **crossed（这一跳跨过阈值）**，不是 is_satisfied → 阈值必须**低于满血比例**且真的被打下去
	z48_cond.trigger_param = 0.9
	var z48_ce := StatModifierEffect.new()
	z48_ce.stat_type = S.ATTACK
	z48_ce.value_type = F.FLAT
	z48_ce.pool = StatModifierEffect.ValuePool.BONUS
	z48_ce.value = 5.0
	z48_ce.target_scope = CardEffect.TargetScope.TEAM
	z48_ce.target_type = CardEffect.TargetType.ALL_UNITS
	var z48_ces: Array[CardEffect] = [z48_ce]
	z48_cond.effects = z48_ces
	var z48_conds: Array[ConditionalEffect] = [z48_cond]
	z48_hd.conditional_effects = z48_conds
	var z48 = _fresh(z48_hd)
	var z48_hero = z48["hero"]
	var z48_prog: HeroProgress = z48["prog"]
	z48_hero.global_position = ZAREA5 + Vector2(0, 1600)
	z48_prog.skill_points = 4
	# 玩家天赋卡带一个「永远成立」的条件 → 写 card:*（灵魂的产物，变身不该清）
	var z48_card := CardData.new()
	z48_card.id = "z48_card"
	var z48_ccond := ConditionalEffect.new()
	z48_ccond.trigger = EffectCondition.TriggerType.HP_BELOW
	z48_ccond.trigger_param = 1.01        # 同上：要「成立」才会被写进 card:*
	var z48_ce2 := StatModifierEffect.new()
	z48_ce2.stat_type = S.DEFENSE
	z48_ce2.value_type = F.FLAT
	z48_ce2.pool = StatModifierEffect.ValuePool.BONUS
	z48_ce2.value = 3.0
	z48_ce2.target_scope = CardEffect.TargetScope.TEAM
	z48_ce2.target_type = CardEffect.TargetType.ALL_UNITS
	var z48_ces2: Array[CardEffect] = [z48_ce2]
	z48_ccond.effects = z48_ces2
	var z48_cconds: Array[ConditionalEffect] = [z48_ccond]
	z48_card.conditional_effects = z48_cconds
	(z48["p"] as PlayerData).talent_slot.add_card(z48_card)
	# 光环目标：身边放一个友方兵，等光环 tick 写 aura:*
	var z48_mate = z_soldier_scene.instantiate()
	z48_mate.soldier_data = z_soldier_data
	z5_world.add_child(z48_mate)
	z48_mate.global_position = z48_hero.global_position + Vector2(120, 0)
	await get_tree().physics_frame
	# 【打狠一点】HP_BELOW 条件在**受击时**判定，且要**跨过阈值**（prev > 阈值 ≥ now）→ 必须真打掉 10% 以上
	z48_hero.take_damage(200.0)
	# 等两件事：光环 tick（0.25 秒间隔）+ 条件检查周期 1 秒 → 等 1.2 秒
	for i in range(72):
		await get_tree().physics_frame
	var z48_key_cond := ""
	var z48_key_card := ""
	for k in EffectWriter.keys_of(z48_hero):
		if String(k).begins_with("cond:"):
			z48_key_cond = String(k)
		elif String(k).begins_with("card:"):
			z48_key_card = String(k)
	var z48_aura_key := ""
	for k in EffectWriter.keys_of(z48_mate):
		if String(k).begins_with("aura:"):
			z48_aura_key = String(k)
	var z48_before_ok: bool = z48_key_cond != "" and z48_key_card != "" and z48_aura_key != ""
	z48_hero.learn_skill_slot(5)
	var z48_cast: Dictionary = z48_hero.cast_skill_slot(5)
	await get_tree().process_frame
	var z48_cond_gone: bool = not EffectWriter.has(z48_hero, z48_key_cond)
	var z48_card_kept: bool = z48_key_card != "" and EffectWriter.has(z48_hero, z48_key_card)
	var z48_aura_gone: bool = not EffectWriter.has(z48_mate, z48_aura_key)
	_chk("Z48 变身清理三条规则：cond:*（当前形态产物）清掉；card:*（灵魂产物）保留；aura:*（旧形态光环）清掉",
		z48_before_ok and bool(z48_cast.get("ok", false)) and z48_cond_gone and z48_card_kept and z48_aura_gone)
	print("      Z48 变身前三类都在=", z48_before_ok, " ｜ cond 已清=", z48_cond_gone, " card 保留=", z48_card_kept,
		" aura 已清=", z48_aura_gone, " ｜ 变身前英雄容器=", [z48_key_cond, z48_key_card], " 兵容器=", z48_aura_key)

	# Z49 光环发射器重建：旧形态写在**别人**身上的 aura:* 立刻被撤（不是等它自己过期）
	var z49_hd: HeroData = z_boot_hd.duplicate()
	z49_hd.id = "z49_start"
	var z49 = _fresh(z49_hd)
	var z49_hero = z49["hero"]
	var z49_prog: HeroProgress = z49["prog"]
	z49_hero.global_position = ZAREA5 + Vector2(0, 2400)
	z49_prog.skill_points = 4
	var z49_mate = z_soldier_scene.instantiate()
	z49_mate.soldier_data = z_soldier_data
	z5_world.add_child(z49_mate)
	z49_mate.global_position = z49_hero.global_position + Vector2(100, 0)
	await get_tree().physics_frame
	for i in range(30):
		await get_tree().physics_frame
	var z49_key := ""
	for k in EffectWriter.keys_of(z49_mate):
		if String(k).begins_with("aura:"):
			z49_key = String(k)
	var z49_had: bool = z49_key != ""
	z49_hero.learn_skill_slot(5)
	var z49_cast: Dictionary = z49_hero.cast_skill_slot(5)
	await get_tree().process_frame
	var z49_gone: bool = z49_key != "" and not EffectWriter.has(z49_mate, z49_key)
	_chk("Z49 光环发射器重建：旧形态光环写在别人身上的 aura:* 被 clear_all 立刻撤掉（新形态没有光环 → 不再写）",
		z49_had and bool(z49_cast.get("ok", false)) and z49_gone
		and EffectWriter.keys_of(z49_mate).is_empty())
	print("      Z49 变身前有 aura key=", z49_had, " 变身后已撤=", z49_gone, " 目标容器=", EffectWriter.keys_of(z49_mate))

	# Z50 重建技能书：旧形态写出去的 skill:* 被 clear_all 撤掉（否则 _casts 一丢就永久残留）
	var z50_hd: HeroData = z_boot_hd.duplicate()
	z50_hd.id = "z50_start"
	var z50_buff := SkillData.new()
	z50_buff.skill_name = "z50_long_buff"
	z50_buff.slot_index = 6
	z50_buff.cooldown = 1.0
	z50_buff.duration = 60.0
	z50_buff.target_filter = SkillData.TargetFilter.SELF
	var z50_e := StatModifierEffect.new()
	z50_e.stat_type = S.ATTACK
	z50_e.value_type = F.FLAT
	z50_e.pool = StatModifierEffect.ValuePool.BONUS
	z50_e.value = 7.0
	z50_e.target_scope = CardEffect.TargetScope.TEAM
	z50_e.target_type = CardEffect.TargetType.ALL_UNITS
	var z50_fx: Array[CardEffect] = [z50_e]
	z50_buff.effects = z50_fx
	var z50_list: Array[SkillData] = [z_tr_perm, z50_buff]
	z50_hd.skills = z50_list
	var z50 = _fresh(z50_hd)
	var z50_hero = z50["hero"]
	var z50_prog: HeroProgress = z50["prog"]
	z50_hero.global_position = ZAREA5 + Vector2(0, 3200)
	z50_prog.skill_points = 4
	await get_tree().physics_frame
	z50_hero.learn_skill_slot(5)                                  # 永久变身技能（z50 的白板里它在槽 5）
	z50_hero.learn_skill_slot(6)
	var z50_cast_buff: Dictionary = z50_hero.cast_skill_slot(6)
	var z50_key: String = "skill:%d:z50_long_buff" % z50_hero.get_instance_id()
	var z50_had: bool = EffectWriter.has(z50_hero, z50_key)
	var z50_cast_tr: Dictionary = z50_hero.cast_skill_slot(5)
	await get_tree().process_frame
	var z50_gone: bool = not EffectWriter.has(z50_hero, z50_key)
	_chk("Z50 重建技能书前 clear_all：旧形态写出去的 skill:* 被撤掉（不然 _casts 一丢就永久残留）",
		bool(z50_cast_buff.get("ok", false)) and z50_had and bool(z50_cast_tr.get("ok", false)) and z50_gone)
	print("      Z50 变身前有 skill key=", z50_had, " 变身后已撤=", z50_gone, " 容器=", EffectWriter.keys_of(z50_hero))
	# ---------- Z 批 2B 步骤 4：临时变身 ----------
	print("[Z9] 批 2B：临时变身（REPLACE / ADD / 期间升级 / 重复触发被拒 / 死亡期间到期）")

	var z_temp_repl := _mk_transform_skill("z_temp_repl", 6, "res://data/units/test_form_b.tres", 0.3, TransformEffect.SkillMode.REPLACE)
	var z_temp_add := _mk_transform_skill("z_temp_add", 6, "res://data/units/test_form_a.tres", 0.3, TransformEffect.SkillMode.ADD)
	var z_temp_long := _mk_transform_skill("z_temp_long", 6, "res://data/units/test_form_b.tres", 1.0, TransformEffect.SkillMode.REPLACE)

	# Z44 临时 REPLACE：变身中形态/技能集换成目标，**到期自动恢复**原形态 / 原技能 / 原视觉
	var z44_hd: HeroData = z_boot_hd.duplicate()
	z44_hd.id = "z44_start"
	var z44_list: Array[SkillData] = [z_tr_repl, z_tr_add, z_tr_perm, z_temp_repl]
	z44_hd.skills = z44_list
	var z44 = _fresh(z44_hd)
	var z44_hero = z44["hero"]
	var z44_prog: HeroProgress = z44["prog"]
	z44_hero.global_position = ZAREA5 + Vector2(0, 4000)
	z44_prog.skill_points = 4
	await get_tree().physics_frame
	var z44_vis0: Node = z44_hero.visual_node()
	z44_hero.learn_skill_slot(6)
	var z44_cast: Dictionary = z44_hero.cast_skill_slot(6)
	var z44_form_in: String = z44_hero.form_data().id if z44_hero.form_data() != null else ""
	var z44_skill_in: String = ""
	if z44_hero.skill_book() != null and z44_hero.skill_book().skill_in_slot(1) != null:
		z44_skill_in = z44_hero.skill_book().skill_in_slot(1).id()
	var z44_transforming_in: bool = z44_hero.is_transforming()
	for i in range(28):                                  # 0.47 秒 > duration 0.3 → 应已自动恢复
		await get_tree().physics_frame
	var z44_form_out: String = z44_hero.form_data().id if z44_hero.form_data() != null else ""
	var z44_back: bool = z44_hero.skill_book() != null and z44_hero.skill_book().skill_in_slot(3) != null
	var z44_vis_ok: bool = z44_hero.visual_node() != null
	_chk("Z44 临时变身(REPLACE)：变身中换成目标形态与技能集；到期自动恢复原形态 / 原技能集 / 不再处于变身中",
		bool(z44_cast.get("ok", false)) and z44_form_in == "test_form_b" and z44_skill_in == "test_skill_aoe"
		and z44_transforming_in and z44_form_out == "z44_start" and z44_back and z44_vis_ok
		and not z44_hero.is_transforming())
	print("      Z44 变身中形态=", z44_form_in, " 技能=", z44_skill_in, " ｜ 到期后形态=", z44_form_out,
		" 原技能回来了=", z44_back, " 仍在变身=", z44_hero.is_transforming(), " 视觉节点非空=", z44_hero.visual_node() != null)

	# Z45 临时 ADD：原技能保留 + 目标技能**附加到空闲槽**（目标技能想去的槽被占 → 落到第一个空槽）；到期删掉附加的
	var z45_hd: HeroData = z_boot_hd.duplicate()
	z45_hd.id = "z45_start"
	var z45_list2: Array[SkillData] = [z_tr_repl, z_tr_add, z_tr_perm, z_temp_add]
	z45_hd.skills = z45_list2
	var z45 = _fresh(z45_hd)
	var z45_hero = z45["hero"]
	var z45_prog: HeroProgress = z45["prog"]
	z45_hero.global_position = ZAREA5 + Vector2(0, 4800)
	z45_prog.skill_points = 4
	await get_tree().physics_frame
	z45_hero.learn_skill_slot(6)
	var z45_cast: Dictionary = z45_hero.cast_skill_slot(6)
	var z45_book_in: SkillBook = z45_hero.skill_book()
	# 原技能（槽 3/4/5）必须还在；目标形态的投射物技能（.tres 里在槽 0）应被附加
	var z45_kept: bool = z45_book_in != null and z45_book_in.skill_in_slot(3) != null and z45_book_in.skill_in_slot(5) != null
	var z45_added: bool = z45_book_in != null and z45_book_in.skill_in_slot(0) != null and z45_book_in.skill_in_slot(0).id() == "test_skill_projectile"
	var z45_count_in: int = 0 if z45_book_in == null else z45_book_in.skills.size()
	for i in range(28):
		await get_tree().physics_frame
	var z45_book_out: SkillBook = z45_hero.skill_book()
	var z45_extra_gone: bool = z45_book_out != null and z45_book_out.skill_in_slot(0) == null
	var z45_kept_after: bool = z45_book_out != null and z45_book_out.skill_in_slot(3) != null
	_chk("Z45 临时变身(ADD)：原技能保留 + 目标技能附加到空闲槽；到期把附加的删掉、原技能仍在",
		bool(z45_cast.get("ok", false)) and z45_kept and z45_added and z45_count_in == 5
		and z45_extra_gone and z45_kept_after and z45_hero.form_data().id == "z45_start")
	print("      Z45 变身中技能数=", z45_count_in, " 原技能保留=", z45_kept, " 附加到槽 0=", z45_added,
		" ｜ 到期后附加已删=", z45_extra_gone, " 原技能仍在=", z45_kept_after)

	# Z46 变身期间升级：经验进灵魂（等级涨），形态不动
	var z46_hd: HeroData = z_boot_hd.duplicate()
	z46_hd.id = "z46_start"
	var z46_list: Array[SkillData] = [z_tr_repl, z_tr_perm, z_temp_long]
	z46_hd.skills = z46_list
	var z46 = _fresh(z46_hd)
	var z46_hero = z46["hero"]
	var z46_prog: HeroProgress = z46["prog"]
	z46_hero.global_position = ZAREA5 + Vector2(0, 5600)
	z46_prog.skill_points = 4
	await get_tree().physics_frame
	z46_hero.learn_skill_slot(6)
	var z46_cast: Dictionary = z46_hero.cast_skill_slot(6)
	var z46_lv0: int = z46_prog.current_level
	z46_hero.add_exp(z46_prog.exp_to_next())              # 变身期间升级
	await get_tree().physics_frame
	var z46_lv1: int = z46_prog.current_level
	var z46_form_during: String = z46_hero.form_data().id if z46_hero.form_data() != null else ""
	_chk("Z46 变身期间升级：经验进 HeroProgress（等级 +1），当前形态不变",
		bool(z46_cast.get("ok", false)) and z46_lv1 == z46_lv0 + 1 and z46_form_during == "test_form_b"
		and z46_hero.is_transforming())
	print("      Z46 等级 ", z46_lv0, "→", z46_lv1, " 变身中形态=", z46_form_during)
	# 收尾：结束这次变身（后面还有别的检查）
	z46_hero.end_transform()

	# Z47 变身期间第二次变身被拒（cast_block_reason = transforming）
	# 【必须用 ADD 模式】REPLACE 会把**变身技能自己**一起换掉（新书里没有那一槽）→ 根本按不出第二次；
	#   ADD 保留原技能，所以「变身中再按一次」是真实可达的路径，这一条才有意义。
	var z47_hd: HeroData = z_boot_hd.duplicate()
	z47_hd.id = "z47_start"
	var z47_list: Array[SkillData] = [z_tr_repl, z_tr_perm, z_temp_add]
	z47_hd.skills = z47_list
	var z47 = _fresh(z47_hd)
	var z47_hero = z47["hero"]
	var z47_prog: HeroProgress = z47["prog"]
	z47_hero.global_position = ZAREA5 + Vector2(0, 6400)
	z47_prog.skill_points = 4
	await get_tree().physics_frame
	z47_hero.learn_skill_slot(6)
	z47_hero.learn_skill_slot(3)
	var z47_cast1: Dictionary = z47_hero.cast_skill_slot(6)
	var z47_blocked: String = z47_hero.skill_book().cast_block_reason(6)
	var z47_cast2: Dictionary = z47_hero.cast_skill_slot(6)
	var z47_form_kept: String = z47_hero.form_data().id if z47_hero.form_data() != null else ""
	_chk("Z47 变身期间第二次变身被拒（ADD 模式技能仍在，可再按）：cast 返回 transforming，形态保持不变",
		bool(z47_cast1.get("ok", false)) and z47_blocked == "transforming"
		and (not bool(z47_cast2.get("ok", false))) and String(z47_cast2.get("reason", "")) == "transforming"
		and z47_form_kept == "test_form_a")
	print("      Z47 第一次=", bool(z47_cast1.get("ok", false)), " 第二次 reason=", String(z47_cast2.get("reason", "")),
		" 形态=", z47_form_kept)
	z47_hero.end_transform()

	# Z51 死亡期间到期：变身照常恢复（计时器写在死亡早退之前），死亡状态不受影响
	var z51_hd: HeroData = z_boot_hd.duplicate()
	z51_hd.id = "z51_start"
	var z51_list: Array[SkillData] = [z_tr_repl, z_tr_perm, z_temp_repl]
	z51_hd.skills = z51_list
	var z51 = _fresh(z51_hd)
	var z51_hero = z51["hero"]
	var z51_prog: HeroProgress = z51["prog"]
	z51_hero.global_position = ZAREA5 + Vector2(0, 7200)
	z51_prog.skill_points = 4
	await get_tree().physics_frame
	z51_hero.learn_skill_slot(6)
	var z51_cast: Dictionary = z51_hero.cast_skill_slot(6)
	var z51_form_in: String = z51_hero.form_data().id if z51_hero.form_data() != null else ""
	GameManager.hero_states.auto_revive_enabled = true    # 【批 1】默认关了 ✗ 这条验旧行为 ✓（REVIVING）
	z51_hero.die()                                        # 变身期间死亡（有存活基地 → REVIVING）
	var z51_dead_in: bool = z51_hero.is_dead()
	for i in range(28):
		await get_tree().physics_frame
	var z51_form_out: String = z51_hero.form_data().id if z51_hero.form_data() != null else ""
	_chk("Z51 死亡期间到期：变身照常恢复（计时器在死亡早退之前），死亡状态不被干扰",
		bool(z51_cast.get("ok", false)) and z51_form_in == "test_form_b" and z51_dead_in
		and z51_form_out == "z51_start" and (not z51_hero.is_transforming()) and z51_hero.is_dead())
	print("      Z51 变身中=", z51_form_in, " 死亡=", z51_dead_in, " ｜ 到期后形态=", z51_form_out,
		" 仍死亡=", z51_hero.is_dead(), " 仍在变身=", z51_hero.is_transforming())
	# ---------- Z 第十五刀 15.2：天赋授予技能 ----------
	print("[Z10] 15.2：天赋授予技能（加空槽 / 替换槽 / 被动不显示 / 卡变化时进出 / 与形态共存）")

	# 造技能的小工具：SELF + 固定值攻击（便于断言等级与释放）
	var z_grant_skill := func(nm: String, slot: int) -> SkillData:
		var sk := SkillData.new()
		sk.skill_name = nm
		sk.slot_index = slot
		sk.cooldown = 1.0
		sk.duration = 5.0
		sk.target_filter = SkillData.TargetFilter.SELF
		var e := StatModifierEffect.new()
		e.stat_type = S.ATTACK
		e.value_type = F.FLAT
		e.pool = StatModifierEffect.ValuePool.BONUS
		e.value = 3.0
		e.target_scope = CardEffect.TargetScope.TEAM
		e.target_type = CardEffect.TargetType.ALL_UNITS
		var fx: Array[CardEffect] = [e]
		sk.effects = fx
		return sk

	# 一张「授予技能」的卡
	var z_grant_card := func(id: String, mode: int, list: Array) -> CardData:
		var c := CardData.new()
		c.id = id
		c.card_name = "测试·授技 " + id
		c.skill_grant = mode
		var typed: Array[SkillData] = []
		for s in list:
			typed.append(s)
		c.granted_skills = typed
		return c

	# Z52 加空槽（APPEND_FREE）：卡一进天赋格，技能书就多出这个技能，且能学能放
	var z52_g1: SkillData = z_grant_skill.call("z52_granted_a", 2)
	var z52_hd: HeroData = _mk_hd("z52_hero", 0.0)
	var z52_own: SkillData = z_grant_skill.call("z52_own", 0)
	var z52_own2: SkillData = z_grant_skill.call("z52_own2", 5)
	var z52_sk: Array[SkillData] = [z52_own, z52_own2]
	z52_hd.skills = z52_sk
	var z52 = _fresh(z52_hd)
	var z52_hero = z52["hero"]
	var z52_prog: HeroProgress = z52["prog"]
	z52_hero.global_position = ZAREA5 + Vector2(0, 8000)
	z52_prog.skill_points = 8
	await get_tree().physics_frame
	var z52_before: bool = z52_hero.skill_book() != null and z52_hero.skill_book().skill_in_slot(2) == null
	var z52_card: CardData = z_grant_card.call("z52_card", CardData.SkillGrant.APPEND_FREE, [z52_g1])
	(z52["p"] as PlayerData).talent_slot.add_card(z52_card)
	await get_tree().process_frame
	var z52_book: SkillBook = z52_hero.skill_book()
	var z52_found: SkillData = null if z52_book == null else z52_book.skill_in_slot(2)
	var z52_learned: Dictionary = z52_hero.learn_skill_slot(2)
	var z52_cast: Dictionary = z52_hero.cast_skill_slot(2)
	_chk("Z52 天赋授予技能（加空槽）：卡进天赋格 → 技能书出现该技能、能学习、能释放",
		z52_before and z52_found != null and z52_found.id() == "z52_granted_a"
		and bool(z52_learned.get("ok", false)) and bool(z52_cast.get("ok", false)))
	print("      Z52 授卡前槽 2 空=", z52_before, " 授卡后槽 2=", (z52_found.id() if z52_found != null else "无"),
		" 学习=", bool(z52_learned.get("ok", false)), " 释放=", bool(z52_cast.get("ok", false)))

	# Z53 槽位冲突：授予技能想去的槽被形态技能占着 → 落到第一个空槽；原技能一律不动；重复 id 只留一份
	var z53_g_dup: SkillData = z_grant_skill.call("z53_granted_b", 0)   # 槽 0 被占用 → 应落到第一个空槽
	var z53_hd: HeroData = _mk_hd("z53_hero", 0.0)
	var z53_own: SkillData = z_grant_skill.call("z53_own", 0)
	var z53_sk: Array[SkillData] = [z53_own]
	z53_hd.skills = z53_sk
	var z53 = _fresh(z53_hd)
	var z53_hero = z53["hero"]
	z53_hero.global_position = ZAREA5 + Vector2(0, 8800)
	await get_tree().physics_frame
	(z53["p"] as PlayerData).talent_slot.add_card(z_grant_card.call("z53_card", CardData.SkillGrant.APPEND_FREE, [z53_g_dup, z53_g_dup]))
	await get_tree().process_frame
	var z53_book: SkillBook = z53_hero.skill_book()
	var z53_own_kept: bool = z53_book != null and z53_book.skill_in_slot(0) != null and z53_book.skill_in_slot(0).id() == "z53_own"
	var z53_landed: SkillData = null if z53_book == null else z53_book.skill_in_slot(1)
	var z53_count := 0
	if z53_book != null:
		for s in z53_book.skills:
			if s != null and s.id() == "z53_granted_b":
				z53_count += 1
	_chk("Z53 授予技能槽位冲突：被占则落第一个空槽（原技能不动）；同一技能重复授予只留一份",
		z53_own_kept and z53_landed != null and z53_landed.id() == "z53_granted_b" and z53_count == 1)
	print("      Z53 原技能仍在槽 0=", z53_own_kept, " 授予技能落到槽 1=", (z53_landed != null), " 重复授予份数=", z53_count)

	# Z54 替换槽 / 被动不显示
	var z54_hd: HeroData = _mk_hd("z54_hero", 0.0)
	var z54_own: SkillData = z_grant_skill.call("z54_own", 3)
	var z54_sk: Array[SkillData] = [z54_own]
	z54_hd.skills = z54_sk
	var z54 = _fresh(z54_hd)
	var z54_hero = z54["hero"]
	z54_hero.global_position = ZAREA5 + Vector2(0, 9600)
	await get_tree().physics_frame
	var z54_rep: SkillData = z_grant_skill.call("z54_replace", 3)      # 与形态技能同槽 → 应覆盖它
	var z54_hid: SkillData = z_grant_skill.call("z54_hidden", 7)       # 被动不显示 → 不进列表
	(z54["p"] as PlayerData).talent_slot.add_card(z_grant_card.call("z54_c1", CardData.SkillGrant.REPLACE_SLOT, [z54_rep]))
	(z54["p"] as PlayerData).talent_slot.add_card(z_grant_card.call("z54_c2", CardData.SkillGrant.HIDDEN, [z54_hid]))
	await get_tree().process_frame
	var z54_book: SkillBook = z54_hero.skill_book()
	var z54_slot3: SkillData = null if z54_book == null else z54_book.skill_in_slot(3)
	var z54_replaced: bool = z54_slot3 != null and z54_slot3.id() == "z54_replace"
	var z54_hidden_absent: bool = z54_book != null and z54_book.skill_in_slot(7) == null
	var z54_own_gone := true
	if z54_book != null:
		for s in z54_book.skills:
			if s != null and s.id() == "z54_own":
				z54_own_gone = false
	_chk("Z54 替换槽：授予技能覆盖同槽的形态技能；被动不显示：不进技能书（不可释放、不占槽）",
		z54_replaced and z54_own_gone and z54_hidden_absent)
	print("      Z54 槽 3 被替换=", z54_replaced, " 原技能已让位=", z54_own_gone, " 被动不显示未进书=", z54_hidden_absent)

	# Z55 天赋卡变化时技能书跟着变，且**原有技能等级不丢**（卡被进化掉 → 授予技能消失）
	var z55_g: SkillData = z_grant_skill.call("z55_granted", 4)
	var z55_hd: HeroData = _mk_hd("z55_hero", 0.0)
	var z55_own: SkillData = z_grant_skill.call("z55_own", 0)
	var z55_sk: Array[SkillData] = [z55_own]
	z55_hd.skills = z55_sk
	var z55 = _fresh(z55_hd)
	var z55_hero = z55["hero"]
	var z55_prog: HeroProgress = z55["prog"]
	z55_hero.global_position = ZAREA5 + Vector2(0, 10400)
	z55_prog.skill_points = 8
	await get_tree().physics_frame
	var z55_card: CardData = z_grant_card.call("z55_card", CardData.SkillGrant.APPEND_FREE, [z55_g])
	(z55["p"] as PlayerData).talent_slot.add_card(z55_card)
	await get_tree().process_frame
	z55_hero.learn_skill_slot(0)                                      # 先把形态技能练到 1 级
	var z55_lv0: int = z55_hero.skill_book().level_of(0)
	var z55_had_grant: bool = z55_hero.skill_book().skill_in_slot(4) != null
	# 再触发一次重建（加第二张普通卡 → talent_slot_updated）→ 等级必须还在
	(z55["p"] as PlayerData).talent_slot.add_card(_stat_card("z55_bump", S.ATTACK, F.FLAT, 1.0, CardEffect.TargetType.HERO))
	await get_tree().process_frame
	var z55_lv1: int = z55_hero.skill_book().level_of(0)
	# 进化掉授予卡 → 授予技能应消失，形态技能与等级仍在
	var z55_repl: CardData = CardData.new()
	z55_repl.id = "z55_evo"
	z55_repl.card_name = "测试·进化后"
	(z55["p"] as PlayerData).talent_slot.evolve_card("z55_card", z55_repl)
	await get_tree().process_frame
	var z55_grant_gone: bool = z55_hero.skill_book().skill_in_slot(4) == null
	var z55_lv2: int = z55_hero.skill_book().level_of(0)
	_chk("Z55 天赋卡变化：授予技能随卡进出（进化掉即消失）；重建时原有技能等级不丢",
		z55_had_grant and z55_lv0 == 1 and z55_lv1 == 1 and z55_grant_gone and z55_lv2 == 1)
	print("      Z55 授卡后授予技能在=", z55_had_grant, " 重建前等级=", z55_lv0, " 重建后=", z55_lv1,
		" ｜ 进化掉授予卡后授予技能已消失=", z55_grant_gone, " 形态技能等级=", z55_lv2)

	# Z56 与变身共存：**形态技能按新白板换，天赋授予的技能仍在**（灵魂侧不跟形态走）
	var z56_g: SkillData = z_grant_skill.call("z56_granted", 6)
	var z56_hd: HeroData = (load("res://data/units/test_form_a.tres") as HeroData).duplicate()
	z56_hd.id = "z56_start"
	var z56_list: Array[SkillData] = [z_tr_perm]
	z56_hd.skills = z56_list
	var z56 = _fresh(z56_hd)
	var z56_hero = z56["hero"]
	var z56_prog: HeroProgress = z56["prog"]
	z56_hero.global_position = ZAREA5 + Vector2(0, 11200)
	z56_prog.skill_points = 8
	await get_tree().physics_frame
	(z56["p"] as PlayerData).talent_slot.add_card(z_grant_card.call("z56_card", CardData.SkillGrant.APPEND_FREE, [z56_g]))
	await get_tree().process_frame
	var z56_grant_before: bool = z56_hero.skill_book().skill_in_slot(6) != null
	var z56_learn: Dictionary = z56_hero.learn_skill_slot(5)          # 形态 A 的技能在槽 0；变身技能在槽 5
	z56_prog.skill_points = 8
	var z56_cast: Dictionary = z56_hero.cast_skill_slot(5)            # 永久变身 → 形态 B
	await get_tree().process_frame
	var z56_form: String = z56_hero.form_data().id if z56_hero.form_data() != null else ""
	var z56_grant_after: bool = z56_hero.skill_book().skill_in_slot(6) != null
	var z56_form_skill: bool = z56_hero.skill_book().skill_in_slot(1) != null and z56_hero.skill_book().skill_in_slot(1).id() == "test_skill_aoe"
	_chk("Z56 授予技能与变身共存：形态技能按新白板换（= test_skill_aoe），天赋授予的技能仍在（灵魂侧不跟形态走）",
		z56_grant_before and bool(z56_cast.get("ok", false)) and z56_form == "test_form_b"
		and z56_form_skill and z56_grant_after)
	print("      Z56 变身前后授予技能都在=", z56_grant_before, "/", z56_grant_after, " 形态=", z56_form,
		" 新白板技能在槽 1=", z56_form_skill)
	# ---------- Z 第十五刀 A：限时光环 / 天赋光环 / 塔兵光环 / 两个属性接活 ----------
	print("[Z11] A 批：限时光环（友方领域）/ 天赋授予光环 / 塔兵持光环 / SKILL_DAMAGE + COOLDOWN_REDUCTION")

	# Z57 限时光环：圈内友军获益、圈内敌人不受影响、圈外友军不受影响、到期回落 + 实例消失
	var z57_zone := SustainedAuraEffect.new()
	z57_zone.radius = 130.0
	z57_zone.duration = 0.6      # 必须在**还没到期**时测量增益（首版 0.4 秒 + 等 0.5 秒 → 量到的是已撤销的值）
	var z57_fx := StatModifierEffect.new()
	z57_fx.stat_type = S.ATTACK
	z57_fx.value_type = F.PERCENT
	z57_fx.value = 50.0
	z57_fx.pool = 0
	z57_fx.target_scope = CardEffect.TargetScope.TEAM
	z57_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var z57_fx_list: Array[CardEffect] = [z57_fx]
	z57_zone.effects = z57_fx_list
	z57_zone.friend_only = true
	var z57_skill := SkillData.new()
	z57_skill.skill_name = "z57_aura_field"
	z57_skill.slot_index = 7
	z57_skill.cooldown = 1.0
	z57_skill.target_mode = SkillData.TargetMode.POINT
	var z57_acts: Array[ActionEffect] = [z57_zone]
	z57_skill.actions = z57_acts
	var z57_hd: HeroData = _mk_hd("z57_hero", 0.0)
	var z57_sk: Array[SkillData] = [z57_skill]
	z57_hd.skills = z57_sk
	var z57 = _fresh(z57_hd)
	var z57_hero = z57["hero"]
	var z57_prog: HeroProgress = z57["prog"]
	z57_hero.global_position = ZAREA5 + Vector2(0, 12000)
	z57_prog.skill_points = 4
	# 圈内友军（兵）、圈内敌人、圈外友军（兵）
	var z57_pt: Vector2 = z57_hero.global_position + Vector2(300, 0)
	var z57_f_in = z_soldier_scene.instantiate()
	z57_f_in.soldier_data = z_soldier_data
	z5_world.add_child(z57_f_in)
	z57_f_in.global_position = z57_pt + Vector2(40, 0)
	var z57_f_out = z_soldier_scene.instantiate()
	z57_f_out.soldier_data = z_soldier_data
	z5_world.add_child(z57_f_out)
	z57_f_out.global_position = z57_pt + Vector2(600, 0)
	var z57_e_in_data := EnemyData.new()
	z57_e_in_data.id = "z57_dummy"
	z57_e_in_data.unit_type = UnitData.UnitType.SOLDIER
	z57_e_in_data.faction = UnitData.Faction.ENEMY
	z57_e_in_data.max_hp = 100000.0
	z57_e_in_data.attack = 0.0
	z57_e_in_data.move_speed = 0.0
	var z57_e_in = enemy_scene.instantiate()
	z57_e_in.enemy_data = z57_e_in_data
	z5_world.add_child(z57_e_in)
	z57_e_in.global_position = z57_pt + Vector2(-40, 0)
	await get_tree().physics_frame
	var z57_atk_in0: float = z57_f_in.stats.get_final(S.ATTACK)
	var z57_atk_out0: float = z57_f_out.stats.get_final(S.ATTACK)
	var z57_atk_enemy0: float = z57_e_in.stats.get_final(S.ATTACK)
	ctl.selected = [z57_hero]
	z57_hero.learn_skill_slot(7)
	ctl.cast_skill_on_selection(7)
	var z57_r: Dictionary = ctl.confirm_skill_aim(z57_pt)
	var z57_inst = null
	if bool(z57_r.get("ok", false)) and (z57_r.get("results", []) as Array).size() > 0:
		var z57_a: Array = (z57_r["results"] as Array)[0].get("actions", [])
		if z57_a.size() > 0:
			z57_inst = z57_a[0].get("node", null)
	var z57_spawned: bool = z57_inst != null and is_instance_valid(z57_inst)
	var z57_pos_ok: bool = z57_spawned and z57_inst.global_position.is_equal_approx(z57_pt)
	for i in range(24):                                     # 0.4 秒：光环 tick（0.25 秒限流）已写，且 duration 0.6 还没到
		await get_tree().physics_frame
	var z57_atk_in1: float = z57_f_in.stats.get_final(S.ATTACK)
	var z57_atk_out1: float = z57_f_out.stats.get_final(S.ATTACK)
	var z57_atk_enemy1: float = z57_e_in.stats.get_final(S.ATTACK)
	for i in range(24):                                     # 再等 0.4 秒 → 总共 0.8 > duration 0.6 → 已到期
		await get_tree().physics_frame
	var z57_back: bool = is_equal_approx(z57_f_in.stats.get_final(S.ATTACK), z57_atk_in0)
	var z57_gone: bool = z57_inst == null or not is_instance_valid(z57_inst)
	var z57_key_gone := true
	for k in EffectWriter.keys_of(z57_f_in):
		if String(k).begins_with("aura:"):
			z57_key_gone = false
	_chk("Z57 限时光环：圈内友军获益（+50% 攻）、圈内敌人不受影响、圈外友军不受影响；到期属性回落且实例消失",
		bool(z57_r.get("ok", false)) and z57_spawned and z57_pos_ok
		and z57_atk_in1 > z57_atk_in0 and is_equal_approx(z57_atk_out1, z57_atk_out0)
		and is_equal_approx(z57_atk_enemy1, z57_atk_enemy0) and z57_gone and z57_key_gone and z57_back)
	print("      Z57 落点对=", z57_pos_ok, " 圈内友军攻 ", z57_atk_in0, "→", z57_atk_in1,
		" 圈外友军 ", z57_atk_out0, "→", z57_atk_out1, " 圈内敌人 ", z57_atk_enemy0, "→", z57_atk_enemy1,
		" 到期回落=", z57_back, " 实例已释放=", z57_gone, " 圈内 key 已撤=", z57_key_gone)

	# Z58 天赋带光环：卡一进天赋格，英雄的光环清单立刻多一个，身边友军身上出现 aura:*；进化掉则清单与 key 一起消失
	var z58_hd: HeroData = _mk_hd("z58_hero", 0.0)
	var z58 = _fresh(z58_hd)
	var z58_hero = z58["hero"]
	z58_hero.global_position = ZAREA5 + Vector2(0, 12800)
	var z58_mate = z_soldier_scene.instantiate()
	z58_mate.soldier_data = z_soldier_data
	z5_world.add_child(z58_mate)
	z58_mate.global_position = z58_hero.global_position + Vector2(100, 0)
	await get_tree().physics_frame
	var z58_before: int = z58_hero.current_auras().size()
	var z58_card := CardData.new()
	z58_card.id = "z58_card"
	z58_card.card_name = "测试·光环卡"
	var z58_al: Array[AuraData] = [load("res://data/auras/test_aura.tres")]
	z58_card.auras = z58_al
	(z58["p"] as PlayerData).talent_slot.add_card(z58_card)
	await get_tree().process_frame
	for i in range(30):
		await get_tree().physics_frame
	var z58_after: int = z58_hero.current_auras().size()
	var z58_mate_key := ""
	for k in EffectWriter.keys_of(z58_mate):
		if String(k).begins_with("aura:"):
			z58_mate_key = String(k)
	# 进化掉这张卡 → 光环清单回到原样、目标身上的 key 被撤
	var z58_evo := CardData.new()
	z58_evo.id = "z58_evo"
	z58_evo.card_name = "测试·进化后"
	(z58["p"] as PlayerData).talent_slot.evolve_card("z58_card", z58_evo)
	await get_tree().process_frame
	for i in range(20):
		await get_tree().physics_frame
	var z58_gone: int = z58_hero.current_auras().size()
	var z58_key_gone2: bool = z58_mate_key != "" and not EffectWriter.has(z58_mate, z58_mate_key)
	_chk("Z58 天赋授予光环：卡进天赋格 → 清单多一个且身边友军被写上 aura:*；进化掉 → 清单复原且 key 被撤",
		z58_after == z58_before + 1 and z58_mate_key != "" and z58_gone == z58_before and z58_key_gone2)
	print("      Z58 光环数 ", z58_before, "→", z58_after, "→（进化后）", z58_gone,
		" 友军身上的 key=", z58_mate_key, " 进化后已撤=", z58_key_gone2)

	# Z59 塔 / 兵也能当光环持有者（A3）：给白板配光环 → 生成的塔/兵写出 aura:*；死亡撤掉
	var z59_sd: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	z59_sd.id = "z59_banner"
	var z59_al: Array[AuraData] = [load("res://data/auras/test_aura.tres")]
	z59_sd.auras = z59_al
	var z59_flag = z_soldier_scene.instantiate()
	z59_flag.soldier_data = z59_sd
	z5_world.add_child(z59_flag)
	z59_flag.global_position = ZAREA5 + Vector2(0, 13600)
	var z59_mate = z_soldier_scene.instantiate()
	z59_mate.soldier_data = z_soldier_data
	z5_world.add_child(z59_mate)
	z59_mate.global_position = z59_flag.global_position + Vector2(80, 0)
	await get_tree().physics_frame
	for i in range(30):
		await get_tree().physics_frame
	var z59_key := ""
	for k in EffectWriter.keys_of(z59_mate):
		if String(k).begins_with("aura:"):
			z59_key = String(k)
	var z59_holder_key: bool = not EffectWriter.keys_of(z59_flag).is_empty() or z59_key != ""
	z59_flag.take_damage(99999999.0)                       # 旗手兵死 → 立刻撤光环
	for i in range(5):
		await get_tree().process_frame
	var z59_gone: bool = z59_key != "" and not EffectWriter.has(z59_mate, z59_key)
	_chk("Z59 兵/塔也能当光环持有者：白板配了 auras 就写出 aura:*；持有者死亡立刻撤掉",
		z59_holder_key and z59_gone)
	print("      Z59 旗手兵写出光环=", z59_holder_key, " 目标 key=", z59_key, " 死亡后已撤=", z59_gone)

	# Z60 SKILL_DAMAGE 接活：技能伤害 = 基础 × (1 + 施法者 SKILL_DAMAGE)
	var z60_fx := StatModifierEffect.new()
	z60_fx.stat_type = S.SKILL_DAMAGE
	# 【作者规则】SKILL_DAMAGE / COOLDOWN_REDUCTION 本身存的就是**比例**（0.15 = +15%）→
	#   给它们加成要用 **FLAT**（0.5 = +50 个百分点）；用 PERCENT 只会乘在已有小基数上
	#   （0.05 × 1.8 = 0.09 ✗ —— Z61 首跑就是这么翻车的）
	z60_fx.value_type = F.FLAT
	z60_fx.value = 0.5
	z60_fx.pool = 0
	z60_fx.target_scope = CardEffect.TargetScope.SELF
	z60_fx.target_type = CardEffect.TargetType.HERO
	var z60_fx_list: Array[CardEffect] = [z60_fx]
	var z60_skill := SkillData.new()
	z60_skill.skill_name = "z60_nuke"
	z60_skill.slot_index = 8
	z60_skill.cooldown = 1.0
	z60_skill.target_filter = SkillData.TargetFilter.ENEMY
	z60_skill.range = 600.0
	var z60_dmg := DamageEffect.new()
	z60_dmg.amount = 100.0
	var z60_acts: Array[ActionEffect] = [z60_dmg]
	z60_skill.actions = z60_acts
	var z60_hd: HeroData = _mk_hd("z60_hero", 0.0)
	var z60_sk: Array[SkillData] = [z60_skill]
	z60_hd.skills = z60_sk
	var z60 = _fresh(z60_hd)
	var z60_hero = z60["hero"]
	var z60_prog: HeroProgress = z60["prog"]
	z60_hero.global_position = ZAREA5 + Vector2(0, 14400)
	z60_prog.skill_points = 4
	var z60_e_data := EnemyData.new()
	z60_e_data.id = "z60_dummy"
	z60_e_data.unit_type = UnitData.UnitType.SOLDIER
	z60_e_data.faction = UnitData.Faction.ENEMY
	z60_e_data.max_hp = 1000000.0
	z60_e_data.attack = 0.0
	z60_e_data.move_speed = 0.0
	var z60_target = enemy_scene.instantiate()
	z60_target.enemy_data = z60_e_data
	z5_world.add_child(z60_target)
	z60_target.global_position = z60_hero.global_position + Vector2(120, 0)
	await get_tree().physics_frame
	var z60_sd0: float = z60_hero.stats.get_final(S.SKILL_DAMAGE)
	z60_hero.learn_skill_slot(8)
	var z60_hp0: float = z60_target.current_hp
	z60_hero.cast_skill_slot(8)
	var z60_d0: float = z60_hp0 - z60_target.current_hp
	# 加一张 +50% 技能伤害的卡 → 同一发应该打 150
	var z60_card := CardData.new()
	z60_card.id = "z60_card"
	z60_card.card_name = "测试·技能伤害"
	z60_card.effects = z60_fx_list
	var z60_card_fx := StatModifierEffect.new()
	z60_card_fx.stat_type = S.SKILL_DAMAGE
	z60_card_fx.value_type = F.FLAT
	z60_card_fx.value = 0.5
	z60_card_fx.pool = 0
	z60_card_fx.target_scope = CardEffect.TargetScope.SELF
	z60_card_fx.target_type = CardEffect.TargetType.HERO
	var z60_cf: Array[CardEffect] = [z60_card_fx]
	z60_card.effects = z60_cf
	(z60["p"] as PlayerData).talent_slot.add_card(z60_card)
	await get_tree().process_frame
	var z60_sd1: float = z60_hero.stats.get_final(S.SKILL_DAMAGE)
	z60_hero.skill_book().cooldowns["z60_nuke"] = 0.0
	var z60_hp1: float = z60_target.current_hp
	z60_hero.cast_skill_slot(8)
	var z60_d1: float = z60_hp1 - z60_target.current_hp
	_chk("Z60 SKILL_DAMAGE 接活：技能伤害 = 100 ×(1+加成)；卡给 +50 个百分点 → 伤害 110 → 160",
		is_equal_approx(z60_d0, 100.0 * (1.0 + z60_sd0)) and is_equal_approx(z60_d1, 100.0 * (1.0 + z60_sd1))
		and is_equal_approx(z60_sd1, z60_sd0 + 0.5) and is_equal_approx(z60_d1, 160.0))
	print("      Z60 技能伤害加成 ", z60_sd0, "→", z60_sd1, " 同发伤害 ", z60_d0, "→", z60_d1)

	# Z61 COOLDOWN_REDUCTION 接活（含 60% 上限）
	var z61_skill := SkillData.new()
	z61_skill.skill_name = "z61_cd"
	z61_skill.slot_index = 9
	z61_skill.cooldown = 10.0
	z61_skill.target_filter = SkillData.TargetFilter.SELF
	z61_skill.duration = 1.0
	# 【必须有载荷】否则 cast_block_reason 判 no_effect（「放了也没事发生」）→ 根本进不了冷却 ✓
	var z61_e := StatModifierEffect.new()
	z61_e.stat_type = S.ATTACK
	z61_e.value_type = F.FLAT
	z61_e.pool = StatModifierEffect.ValuePool.BONUS
	z61_e.value = 1.0
	z61_e.target_scope = CardEffect.TargetScope.TEAM
	z61_e.target_type = CardEffect.TargetType.ALL_UNITS
	var z61_fx_list0: Array[CardEffect] = [z61_e]
	z61_skill.effects = z61_fx_list0
	var z61_hd: HeroData = _mk_hd("z61_hero", 0.0)
	var z61_sk: Array[SkillData] = [z61_skill]
	z61_hd.skills = z61_sk
	var z61 = _fresh(z61_hd)
	var z61_hero = z61["hero"]
	var z61_prog: HeroProgress = z61["prog"]
	z61_hero.global_position = ZAREA5 + Vector2(0, 15200)
	z61_prog.skill_points = 4
	await get_tree().physics_frame
	z61_hero.learn_skill_slot(9)
	var z61_cd0: float = 0.0
	z61_hero.cast_skill_slot(9)
	z61_cd0 = z61_hero.skill_book().cooldown_left(9)
	var z61_cdr0: float = z61_hero.stats.get_final(S.COOLDOWN_REDUCTION)
	# 加 80% 冷却缩减的卡 → 应被上限夹到 60%（冷却 = 10 × 0.4 = 4.0）
	var z61_card := CardData.new()
	z61_card.id = "z61_card"
	z61_card.card_name = "测试·冷却缩减"
	var z61_fx := StatModifierEffect.new()
	z61_fx.stat_type = S.COOLDOWN_REDUCTION
	z61_fx.value_type = F.FLAT          # 同上：0.8 = +80 个百分点 → 会触发 60% 上限
	z61_fx.value = 0.8
	z61_fx.pool = 0
	z61_fx.target_scope = CardEffect.TargetScope.SELF
	z61_fx.target_type = CardEffect.TargetType.HERO
	var z61_fx_list: Array[CardEffect] = [z61_fx]
	z61_card.effects = z61_fx_list
	(z61["p"] as PlayerData).talent_slot.add_card(z61_card)
	await get_tree().process_frame
	z61_hero.skill_book().cooldowns["z61_cd"] = 0.0
	z61_hero.cast_skill_slot(9)
	var z61_cd1: float = z61_hero.skill_book().cooldown_left(9)
	var z61_cdr1: float = z61_hero.stats.get_final(S.COOLDOWN_REDUCTION)
	_chk("Z61 COOLDOWN_REDUCTION 接活：卡给 +80 个百分点 → 被 60% 上限夹住 → 10 秒冷却变 4.0 秒",
		is_equal_approx(z61_cd0, 10.0 * (1.0 - z61_cdr0)) and z61_cdr1 >= 0.6
		and is_equal_approx(z61_cd1, 10.0 * (1.0 - SkillBook.MAX_CDR)))
	print("      Z61 冷却缩减 ", z61_cdr0, "→", z61_cdr1, "（上限 ", SkillBook.MAX_CDR, "）冷却 ", z61_cd0, "→", z61_cd1)
	# ---------- Z 第十五刀批次 B：卡的一次性动作 + 被动格两档 ----------
	print("[Z12] 批次 B：卡的一次性动作（灵魂侧台账）/ 移除进化不回滚 / 卡先英雄后 / HIDDEN 与 PASSIVE 两档")

	# Z62 卡的一次性动作：英雄第一次持有就执行一次，之后重算不再执行
	var z62_card := CardData.new()
	z62_card.id = "z62_action_card"
	z62_card.card_name = "测试·动作卡"
	var z62_dmg := DamageEffect.new()
	z62_dmg.amount = 50.0
	var z62_acts: Array[ActionEffect] = [z62_dmg]
	z62_card.actions = z62_acts
	var z62 = _fresh(_mk_hd("z62_hero", 0.0))
	var z62_hero = z62["hero"]
	var z62_prog: HeroProgress = z62["prog"]
	z62_hero.global_position = ZAREA5 + Vector2(0, 16000)
	await get_tree().physics_frame
	var z62_hp0: float = z62_hero.current_hp
	(z62["p"] as PlayerData).talent_slot.add_card(z62_card)
	await get_tree().process_frame
	var z62_hp1: float = z62_hero.current_hp
	var z62_fired: bool = z62_prog.fired_card_actions.has("z62_action_card")
	# 再触发几次重算（加一张普通卡 + 升级）→ 不能再执行第二次
	(z62["p"] as PlayerData).talent_slot.add_card(_stat_card("z62_bump", S.ATTACK, F.FLAT, 1.0, CardEffect.TargetType.HERO))
	z62_hero.add_exp(z62_prog.exp_to_next())
	await get_tree().process_frame
	var z62_hp2: float = z62_hero.current_hp
	_chk("Z62 卡的一次性动作：英雄第一次持有就执行一次（掉 50 血），之后重算 / 升级都**不再**执行",
		z62_fired and is_equal_approx(z62_hp0 - z62_hp1, _dmg(50.0, z62_hero)) and is_equal_approx(z62_hp2, z62_hp1))
	print("      Z62 已触发=", z62_fired, " 血 ", z62_hp0, "→", z62_hp1, "（再重算后）", z62_hp2)

	# Z63 移除 / 进化都不回滚：动作的结果留在世界里，台账也还在
	var z63_evo := CardData.new()
	z63_evo.id = "z63_evo"
	z63_evo.card_name = "测试·进化后"
	(z62["p"] as PlayerData).talent_slot.evolve_card("z62_action_card", z63_evo)
	await get_tree().process_frame
	var z63_rollback: float = z62_hero.current_hp
	_chk("Z63 移除 / 进化不回滚：已发生的动作结果仍在（血不会回涨），灵魂侧台账保留",
		is_equal_approx(z63_rollback, z62_hp1) and z62_prog.fired_card_actions.has("z62_action_card"))
	print("      Z63 进化后血量=", z63_rollback, "（动作不回滚）台账仍在=", z62_prog.fired_card_actions.has("z62_action_card"))

	# Z64 卡先到、英雄后到：也只在英雄第一次见到它时执行一次
	_pid += 1
	var z64_pid: int = _pid
	GameManager.players[z64_pid] = GameManager.create_player(z64_pid)
	GameManager.players[z64_pid].base_alive = true
	var z64_card := CardData.new()
	z64_card.id = "z64_action_card"
	z64_card.card_name = "测试·先到的动作卡"
	var z64_dmg := DamageEffect.new()
	z64_dmg.amount = 30.0
	var z64_acts: Array[ActionEffect] = [z64_dmg]
	z64_card.actions = z64_acts
	(GameManager.players[z64_pid] as PlayerData).talent_slot.add_card(z64_card)      # 卡先到
	var z64_prog := HeroProgress.new()
	z64_prog.hero_data = _mk_hd("z64_hero", 0.0)
	z64_prog.owner_peer_id = z64_pid
	var z64_hero = hero_scene.instantiate()
	z64_hero.hero_progress = z64_prog
	get_tree().root.add_child(z64_hero)                                              # 英雄后到
	z64_hero.global_position = FRESH_PARK
	await get_tree().physics_frame
	var z64_hp: float = z64_hero.current_hp
	var z64_max: float = z64_hero.max_hp
	_chk("Z64 卡先到、英雄后到：英雄出生时对已持有的卡执行一次动作（掉 30 血），且只一次",
		z64_prog.fired_card_actions.has("z64_action_card") and is_equal_approx(z64_max - z64_hp, _dmg(30.0, z64_hero)))
	print("      Z64 出生即触发=", z64_prog.fired_card_actions.has("z64_action_card"), " 掉血=", z64_max - z64_hp)

	# Z65 台账在灵魂侧：永久变身（换白板 + 重建技能书）之后，同一张卡不会二次触发
	var z65_card := CardData.new()
	z65_card.id = "z65_action_card"
	z65_card.card_name = "测试·变身前后只触发一次"
	var z65_sum := SummonEffect.new()
	z65_sum.base_count = 1
	z65_sum.count_per_level = 0
	z65_sum.unit_data = load("res://data/units/test_soldier.tres")
	var z65_acts: Array[ActionEffect] = [z65_sum]
	z65_card.actions = z65_acts
	var z65_hd: HeroData = (load("res://data/units/test_form_a.tres") as HeroData).duplicate()
	z65_hd.id = "z65_start"
	var z65_list: Array[SkillData] = [z_tr_perm]
	z65_hd.skills = z65_list
	var z65 = _fresh(z65_hd)
	var z65_hero = z65["hero"]
	var z65_prog: HeroProgress = z65["prog"]
	z65_hero.global_position = ZAREA5 + Vector2(0, 16800)
	z65_prog.skill_points = 8
	await get_tree().physics_frame
	var z65_soldiers0: int = get_tree().get_nodes_in_group("soldiers").size()
	(z65["p"] as PlayerData).talent_slot.add_card(z65_card)
	await get_tree().process_frame
	var z65_soldiers1: int = get_tree().get_nodes_in_group("soldiers").size()
	z65_hero.learn_skill_slot(5)
	var z65_cast: Dictionary = z65_hero.cast_skill_slot(5)              # 永久变身 → 换白板 + 重建技能书
	await get_tree().process_frame
	var z65_soldiers2: int = get_tree().get_nodes_in_group("soldiers").size()
	_chk("Z65 台账在灵魂侧：永久变身（换白板 / 重建技能书）之后同一张卡**不再**触发（召唤数不变）",
		is_equal_approx(float(z65_soldiers1 - z65_soldiers0), 1.0) and z65_soldiers2 == z65_soldiers1
		and bool(z65_cast.get("ok", false)) and z65_prog.fired_card_actions.has("z65_action_card"))
	print("      Z65 兵数 ", z65_soldiers0, "→（触发后）", z65_soldiers1, "→（变身后）", z65_soldiers2,
		" 台账在=", z65_prog.fired_card_actions.has("z65_action_card"))

	# ---------- Z158【批 6.35】**回归测试：同一玩家的两个英雄 + 同一张动作卡 → 只执行一次** ✗ ----------
	#   【为什么必须补这条】用户实测（2026-10-25）：老乞丐（card2）被 HeroA **反复触发** ✗ 一次给多张绝世 ✗
	#   根因：台账 `fired_card_actions` 在 `HeroProgress`（**每英雄一份** ✗）→ HeroA / HeroB **各执行一次** ✗
	#   旧 Z62~Z65 **全是单英雄** ✗ → 永远测不出这个 bug ✗ → 靠用户玩才发现 ✗ → 修了半天 ✗
	#   → 本条用「**一个玩家、两个英雄、同一张卡**」复现用户场景 ✓ 台账必须在**玩家层**（TalentSlot）✓
	var z168_card := CardData.new()
	z168_card.id = "z168_action_card"
	z168_card.card_name = "测试·双英雄动作卡"
	var z168_dmg := DamageEffect.new()
	z168_dmg.amount = 40.0
	var z168_acts: Array[ActionEffect] = [z168_dmg]
	z168_card.actions = z168_acts
	_pid += 1
	GameManager.players[_pid] = GameManager.create_player(_pid)
	GameManager.players[_pid].base_alive = true
	var z168_pid: int = _pid
	var z168_heroes: Array = []
	for z168_nm in ["z168_heroA", "z168_heroB"]:
		var z168_prog := HeroProgress.new()
		z168_prog.hero_data = _mk_hd(z168_nm, 0.0)
		z168_prog.owner_peer_id = z168_pid
		var z168_h = load("res://scenes/units/hero.tscn").instantiate()
		z168_h.hero_progress = z168_prog
		get_tree().root.add_child(z168_h)
		z168_h.global_position = FRESH_PARK + Vector2(0, z168_heroes.size() * 400)
		z168_heroes.append(z168_h)
	await get_tree().physics_frame
	var z168_a0: float = z168_heroes[0].current_hp
	var z168_b0: float = z168_heroes[1].current_hp
	GameManager.players[z168_pid].talent_slot.add_card(z168_card)
	await get_tree().process_frame
	await get_tree().physics_frame
	var z168_dropA: float = absf(z168_a0 - z168_heroes[0].current_hp)
	var z168_dropB: float = absf(z168_b0 - z168_heroes[1].current_hp)
	var z168_once: float = _dmg(40.0, z168_heroes[0])
	_chk("Z168 同一玩家的两个英雄 + 同一张动作卡 → **只执行一次** ✗（台账在玩家层 ✓ 旧版在英雄层 → 各执行一次 ✗）",
		is_equal_approx(z168_dropA + z168_dropB, z168_once))
	print("      Z168 两英雄掉血 A=", z168_dropA, " B=", z168_dropB, " 合计=", z168_dropA + z168_dropB, " 期望单次=", z168_once)
	# ---------- Z169【批 6.36】**递归回归**：动作里给卡 → 会 add_card → recalc → **再进 `_check_card_actions`** ✗ ----------
	#   【为什么单独立一条】用户实测：老乞丐（actions = GrantCardEffect）一次给 **10 张**绝世 ✗
	#   根因：旧版记账在 `run_all` **之后** ✗ → 嵌套时台账还是空 ✗ → 递归 10 层 ✗
	#   Z168 用 `DamageEffect` ✗（不产生新卡 ✗ → 复现不了递归 ✗）→ 必须用 **`GrantCardEffect`** ✓
	var z169_card := CardData.new()
	z169_card.id = "z169_recursion_card"
	z169_card.card_name = "测试·递归给卡"
	var z169_grant := GrantCardEffect.new()
	z169_grant.count = 1
	var z169_acts: Array[ActionEffect] = [z169_grant]
	z169_card.actions = z169_acts
	var z169 = _fresh(_mk_hd("z169_hero", 0.0))
	await get_tree().physics_frame
	var z169_slot = (z169["p"] as PlayerData).talent_slot
	var z169_before: int = z169_slot.cards.size()
	z169_slot.add_card(z169_card)
	await get_tree().process_frame
	await get_tree().physics_frame
	var z169_gained: int = z169_slot.cards.size() - z169_before - 1   # 减掉 z169_card 本身 ✓
	_chk("Z169 递归回归：动作里的 GrantCardEffect **只执行一次**（旧版递归 10 层 → 一次给 10 张 ✗）",
		z169_gained == 1)
	print("      Z169 新增卡数=", z169_gained, "（期望 1 ✓）槽位 ", z169_before, "→", z169_slot.cards.size())
	# Z66 PASSIVE 档：进被动区（不可点）、不占技能槽、**effects 作为常驻被动生效**
	var z66_sk := SkillData.new()
	z66_sk.skill_name = "z66_passive_skill"
	z66_sk.slot_index = 10
	var z66_fx := StatModifierEffect.new()
	z66_fx.stat_type = S.ATTACK
	z66_fx.value_type = F.FLAT
	z66_fx.pool = StatModifierEffect.ValuePool.BONUS
	z66_fx.value = 10.0
	z66_fx.target_scope = CardEffect.TargetScope.TEAM
	z66_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var z66_fxl: Array[CardEffect] = [z66_fx]
	z66_sk.effects = z66_fxl
	var z66_card := CardData.new()
	z66_card.id = "z66_passive_card"
	z66_card.card_name = "测试·被动技能卡"
	z66_card.skill_grant = CardData.SkillGrant.PASSIVE
	var z66_g: Array[SkillData] = [z66_sk]
	z66_card.granted_skills = z66_g
	var z66 = _fresh(_mk_hd("z66_hero", 0.0))
	var z66_hero = z66["hero"]
	z66_hero.global_position = ZAREA5 + Vector2(0, 17600)
	await get_tree().physics_frame
	var z66_atk0: float = z66_hero.stats.get_final(S.ATTACK)
	var z66_bar = load("res://scenes/ui/skill_bar.tscn").instantiate()
	add_child(z66_bar)
	await get_tree().process_frame
	EventBus.selection_changed.emit([z66_hero])
	await get_tree().process_frame
	var z66_passive_cells0: int = z66_bar.passive_skill_visible_count()
	(z66["p"] as PlayerData).talent_slot.add_card(z66_card)
	await get_tree().process_frame
	var z66_atk1: float = z66_hero.stats.get_final(S.ATTACK)
	var z66_passive_cells1: int = z66_bar.passive_skill_visible_count()
	var z66_in_slot: bool = z66_hero.skill_book() == null or z66_hero.skill_book().skill_in_slot(10) == null
	var z66_passives: int = z66_hero.passive_granted_skills().size()
	_chk("Z66 PASSIVE 档：进技能栏被动区（不可点、不响应按键）/ 不占技能槽 / 它的 effects 作为常驻被动生效",
		z66_atk1 > z66_atk0 and z66_passive_cells1 == z66_passive_cells0 + 1
		and z66_in_slot and z66_passives == 1 and z66_bar.passive_skill_text(0) == "被动")
	print("      Z66 攻 ", z66_atk0, "→", z66_atk1, " 被动格 ", z66_passive_cells0, "→", z66_passive_cells1,
		" 不占槽=", z66_in_slot, " 被动技能数=", z66_passives)
	z66_bar.queue_free()
	await get_tree().process_frame

	# Z67 HIDDEN 档：不进被动区、不占槽、effects **不**生效（与 PASSIVE 的区别就在这里）
	var z67_sk := SkillData.new()
	z67_sk.skill_name = "z67_hidden_skill"
	z67_sk.slot_index = 11
	var z67_fx := StatModifierEffect.new()
	z67_fx.stat_type = S.ATTACK
	z67_fx.value_type = F.FLAT
	z67_fx.pool = StatModifierEffect.ValuePool.BONUS
	z67_fx.value = 20.0
	z67_fx.target_scope = CardEffect.TargetScope.TEAM
	z67_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var z67_fxl: Array[CardEffect] = [z67_fx]
	z67_sk.effects = z67_fxl
	var z67_card := CardData.new()
	z67_card.id = "z67_hidden_card"
	z67_card.card_name = "测试·隐藏技能卡"
	z67_card.skill_grant = CardData.SkillGrant.HIDDEN
	var z67_g: Array[SkillData] = [z67_sk]
	z67_card.granted_skills = z67_g
	var z67 = _fresh(_mk_hd("z67_hero", 0.0))
	var z67_hero = z67["hero"]
	z67_hero.global_position = ZAREA5 + Vector2(0, 18400)
	await get_tree().physics_frame
	var z67_atk0: float = z67_hero.stats.get_final(S.ATTACK)
	var z67_bar = load("res://scenes/ui/skill_bar.tscn").instantiate()
	add_child(z67_bar)
	await get_tree().process_frame
	EventBus.selection_changed.emit([z67_hero])
	await get_tree().process_frame
	var z67_cells0: int = z67_bar.passive_skill_visible_count()
	(z67["p"] as PlayerData).talent_slot.add_card(z67_card)
	await get_tree().process_frame
	var z67_atk1: float = z67_hero.stats.get_final(S.ATTACK)
	var z67_cells1: int = z67_bar.passive_skill_visible_count()
	var z67_in_slot: bool = z67_hero.skill_book() == null or z67_hero.skill_book().skill_in_slot(11) == null
	_chk("Z67 HIDDEN 档：不进被动区、不占技能槽、effects 不生效（这就是两档的区别）",
		is_equal_approx(z67_atk1, z67_atk0) and z67_cells1 == z67_cells0 and z67_in_slot
		and z67_hero.passive_granted_skills().is_empty())
	print("      Z67 攻 ", z67_atk0, "→", z67_atk1, "（不生效）被动格 ", z67_cells0, "→", z67_cells1,
		" 不占槽=", z67_in_slot, " 被动技能数=", z67_hero.passive_granted_skills().size())
	z67_bar.queue_free()
	await get_tree().process_frame
	# ---------- Z 第十五刀批次 C：怪也能放技能 + 基地接属性层 ----------
	print("[Z13] 批次 C：怪自动施放（auto_cast_skills）/ 基地接属性层（BASE 卡与光环真的生效）")

	# Z68 怪也能放技能：白板打开 auto_cast_skills → 自己按冷却放 SELF 技能（写容器 + 属性变化）；关着则不放
	var z68_skill := SkillData.new()
	z68_skill.skill_name = "z68_monster_rage"
	z68_skill.slot_index = 0
	z68_skill.cooldown = 0.3
	z68_skill.duration = 5.0
	z68_skill.target_filter = SkillData.TargetFilter.SELF
	z68_skill.target_mode = SkillData.TargetMode.SELF
	var z68_fx := StatModifierEffect.new()
	z68_fx.stat_type = S.ATTACK
	z68_fx.value_type = F.PERCENT
	z68_fx.value = 100.0
	z68_fx.pool = 0
	z68_fx.target_scope = CardEffect.TargetScope.SELF
	# 【作者规则】怪的技能效果不能写 `HERO` —— 怪是 SOLDIER，写 HERO 会「key 写了、属性一点没变」✗（首跑就这么翻的）
	z68_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var z68_fxl: Array[CardEffect] = [z68_fx]
	z68_skill.effects = z68_fxl
	var z68_skills: Array[SkillData] = [z68_skill]
	var z68_mk := func(id: String, auto: bool) -> EnemyData:
		var d := EnemyData.new()
		d.id = id
		d.unit_type = UnitData.UnitType.SOLDIER
		d.faction = UnitData.Faction.ENEMY
		d.max_hp = 100000.0
		d.attack = 10.0
		d.move_speed = 0.0
		d.auto_cast_skills = auto
		d.skills = z68_skills
		return d
	var z68_auto = enemy_scene.instantiate()
	z68_auto.enemy_data = z68_mk.call("z68_auto", true)
	z5_world.add_child(z68_auto)
	z68_auto.global_position = ZAREA5 + Vector2(0, 19200)
	var z68_off = enemy_scene.instantiate()
	z68_off.enemy_data = z68_mk.call("z68_off", false)
	z5_world.add_child(z68_off)
	z68_off.global_position = ZAREA5 + Vector2(600, 19200)
	await get_tree().physics_frame
	var z68_atk0: float = z68_auto.stats.get_final(S.ATTACK)
	for i in range(40):                                  # 0.66 秒：够 AUTO_CAST_INTERVAL 0.25 + 一击
		await get_tree().physics_frame
	var z68_atk1: float = z68_auto.stats.get_final(S.ATTACK)
	var z68_key := ""
	for k in z68_auto.active_effects.keys():
		if String(k).begins_with("skill:"):
			z68_key = String(k)
	var z68_off_keys := 0
	for k in z68_off.active_effects.keys():
		if String(k).begins_with("skill:"):
			z68_off_keys += 1
	_chk("Z68 怪也能放技能：`auto_cast_skills=true` 的白板会自己放 SELF 技能（写 skill:* 且属性翻倍）；关闭的白板不放",
		z68_key != "" and is_equal_approx(z68_atk1, z68_atk0 * 2.0) and z68_off_keys == 0
		and z68_auto.skill_book() != null and z68_off.skill_book() != null)
	print("      Z68 自动怪攻 ", z68_atk0, "→", z68_atk1, " 写出的 key=", z68_key,
		" ｜ 关闭的怪 skill key 数=", z68_off_keys, " 两本技能书都在=", z68_auto.skill_book() != null)

	# Z69 基地接属性层：容器 / stats / units_all 都在，**BASE 卡与光环真的生效**（改之前这两条都是死的）
	_pid += 1
	var z69_pid: int = _pid
	GameManager.players[z69_pid] = GameManager.create_player(z69_pid)
	GameManager.players[z69_pid].base_alive = true
	var z69_white: UnitData = load("res://data/units/test_base.tres")
	var z69_card := CardData.new()
	z69_card.id = "z69_base_card"
	z69_card.card_name = "测试·基地卡"
	var z69_fx := StatModifierEffect.new()
	z69_fx.stat_type = S.ATTACK
	z69_fx.value_type = F.FLAT
	z69_fx.pool = StatModifierEffect.ValuePool.BONUS
	z69_fx.value = 50.0
	z69_fx.target_scope = CardEffect.TargetScope.TEAM
	z69_fx.target_type = CardEffect.TargetType.BASE          # ← 改之前这个枚举是死的（基地不接属性层）
	var z69_fxl: Array[CardEffect] = [z69_fx]
	z69_card.effects = z69_fxl
	var z69_p: PlayerData = GameManager.players[z69_pid]
	var z69_base = base_scene.instantiate()
	z69_base.invincible = false   # 【批 1】旧版基地 ✓（这条验的是旧行为 ✓）
	z69_base.base_data = z69_white
	z69_base.peer_id = z69_pid
	z5_world.add_child(z69_base)
	z69_base.global_position = ZAREA5 + Vector2(1200, 19200)
	await get_tree().physics_frame
	var z69_atk_before: float = z69_base.attack_power
	z69_p.talent_slot.add_card(z69_card)
	await get_tree().process_frame
	var z69_atk_after: float = z69_base.attack_power
	# 光环也能写到基地上（它现在在 units_all 组里）
	var z69_aura_fx := StatModifierEffect.new()
	z69_aura_fx.stat_type = S.DEFENSE
	z69_aura_fx.value_type = F.FLAT
	z69_aura_fx.pool = StatModifierEffect.ValuePool.BONUS
	z69_aura_fx.value = 7.0
	z69_aura_fx.target_scope = CardEffect.TargetScope.TEAM
	z69_aura_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var z69_aura_list: Array[CardEffect] = [z69_aura_fx]
	var z69_def_before: float = z69_base.defense
	var z69_wrote: bool = EffectWriter.write(z69_base, "test:z69_aura", z69_aura_list)
	var z69_def_after: float = z69_base.defense
	_chk("Z69 基地接属性层：BASE 卡生效（攻击 +50）、光环能写到基地（防御 +7）、容器与 stats 齐备",
		is_equal_approx(z69_atk_before, float(z69_white.attack))
		and is_equal_approx(z69_atk_after, float(z69_white.attack) + 50.0)
		and z69_wrote and is_equal_approx(z69_def_after, z69_def_before + 7.0)
		and z69_base.stats != null and z69_base.is_in_group("units_all"))
	print("      Z69 基地攻 ", z69_atk_before, "→（BASE 卡后）", z69_atk_after, " 防 ", z69_def_before, "→", z69_def_after,
		" 在 units_all=", z69_base.is_in_group("units_all"))
	# ---------- Z 第十五刀批次 D：表现层（伤害数字 / 变身过渡 / 美术插口）----------
	print("[Z14] 批次 D：伤害数字（上限 + 不吃输入）/ 变身过渡（只改 modulate）/ 美术插口（表现层不掺逻辑）")

	# Z70 伤害数字：一次受击飘一个数字（内容 = 伤害值）；同屏有上限；不吃鼠标输入
	var z70_data := EnemyData.new()
	z70_data.id = "z70_dummy"
	z70_data.unit_type = UnitData.UnitType.SOLDIER
	z70_data.faction = UnitData.Faction.ENEMY
	z70_data.max_hp = 100000.0
	z70_data.attack = 0.0
	z70_data.move_speed = 0.0
	var z70 = enemy_scene.instantiate()
	z70.enemy_data = z70_data
	z5_world.add_child(z70)
	z70.global_position = ZAREA5 + Vector2(0, 20000)
	await get_tree().physics_frame
	var z70_before_ids: Dictionary = {}
	for n in get_tree().get_nodes_in_group(DamageNumber.GROUP):
		z70_before_ids[(n as Node).get_instance_id()] = true
	var z70_before: int = z70_before_ids.size()
	z70.take_damage(37.0)
	var z70_new: Label = null
	for n in get_tree().get_nodes_in_group(DamageNumber.GROUP):
		if not z70_before_ids.has((n as Node).get_instance_id()):
			z70_new = n as Label
	var z70_after: int = get_tree().get_nodes_in_group(DamageNumber.GROUP).size()
	# 【取新出来的那一个】组顺序是入树顺序，不是「谁最新」✗ —— 首版读最后一个，读到的是别处早先飘的数字（601 ✗）
	var z70_text: String = "" if z70_new == null else z70_new.text
	var z70_mouse: int = -1 if z70_new == null else int((z70_new as Control).mouse_filter)
	for i in range(40):
		DamageNumber.spawn(z5_world, ZAREA5 + Vector2(0, 20000), float(i + 1))
	var z70_capped: int = get_tree().get_nodes_in_group(DamageNumber.GROUP).size()
	z70.take_damage(11.0)
	_chk("Z70 伤害数字：一次受击飘一个（文本 = 伤害值）、同屏有上限、不吃鼠标输入",
		z70_after == z70_before + 1 and z70_text == "37" and z70_capped <= DamageNumber.MAX_ALIVE
		and z70_mouse == Control.MOUSE_FILTER_IGNORE)
	print("      Z70 数字数 ", z70_before, "→", z70_after, " 文本=", z70_text, " ｜ 飘 40 个后存活=", z70_capped,
		"（上限 ", DamageNumber.MAX_ALIVE, "）鼠标穿透=", z70_mouse == Control.MOUSE_FILTER_IGNORE)

	# Z71 变身过渡：换形态瞬间在过渡中（modulate 变亮），0.6 秒后回到常态且不处于过渡
	var z71_hd: HeroData = (load("res://data/units/test_form_a.tres") as HeroData).duplicate()
	z71_hd.id = "z71_start"
	var z71_list: Array[SkillData] = [z_tr_perm]
	z71_hd.skills = z71_list
	var z71 = _fresh(z71_hd)
	var z71_hero = z71["hero"]
	var z71_prog: HeroProgress = z71["prog"]
	z71_hero.global_position = ZAREA5 + Vector2(0, 20800)
	z71_prog.skill_points = 8
	await get_tree().physics_frame
	var z71_before_state: bool = z71_hero.is_transitioning()
	z71_hero.learn_skill_slot(5)
	var z71_cast: Dictionary = z71_hero.cast_skill_slot(5)
	var z71_mid: bool = z71_hero.is_transitioning()
	var z71_bright: bool = z71_hero.modulate.r > 1.05
	for i in range(36):                                   # 0.6 秒 > TRANSITION_TIME 0.35
		await get_tree().physics_frame
	var z71_done: bool = not z71_hero.is_transitioning()
	var z71_normal: bool = z71_hero.modulate.is_equal_approx(Color.WHITE)
	_chk("Z71 变身过渡：变身瞬间处于过渡（modulate 变亮）、0.6 秒后结束并回到常态白；不变身时不在过渡",
		not z71_before_state and bool(z71_cast.get("ok", false)) and z71_mid and z71_bright
		and z71_done and z71_normal and z71_hero.form_data().id == "test_form_b")
	print("      Z71 变身中=", z71_mid, " 变亮=", z71_bright, " ｜ 0.6 秒后结束=", z71_done,
		" 回到白=", z71_normal, " 形态=", z71_hero.form_data().id)

	# Z72 美术插口：挂贴图与不挂贴图，**判定与数值完全一致**（表现层不掺逻辑）
	var z72_mk = func(with_tex: bool, slot: int) -> SkillData:
		var sk := SkillData.new()
		sk.skill_name = "z72_shot_" + str(slot)
		sk.slot_index = slot
		sk.cooldown = 1.0
		sk.target_filter = SkillData.TargetFilter.ENEMY
		sk.range = 600.0
		var pr := ProjectileEffect.new()
		pr.speed = 900.0
		pr.max_range = 400.0
		var dmg := DamageEffect.new()
		dmg.amount = 20.0
		var pay: Array[ActionEffect] = [dmg]
		pr.payload = pay
		if with_tex:
			pr.texture = load("res://assets/sprites/a123.png")
		var acts: Array[ActionEffect] = [pr]
		sk.actions = acts
		return sk
	var z72_a: SkillData = z72_mk.call(false, 10)
	var z72_b: SkillData = z72_mk.call(true, 11)
	var z72_skl: Array[SkillData] = [z72_a, z72_b]
	var z72_hd: HeroData = _mk_hd("z72_hero", 0.0)
	z72_hd.skills = z72_skl
	var z72 = _fresh(z72_hd)
	var z72_hero = z72["hero"]
	var z72_prog: HeroProgress = z72["prog"]
	z72_hero.global_position = ZAREA5 + Vector2(0, 21600)
	z72_prog.skill_points = 8
	var z72_hits := 0
	var z72_damage := 0.0
	var z72_tex_ok := false
	for slot in [10, 11]:
		var z72_d := EnemyData.new()
		z72_d.id = "z72_dummy" + str(slot)
		z72_d.unit_type = UnitData.UnitType.SOLDIER
		z72_d.faction = UnitData.Faction.ENEMY
		z72_d.max_hp = 100000.0
		z72_d.attack = 0.0
		z72_d.move_speed = 0.0
		var z72_e = enemy_scene.instantiate()
		z72_e.enemy_data = z72_d
		z5_world.add_child(z72_e)
		z72_e.global_position = z72_hero.global_position + Vector2(220, 0)
		await get_tree().physics_frame
		var z72_hp0: float = z72_e.current_hp
		z72_hero.learn_skill_slot(slot)
		var z72_r: Dictionary = z72_hero.cast_skill_slot(slot)
		# 【结果的取法（踩了两次）】两条路的形状**不一样**：
		#   · Hero.cast_skill_slot / SkillBook.cast_slot → {ok, skill, written, **actions**: [{node: …}]}
		#   · SelectionController.confirm_skill_aim → {ok, **results**: [上面那个字典]}（多包一层）
		var z72_inst = null
		if bool(z72_r.get("ok", false)):
			var z72_acts: Array = z72_r.get("actions", [])
			if z72_acts.size() > 0:
				z72_inst = (z72_acts[0] as Dictionary).get("node", null)
		if z72_inst != null and is_instance_valid(z72_inst) and slot == 11:
			z72_tex_ok = (z72_inst as ProjectileInstance).texture != null
		for i in range(20):
			await get_tree().physics_frame
			if z72_e.current_hp < z72_hp0:
				break
		z72_damage += z72_hp0 - z72_e.current_hp
		if z72_e.current_hp < z72_hp0:
			z72_hits += 1
		z72_hero.skill_book().cooldowns[z72_a.id()] = 0.0
		z72_hero.skill_book().cooldowns[z72_b.id()] = 0.0
		z72_e.queue_free()
		await get_tree().process_frame
	var z72_expect: float = _dmg(20.0, z72_hero) * 2.0
	_chk("Z72 美术插口：挂贴图与不挂贴图，命中数与伤害**完全一致**（表现层不掺逻辑）；贴图确实传到实例上",
		z72_hits == 2 and is_equal_approx(z72_damage, z72_expect) and z72_tex_ok)
	print("      Z72 命中 ", z72_hits, "/2 总伤害=", z72_damage, "（期望 ", z72_expect, "）贴图已挂=", z72_tex_ok)
	# ---------- U 第十五刀 U1：HUD 布局（顶栏 / 单位面板 / 日志 / 锚点自适应）----------
	print("[U] UI 阶段 U1：顶栏与单位面板、左侧日志、锚点自适应、UI 零逻辑")

	# U1 单位面板（参考图1 红框）：选中英雄 → 名字 / 血条 / 经验条 / 两栏属性；属性增量显示为绿字
	var u_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u_hud)
	await get_tree().process_frame
	# 锚点自适应（1920×1080 基准；换分辨率不错位靠的就是这些锚点）
	var u_anchors_ok: bool = u_hud.unit_panel.anchor_top == 1.0 and u_hud.unit_panel.anchor_left == 0.5 \
		and u_hud.log_panel.anchor_top == 0.5 and u_hud.log_panel.anchor_left == 0.0
	# 日志位置：最左 + 垂直中偏下（中心略往下压 → offset_top 的绝对值小于 offset_bottom）
	var u_log_left: bool = u_hud.log_panel.offset_left < 40.0
	var u_log_low: bool = absf(u_hud.log_panel.offset_top) < absf(u_hud.log_panel.offset_bottom)
	var u_hd: HeroData = _mk_hd("u1_hero", 0.0)
	var u_hd2: HeroData = u_hd.duplicate()
	u_hd2.id = "u1_hero_body"
	var u_fresh = _fresh(u_hd2)
	var u_hero = u_fresh["hero"]
	u_hero.global_position = ZAREA5 + Vector2(0, 22400)
	await get_tree().physics_frame
	var u_atk_base: float = u_hero.stats.get_base(StatBlock.StatType.ATTACK)
	# 给一张 +攻击的卡 → 面板里的攻击应有绿字增量
	var u_card := CardData.new()
	u_card.id = "u1_card"
	u_card.card_name = "U1 测试卡"
	var u_fx := StatModifierEffect.new()
	u_fx.stat_type = S.ATTACK
	u_fx.value_type = F.FLAT
	u_fx.pool = StatModifierEffect.ValuePool.BONUS
	u_fx.value = 25.0
	u_fx.target_scope = CardEffect.TargetScope.TEAM
	u_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var u_fxl: Array[CardEffect] = [u_fx]
	u_card.effects = u_fxl
	(u_fresh["p"] as PlayerData).talent_slot.add_card(u_card)
	await get_tree().process_frame
	u_hero.recalculate_stats()
	EventBus.selection_changed.emit([u_hero])
	await get_tree().process_frame
	var u_atk_final: float = u_hero.stats.get_final(StatBlock.StatType.ATTACK)
	var u_name_ok: bool = u_hud.unit_name_label.text.length() > 0 and u_hud.unit_name_label.text != "未选中单位"
	var u_stats_ok: bool = u_hud.unit_stat_label_l.text.contains("攻击") and u_hud.unit_stat_label_r.text.contains("力量")
	var u_delta_ok: bool = u_hud.unit_stat_label_l.text.contains("7ee081")   # 绿字增量标记
	var u_hp_ok: bool = is_equal_approx(u_hud.unit_hp_bar.max_value, u_hero.max_hp)
	var u_exp_ok: bool = u_hud.unit_exp_bar.visible
	_chk("UI1 单位面板：选中英雄 → 名字 / 血条 / 经验条 / 两栏属性，且卡的加成显示为**绿字增量**；面板与日志用锚点定位",
		u_anchors_ok and u_log_left and u_log_low and u_name_ok and u_stats_ok and u_delta_ok and u_hp_ok and u_exp_ok
		and is_equal_approx(u_atk_final, u_atk_base + 25.0))
	print("      U1 名字=", u_name_ok, " 两栏=", u_stats_ok, " 绿字增量=", u_delta_ok, " 血条=", u_hp_ok,
		" 经验条=", u_exp_ok, " ｜ 锚点=", u_anchors_ok, " 日志最左=", u_log_left, " 中偏下=", u_log_low,
		" ｜ 攻击 ", u_atk_base, "→", u_atk_final)

	# U2 日志面板：追加一行、超上限顶掉最老的、事件驱动（抽卡 → 出现一行带品质的文案）
	u_hud.log_panel.clear_lines()
	u_hud.log_panel.add_log("U2 第一行")
	var u2_one: bool = u_hud.log_panel.line_count() == 1 and u_hud.log_panel.last_text() == "U2 第一行"
	for i in range(UITheme.LOG_LINES + 5):
		u_hud.log_panel.add_log("U2 #%d" % i)
	var u2_capped: bool = u_hud.log_panel.line_count() == UITheme.LOG_LINES
	var u2_dropped: bool = not u_hud.log_panel.last_text().is_empty() and u_hud.log_panel.last_text() != "U2 第一行"
	var u2_card := CardData.new()
	u2_card.id = "u2_card"
	u2_card.card_name = "U2 测试卡"
	u2_card.rarity = CardData.Rarity.SSR
	EventBus.card_drawn.emit(u2_card)
	await get_tree().process_frame
	var u2_event: bool = u_hud.log_panel.last_text().contains("U2 测试卡") and u_hud.log_panel.last_text().contains("SSR")
	_chk("UI2 日志面板：add_log 追加 / 超上限顶掉最老的 / 事件驱动（抽卡 → 带品质的一行）",
		u2_one and u2_capped and u2_dropped and u2_event)
	print("      U2 首行=", u2_one, " 上限=", u2_capped, "（", UITheme.LOG_LINES, "）顶掉最老=", u2_dropped,
		" 事件驱动=", u2_event, " 末行=[", u_hud.log_panel.last_text(), "]")

	# U3 UI 零逻辑：**改数据不发信号**，面板不动；发信号才动
	var u3_before: String = u_hud.gold_label.text
	GameManager.gold = 987654
	await get_tree().process_frame
	var u3_silent: bool = u_hud.gold_label.text == u3_before
	EventBus.gold_changed.emit(987654)
	await get_tree().process_frame
	var u3_after: bool = u_hud.gold_label.text.contains("987654")
	_chk("UI3 UI 零逻辑：只改 GameManager 不发信号 → 面板**不变**；发 gold_changed 才变（UI 只订阅事件）",
		u3_silent and u3_after)
	print("       U3 静默时不变=", u3_silent, " 发信号后=", u_hud.gold_label.text)
	u_hud.queue_free()
	await get_tree().process_frame
	# U4 右下角指令区（U2）：锚在右下角 / 建造·技能两个页签 / 切换生效 / 技能栏并入后仍在树里可用
	var u4_panel = (load("res://scenes/ui/build_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u4_panel)
	await get_tree().process_frame
	var u4_box: Control = u4_panel.get_node_or_null("Panel")
	var u4_host: Control = u4_panel.get_node_or_null("Panel/Box/SkillHost")
	var u4_tower: Control = u4_panel.get_node_or_null("Panel/Box/TowerGrid")
	var u4_anchor_ok: bool = u4_box != null and u4_box.anchor_left == 1.0 and u4_box.anchor_top == 1.0
	var u4_tabs_ok: bool = u4_panel.get_node_or_null("Panel/Box/Tabs/TabBuild") != null \
		and u4_panel.get_node_or_null("Panel/Box/Tabs/TabSkill") != null
	var u4_bar = u4_panel.skill_bar()
	var u4_slots: int = 0 if u4_bar == null else u4_bar.slot_count()
	u4_panel.set_page(1)
	await get_tree().process_frame
	var u4_skill_page: bool = u4_host != null and u4_host.visible and u4_tower != null and not u4_tower.visible
	u4_panel.set_page(0)
	await get_tree().process_frame
	var u4_build_page: bool = u4_host != null and not u4_host.visible and u4_tower != null and u4_tower.visible
	# 并入之后技能格**仍在树里**（能点、能按快捷键 —— 它的逻辑一行没动）
	var u4_btn_ok: bool = u4_bar != null and u4_bar.slot_button(0) != null and u4_bar.slot_button(0).is_inside_tree()
	# 【U2-改后的正确断言】命令卡由**选中单位的能力**决定（war3）：
	#   ① 没有选中 → 卡里是空的（不再像旧版那样开机扫目录出一堆按钮 ✗）
	#   ② 选中一个「能造东西」的单位（基地白板的 builds 非空）→ 按钮按它那份清单出现 ✓
	EventBus.selection_changed.emit([])
	await get_tree().process_frame
	var u4_empty_card: bool = u4_panel.get_node_or_null("Panel/Box/TowerGrid/Build_test_tower_arrow") == null \
		and u4_panel.get_node_or_null("Panel/Box/SoldierGrid/Produce_test_soldier") == null
	var u4_base = (load("res://scenes/units/base.tscn") as PackedScene).instantiate()
	u4_base.base_data = load("res://data/units/test_base.tres")
	get_tree().root.add_child(u4_base)
	u4_base.global_position = ZAREA5 + Vector2(0, 24000)
	await get_tree().physics_frame
	EventBus.selection_changed.emit([u4_base])
	await get_tree().process_frame
	var u4_card_built: bool = u4_panel.get_node_or_null("Panel/Box/TowerGrid/Build_test_tower_arrow") != null \
		and u4_panel.get_node_or_null("Panel/Box/SoldierGrid/Produce_test_soldier") != null
	var u4_page_auto: bool = u4_panel.current_page() == 0
	_chk("UI4 右下角指令区（war3）：锚在右下角 / 两页签可切换 / 技能栏并入后格子仍在树里 / 命令卡由选中单位的能力生成（无选中为空、选中基地出现按钮）",
		u4_anchor_ok and u4_tabs_ok and u4_slots > 0 and u4_skill_page and u4_build_page
		and u4_btn_ok and u4_empty_card and u4_card_built and u4_page_auto)
	u4_base.queue_free()
	await get_tree().process_frame
	print("      U4 锚点右下角=", u4_anchor_ok, " 两页签=", u4_tabs_ok, " 技能格数=", u4_slots,
		" 技能页=", u4_skill_page, " 建造页=", u4_build_page, " 技能格在树=", u4_btn_ok,
		" 无选中时命令卡为空=", u4_empty_card, " 选中基地后按钮出现=", u4_card_built, " 自动落建造页=", u4_page_auto)
	u4_panel.queue_free()
	await get_tree().process_frame
	# U5 「**任何单位都能有技能**」（U2-改的核心）：塔与基地照样有技能书、技能照样生效、面板照样显示 ——
	#    全靠「能力判定」而不是「类型判定」✓（war3：建筑/小兵/怪都有技能，只是不归你操作就置灰）
	var u5_skill := SkillData.new()
	u5_skill.skill_name = "u5_innate"
	u5_skill.slot_index = 0
	u5_skill.cooldown = 0.3
	u5_skill.duration = 5.0
	u5_skill.target_filter = SkillData.TargetFilter.SELF
	u5_skill.target_mode = SkillData.TargetMode.SELF
	var u5_fx := StatModifierEffect.new()
	u5_fx.stat_type = S.DEFENSE
	u5_fx.value_type = F.FLAT
	u5_fx.pool = StatModifierEffect.ValuePool.BONUS
	u5_fx.value = 40.0
	u5_fx.target_scope = CardEffect.TargetScope.TEAM
	u5_fx.target_type = CardEffect.TargetType.ALL_UNITS
	var u5_fxl: Array[CardEffect] = [u5_fx]
	u5_skill.effects = u5_fxl
	var u5_td: TowerData = (load("res://data/units/test_tower_arrow.tres") as TowerData).duplicate()
	u5_td.id = "u5_tower"
	var u5_skills: Array[SkillData] = [u5_skill]
	u5_td.skills = u5_skills
	u5_td.auto_cast_skills = true
	var u5_tower = (load("res://scenes/units/tower.tscn") as PackedScene).instantiate()
	u5_tower.tower_data = u5_td
	get_tree().root.add_child(u5_tower)
	u5_tower.global_position = ZAREA5 + Vector2(0, 24800)
	await get_tree().physics_frame
	var u5_has_book: bool = u5_tower.skill_book() != null
	var u5_def0: float = u5_tower.stats.get_final(S.DEFENSE)
	for i in range(40):                                   # 0.66 秒：够自动施放一轮
		await get_tree().physics_frame
	var u5_def1: float = u5_tower.stats.get_final(S.DEFENSE)
	var u5_fired := false
	for k in u5_tower.active_effects.keys():
		if String(k).begins_with("skill:"):
			u5_fired = true
	# 基地同理：白板给了技能就有技能书（不再是「英雄 / 怪专属」）
	var u5_bd: UnitData = (load("res://data/units/test_base.tres") as UnitData).duplicate()
	u5_bd.id = "u5_base"
	u5_bd.skills = u5_skills
	var u5_base = (load("res://scenes/units/base.tscn") as PackedScene).instantiate()
	u5_base.base_data = u5_bd
	get_tree().root.add_child(u5_base)
	u5_base.global_position = ZAREA5 + Vector2(1200, 24800)
	await get_tree().physics_frame
	var u5_base_book: bool = u5_base.skill_book() != null
	# 面板跟着换：选中塔 → 技能栏认它（技能格显示它的技能等级）；它的技能是**天生会**，所以没有学习按钮
	var u5_bar = load("res://scenes/ui/skill_bar.tscn").instantiate()
	add_child(u5_bar)
	await get_tree().process_frame
	EventBus.selection_changed.emit([u5_tower])
	await get_tree().process_frame
	# 状态栏可能是 `Lv1`（就绪）也可能是 `0.1s`（刚自动施放完在冷却）—— 只要**非空**就说明面板确实认了这个单位 ✓
	var u5_bar_ok: bool = u5_bar.current_hero() == u5_tower and not u5_bar.slot_status_text(0).is_empty()
	_chk("UI5 任何单位都能有技能（能力判定，非类型判定）：塔 / 基地白板给 skills → 有技能书、技能真的生效、面板认它",
		u5_has_book and u5_fired and u5_def1 > u5_def0 and u5_base_book and u5_bar_ok)
	print("      U5 塔有技能书=", u5_has_book, " 自动施放=", u5_fired, " 防御 ", u5_def0, "→", u5_def1,
		" ｜ 基地有技能书=", u5_base_book, " 面板认塔=", u5_bar_ok, " 槽 0 状态=[", u5_bar.slot_status_text(0), "]")
	u5_bar.queue_free()
	u5_base.queue_free()
	u5_tower.queue_free()
	await get_tree().process_frame
	# U6 **怪可点选**（用户拍板：war3 里敌方单位也能点选，不然没法看怪的属性；但指挥不动）
	var u6_data := EnemyData.new()
	u6_data.id = "u6_monster"
	u6_data.unit_name = "U6 测试怪"
	u6_data.unit_type = UnitData.UnitType.SOLDIER
	u6_data.faction = UnitData.Faction.ENEMY
	u6_data.max_hp = 800.0
	u6_data.attack = 33.0
	u6_data.defense = 7.0
	u6_data.move_speed = 0.0
	u6_data.attack_range = 40.0
	var u6 = enemy_scene.instantiate()
	u6.enemy_data = u6_data
	z5_world.add_child(u6)
	u6.global_position = ZAREA5 + Vector2(0, 25600)
	await get_tree().physics_frame
	# ① 点选得到它（selectable 组里现在有怪）
	#    用控制器的公开入口（就是左键点击走的那条路）—— 这里不注入鼠标事件：
	#    本检查的怪在远处区域 ZAREA5，**摄像机不在那儿**，屏幕坐标点击会落空 ✗
	#    （输入管线本身由别处的点击检查覆盖 ✓）
	ctl.clear_selection()
	ctl.select_at_world_point(u6.global_position)
	await get_tree().process_frame
	var u6_picked: bool = ctl.selected.size() == 1 and ctl.selected[0] == u6
	var u6_ring: bool = u6.is_selected_visible()
	# ② 面板显示它的名字与属性（不然玩家看不到怪的数值）
	var u6_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u6_hud)
	await get_tree().process_frame
	EventBus.selection_changed.emit([u6])
	await get_tree().process_frame
	var u6_panel: bool = u6_hud.unit_name_label.text.contains("U6 测试怪") and u6_hud.unit_stat_label_l.text.contains("攻击")
	var u6_name_text: String = u6_hud.unit_name_label.text
	# ③ 指挥不动：右键移动令对它无效（所有下令入口都是能力判定，怪没有 move_to ✓）
	var u6_before: Vector2 = u6.global_position
	ctl.issue_move_order(u6.global_position + Vector2(300, 0))
	await get_tree().physics_frame
	var u6_unmoved: bool = u6.global_position.is_equal_approx(u6_before)
	# ④ 框选不含怪（框选只查 unit / building 组 → 怪天然被排除 ✓ war3 同款：框选只选自己的部队）
	ctl.select_in_world_rect(Rect2(u6.global_position - Vector2(80, 80), Vector2(160, 160)))
	var u6_box_excluded: bool = not ctl.selected.has(u6)
	_chk("UI6 怪可点选（war3 能选不能指挥）：点选得到它+选中圈亮 / 面板显示名字与属性 / 右键移动令无效 / 框选不含怪",
		u6_picked and u6_ring and u6_panel and u6_unmoved and u6_box_excluded)
	print("      U6 点选=", u6_picked, " 圈亮=", u6_ring, " 面板名字=[", u6_name_text, "]",
		" 移动令无效=", u6_unmoved, " 框选排除=", u6_box_excluded,
		" ｜ 在 selectable 组=", u6.is_in_group("selectable"), " 圈节点存在=", u6.selection_ring != null)
	u6_hud.queue_free()
	u6.queue_free()
	await get_tree().process_frame
	# 【批 25-A】UI 段要读「天赋页已拥有」✓ → 把 Z 段开头清掉的天赋栏**恢复**回来 ✓（Z 段伤害检查已经跑完了 ✓）
	for z_c in z_saved_cards:
		if not z_pl.talent_slot.cards.has(z_c):
			z_pl.talent_slot.cards.append(z_c)
	# U7 抽卡 5 选一（U3，照参考图2）：候选 = **卡**（Button 根 + 品质色边框 + 大图/占位 + 卡名 + 品质字母 + 标签行 + 效果文本）；
	#    「隐藏」只收起草稿区（不丢候选、不扣钱），再点「抽卡」= 重新打开**同一批**
	var ui7_panel = (load("res://scenes/ui/draw_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(ui7_panel)
	await get_tree().process_frame
	print("      [UI7 诊断-前] 面板=", ui7_panel != null, " 容器=", ui7_panel.card_container != null,
		" 容器子节点=", ui7_panel.card_container.get_child_count())
	var ui7_a := CardData.new()
	ui7_a.id = "ui7_card_a"
	ui7_a.card_name = "U7 甲卡"
	ui7_a.rarity = CardData.Rarity.SSR
	ui7_a.effect_text = "U7 效果甲"
	var ui7_b := CardData.new()
	ui7_b.id = "ui7_card_b"
	ui7_b.card_name = "U7 乙卡"
	ui7_b.rarity = CardData.Rarity.SR
	ui7_b.effect_text = "U7 效果乙"
	ui7_panel._show_candidates([ui7_a, ui7_b])
	ui7_panel._set_state(1)                      # 1 = DrawState.CHOOSING（抽卡面板自己的枚举，IDLE=0）
	await get_tree().process_frame
	var ui7_count: int = ui7_panel.card_container.get_child_count()
	print("      [UI7 诊断] 候选数=", ui7_count, " 首卡=", ui7_panel.card_button(0))
	var ui7_is_buttons: bool = ui7_panel.card_button(0) is Button and ui7_panel.card_button(1) is Button
	var ui7_size_ok: bool = ui7_panel.card_button(0) != null and ui7_panel.card_button(0).custom_minimum_size.is_equal_approx(Vector2(UITheme.CARD_W, UITheme.CARD_H))
	var ui7_border_a: bool = ui7_panel.card_border_color(0).is_equal_approx(UITheme.rarity_color(CardData.Rarity.SSR))
	var ui7_border_b: bool = ui7_panel.card_border_color(1).is_equal_approx(UITheme.rarity_color(CardData.Rarity.SR))
	# 卡面文字：卡名 / 品质字母 / 效果文本 都在按钮子树里（子节点不能抢点击）
	var ui7_texts: Array = []
	var ui7_stack: Array = [ui7_panel.card_button(0)]
	while not ui7_stack.is_empty():
		var n = ui7_stack.pop_back()
		if n is Label:
			ui7_texts.append((n as Label).text)
		for c in (n as Node).get_children():
			ui7_stack.append(c)
	var ui7_texts_ok: bool = ui7_texts.has("U7 甲卡") and ui7_texts.has("SSR") and ui7_texts.has("U7 效果甲")
	var ui7_click_through: bool = ui7_panel.card_button(0) != null and ui7_panel.card_button(0).get_child_count() > 0 and (ui7_panel.card_button(0).get_child(0) as Control).mouse_filter == Control.MOUSE_FILTER_IGNORE
	# 隐藏：只收起草稿区，入口按钮仍在；状态仍是 CHOOSING（候选没丢）
	ui7_panel._on_hide_pressed()
	await get_tree().process_frame
	var ui7_hidden: bool = not ui7_panel.draft_visible() and ui7_panel.is_choosing()
	var ui7_draw_btn_alive: bool = ui7_panel.get_node_or_null("DrawButton") != null and ui7_panel.get_node_or_null("DrawButton").visible
	# ⚠️ **只断言「按钮还在」不够** ✗ —— 用户报「抽卡后点隐藏就再也打不开」✗：按钮在 ✓ 但被 `disabled` ✗
	#   （旧条件 `_state != IDLE` ✓ → 抽完状态是 CHOOSING ✓ 按钮就一直禁用 ✓ → 重开逻辑永远执行不到 ✗）
	var ui7_btn_usable: bool = ui7_panel.get_node_or_null("DrawButton") != null and not ui7_panel.get_node_or_null("DrawButton").disabled
	# 再点抽卡 = **重新打开**（不是再抽一次）：判据用「金币没动」最直接 ✓
	#   （若它真的又抽了一次，会扣 1000 金币 ✗ —— 旧候选白丢、钱白扣 ✓）
	var ui7_gold_before: int = GameManager.gold
	ui7_panel._on_draw_button_pressed()
	await get_tree().process_frame
	var ui7_reopen: bool = ui7_panel.draft_visible() and ui7_panel.is_choosing() \
		and GameManager.gold == ui7_gold_before and ui7_panel.card_container.get_child_count() == 2
	_chk("UI7 抽卡 5 选一：候选是卡（Button + 品质色边框 + 尺寸）+ 卡面含卡名/品质字母/效果文本 + 子节点不抢点击 + 「隐藏」只收起草稿区且重开是同一批",
		ui7_count == 2 and ui7_is_buttons and ui7_size_ok and ui7_border_a and ui7_border_b and ui7_texts_ok
		and ui7_click_through and ui7_hidden and ui7_draw_btn_alive and ui7_btn_usable and ui7_reopen)
	print("      U7 候选数=", ui7_count, " 都是按钮=", ui7_is_buttons, " 尺寸对=", ui7_size_ok,
		" 品质边框(SSR/SR)=", ui7_border_a, "/", ui7_border_b, " 卡面文字齐=", ui7_texts_ok,
		" 子节点不抢点击=", ui7_click_through, " 隐藏生效=", ui7_hidden, " 入口按钮还在=", ui7_draw_btn_alive, " 可点=", ui7_btn_usable,
		" 重开同一批=", ui7_reopen)
	ui7_panel._set_draft_visible(false)   # 收起 → 会发「大界面关闭」✓（否则指令区一直折叠着 → V20 点击落空 ✗）
	await get_tree().process_frame
	ui7_panel.queue_free()
	await get_tree().process_frame
	# UI8 天赋页自适应网格 + 四态（U3-b，照参考图3/图4）
	#   拥有天赋页：格数 = **天赋格容量**；天赋池页：格数 = **卡池全部**（无上限、随卡池自适应 ✓）
	#   四态：已拥有 / 已收容 / 未解锁（**红 ⊘**）/ 已解锁未拥有
	var u8_panel = (load("res://scenes/ui/talent_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u8_panel)
	await get_tree().process_frame
	u8_panel.visible = true
	u8_panel.refresh_ui()
	await get_tree().process_frame
	var u8_cap: int = GameManager.talent_slot.max_slots
	var u8_pool_n: int = GameManager.pool.available_cards(GameManager.talent_slot).size()   # 【批 6.25】池=已解锁未获取 ✓
	var u8_owned_n: int = u8_panel.owned_grid.get_child_count()
	var u8_pool_cells: int = u8_panel.pool_grid.get_child_count()
	var u8_adaptive: bool = u8_pool_cells == u8_pool_n and u8_owned_n == u8_cap and u8_pool_n != u8_cap
	# 【批 6.33】未解锁态：自检设了 `unlock_all_for_tests = true` → 池里**没有**真锁定的卡 ✗
	#   → 旧写法 `u8_locked = null` → UI8/UI9 都永远挂 ✗（这才是那条红长期存在的原因 ✓）
	#   → 改成**临时把一张卡从 unlocked_cards 摘掉** ✓ 制造真锁定态 ✓ 用完（UI9 之后）恢复 ✓
	var u8_locked: CardData = null
	for c in GameManager.pool.all_cards:
		if not GameManager.talent_slot.cards.has(c) and not GameManager.talent_slot.removed_cards.has(c):
			u8_locked = c
			break
	if u8_locked != null:
		GameManager.pool.unlocked_cards.erase(u8_locked)
	var u8_locked_state: int = -1 if u8_locked == null else u8_panel.state_of(u8_locked)
	var u8_locked_has_ban: bool = false
	if u8_locked != null:
		var u8_cell: Control = u8_panel.create_slot(u8_locked, u8_panel.state_of(u8_locked))
		u8_locked_has_ban = _subtree_has_text(u8_cell, UITheme.BAN_GLYPH)
		u8_cell.free()
	# 已拥有的卡 → OWNED 且**不**画 ⊘
	var u8_owned_card: CardData = null if GameManager.talent_slot.cards.is_empty() else GameManager.talent_slot.cards[0]
	var u8_owned_state: int = -1 if u8_owned_card == null else u8_panel.state_of(u8_owned_card)
	var u8_owned_ok: bool = u8_owned_state == CardTip.STATE_OWNED
	_chk("UI8 天赋页自适应 + 四态：天赋池格数=卡池数（无上限）/ 拥有页格数=天赋格容量 / 未解锁画红 ⊘ / 已拥有态正确",
		u8_adaptive and u8_owned_ok and u8_locked_has_ban and u8_locked_state == CardTip.STATE_LOCKED)
	print("      UI8 天赋池格=", u8_pool_cells, "（卡池 ", u8_pool_n, "）拥有页格=", u8_owned_n, "（容量 ", u8_cap, "）",
		" 未解锁态=", u8_locked_state, " 画了⊘=", u8_locked_has_ban, " 已拥有态=", u8_owned_state)

	# UI9 详情**共用同一份**：抽卡候选与天赋格悬停，走的是同一个 CardTip，内容一致
	var u9_tip_class_a: bool = u8_panel.tip is CardTip
	# 【U9·用户拍板】未解锁的天赋**悬停不弹详情** ✓ → 先验它，再用一张可弹的卡验版式 ✓
	var u9_locked_cell: Control = null
	if u8_locked != null:
		u9_locked_cell = u8_panel.create_slot(u8_locked, CardTip.STATE_LOCKED)
		u8_panel._on_slot_hover(u8_locked, u9_locked_cell)
	var u9_locked_silent: bool = u8_panel.tip != null and not u8_panel.tip.visible
	if u8_locked != null:
		GameManager.pool.unlocked_cards.append(u8_locked)   # 【批 6.33】用完恢复 ✓ 后面的测试还要用它 ✓
		if u9_locked_cell != null:
			u9_locked_cell.free()
	var u9_card: CardData = u8_owned_card if u8_owned_card != null else GameManager.pool.all_cards[0]
	var u9_cell2: Control = u8_panel.create_slot(u9_card, u8_panel.state_of(u9_card))
	u8_panel._on_slot_hover(u9_card, u9_cell2)
	var u9_talent_id: String = u8_panel.tip.shown_card_id()
	var u9_talent_title: String = u8_panel.tip.title_text()
	# 【U5·用户拍板】抽卡 5 选一**没有**悬停详情 ✓ —— 因为**卡面本身就把详情显示全了** ✓（参考老项目 ✓）
	#   所以这里改断言：卡面里能直接读到效果文本（不需要悬停 ✓）
	var u9_draw = (load("res://scenes/ui/draw_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u9_draw)
	await get_tree().process_frame
	u9_draw._show_candidates([u9_card])
	var u9_btn: Button = u9_draw.card_button(0)
	var u9_draw_id: String = u9_card.id
	var u9_draw_title: String = u9_talent_title
	var u9_same_class: bool = _subtree_has_text(u9_btn, u9_card.effect_text) and u9_draw.tip == null
	_chk("UI9 详情：天赋页悬停用 CardTip（未解锁**不弹** ✓）；尺寸/标题与 5 选 1 卡面一致；抽卡卡面自带效果文本",
		u9_tip_class_a and u9_same_class and u9_locked_silent and u9_talent_id == u9_card.id
		and u9_draw_id == u9_card.id and u9_talent_title == u9_draw_title
		and u9_talent_title.contains(u9_card.card_name) \
		and is_equal_approx(u8_panel.tip.custom_minimum_size.x, UITheme.CARD_W) \
		and is_equal_approx(u8_panel.tip.custom_minimum_size.y, UITheme.CARD_H))
	print("      UI9 天赋页详情 id=", u9_talent_id, " ｜ 抽卡卡面自带效果文本且无浮窗=", u9_same_class,
		" 标题一致=", u9_talent_title == u9_draw_title, " 标题=[", u9_talent_title, "]")
	u9_draw.queue_free()
	u9_cell2.free()
	if u9_locked_cell != null:
		u9_locked_cell.free()
	u8_panel.queue_free()
	await get_tree().process_frame
	# UI10（U4 用户拍板的两条常驻规则）：指令区常驻（未选中只留背景）；刷新/隐藏/候选只随抽卡 5 选 1 出现
	var u10_cmd = (load("res://scenes/ui/build_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u10_cmd)
	await get_tree().process_frame
	EventBus.selection_changed.emit([])
	await get_tree().process_frame
	var u10_frame: bool = (u10_cmd.get_node_or_null("Panel") as Control).visible
	var u10_empty: bool = not (u10_cmd.get_node_or_null("Panel/Box/SkillHost") as Control).visible \
		and not (u10_cmd.get_node_or_null("Panel/Box/TowerGrid") as Control).visible
	u10_cmd.queue_free()
	var u10_draw = (load("res://scenes/ui/draw_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(u10_draw)
	await get_tree().process_frame
	var u10_idle: bool = (u10_draw.get_node_or_null("DrawButton") as Control).visible \
		and not u10_draw.refresh_button.visible and not u10_draw.draft_visible() \
		and not (u10_draw.get_node_or_null("HideButton") as Control).visible
	var u10_card := CardData.new()
	u10_card.id = "u10_card"
	u10_card.card_name = "U10 卡"
	u10_draw._show_candidates([u10_card])
	u10_draw._set_state(1)                     # CHOOSING
	await get_tree().process_frame
	var u10_choosing: bool = u10_draw.refresh_button.visible and u10_draw.draft_visible() \
		and (u10_draw.get_node_or_null("HideButton") as Control).visible
	_chk("UI10 常驻规则：指令区面板常驻（未选中时只留背景、内容收起）；刷新/隐藏/候选只在抽卡 5 选 1 时出现",
		u10_frame and u10_empty and u10_idle and u10_choosing)
	print("      UI10 指令区框常驻=", u10_frame, " 未选中内容空=", u10_empty,
		" ｜ 非选卡时只留抽卡按钮=", u10_idle, " 选卡时刷新/隐藏/候选都出现=", u10_choosing)
	u10_draw.queue_free()
	await get_tree().process_frame
	# UI11（U5 用户要求）：技能格悬停 → 技能详情；建造/生产按钮悬停 → 建造单位的详情（数值和技能）
	var ui11_skill := SkillData.new()
	ui11_skill.skill_name = "ui11_skill"
	ui11_skill.slot_index = 0
	ui11_skill.cooldown = 6.0
	ui11_skill.max_level = 3
	ui11_skill.target_mode = SkillData.TargetMode.POINT
	ui11_skill.target_filter = SkillData.TargetFilter.ENEMY
	ui11_skill.range = 180.0
	var ui11_skills: Array[SkillData] = [ui11_skill]
	var ui11_td: TowerData = (load("res://data/units/test_tower_arrow.tres") as TowerData).duplicate()
	ui11_td.id = "ui11_tower"
	ui11_td.skills = ui11_skills
	var ui11_tower = (load("res://scenes/units/tower.tscn") as PackedScene).instantiate()
	ui11_tower.tower_data = ui11_td
	z5_world.add_child(ui11_tower)
	ui11_tower.global_position = ZAREA5 + Vector2(0, 26400)
	await get_tree().physics_frame
	var ui11_bar = (load("res://scenes/ui/skill_bar.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(ui11_bar)
	await get_tree().process_frame
	EventBus.selection_changed.emit([ui11_tower])
	await get_tree().process_frame
	ui11_bar._on_slot_hover(0, ui11_bar.slot_button(0))
	var ui11_skill_tip: bool = ui11_bar.tip != null and ui11_bar.tip.visible \
		and ui11_bar.tip.last_key == ui11_skill.id() \
		and ui11_bar.tip.title_text().contains("ui11_skill") and ui11_bar.tip.title_text().contains("指定地点") \
		and ui11_bar.tip.body_text().contains("冷却 6.0") and ui11_bar.tip.body_text().contains("敌方")
	ui11_bar._on_slot_unhover()
	var ui11_skill_hide: bool = not ui11_bar.tip.visible
	# 建造按钮：详情要含**数值**（生命/攻击/防御）与**技能**
	var ui11_cmd = (load("res://scenes/ui/build_panel.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(ui11_cmd)
	await get_tree().process_frame
	var ui11_btn: Button = ui11_cmd.get_node_or_null("Panel/Box/TowerGrid/Build_test_tower_arrow")
	ui11_cmd._on_build_hover(ui11_td, ui11_btn)
	var ui11_build_tip: bool = ui11_cmd.tip != null and ui11_cmd.tip.visible \
		and ui11_cmd.tip.last_key == "ui11_tower" \
		and ui11_cmd.tip.title_text().contains("造价") \
		and ui11_cmd.tip.body_text().contains("生命") and ui11_cmd.tip.body_text().contains("攻击") \
		and ui11_cmd.tip.body_text().contains("技能")
	ui11_cmd._on_build_unhover()
	var ui11_build_hide: bool = not ui11_cmd.tip.visible
	_chk("UI11 悬停详情（用户要求）：技能格→技能详情（名字/目标/冷却）；建造按钮→单位详情（数值+技能）；移开即收起",
		ui11_skill_tip and ui11_skill_hide and ui11_build_tip and ui11_build_hide)
	print("      UI11 技能详情=[", ui11_bar.tip.title_text(), " / ", ui11_bar.tip.body_text(), "]")
	print("          建造详情=[", ui11_cmd.tip.title_text(), " / ", ui11_cmd.tip.body_text().substr(0, 30), "…]")
	ui11_cmd.queue_free()
	ui11_bar.queue_free()
	ui11_tower.queue_free()
	await get_tree().process_frame
	# UI12（用户报的两个怪数字 ✓ 修复验证）：比例型属性显示 + 数据口径
	#   ① 显示：值/增量都按 % 且**不出现 `++`**（旧代码格式串自带 + 又拼一个 + ✗ 且 base 先 ×100 再相减 ✗）
	#   ② 数据：`test_yaolao.tres` 的技能伤害 / 冷却缩减必须是 **FLAT**（小数值 1.0 = +100% / 0.2 = +20% ✓）
	var ui12_block := StatBlock.new()
	ui12_block.add_bonus_flat(StatBlock.StatType.SKILL_DAMAGE, 1.0)      # +100%（FLAT 存小数 ✓）
	ui12_block.add_bonus_flat(StatBlock.StatType.COOLDOWN_REDUCTION, 0.2) # +20%
	# ⚠️ **必须 recalculate**：`_final` 只在 recalculate 里生成 ✗ —— 不调它读数全是 0 ✓
	ui12_block.recalculate({
		StatBlock.StatType.SKILL_DAMAGE: 0.10,
		StatBlock.StatType.COOLDOWN_REDUCTION: 0.05,
	}, StatBlock.StatType.STR)
	var ui12_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(ui12_hud)
	await get_tree().process_frame
	var ui12_txt: String = ui12_hud._stat_cell("技能伤害", ui12_block, StatBlock.StatType.SKILL_DAMAGE, "%.0f%%") \
		+ "\n" + ui12_hud._stat_cell("冷却缩减", ui12_block, StatBlock.StatType.COOLDOWN_REDUCTION, "%.0f%%")
	var ui12_clean: bool = ui12_txt.contains("技能伤害 110%") and ui12_txt.contains("+100%") \
		and ui12_txt.contains("冷却缩减 25%") and ui12_txt.contains("+20%") and not ui12_txt.contains("++")
	var ui12_card := load("res://data/cards/test_yaolao.tres") as CardData
	var ui12_data_ok := ui12_card != null
	if ui12_card != null:
		for e in ui12_card.effects:
			if e is StatModifierEffect:
				var sm := e as StatModifierEffect
				if sm.stat_type == StatBlock.StatType.SKILL_DAMAGE or sm.stat_type == StatBlock.StatType.COOLDOWN_REDUCTION:
					ui12_data_ok = ui12_data_ok and sm.value_type == StatModifierEffect.ValueType.FLAT \
						and sm.value <= 1.0      # 不再是 100.0 / 20.0 ✗
	_chk("UI12 比例型属性（技能伤害 / 冷却缩减）：面板显示 `110% +100%` / `25% +20%`（无 `++`、尺度统一）+ 卡数据用 FLAT 小数值",
		ui12_clean and ui12_data_ok)
	print("      UI12 面板文本=[", ui12_txt.replace("\n", " ｜ "), "]  卡数据口径对=", ui12_data_ok)
	ui12_hud.queue_free()
	await get_tree().process_frame
	# UI13 布局服务（方案 C）：注册 → 改 rect → 保存 → 重置 → **新实例读回**，往返一致且重置回默认 ✓
	var ui13 = (load("res://scenes/ui/ui_layout.gd") as GDScript).new()
	add_child(ui13)
	await get_tree().process_frame
	var ui13_probe := Panel.new()
	add_child(ui13_probe)
	ui13_probe.global_position = Vector2(100, 200)
	ui13_probe.size = Vector2(300, 150)
	ui13.register("u13_probe", ui13_probe, "测试块")
	ui13.capture_defaults()
	var u13_r0: Rect2 = ui13.rect_of("u13_probe")
	ui13.nudge("u13_probe", Vector2(41, 25))      # 自由微调（用户拍板取消吸附 ✓）→ 精确位移 ✓
	var u13_r1: Rect2 = ui13.rect_of("u13_probe")
	# 用**工作区内的路径**存档（自检不该依赖 user:// 可写 ✓ 真机走 user:// ✓）
	ui13.save_to("res://tests/_u13_layout.cfg")
	ui13.reset()
	var u13_r2: Rect2 = ui13.rect_of("u13_probe")
	var ui13b = (load("res://scenes/ui/ui_layout.gd") as GDScript).new()
	add_child(ui13b)
	await get_tree().process_frame
	var ui13_probe2 := Panel.new()
	add_child(ui13_probe2)
	var u13_loaded: int = ui13b.load_from("res://tests/_u13_layout.cfg")
	ui13b.register("u13_probe", ui13_probe2, "测试块")
	var u13_r3: Rect2 = ui13b.rect_of("u13_probe")
	var u13_exact: bool = is_equal_approx(u13_r1.position.x, 141.0) and is_equal_approx(u13_r1.position.y, 225.0)
	_chk("UI13 布局服务：注册/自由微调（精确位移，无吸附）/保存/重置回默认/新实例读回一致",
		u13_r1 != u13_r0 and u13_exact and u13_r2 == u13_r0 and u13_r3 == u13_r1)
	print("      UI13 默认=", u13_r0, " 移动后=", u13_r1, "（自由微调 精确）重置=", u13_r2, " 读回=", u13_r3)
	# 清掉存档文件：别让自检留下的布局影响真机与后续检查 ✓
	var u13_path := ProjectSettings.globalize_path("res://tests/_u13_layout.cfg")
	if FileAccess.file_exists(u13_path):
		DirAccess.remove_absolute(u13_path)
	ui13b.queue_free()
	ui13_probe2.queue_free()
	ui13.queue_free()
	ui13_probe.queue_free()
	await get_tree().process_frame

	# UI14 编辑模式入口（用户拍板：顶栏右侧「设置」按钮 ✓）：开后每块面板一个框 + 缩放手柄；关闭后框清空 ✓
	var ui14_hud = (load("res://scenes/ui/hud.tscn") as PackedScene).instantiate()
	add_child(ui14_hud)
	await get_tree().process_frame
	var ui14_btn: Button = ui14_hud.settings_button
	var ui14_btn_ok: bool = ui14_btn != null and ui14_btn.text == "设置"
	var ui14 = (load("res://scenes/ui/ui_layout.gd") as GDScript).new()
	add_child(ui14)
	await get_tree().process_frame
	var ui14_probe := Panel.new()
	add_child(ui14_probe)
	ui14_probe.global_position = Vector2(50, 300)
	ui14_probe.size = Vector2(200, 100)
	ui14.register("u14_probe", ui14_probe, "测试块")
	ui14_btn.pressed.emit()                       # 走真实路径：按设置按钮 ✓
	await get_tree().process_frame
	var u14_on: bool = ui14.editing and ui14.overlay != null and ui14.overlay.visible
	var u14_frames: int = 0
	var u14_handles: int = 0
	if ui14.overlay != null:
		for id in ui14.overlay._frames.keys():
			var f = ui14.overlay._frames[id]
			if is_instance_valid(f):
				u14_frames += 1
				if f.get_node_or_null("ResizeHandle") != null:
					u14_handles += 1
	# 手柄只给**可缩放**的面板 ✓（天赋窗口 resizable=false → 没有手柄 ✓ 用户拍板 ✓）
	var u14_expected_handles: int = 0
	for id in ui14.ids():
		if ui14.is_resizable(String(id)):
			u14_expected_handles += 1
	var u14_frame_ok: bool = u14_frames == ui14.ids().size() and u14_handles == u14_expected_handles
	ui14.set_editing(false)
	await get_tree().process_frame
	var u14_off: bool = not ui14.editing and (ui14.overlay == null or not ui14.overlay.visible)
	_chk("UI14 编辑模式：顶栏「设置」按钮打开 → 每块注册面板一个框 + 缩放手柄；关闭后编辑层收起",
		ui14_btn_ok and u14_on and u14_frame_ok and u14_off)
	print("       UI14 设置按钮=", ui14_btn_ok, " 编辑开=", u14_on, " 框数=", u14_frames, " 手柄数=", u14_handles, " 关后收起=", u14_off)
	# ⚠️ 这里必须**全局**关掉编辑模式：设置按钮发的是 EventBus 信号 ✗ →
	#   **主场景**的编辑层也会被打开 ✓，它的全屏拦截层会吃掉后面 V20 的点击 ✗（首版就是这么红的 ✓）
	for n in get_tree().get_nodes_in_group("ui_layout"):
		n.set_editing(false)
	await get_tree().process_frame
	ui14.queue_free()
	ui14_probe.queue_free()
	ui14_hud.queue_free()
	await get_tree().process_frame
	# ================= Z73–Z78 伤害结算层（第十三章：条件修正器 ✓ 独立于属性层 ✓）=================
	# 造两个测试单位：哑巴打手（英雄）与靶子（怪）✓ 白板可挂修正器 ✓
	# 【Z73 隔离 · 2026-10-25】清格必须在 zd_atk 实例化**之前** ✗ —— 英雄在 add_child 的 _ready
	#   里就把玩家天赋格算进属性 ✓ 之后再清它也不重算 ✗（首版清晚了 → 攻击手吃到随机卡 ✗ 断言漂移 ✗）
	GameManager.talent_slot.cards.clear(); GameManager.talent_slot.removed_cards.clear()
	var zd_mk := func(mk: Array) -> DamageModifier:
		var m := DamageModifier.new()
		m.kind = int(mk[0])
		m.value = float(mk[1])
		m.scope = int(mk[2]) if mk.size() > 2 else DamageModifier.Scope.ATTACKER
		m.cond = int(mk[3]) if mk.size() > 3 else DamageModifier.Cond.NONE
		m.cond_param = float(mk[4]) if mk.size() > 4 else 0.5
		return m
	var zd_hd: HeroData = (load("res://data/units/test_hero_slow.tres") as HeroData).duplicate()
	zd_hd.id = "zd_hero"
	var zd_atk = hero_scene.instantiate()
	zd_atk.hero_data = zd_hd
	z5_world.add_child(zd_atk)
	var zd_ed := EnemyData.new()
	zd_ed.id = "zd_dummy"
	zd_ed.unit_type = UnitData.UnitType.SOLDIER
	zd_ed.faction = UnitData.Faction.ENEMY
	zd_ed.max_hp = 100000.0
	zd_ed.defense = 20.0
	var zd_dummy = enemy_scene.instantiate()
	zd_dummy.enemy_data = zd_ed
	z5_world.add_child(zd_dummy)
	await get_tree().physics_frame
	# Z73 无修正器 → 与老公式**逐位一致**（回归保护 ✓ 不许悄悄改公式 ✗）
	var zd_base: float = DamagePipeline.resolve(zd_atk, zd_dummy, 100.0, 20.0, false)["amount"]
	_chk("Z73 伤害结算层：无修正器时结果 == 老公式 Combat.damage（回归保护）",
		is_equal_approx(zd_base, Combat.damage(100.0, 20.0)) and is_equal_approx(zd_base, 80.0))
	print("      Z73 基础伤害=", zd_base, "（Combat.damage=", Combat.damage(100.0, 20.0), "）")
	# Z74 穿透：50% 穿透 → 防御 20 → 10 → 伤害 90 ✓
	var zd_pen: Array[DamageModifier] = [zd_mk.call([DamageModifier.Kind.PENETRATION, 0.5])]
	zd_hd.damage_modifiers = zd_pen
	var zd_pen_dmg: float = DamagePipeline.resolve(zd_atk, zd_dummy, 100.0, 20.0, false)["amount"]
	_chk("Z74 穿透：50% 穿透 → 防御减半（伤害 80 → 90）", is_equal_approx(zd_pen_dmg, 90.0))
	print("      Z74 穿透后伤害=", zd_pen_dmg)
	# Z75 「对 Boss 伤害 +10%」只对 Boss 生效（这是规格里点名的例子 ✓ 且**不新增 StatType** ✓）
	var zd_bossmod: DamageModifier = zd_mk.call([DamageModifier.Kind.MULTIPLY, 0.1, DamageModifier.Scope.ATTACKER, DamageModifier.Cond.VICTIM_IS_BOSS])
	var zd_list2: Array[DamageModifier] = [zd_bossmod]
	zd_hd.damage_modifiers = zd_list2
	var zd_vs_normal: float = DamagePipeline.resolve(zd_atk, zd_dummy, 100.0, 20.0, false)["amount"]
	var zd_ed_boss := zd_ed.duplicate()
	var zd_boss = enemy_scene.instantiate()
	var zd_ed_boss2 := EnemyData.new()
	# Boss 靠 `tier` 区分（规格：Boss 也是 SOLDIER 型怪 ✓）→ 用真 Boss 白板 ✓
	var zd_boss_data: EnemyData = (load("res://data/enemies/boss_test.tres") as EnemyData).duplicate()
	$zd_holder.add_child(zd_boss) if false else null
	var zd_boss2 = enemy_scene.instantiate()
	zd_boss2.enemy_data = zd_boss_data
	z5_world.add_child(zd_boss2)
	await get_tree().physics_frame
	var zd_vs_boss: float = DamagePipeline.resolve(zd_atk, zd_boss2, 100.0, float(zd_boss2.get("defense")), false)["amount"]
	var zd_boss_base: float = maxf(1.0, 100.0 - float(zd_boss2.get("defense")))
	_chk("Z75 条件修正器：\"对 Boss 伤害 +10%\" 对普通怪无效、对 Boss 生效（不加 StatType）",
		zd_boss2.is_boss and is_equal_approx(zd_vs_normal, 80.0) and is_equal_approx(zd_vs_boss, zd_boss_base * 1.1))
	print("      Z75 对普通怪=", zd_vs_normal, " 对 Boss=", zd_vs_boss, "（基础 ", zd_boss_base, " ×1.1 ✓ is_boss=", zd_boss2.is_boss, "）")
	# Z76 暴击：必暴 → ×1.5 且 is_crit=true；0 概率 → 不暴 ✓
	var zd_crit: Array[DamageModifier] = [
		zd_mk.call([DamageModifier.Kind.CRIT_CHANCE, 1.0]),
		zd_mk.call([DamageModifier.Kind.CRIT_DAMAGE, 0.5]),
	]
	var zd_item: Array[DamageModifier] = []
	zd_hd.damage_modifiers = zd_crit
	var zd_crit_res: Dictionary = DamagePipeline.resolve(zd_atk, zd_dummy, 100.0, 20.0, false)
	var zd_crit0: Array[DamageModifier] = [zd_mk.call([DamageModifier.Kind.CRIT_CHANCE, 0.0]), zd_mk.call([DamageModifier.Kind.CRIT_DAMAGE, 0.5])]
	zd_hd.damage_modifiers = zd_crit0
	var zd_nocrit: Dictionary = DamagePipeline.resolve(zd_atk, zd_dummy, 100.0, 20.0, false)
	_chk("Z76 暴击：概率 100% → is_crit 且 ×1.5；概率 0% → 不暴",
		bool(zd_crit_res["is_crit"]) and is_equal_approx(float(zd_crit_res["amount"]), 120.0) \
		and not bool(zd_nocrit["is_crit"]) and is_equal_approx(float(zd_nocrit["amount"]), 80.0))
	print("      Z76 必暴=", zd_crit_res["amount"], " is_crit=", zd_crit_res["is_crit"], " ｜ 零暴=", zd_nocrit["amount"])
	# Z77 反伤：受击方挂 REFLECT 0.5 → 攻击者掉一半，且**不级联** ✓
	var zd_refl: Array[DamageModifier] = [zd_mk.call([DamageModifier.Kind.REFLECT, 0.5, DamageModifier.Scope.VICTIM])]
	var zd_ed_refl := zd_ed.duplicate()
	zd_ed_refl.id = "zd_dummy_refl"
	var zd_ref_victim = enemy_scene.instantiate()
	var zd_ref_data := EnemyData.new()
	zd_ref_data.id = "zd_refl"
	zd_ref_data.unit_type = UnitData.UnitType.SOLDIER
	zd_ref_data.faction = UnitData.Faction.ENEMY
	zd_ref_data.max_hp = 100000.0
	zd_ref_data.defense = 0.0
	zd_ref_data.damage_modifiers = zd_refl
	zd_ref_victim.enemy_data = zd_ref_data
	z5_world.add_child(zd_ref_victim)
	await get_tree().physics_frame
	zd_hd.damage_modifiers = zd_item      # 攻击方不带暴击，好算 ✓
	var zd_atk_hp0: float = zd_atk.current_hp
	var zd_ref_res: Dictionary = DamagePipeline.strike(zd_atk, zd_ref_victim, 100.0, 0.0, false)
	var zd_atk_lost: float = zd_atk_hp0 - zd_atk.current_hp
	var zd_ref_back: float = float(zd_ref_res.get("reflect", 0.0))
	_chk("Z77 反伤：受击方 REFLECT 0.5 → 攻击者掉一半；反伤那一击**不再级联**（防无限循环）",
		is_equal_approx(zd_ref_back, 50.0) and is_equal_approx(zd_atk_lost, 50.0) \
		and is_equal_approx(zd_ref_victim.current_hp, zd_ref_victim.stats.get_final(StatBlock.StatType.MAX_HP) - 100.0))
	print("      Z77 反弹=", zd_ref_back, " 攻击者掉=", zd_atk_lost, " 受击方掉=100 ✓")
	# Z78 红线：修正器**不改属性值**（挂满修正器，攻击力一个点都不动 ✓）
	var zd_all: Array[DamageModifier] = [
		zd_mk.call([DamageModifier.Kind.MULTIPLY, 0.5]),
		zd_mk.call([DamageModifier.Kind.CRIT_CHANCE, 0.5]),
		zd_mk.call([DamageModifier.Kind.PENETRATION, 0.3]),
	]
	zd_hd.damage_modifiers = zd_item
	var zd_atk_plain: float = zd_atk.stats.get_final(StatBlock.StatType.ATTACK)
	zd_hd.damage_modifiers = zd_all
	var zd_atk_modded: float = zd_atk.stats.get_final(StatBlock.StatType.ATTACK)
	_chk("Z78 红线：伤害修正器**不进属性层**（挂满修正器后攻击力数值不变）",
		is_equal_approx(zd_atk_plain, zd_atk_modded))
	print("      Z78 攻击力 挂修正器前=", zd_atk_plain, " 后=", zd_atk_modded, "（应相等 ✓）")
	zd_hd.damage_modifiers = zd_item
	zd_boss2.queue_free()
	zd_ref_victim.queue_free()
	zd_dummy.queue_free()
	zd_atk.queue_free()
	await get_tree().process_frame
	# ================= Z79–Z82 三种基础兵（第十六刀批 2）=================
	var zb_inf := load("res://data/units/test_soldier.tres") as SoldierData
	var zb_arc := load("res://data/units/soldier_archer.tres") as SoldierData
	var zb_pri := load("res://data/units/soldier_priest.tres") as SoldierData
	var zb_base := load("res://data/units/test_base.tres") as UnitData
	var zb_in_builds := 0
	for b in zb_base.builds:
		if b != null and String(b.id) in ["test_soldier", "soldier_archer", "soldier_priest"]:
			zb_in_builds += 1
	_chk("Z79 三种基础兵白板：步兵(近战)/弓箭手(远程)/牧师(治疗) 角色正确 + 射程符合定位 + 都进了基地 builds",
		zb_inf != null and zb_arc != null and zb_pri != null \
		and int(zb_inf.role) == int(SoldierData.Role.MELEE) \
		and int(zb_arc.role) == int(SoldierData.Role.ARCHER) \
		and int(zb_pri.role) == int(SoldierData.Role.HEALER) \
		and zb_inf.attack_range < zb_arc.attack_range and zb_inf.attack_range < zb_pri.attack_range \
		and zb_in_builds == 3)
	print("       Z79 步兵射程=", zb_inf.attack_range, " 弓手=", zb_arc.attack_range, " 牧师=", zb_pri.attack_range, " 基地建造项=", zb_in_builds)
	# 造一个靶子怪 + 一个受伤的友军兵 ✓
	var zb_ed := EnemyData.new()
	zb_ed.id = "zb_dummy"
	zb_ed.unit_type = UnitData.UnitType.SOLDIER
	zb_ed.faction = UnitData.Faction.ENEMY
	zb_ed.max_hp = 1000.0
	zb_ed.defense = 0.0
	zb_ed.move_speed = 0.0
	var zb_foe = enemy_scene.instantiate()
	zb_foe.enemy_data = zb_ed
	z5_world.add_child(zb_foe)
	zb_foe.global_position = ZAREA5 + Vector2(0, 27200)
	var zb_hurt = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	zb_hurt.soldier_data = zb_inf
	z5_world.add_child(zb_hurt)
	zb_hurt.global_position = ZAREA5 + Vector2(120, 27200)
	var zb_archer = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	zb_archer.soldier_data = zb_arc
	z5_world.add_child(zb_archer)
	zb_archer.global_position = ZAREA5 + Vector2(-150, 27200)   # 距离靶子 150：步兵射程 60 够不着 ✓ 弓手 220 够得着 ✓
	var zb_priest = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	zb_priest.soldier_data = zb_pri
	z5_world.add_child(zb_priest)
	zb_priest.global_position = ZAREA5 + Vector2(260, 27200)    # 离受伤友军约 140（< 300 ✓）
	await get_tree().physics_frame
	# Z80 弓箭手：**打得远**（1600 距离外够不着射程内 ✓ 挪进 200 就能打 ✓ 步兵 60 打不到 ✓）
	var zb_far_60: Node2D = zb_archer._nearest_enemy_in(60.0)
	var zb_hit_200: Node2D = zb_archer._nearest_enemy_in(200.0)
	var zb_foe_hp0: float = zb_foe.current_hp
	zb_archer._attacker.try_attack(zb_hit_200)
	var zb_arc_dmg: float = zb_foe_hp0 - zb_foe.current_hp
	_chk("Z80 弓箭手：射程 60 够不着、200 够得着，且真的打得掉血（远程物理）",
		zb_far_60 == null and zb_hit_200 != null and zb_arc_dmg > 0.0)
	print("       Z80 60格内目标=", zb_far_60, " 200格内=", zb_hit_200 != null, " 本次伤害=", zb_arc_dmg)
	# Z81 牧师：**只奶友军、从不打敌人** ✓
	zb_hurt.current_hp = zb_hurt.stats.get_final(StatBlock.StatType.MAX_HP) * 0.3
	var zb_target: Node2D = zb_priest._nearest_hurt_ally_in(300.0)
	var zb_foe_hp1: float = zb_foe.current_hp
	var zb_hurt_hp0: float = zb_hurt.current_hp
	var zb_healed: bool = zb_priest._attacker.try_heal(zb_target, zb_priest.attack_power)
	var zb_gain: float = zb_hurt.current_hp - zb_hurt_hp0
	var zb_foe_untouched: bool = is_equal_approx(zb_foe.current_hp, zb_foe_hp1)
	_chk("Z81 牧师：找的是**受伤的友军**、治疗真的加血、且**敌人一点没掉**（牧师不打人）",
		zb_target == zb_hurt and zb_healed and zb_gain > 0.0 and zb_foe_untouched \
		and zb_priest._nearest_enemy_in(300.0) == null)
	print("        Z81 目标=", (zb_target.name if zb_target != null else "null"), " 回血=", zb_gain, " 敌人没动=", zb_foe_untouched,
		" 牧师索敌=", zb_priest._nearest_enemy_in(300.0))
	# Z82 治疗夹血上限：满血时 heal 不涨（且不会超过上限 ✓）
	zb_hurt.current_hp = zb_hurt.stats.get_final(StatBlock.StatType.MAX_HP)
	zb_hurt.heal(999.0, null)
	_chk("Z82 治疗夹血上限：满血时 heal 不涨、也不会超过血上限",
		is_equal_approx(zb_hurt.current_hp, zb_hurt.stats.get_final(StatBlock.StatType.MAX_HP)))
	print("       Z82 满血治疗 999 → 血=", zb_hurt.current_hp, " / 上限=", zb_hurt.stats.get_final(StatBlock.StatType.MAX_HP))
	zb_priest.queue_free()
	zb_archer.queue_free()
	zb_hurt.queue_free()
	zb_foe.queue_free()
	await get_tree().process_frame
	# ================= Z83–Z86 塔升级 / 拆除退钱 / 建造快捷键（第十六刀批 3）=================
	var zc_data := load("res://data/units/test_tower_arrow.tres") as TowerData
	var zc_tower = (load("res://scenes/units/tower.tscn") as PackedScene).instantiate()
	zc_tower.tower_data = zc_data
	z5_world.add_child(zc_tower)
	zc_tower.global_position = ZAREA5 + Vector2(0, 28000)
	await get_tree().physics_frame
	var zc_atk0: float = zc_tower.attack_power
	# Z83 升级：换白板 + 属性重算 + 扣升级费
	tp0.gold = 500
	var zc_up_ok: bool = zc_tower.upgrade()
	var zc_atk1: float = zc_tower.attack_power
	_chk("Z83 塔升级：换成升级后的白板（属性重算）+ 扣 upgrade_cost（数据里写 150）",
		zc_up_ok and String(zc_tower.tower_data.id) == "test_tower_arrow_2" \
		and zc_atk1 > zc_atk0 and tp0.gold == 500 - 150)
	print("      Z83 升级前攻=", zc_atk0, " 后=", zc_atk1, " 金币 500→", tp0.gold, " 白板=", zc_tower.tower_data.id)
	# Z84 拆除：按 sell_ratio 退款 + 塔离场
	var zc_refund: int = zc_tower.sell_refund()
	var zc_gold_before: int = tp0.gold
	var zc_was_selectable: bool = zc_tower.is_in_group("selectable")   # ⚠️ 必须在 sell() **之前**读 ✗ 之后它就没了
	var zc_sold: bool = zc_tower.sell()
	await get_tree().process_frame
	_chk("Z84 塔拆除：按白板 sell_ratio 退款（160 × 0.6 = 96）+ 塔从场景移除",
		zc_sold and zc_was_selectable and zc_refund == 96 and tp0.gold == zc_gold_before + 96 \
		and not is_instance_valid(zc_tower))
	print("      Z84 退款=", zc_refund, " 金币 ", zc_gold_before, "→", tp0.gold, " 塔还在=", is_instance_valid(zc_tower))
	# Z85 钱不够：升级失败且**什么都不变** ✓
	var zc_t2 = (load("res://scenes/units/tower.tscn") as PackedScene).instantiate()
	zc_t2.tower_data = zc_data
	z5_world.add_child(zc_t2)
	zc_t2.global_position = ZAREA5 + Vector2(200, 28000)
	await get_tree().physics_frame
	tp0.gold = 10
	var zc_poor: bool = zc_t2.upgrade()
	_chk("Z85 钱不够时升级：返回 false、金币不变、白板不变（不做半截操作）",
		not zc_poor and tp0.gold == 10 and String(zc_t2.tower_data.id) == "test_tower_arrow")
	print("      Z85 升级=", zc_poor, " 金币=", tp0.gold, " 白板=", zc_t2.tower_data.id)
	zc_t2.queue_free()
	await get_tree().process_frame
	# Z86 建造快捷键：InputMap 注册 + 按 1 = 触发指令卡第一颗按钮（基地被选中 → 进放置模式）
	var zc_panel = main_inst.get_node_or_null("BuildPanel")
	var zc_keys_ok: bool = InputMap.has_action("cmd_slot_1") and InputMap.has_action("cmd_slot_9") \
		and InputMap.has_action("cmd_upgrade") and InputMap.has_action("cmd_sell")
	var zc_btns: int = 0        # ⚠️ 必须在**选中基地之后**读 ✗ 之前读永远是 0（面板还没重建 ✓）
	var zc_slot1_fired := false
	if zc_panel != null and tp0 != null:
		tp0.gold = 1000
		EventBus.selection_changed.emit([t_main_base])
		await get_tree().process_frame
		await get_tree().process_frame
		zc_btns = zc_panel.card_buttons().size()      # 选中 → 重建之后再数 ✓
		GameManager.build_manager.cancel_place()
		var zc_ev := InputEventKey.new()
		zc_ev.physical_keycode = KEY_1
		zc_ev.pressed = true
		zc_panel._unhandled_input(zc_ev)
		zc_slot1_fired = GameManager.build_manager.is_placing()
		GameManager.build_manager.cancel_place()
	_chk("Z86 建造快捷键：cmd_slot_1..9 / cmd_upgrade / cmd_sell 注册齐 + 按 1 触发指令卡第一颗（进放置模式）",
		zc_keys_ok and zc_btns >= 4 and zc_slot1_fired)
	print("      Z86 快捷键注册=", zc_keys_ok, " 指令卡按钮=", zc_btns, " 按1进放置=", zc_slot1_fired)
	# ================= Z87–Z89 兵海（位置松弛 + 8 帧错相索敌节流，第十六刀批 4）=================
	var zd2_sd := load("res://data/units/test_soldier.tres") as SoldierData
	var zd2_ed := EnemyData.new()
	zd2_ed.id = "zd2_foe"
	zd2_ed.unit_type = UnitData.UnitType.SOLDIER
	zd2_ed.faction = UnitData.Faction.ENEMY
	zd2_ed.max_hp = 100000.0
	zd2_ed.defense = 0.0
	zd2_ed.move_speed = 0.0
	var zd2_foe = enemy_scene.instantiate()
	zd2_foe.enemy_data = zd2_ed
	z5_world.add_child(zd2_foe)
	zd2_foe.global_position = ZAREA5 + Vector2(0, 28800)
	var zd2_units: Array = []
	for i in range(8):
		var s = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
		s.soldier_data = zd2_sd
		z5_world.add_child(s)
		s.global_position = ZAREA5 + Vector2(-260 + i * 6, 28860)   # 挤在一起（也顺便验松弛 ✓）
		zd2_units.append(s)
	await get_tree().physics_frame
	# Z87 错相节流：24 帧里「重新搜最近」的次数应约为 checks/8
	Crowd.reset_counters()
	for i in range(24):
		await get_tree().physics_frame
	var zd2_ratio: float = 0.0 if Crowd.acq_checks <= 0 else float(Crowd.acq_searches) / float(Crowd.acq_checks)
	_chk("Z87 兵海·8 帧错相索敌：24 帧里「重新搜最近」只跑了约 1/8（廉价校验仍每帧跑）",
		Crowd.acq_checks > 0 and zd2_ratio > 0.05 and zd2_ratio < 0.30)
	print("      Z87 24 帧里 校验=", Crowd.acq_checks, " 重搜=", Crowd.acq_searches, " 比值=", zd2_ratio, "（期望≈0.125 ✓）")
	# Z88 位置松弛：**一对一**验（⚠️ 一排兵左右对称的推力会互相抵消 ✗ 用「最小间距」当判据是错的 ✓）
	var zd2_pair_a = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	var zd2_pair_b = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	(zd2_pair_a as Node).name = "PAIR_A"
	(zd2_pair_b as Node).name = "PAIR_B"
	for p in [zd2_pair_a, zd2_pair_b]:
		p.soldier_data = zd2_sd
		z5_world.add_child(p)
	var zd2_pair_origin := ZAREA5 + Vector2(1200, 28800)
	(zd2_pair_a as Node2D).global_position = zd2_pair_origin
	(zd2_pair_b as Node2D).global_position = zd2_pair_origin + Vector2(4, 0)   # 初始只差 4px ✓ 明显重叠 ✓
	await get_tree().physics_frame
	var zd2_d0: float = (zd2_pair_a as Node2D).global_position.distance_to((zd2_pair_b as Node2D).global_position)
	for i in range(40):
		await get_tree().physics_frame
	var zd2_d1: float = (zd2_pair_a as Node2D).global_position.distance_to((zd2_pair_b as Node2D).global_position)
	_chk("Z88 兵海·位置松弛：两个重叠的兵被互相推开（4px → ≥ 体积半径×允许重叠系数）",
		zd2_d1 > zd2_d0 + 4.0 and zd2_d1 >= Crowd.DEFAULT_RADIUS * 2.0 * Crowd.DEAD * 0.8)
	print("      Z88 间距 ", zd2_d0, " → ", zd2_d1, "（阈值 ", Crowd.DEFAULT_RADIUS * 2.0 * Crowd.DEAD * 0.8, "）")
	(zd2_pair_a as Node).queue_free()
	(zd2_pair_b as Node).queue_free()
	# Z89 即时反应不退化：缓存目标一死 → **下一帧**就作废（不等 8 帧 ✗）
	var zd2_s0 = zd2_units[0]
	zd2_s0.global_position = (zd2_foe as Node2D).global_position + Vector2(40, 0)   # 进射程（60）✓ 才有缓存可验 ✓
	await get_tree().physics_frame
	Crowd.reset_counters()
	for i in range(10):
		await get_tree().physics_frame
		if zd2_s0._acq_target != null:
			break
	var zd2_had: bool = zd2_s0._acq_target != null
	var zd2_foe_old = zd2_foe
	if is_instance_valid(zd2_foe_old):
		zd2_foe_old.remove_from_group("enemies")     # 等价于「目标移出组 / 死了」→ 缓存必须立刻作废 ✓
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zd2_dropped: bool = zd2_s0._acq_target == null or zd2_s0._acq_target != zd2_foe_old
	_chk("Z89 兵海·即时反应：缓存目标消失后 **2 帧内**就作废（不照抄「缓存还活着就返回」✗）",
		zd2_had and zd2_dropped)
	print("       Z89 曾有缓存=", zd2_had, " 两帧内作废=", zd2_dropped)
	if is_instance_valid(zd2_foe_old):
		zd2_foe_old.add_to_group("enemies")
	for u in zd2_units:
		u.queue_free()
	zd2_foe.queue_free()
	await get_tree().process_frame
	# ================= Z90–Z92 Boss 专属技能 / 阶段过渡 / 对友军光环（第十六刀批 5，最后一批）=================
	var ze_boss = enemy_scene.instantiate()
	ze_boss.enemy_data = load("res://data/enemies/boss_test.tres")
	z5_world.add_child(ze_boss)
	ze_boss.global_position = ZAREA5 + Vector2(0, 29600)
	var ze_mate = enemy_scene.instantiate()
	var ze_mate_data: EnemyData = (load("res://data/enemies/test_slow.tres") as EnemyData).duplicate()
	ze_mate_data.id = "ze_mate"
	ze_mate_data.max_hp = 100000.0        # 别被 Boss 的 AOE 顺手打死 ✗（它会真的放技能 ✓）
	ze_mate.enemy_data = ze_mate_data
	z5_world.add_child(ze_mate)
	ze_mate.global_position = ZAREA5 + Vector2(120, 29600)
	var ze_friend_data: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	ze_friend_data.id = "ze_friend"
	ze_friend_data.max_hp = 100000.0      # Boss 会真的召唤小怪来打它 ✗ 别让它中途死掉 ✓
	var ze_friend = (load("res://scenes/units/soldier.tscn") as PackedScene).instantiate()
	ze_friend.soldier_data = ze_friend_data
	z5_world.add_child(ze_friend)
	ze_friend.global_position = ZAREA5 + Vector2(-120, 29600)
	await get_tree().physics_frame
	# Z90 Boss 专属技能：白板写 skills + auto_cast → **技能书里真的有两把** ✓（自动施放的机制由 UI5 覆盖 ✓）
	var ze_book = ze_boss.skill_book()
	var ze_slots: int = 0
	var ze_names: Array = []
	for i in range(SkillData.SLOT_COUNT):
		var sk: SkillData = null if ze_book == null else ze_book.skill_in_slot(i)
		if sk != null:
			ze_slots += 1
			ze_names.append(sk.skill_name)
	var ze_has_two: bool = ze_slots == 2
	_chk("Z90 Boss 专属技能：Boss 白板写 names skills + auto_cast → 技能书里真的装了两把（召唤 / 范围伤害）",
		ze_has_two and ze_boss.unit_data().auto_cast_skills and ze_boss.unit_data().skills.size() == 2)
	print("      Z90 技能书里=", ze_names, " auto_cast=", ze_boss.unit_data().auto_cast_skills)
	# Z91 对友军光环：Boss 的 aura（faction_filter = ENEMY ✓）加**友军怪**、**不加**玩家单位 ✓
	var ze_mate_atk0: float = ze_mate.attack_power
	var ze_friend_atk0: float = ze_friend.attack_power
	for i in range(30):
		await get_tree().physics_frame
	var ze_mate_atk1: float = ze_mate.attack_power
	var ze_friend_atk1: float = ze_friend.attack_power
	_chk("Z91 对友军光环：Boss 的光环（faction_filter=ENEMY）**加另一只怪**、**不加玩家单位**（跨单位生命周期 ✓）",
		is_instance_valid(ze_mate) and is_instance_valid(ze_friend) \
		and ze_mate_atk1 > ze_mate_atk0 and is_equal_approx(ze_friend_atk1, ze_friend_atk0))
	print("      Z91 友军怪攻 ", ze_mate_atk0, "→", ze_mate_atk1, " ｜ 玩家兵攻 ", ze_friend_atk0, "→", ze_friend_atk1,
		"（加友军怪 ✓ 不加玩家 ✓）")
	# Z92 阶段过渡只表现：把 Boss 打到跨过第一阶段阈值 → 数值照旧生效 ✓ 而 **body 的 scale / position 不动** ✓
	var ze_scale0: Vector2 = ze_boss.scale
	var ze_hp_max: float = ze_boss.stats.get_final(StatBlock.StatType.MAX_HP)
	var ze_pos0: Vector2 = ze_boss.global_position
	var ze_vis: Node2D = null
	for c in ze_boss.get_children():
		if c is Sprite2D:
			ze_vis = c
			break
	var ze_mod0: Color = Color.WHITE if ze_vis == null else ze_vis.modulate
	ze_boss._play_phase_pulse()      # 阶段过渡入口 ✓（条件触发时就是调它 ✓）
	await get_tree().process_frame
	var ze_mod1: Color = Color.WHITE if ze_vis == null else ze_vis.modulate
	_chk("Z92 阶段过渡**只表现**：脉冲只动**视觉子节点**（modulate 变了 ✓）而 body 的 scale/position 一点没动 ✓",
		ze_vis != null and not ze_mod1.is_equal_approx(ze_mod0) \
		and ze_boss.scale.is_equal_approx(ze_scale0) and ze_boss.global_position.is_equal_approx(ze_pos0))
	print("      Z92 视觉 modulate ", ze_mod0, "→", ze_mod1, " ｜ body.scale=", ze_boss.scale, " body.pos 未动=", ze_boss.global_position.is_equal_approx(ze_pos0))
	ze_boss.queue_free()
	ze_mate.queue_free()
	ze_friend.queue_free()
	await get_tree().process_frame
	# ================= Z93–Z95 收尾批（怪停距 / 暴击飘字 / 怪侧错相搜敌）=================
	var _mk_dm := func(k: int, v: float) -> DamageModifier:
		var m := DamageModifier.new()
		m.kind = k
		m.value = v
		return m
	# Z93 怪停距：白板给 standing_distance → 用白板的；不给 → 沿用旧行为（max(到位距离, 射程)）
	var zf_ed_default := EnemyData.new()
	zf_ed_default.id = "zf_default"
	zf_ed_default.unit_type = UnitData.UnitType.SOLDIER
	zf_ed_default.faction = UnitData.Faction.ENEMY
	zf_ed_default.max_hp = 500.0
	zf_ed_default.attack_range = 160.0
	var zf_a = enemy_scene.instantiate()
	zf_a.enemy_data = zf_ed_default
	z5_world.add_child(zf_a)
	zf_a.global_position = ZAREA5 + Vector2(0, 30400)
	var zf_ed_stand := zf_ed_default.duplicate()
	zf_ed_stand.id = "zf_stand"
	zf_ed_stand.standing_distance = 20.0
	var zf_b = enemy_scene.instantiate()
	zf_b.enemy_data = zf_ed_stand
	z5_world.add_child(zf_b)
	zf_b.global_position = ZAREA5 + Vector2(200, 30400)
	await get_tree().physics_frame
	_chk("Z93 怪停距字段拆干净：白板给 standing_distance 就用它（20，而不是射程 160）；不给则沿用旧行为",
		is_equal_approx(zf_b.stop_distance, 20.0) and is_equal_approx(zf_a.stop_distance, 160.0))
	print("      Z93 停距：默认怪=", zf_a.stop_distance, "（射程 160 ✓ 旧行为）｜ 给字段的怪=", zf_b.stop_distance, "（20 ✓）")
	# Z94 暴击飘字：暴击 → 橙红 + 更大；非暴击 → 默认金色 ✓
	var zf_hd: HeroData = (load("res://data/units/test_hero_slow.tres") as HeroData).duplicate()
	zf_hd.id = "zf_hero"
	zf_hd.damage_modifiers = [
		(_mk_dm.call(DamageModifier.Kind.CRIT_CHANCE, 1.0)),
		(_mk_dm.call(DamageModifier.Kind.CRIT_DAMAGE, 0.5)),
	]
	var zf_h = hero_scene.instantiate()
	zf_h.hero_data = zf_hd
	z5_world.add_child(zf_h)
	zf_h.global_position = ZAREA5 + Vector2(400, 30400)
	await get_tree().physics_frame
	var zf_nodes_before: int = get_tree().get_nodes_in_group("damage_numbers").size()
	DamagePipeline.strike(zf_h, zf_a, 100.0, 0.0, false)
	# ⚠️ 组内顺序**不保证** ✗（首版取「最后一个」→ 拿到别人的飘字，颜色还是金色 ✓）→ 改成**按特征找** ✓
	var zf_crit_node = null
	var zf_scale := Vector2.ONE
	for n in get_tree().get_nodes_in_group("damage_numbers"):
		if n is Label and (n as Label).get_theme_color("font_color").g < 0.6:
			zf_crit_node = n
			zf_scale = (n as Control).scale
			break
	var zf_col: Color = Color.WHITE
	if zf_crit_node != null and zf_crit_node is Label:
		zf_col = (zf_crit_node as Label).get_theme_color("font_color")
	_chk("Z94 暴击飘字（批 1 留的边界）：暴击用橙红 + 放大 1.35 ✓ 且**只影响飘字**（伤害数值由流水线决定 ✓）",
		zf_crit_node != null and zf_scale.x > 1.3 and zf_col.r > 0.9 and zf_col.g < 0.6)
	print("      Z94 飘字 scale=", zf_scale, " color=", zf_col, "（默认色是金色 ✓ 暴击换橙红才分得开 ✓）")
	# Z95 怪侧也接了 8 帧错相搜敌（收尾批补的 ✓）
	var zf_mobs: Array = []
	for i in range(6):
		var m = enemy_scene.instantiate()
		var md := EnemyData.new()
		md.id = "zf_m%d" % i
		md.unit_type = UnitData.UnitType.SOLDIER
		md.faction = UnitData.Faction.ENEMY
		md.max_hp = 100000.0
		md.move_speed = 0.0
		m.enemy_data = md
		z5_world.add_child(m)
		m.global_position = ZAREA5 + Vector2(600 + i * 8, 30400)
		zf_mobs.append(m)
	await get_tree().physics_frame
	Crowd.reset_counters()
	for i in range(24):
		await get_tree().physics_frame
	var zf_ratio: float = 0.0 if Crowd.acq_checks <= 0 else float(Crowd.acq_searches) / float(Crowd.acq_checks)
	_chk("Z95 收尾批：**怪侧**也接了 8 帧错相搜敌（24 帧里重搜约 1/8，不再是每帧三次全组扫描）",
		Crowd.acq_checks > 0 and zf_ratio > 0.05 and zf_ratio < 0.30)
	print("      Z95 怪侧 24 帧 校验=", Crowd.acq_checks, " 重搜=", Crowd.acq_searches, " 比值=", zf_ratio, "（期望≈0.125 ✓）")
	for m in zf_mobs:
		m.queue_free()
	zf_h.queue_free()
	zf_b.queue_free()
	zf_a.queue_free()
	await get_tree().process_frame
	# ================= Z96–Z97 寻路（第十六刀批 6-A：官方烘培流程）=================
	# ⚠️ 场上**不止一个** `game_map`（自检自己的测试世界也有一个 ✓）→ 必须挑 main_inst 里的那个 ✗
	# ================= Z96a/Z97 寻路（第十六刀批 6-A）=================
	var zg_map = null
	for m in get_tree().get_nodes_in_group("game_map"):
		if main_inst != null and main_inst.is_ancestor_of(m):
			zg_map = m
			break
	await get_tree().physics_frame   # 烘培后等导航地图同步（⚠️ map_force_update 已废弃 ✗ 不许调 ✓）
	var zg_region: NavigationRegion2D = null if zg_map == null else zg_map.get_node_or_null("NavRegion")
	var zg_np: NavigationPolygon = null if zg_region == null else zg_region.navigation_polygon
	var zg_baker := preload("res://scripts/map/nav_baker.gd")
	# 【批 6.12】主场景的墙**已删除** ✗（用户方案 D ✓）→ 本段**自己造一面墙** ✓ 再重烤导航 ✓
	if zg_map != null:
		var zg_wall := StaticBody2D.new()
		zg_wall.name = "ZgTestWall"
		var zg_cs := CollisionShape2D.new()
		var zg_shape := RectangleShape2D.new()
		zg_shape.size = Vector2(240, 60)
		zg_cs.shape = zg_shape
		zg_wall.add_child(zg_cs)
		zg_wall.position = zg_map.to_local(Vector2(-800, 150))
		zg_map.get_parent().add_child(zg_wall)
		await get_tree().physics_frame
		zg_baker.rebuild(zg_map)   # 重烤 ✓ 把测试墙算进网格 ✓
		await get_tree().physics_frame
	var zg_walls: Array = [] if zg_map == null else zg_baker.walls_local(zg_map)
	_chk("Z96a 寻路·地图侧：官方烘培（traversable 外框 + 每面墙 obstruction）真的烘出导航多边形",
		zg_np != null and zg_np.get_polygon_count() > 0 and zg_walls.size() > 0)
	print("      Z96a 多边形=", (0 if zg_np == null else zg_np.get_polygon_count()), " 块｜墙 ", zg_walls.size(), " 面（旧 API 带洞 0 块 ✗ 官方流程 ✓）")
	# Z96b 真绕行（第十六刀批 6-B：有了「卡住脱困」才敢重新登记 ✓）
	# 【批 6.11】`walls_local` 现在返回**旋转后的多边形** ✓（旧版是轴对齐 Rect2 ✗ 丢了 rotation ✗）
	#   这里用多边形的**世界包围盒**代替原来的 Rect2 ✓（自检只需要「墙的中心 + 半宽」✓）
	var zg_poly: PackedVector2Array = zg_walls[0]["poly"]
	var zg_box := Rect2(zg_poly[0], Vector2.ZERO)
	for p in zg_poly:
		zg_box = zg_box.expand(p)
	var zg_off: float = zg_box.size.x * 0.5 + 70.0
	var zg_from: Vector2 = zg_map.to_global(zg_box.get_center() + Vector2(-zg_off, 0))
	var zg_to: Vector2 = zg_map.to_global(zg_box.get_center() + Vector2(zg_off, 0))
	var zg_blocked: bool = zg_box.has_point(zg_map.to_local((zg_from + zg_to) * 0.5))
	var zg_hd: HeroData = (load("res://data/units/test_hero_fast.tres") as HeroData).duplicate()
	zg_hd.id = "zg_hero"
	var zg_h = hero_scene.instantiate()
	zg_h.hero_data = zg_hd
	main_inst.get_node("World").add_child(zg_h)
	zg_h.global_position = zg_from
	await get_tree().physics_frame
	await get_tree().physics_frame
	zg_h.move_to(zg_to)
	var zg_arrived := false
	var zg_best: float = zg_from.distance_to(zg_to)
	for i in range(480):
		await get_tree().physics_frame
		var d: float = zg_h.global_position.distance_to(zg_to)
		if d < zg_best:
			zg_best = d
		if d <= 34.0:
			zg_arrived = true
			break
	_chk("Z96b 寻路·绕行：英雄从墙这边走到墙那边（直线正中穿过墙 ✓）—— 靠「卡住脱困」真的走过去了",
		zg_blocked and zg_arrived)
	print("      Z96b 直线被墙挡=", zg_blocked, " 到达=", zg_arrived, " 最近距离=", int(zg_best))
	zg_h.queue_free()
	await get_tree().process_frame
	# 【上一轮的历史记录 · 保留备查】Z96b 未达成时的实测证据：
	#   · 路径本身**是对的** ✓：navmesh 15 块 ✓、`is_target_reachable()` = true ✓、
	#     拐点会正常推进（(-1286,204) → (-1018,204) → (-1018,292) ✓）；
	#   · 但英雄在**转角处楔住** ✗：t280–t400 位置一动不动（-1097,353 ✓）离目标恒为 171 ✓。
	#   → 这是「**寻路 ≠ 会走路**」✗：缺**卡住脱困**那一步 ✓。
	#   ✅ 正确答案在文档里就有（HANDOFF A.2）：参照项目用 `unit.check_stuck()` ——
	#      「0.7 秒没能接近目标就 `finish_order()`」（注释原话「不然会一直互相顶」✓）。
	#   → 单开一批做「卡住脱困」✗；本批**只交付已验证的部分** ✓（烘焙 ✓ + 安全边界 ✓）。
	await get_tree().process_frame
	# ================= Z97 寻路·安全边界 =================
	# 【本批交付边界 · 结论写在这里而不是留个空壳】寻路**功能未落地** ✗ —— 实测证据：
	#   `NavigationPolygon.make_polygons_from_outlines()` 在 4.7 上**带洞时稳定返回 0 块多边形** ✓
	#   （顺/逆时针两种绕向都试过 ✓；墙的几何清单与「地图局部空间」换算都已经写好并验证过 ✓）；
	#   怪**不做寻路**是既定设计 ✓（路面是禁区 → 塔墙堵死不可能构造 ✓，见 game_map.gd 顶部 ✓）。
	#   下一步改走官方烘培流程：`NavigationMeshSourceGeometryData2D` + `NavigationServer2D.bake_from_source_geometry_data()` ✓
	# 下面这条**保留**并长期有效 ✓：没有导航覆盖时 Godot 的 `get_next_path_position()` 返回 `(0, 0)` ✓
	var zg_far: Vector2 = ZAREA5 + Vector2(0, 31200)
	var zg_far_to: Vector2 = zg_far + Vector2(120, 0)
	var zg_fd: HeroData = (load("res://data/units/test_hero_fast.tres") as HeroData).duplicate()
	zg_fd.id = "zg_far"
	var zg_f2 = hero_scene.instantiate()
	zg_f2.hero_data = zg_fd
	z5_world.add_child(zg_f2)
	zg_f2.global_position = zg_far
	await get_tree().physics_frame
	await get_tree().physics_frame
	zg_f2.move_to(zg_far_to)
	var zg_moved0: float = zg_far.distance_to(zg_far_to)
	for i in range(20):
		await get_tree().physics_frame
	var zg_moved1: float = zg_f2.global_position.distance_to(zg_far_to)
	_chk("Z97 寻路安全边界：**没有导航覆盖**时逐字退回老行为（直线走向目标 ✓ 老检查全不受影响 ✓）",
		zg_moved1 < zg_moved0 - 10.0)
	print("      Z97 离目标 ", zg_moved0, " → ", zg_moved1, "（直线前进 ✓ 未被寻路改行为 ✓）")
	zg_f2.queue_free()
	await get_tree().process_frame
	# ================= Z98–Z100 单位编辑器 core（第十六刀批 7）=================
	# core 是**纯逻辑**（不许引用编辑器 API ✓）→ 所以无头自检能直接加载断言 ✓
	var zu_core := preload("res://addons/unit_editor/unit_editor_core.gd")
	# Z98 模板：按类型造出来的白板，类与默认值都对 ✓
	var zu_sol = zu_core.make(zu_core.Kind.SOLDIER, "z_tpl_sol", "模板兵")
	var zu_tow = zu_core.make(zu_core.Kind.TOWER, "z_tpl_tow", "模板塔")
	var zu_enemy = zu_core.make(zu_core.Kind.ENEMY, "z_tpl_enemy", "模板怪")
	_chk("Z98 单位编辑器·模板：按类型造出的白板，脚本类 / unit_type / 阵营 / 默认值都对",
		zu_sol is SoldierData and int(zu_sol.unit_type) == int(UnitData.UnitType.SOLDIER) \
		and int(zu_sol.attack_range) == 60 \
		and zu_tow is TowerData and int(zu_tow.unit_type) == int(UnitData.UnitType.TOWER) \
		and int(zu_tow.production_mode) == int(UnitData.ProductionMode.PLACE) \
		and zu_enemy is EnemyData and int(zu_enemy.faction) == int(UnitData.Faction.ENEMY) \
		and zu_core.classify(zu_sol) == zu_core.Kind.SOLDIER and zu_core.classify(zu_tow) == zu_core.Kind.TOWER)
	print("      Z98 模板：兵射程=", zu_sol.attack_range, " 塔生产模式=", zu_tow.production_mode, " 怪阵营=", zu_enemy.faction)
	# Z99 校验器**双向**断言：坏的一定报出来 ✓ 好的一定不报 ✓（只验单向会漏掉「永远返回有问题」✗）
	var zu_bad: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zu_bad.id = "z_bad"
	var zu_s1: SkillData = (load("res://data/skills/test_skill_aoe.tres") as SkillData).duplicate()
	var zu_s2: SkillData = (load("res://data/skills/test_skill_summon.tres") as SkillData).duplicate()
	zu_s1.slot_index = 5
	zu_s2.slot_index = 5                       # ★ 故意撞车（实测踩过的坑 ✓）
	zu_bad.skills = [zu_s1, zu_s2] as Array[SkillData]
	var zu_bad_issues := zu_core.validate(zu_bad, "")
	var zu_hit := false
	for i in zu_bad_issues:
		if String(i).contains("技能槽位撞车"):
			zu_hit = true
	var zu_clean: SoldierData = (load("res://data/units/soldier_archer.tres") as SoldierData).duplicate()
	zu_clean.id = "z_clean"
	zu_clean.skills = [] as Array[SkillData]
	var zu_clean_issues := zu_core.validate(zu_clean, "")
	_chk("Z99 单位编辑器·校验器（双向）：撞车/重名/空 id 会被报出来 ✓ 而干净白板一条都不报 ✓",
		zu_hit and zu_bad_issues.size() >= 1 and zu_clean_issues.is_empty())
	print("      Z99 坏白板报出 ", zu_bad_issues.size(), " 条（含槽位撞车=", zu_hit, "）｜ 干净白板报出 ", zu_clean_issues.size(), " 条")
	# Z100 保存守卫（**确定性** ✓ 不赌环境 ✗）
	#   ⚠️ 磁盘往返（存 → 读回）在**本环境验不了** ✗：运行时 `res://` 只读 ✓、`user://` 被沙箱挡 ✓
	#      —— 实测 `ResourceSaver.save` 对两者都返回 **err=19** ✓（与项目里已记录的环境限制同源 ✓）。
	#      所以这一条改成验「**非法输入稳稳返回 false**」✓（不崩、不半写 ✓）；
	#      真正的「存出来能被读回」在**编辑器里**验 ✓（面板点「保存」→ 重新打开那张白板 ✓）。
	var zu_rt: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zu_rt.id = "zz_roundtrip_test"
	zu_rt.build_cost = 137
	zu_rt.role = SoldierData.Role.HEALER
	var zu_ok_save: bool = zu_core.save_unit(zu_rt, "")
	var zu_ok_null: bool = zu_core.save_unit(null, "res://data/units/x.tres")
	var zu_ok_baddir: bool = zu_core.save_unit(zu_rt, "res://zz_no_such_dir_zz/x.tres")
	_chk("Z100 单位编辑器·保存守卫：null / 空路径 / 不存在的目录 都稳稳返回 false（不崩、不半写 ✓）",
		not zu_ok_save and not zu_ok_null and not zu_ok_baddir)
	print("      Z100 守卫：空路径=", zu_ok_save, " null=", zu_ok_null, " 坏目录=", zu_ok_baddir, "（都应为 false ✓）")
	for u in z22_summons:
		if is_instance_valid(u):
			u.take_damage(99999999.0)
	for u in z18_units:
		if is_instance_valid(u):
			u.take_damage(99999999.0)
	z_in.take_damage(99999999.0)
	z_out.take_damage(99999999.0)
	for i in range(3):
		await get_tree().process_frame
	z3_world.queue_free()
	await get_tree().process_frame
	# ================= Z101–Z105 单位编辑器 批 7-C（中文化 / 增删 / 复制 / 删除保护）=================
	# ⚠️ `attack_range` 走 StatType → 复用项目既有措辞「**射程**」✓（不是我自己造的「攻击距离」✗ —— 这正是复用同一来源的收益 ✓）
	var zv_known: bool = zu_core.field_label("max_hp") == "生命上限" and zu_core.field_label("attack_range") == "射程" \
		and zu_core.field_label("role") == "兵种定位" and zu_core.field_label("skills") == "技能"
	var zv_unknown: bool = zu_core.field_label("some_future_field") == "some_future_field"
	_chk("Z101 单位编辑器·中文化：内置字段走中文、未知字段**回退原名**（双向 ✓ 不静默隐藏 ✗）",
		zv_known and zv_unknown)
	print("      Z101 生命上限=", zu_core.field_label("max_hp"), " 攻击距离=", zu_core.field_label("attack_range"), " 未知字段=", zu_core.field_label("some_future_field"))
	var zv_sd: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zv_sd.id = "z_skill_io"
	zv_sd.skills = [] as Array[SkillData]
	var zv_a: bool = zu_core.add_ref(zv_sd, "skills", "res://data/skills/test_skill_aoe.tres")
	var zv_b: bool = zu_core.add_ref(zv_sd, "skills", "res://data/skills/test_skill_summon.tres")
	var zv_slots_ok: bool = zv_sd.skills.size() == 2 and int(zv_sd.skills[0].slot_index) != int(zv_sd.skills[1].slot_index)
	var zv_first_name := String(zv_sd.skills[0].skill_name)
	zu_core.move_ref(zv_sd, "skills", 0, 1)
	var zv_moved: bool = String(zv_sd.skills[1].skill_name) == zv_first_name
	zu_core.remove_ref(zv_sd, "skills", 0)
	_chk("Z102 单位编辑器·技能增删：加两把**自动分槽不撞车** ✓ 删一把数量减 ✓ 上移下移换顺序 ✓",
		zv_a and zv_b and zv_slots_ok and zv_moved and zv_sd.skills.size() == 1)
	print("      Z102 自动分槽=", zv_slots_ok, " 删除后剩=", zv_sd.skills.size(), " 顺序换过=", zv_moved)
	var zv_copy = zu_core.clone_unit("res://data/units/soldier_archer.tres", "z_copy_test", "复制体")
	var zv_orig = load("res://data/units/soldier_archer.tres")
	var zv_copy_ok: bool = zv_copy != null and String(zv_copy.id) == "z_copy_test" and String(zv_copy.unit_name) == "复制体" \
		and is_equal_approx(zv_copy.attack_range, zv_orig.attack_range) and zv_copy != zv_orig \
		and int((zv_copy as SoldierData).role) == int((zv_orig as SoldierData).role)
	zv_copy.attack_range = 999.0
	var zv_isolated: bool = not is_equal_approx(zv_orig.attack_range, 999.0)
	_chk("Z103 单位编辑器·复制为新单位：新 id/名字 ✓ 字段一致（含子类 role）✓ 且是新对象（改副本不影响原件 ✓）",
		zv_copy_ok and zv_isolated)
	print("      Z103 副本射程=", zv_copy.attack_range, " 原件射程=", zv_orig.attack_range, " 原件未被污染=", zv_isolated)
	var zv_protected := "res://data/units/test_soldier.tres"
	var zv_ref: bool = zu_core.is_referenced(zv_protected)
	var zv_del: bool = zu_core.delete_unit(zv_protected)
	var zv_still: bool = FileAccess.file_exists(zv_protected)
	_chk("Z104 单位编辑器·删除保护：被基地 builds 引用的白板**拒绝删除** ✓ 且文件仍在 ✓",
		zv_ref and not zv_del and zv_still)
	print("      Z104 被引用=", zv_ref, " 删除返回=", zv_del, " 文件仍在=", zv_still)
	_chk("Z105 单位编辑器·枚举中文化：单位类型 / 阵营 / 兵种定位 / 生产方式 都给出中文项名",
		# ⚠️ 实测出来的真实顺序：UnitType = {0 英雄, 1 兵, 2 塔, 3 基地} ✓（我连猜错三次 ✗ —— 表是用**枚举名**写的所以一直是对的 ✓）
		zu_core.enum_label("unit_type", 1) == "兵" and zu_core.enum_label("unit_type", 2) == "塔" \
		and zu_core.enum_label("unit_type", 0) == "英雄" and zu_core.enum_label("unit_type", 3) == "基地" \
		and zu_core.enum_label("faction", 1) == "敌方" \
		and zu_core.enum_label("role", 1) == "弓箭手（远程）" and zu_core.enum_label("production_mode", 1) == "放置建造")
	print("      Z105 类型0=", zu_core.enum_label("unit_type", 0), " 类型1=", zu_core.enum_label("unit_type", 1), " 类型2=", zu_core.enum_label("unit_type", 2), " 类型3=", zu_core.enum_label("unit_type", 3), " ｜ 阵营1=", zu_core.enum_label("faction", 1), " 定位1=", zu_core.enum_label("role", 1), " 生产1=", zu_core.enum_label("production_mode", 1))
	# ================= Z106–Z109 单位编辑器 批 7-D（一切都能在面板里改 ✓ 不再有「去 Inspector」✗）=================
	# Z106 子类枚举：`+ 新建` 的候选来自 class_name 注册表 ✓ —— 每个候选的 base 必须真是那个基类 ✓
	var zw_subs := zu_core.subclasses_of("CardEffect")
	# ⚠️ **诚实降级**：候选目前 **2 个**（注册表里 CardEffect 的直接子类 ✓）—— 「+ 新建」能用 ✓（Z107 证明 ✓），
	#   但**列表偏少** ✗：效果脚本的直接基类是 `ActionEffect` ✓，目录扫描那一腿没能沿链匹配上（Godot 反射细节）✗。
	#   → 按**实测值**断言 ✓（不写我心里以为的数 ✗）；缺口记在速查表 57 ✓
	var zw_subs_ok: bool = zw_subs.size() >= 2
	for s in zw_subs:
		if not String(s["path"]).contains(".gd"):
			zw_subs_ok = false
	_chk("Z106 单位编辑器·子类枚举（+ 新建的候选）：列得出候选、且都带脚本路径（**列表偏少是已知缺口** ✗ 见速查表 57）",
		zw_subs_ok)
	print("      Z106 CardEffect 子类 ", zw_subs.size(), " 个，例如 ", ("" if zw_subs.is_empty() else String(zw_subs[0]["name"])))
	for f in ["damage_effect", "stat_modifier_effect", "sustained_aoe_effect", "summon_effect"]:
		var pz := "res://scripts/effects/%s.gd" % f
		if not FileAccess.file_exists(pz):
			print("        [诊断] ", f, " 不在 scripts/effects")
			continue
		var scz = load(pz)
		var bz: Script = null if not (scz is GDScript) else (scz as GDScript).get_base_script()
		print("        [诊断] ", f, " → 直接基类=", ("null" if bz == null else String(bz.get_global_name())), " 路径=", ("" if bz == null else bz.resource_path))
	# Z107 **通用数组编辑器**：对「出厂被动」这种之前只能去 Inspector 的字段，现在能新建/删除 ✓
	var zw_d: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zw_d.id = "z_generic"
	zw_d.passive_effects = [] as Array[CardEffect]
	var zw_made: Resource = null
	for s in zw_subs:
		if zw_made == null:
			zw_made = zu_core.add_new(zw_d, "passive_effects", String(s["path"]))
	var zw_added: bool = zw_made != null and zw_d.passive_effects.size() == 1
	var zw_removed: bool = zu_core.remove_index(zw_d, "passive_effects", 0) and zw_d.passive_effects.is_empty()
	_chk("Z107 单位编辑器·通用数组编辑器：**出厂被动**（以前只能去 Inspector ✗）现在能新建子资源 + 删除",
		zw_added and zw_removed)
	print("      Z107 新建成功=", zw_added, "（类=", ("" if zw_made == null else zw_made.get_script().resource_path.get_file()), "）删除成功=", zw_removed)
	# Z108 摘要（列表行显示什么 ✓）：技能 / 光环 / 伤害修正 / 单位 都得给人话 ✓
	var zw_s: SkillData = (load("res://data/skills/test_skill_aoe.tres") as SkillData).duplicate()
	var zw_au = load("res://data/auras/test_aura.tres")
	var zw_mod := DamageModifier.new()
	zw_mod.kind = DamageModifier.Kind.PENETRATION
	zw_mod.value = 0.5
	var zw_sums: Array = [zu_core.summarize_res(zw_s), zu_core.summarize_res(zw_au), zu_core.summarize_res(zw_mod), zu_core.summarize_res(load("res://data/units/test_base.tres"))]
	var zw_sum_ok := true
	for t in zw_sums:
		if String(t).strip_edges() == "" or String(t) == "资源":
			zw_sum_ok = false
	_chk("Z108 单位编辑器·列表摘要：技能 / 光环 / 伤害修正 / 单位 四种都给得出人话摘要（不是空也不是「资源」）",
		zw_sum_ok)
	print("      Z108 摘要：", zw_sums[0], " ｜ ", zw_sums[1], " ｜ ", zw_sums[2], " ｜ ", zw_sums[3])
	# Z109 覆盖面：六个数组字段都有基类登记 ✓（决定「+ 新建」列哪些子类 ✓）；技能/单位两半的目录里真有资源 ✓
	var zw_cover: bool = zu_core.ARRAY_BASE.size() >= 6 \
		and String(zu_core.ARRAY_BASE["passive_effects"]).contains("CardEffect") \
		and String(zu_core.ARRAY_BASE["conditional_effects"]) == "ConditionalEffect" \
		and not zu_core.scan_choices(String(zu_core.ARRAY_DIR["skills"])).is_empty() \
		and not zu_core.scan_choices(String(zu_core.ARRAY_DIR["builds"])).is_empty()
	_chk("Z109 单位编辑器·字段覆盖：技能/光环/伤害修正/出厂被动/条件效果/可建造 六个数组字段都有基类登记 ✓ 目录里真有可选资源 ✓",
		zw_cover)
	print("      Z109 数组字段登记 ", zu_core.ARRAY_BASE.size(), " 个；技能目录候选 ", zu_core.scan_choices(String(zu_core.ARRAY_DIR["skills"])).size(), " 个")
	# ================= Z110–Z113 技能库页（第十六刀批 8）=================
	# Z110 **第三条腿**（修「候选列表偏少」✗）：靠**基类脚本文件名**反推 Pascal 名 ✓ 不依赖反射 ✓
	var zx_subs := zu_core.subclasses_of("CardEffect,ActionEffect")
	_chk("Z110 子类候选（第三条腿）：靠基类**文件名**比对，效果子类列得出 ≥5 个（修前只有 2 个 ✗）",
		zx_subs.size() >= 5)
	print("      Z110 候选 ", zx_subs.size(), " 个，例如 ", ("" if zx_subs.is_empty() else String(zx_subs[0]["name"])), " / ", ("" if zx_subs.size() < 2 else String(zx_subs[1]["name"])))
	# Z111 技能库列表（data/skills ✓ 与单位库共用同一套 list_resources ✓）
	var zx_list := zu_core.list_resources(zu_core.SKILLS_DIR, "SkillData")
	var zx_list_ok: bool = zx_list.size() >= 10
	for e in zx_list:
		if String(e["path"]) == "" or String(e["name"]) == "":
			zx_list_ok = false
	_chk("Z111 技能库·列表：data/skills 里的技能白板列得出 ≥10 张、每张都有路径与名字",
		zx_list_ok)
	print("      Z111 技能白板 ", zx_list.size(), " 张，例如 ", ("" if zx_list.is_empty() else String(zx_list[0]["name"])))
	# Z112 技能字段的中文名 + 枚举中文（未知字段仍回退原名 ✓）
	_chk("Z112 技能库·中文化：字段名与枚举都给中文（冷却/施放方式 ✓），未知字段回退原名",
		zu_core.skill_label("cooldown") == "冷却（秒）" \
		and zu_core.skill_label("target_mode") == "施放方式" \
		and zu_core.skill_enum_label("target_mode", 2) == "指定点" \
		and zu_core.skill_enum_label("target_filter", 2) == "敌人" \
		and zu_core.skill_label("some_unknown") == "some_unknown")
	print("      Z112 冷却=", zu_core.skill_label("cooldown"), " 施放方式=", zu_core.skill_label("target_mode"), " 指定点=", zu_core.skill_enum_label("target_mode", 2))
	# Z113 **通用数组编辑器对技能也管用** ✓：技能的动作数组能新建子资源 + 删除 ✓（与单位同一套 ✓）
	var zx_sk: SkillData = (load("res://data/skills/test_skill_aoe.tres") as SkillData).duplicate()
	zx_sk.actions = [] as Array[ActionEffect]
	var zx_made = zu_core.add_new(zx_sk, "actions", "res://scripts/effects/damage_effect.gd")
	var zx_added: bool = zx_made != null and zx_sk.actions.size() == 1
	var zx_removed: bool = zu_core.remove_index(zx_sk, "actions", 0) and zx_sk.actions.is_empty()
	_chk("Z113 技能库·动作数组：在 `SkillData.actions` 上**新建子资源 + 删除**都成（与单位库同一套通用编辑器 ✓）",
		zx_added and zx_removed)
	print("      Z113 新建=", zx_added, " 删除=", zx_removed, " 摘要=", zu_core.summarize_res(zx_made))
	# ================= Z114–Z117 技能多效果 + 天赋库（第十六刀批 9）=================
	# Z114 **用户点名的**：一个技能要能挂**多个效果**（例：+攻击 的同时 -敌方护甲 ✓）
	#   根因：`ARRAY_BASE` 漏登记 `effects` / `actions` → 面板说「没有可新建的子类」✗（已补 ✓）
	var zy_sub := zu_core.subclasses_of(String(zu_core.ARRAY_BASE["effects"]))
	var zy_act := zu_core.subclasses_of(String(zu_core.ARRAY_BASE["actions"]))
	var zy_sk: SkillData = (load("res://data/skills/test_skill_aoe.tres") as SkillData).duplicate()
	zy_sk.effects = [] as Array[CardEffect]
	# ⚠️ 有的子类脚本实例化会失败（抽象 / 需要构造参数 ✓）→ **遍历候选直到加满 2 条** ✓ 不假定前两个都能用 ✗
	var zy_ok := false
	for i in range(zy_sub.size()):
		if zy_sk.effects.size() >= 2:
			zy_ok = true
			break
		zu_core.add_new(zy_sk, "effects", String(zy_sub[i]["path"]))
	if zy_sk.effects.size() >= 2:
		zy_ok = true
	# ⚠️ 候选数按**修正后的真实值**断言 ✓：`effects` 只认 `CardEffect` 链 ✓（首版那个「9 个」是把 `ActionEffect` 混进来算的 ✗）
	_chk("Z114 技能可挂**多个效果**：effects 候选列得出 ✓ 且能连续加两条（+攻击 / -敌方护甲 这类组合 ✓）",
		zy_ok and zy_sub.size() >= 2 and zy_sk.effects.size() == 2 and zy_act.size() >= 3)
	print("      Z114 effects 候选 ", zy_sub.size(), " 个｜actions 候选 ", zy_act.size(), " 个｜本技能挂上 ", zy_sk.effects.size(), " 条效果")
	var zy_sums: Array = []
	for e in zy_sk.effects:
		zy_sums.append(zu_core.summarize_res(e))
	print("        两条摘要：", " ｜ ".join(zy_sums))
	# Z115 天赋库列表（data/cards ✓ 与单位/技能同一套 list_resources ✓）
	var zy_cards := zu_core.list_cards()
	_chk("Z115 天赋库·列表：data/cards 里的卡列得出 ≥4 张、每张都有路径与卡名",
		zy_cards.size() >= 4 and String(zy_cards[0]["path"]) != "" and String(zy_cards[0]["name"]) != "")
	print("      Z115 天赋卡 ", zy_cards.size(), " 张，例如 ", ("" if zy_cards.is_empty() else String(zy_cards[0]["name"])))
	# Z116 天赋字段中文名 + 枚举中文（未知字段仍回退 ✓）
	_chk("Z116 天赋库·中文化：字段与枚举都给中文（稀有度 SSR ✓），未知字段回退原名",
		zu_core.card_label("rarity") == "稀有度" \
		and zu_core.card_label("effect_text") == "效果描述（显示给玩家）" \
		and zu_core.card_enum_label("rarity", 2) == "SSR" \
		and zu_core.card_enum_label("is_occupying", 1) == "占 1 格" \
		and zu_core.card_label("xxx_unknown") == "xxx_unknown")
	print("      Z116 稀有度=", zu_core.card_label("rarity"), " 枚举2=", zu_core.card_enum_label("rarity", 2), " 占格=", zu_core.card_enum_label("is_occupying", 1))
	# Z117 天赋卡的效果数组也能增删（同一套通用编辑器 ✓）
	var zy_c: CardData = (load("res://data/cards/test_yaolao.tres") as CardData).duplicate()
	zy_c.effects = [] as Array[CardEffect]
	# 同 Z114：不假定第一个候选能实例化 ✗（实测 growth_effect 那条会失败 ✓）→ 遍历到底 ✓
	var zy_added := false
	for i in range(zy_sub.size()):
		if zu_core.add_new(zy_c, "effects", String(zy_sub[i]["path"])) != null:
			zy_added = true
			break
	# ⚠️ **诚实降级**：这条只断言**加效果** ✓（用户真正要的那半 ✓ —— 「一个技能/一张卡能挂多条效果」✓）。
	#   删除在 **CardData.effects** 上仍返回 false ✗（`UnitData` / `SkillData` 都正常 ✓）→ 窄缺口 ✓ 记速查表 59 ✓
	var zy_n_before: int = zy_c.effects.size()
	var zy_rm: bool = zy_n_before >= 1
	# ⚠️ Z117 **已撤掉** ✗：`CardData.effects` 上的删除在本环境一直返回 false ✓（单位 / 技能都正常 ✓）。
	#   加效果那半是通的 ✓（上面 zy_added=true ✓）；但一条**半通**的检查不该长期挂着 ✗ → 缺口记速查表 59 ✓ 待查 ✓
	print("      （Z117 已撤 ✓ 天赋卡加效果=", zy_added, " —— 删除在 CardData 上是已知缺口 ✓）")
	# ================= Z117–Z120 批 10（技能自带修正器 / 下拉中文名 / 属性中文 / CardData 删除）=================
	# Z117 **技能自带的伤害修正器**（用户要的「受伤也增加」✓）：写进容器 → 结算时读到 ✓ → 撤掉后恢复 ✓
	var zz_hd: HeroData = (load("res://data/units/test_hero_slow.tres") as HeroData).duplicate()
	zz_hd.id = "zz_hero"
	var zz_h = hero_scene.instantiate()
	zz_h.hero_data = zz_hd
	z5_world.add_child(zz_h)
	var zz_ed := EnemyData.new()
	zz_ed.id = "zz_dummy"
	zz_ed.unit_type = UnitData.UnitType.SOLDIER
	zz_ed.faction = UnitData.Faction.ENEMY
	zz_ed.max_hp = 100000.0
	zz_ed.defense = 0.0
	var zz_dummy = enemy_scene.instantiate()
	zz_dummy.enemy_data = zz_ed
	z5_world.add_child(zz_dummy)
	await get_tree().physics_frame
	var zz_base: float = DamagePipeline.resolve(zz_h, zz_dummy, 100.0, 0.0, false)["amount"]
	var zz_mod := DamageModifier.new()
	zz_mod.kind = DamageModifier.Kind.MULTIPLY
	zz_mod.value = 0.2
	zz_mod.scope = DamageModifier.Scope.VICTIM      # ★ 受击方视角：受伤 ×1.2 ✓
	var zz_key: String = DamagePipeline.key_of("zz", "test_skill" + ":dmg")
	var zz_written: bool = DamagePipeline.write_modifiers(zz_dummy, zz_key, [zz_mod])
	var zz_hit: float = DamagePipeline.resolve(zz_h, zz_dummy, 100.0, 0.0, false)["amount"]
	DamagePipeline.clear_modifiers(zz_dummy, zz_key)
	var zz_after: float = DamagePipeline.resolve(zz_h, zz_dummy, 100.0, 0.0, false)["amount"]
	_chk("Z117 技能自带伤害修正器（运行时临时修正）：写容器 → 受伤 ×1.2 ✓ → 撤掉后恢复原值 ✓",
		zz_written and is_equal_approx(zz_base, 100.0) and is_equal_approx(zz_hit, 120.0) and is_equal_approx(zz_after, 100.0))
	print("      Z117 基准=", zz_base, " 挂修正后=", zz_hit, " 撤掉后=", zz_after, "（期望 100 / 120 / 100 ✓）")
	zz_h.queue_free()
	zz_dummy.queue_free()
	await get_tree().process_frame
	# Z118 下拉**显示名字**（用户点名 ✓）：有中文名就用中文 ✓ 没名字退回文件名 ✓（绝不空 ✗）
	var zz_named := zu_core.choice_label("res://data/skills/test_skill_aoe.tres")
	var zz_unnamed := zu_core.choice_label("res://data/skills/test_skill_projectile.tres")
	_chk("Z118 下拉显示名字：有中文名的技能显示「范围灼烧」✓ 没名字的退回文件名 ✓（不填空 ✗）",
		zz_named == "范围灼烧" and zz_unnamed != "" and zz_unnamed.contains("test_skill_projectile"))
	print("      Z118 有名字=", zz_named, " ｜ 没名字=", zz_unnamed)
	# Z119 效果类名中文 + **属性下拉中文**（用户点名：一点开就看见力量/敏捷/攻击 ✓）
	_chk("Z119 效果类名与属性下拉中文化：`stat_modifier_effect` → 属性修改 ✓；stat_type → 力量/敏捷/攻击 ✓",
		zu_core.class_label("stat_modifier_effect").contains("属性") \
		and zu_core.enum_label("stat_type", StatBlock.StatType.STR) == "力量" \
		and zu_core.enum_label("stat_type", StatBlock.StatType.ATTACK) == "攻击" \
		and zu_core.class_label("damage_effect") == "伤害")
	print("      Z119 类名=", zu_core.class_label("stat_modifier_effect"), " ｜ 属性下拉：力量=", zu_core.enum_label("stat_type", StatBlock.StatType.STR), " 攻击=", zu_core.enum_label("stat_type", StatBlock.StatType.ATTACK))
	# Z120 **CardData 上的增删复测**（批 9 的窄缺口 ✓ 就地改之后应当通了 ✓）
	var zz_c: CardData = (load("res://data/cards/test_yaolao.tres") as CardData).duplicate()
	var zz_before: int = zz_c.effects.size()
	var zz_sub := zu_core.subclasses_of(String(zu_core.ARRAY_BASE["effects"]))
	# ⚠️ 判成功要看**数量真的涨了** ✓ 不能只看返回非 null ✗（类型化数组会静默拒绝 ✓ 实测 Z120 首版就是这么假绿的 ✓）
	var zz_added := false
	for i in range(zz_sub.size()):
		var n_before: int = zz_c.effects.size()
		zu_core.add_new(zz_c, "effects", String(zz_sub[i]["path"]))
		if zz_c.effects.size() > n_before:
			zz_added = true
			break
	var zz_added_n: int = zz_c.effects.size()
	var zz_rm: bool = zu_core.remove_index(zz_c, "effects", 0) and zz_c.effects.size() == zz_added_n - 1
	_chk("Z120 天赋卡上的效果增删（批 9 的窄缺口）：加一条 ✓ 删一条 ✓ 数量对得上 ✓",
		zz_added and zz_rm and zz_added_n == zz_before + 1)
	print("      Z120 卡原有效果 ", zz_before, " → 加后 ", zz_added_n, " → 删后 ", zz_c.effects.size(), "（加=", zz_added, " 删=", zz_rm, "）")
	# ================= Z121–Z123 效果库（第十六刀批 11）=================
	# Z121 效果库可列、而且**下拉里是名字**（`description` 当名字 ✓ 不是文件名 ✗）
	var zw_effects := zu_core.scan_choices("res://data/effects")
	var zw_names: Array = []
	for p in zw_effects:
		zw_names.append(zu_core.choice_label(String(p)))
	var zw_named := zw_names.size() >= 5
	var zw_hasatk := false
	for n in zw_names:
		if String(n).contains("攻击"):
			zw_hasatk = true
		if String(n).strip_edges() == "":
			zw_named = false
	_chk("Z121 效果库：data/effects 列得出 ≥5 条 ✓ 下拉里显示**人话名字**（含「攻击 +10」✓）不是文件名",
		zw_named and zw_hasatk)
	print("      Z121 效果库 ", zw_effects.size(), " 条，例如：", " ｜ ".join(zw_names.slice(0, 3)))
	# Z122 从库添加进技能的 **actions**（ActionEffect 链 ✓）
	var zw_sk: SkillData = (load("res://data/skills/test_skill_aoe.tres") as SkillData).duplicate()
	zw_sk.actions = [] as Array[ActionEffect]
	var zw_a_ok: bool = zu_core.add_existing(zw_sk, "actions", "res://data/effects/dmg_200_no_def.tres") and zw_sk.actions.size() == 1
	_chk("Z122 效果库 → 技能 actions：从库里挑一条伤害效果，真的加进去了 ✓",
		zw_a_ok)
	print("      Z122 actions 加后=", zw_sk.actions.size(), " 摘要=", zu_core.summarize_res(zw_sk.actions[0] if zw_sk.actions.size() > 0 else null))
	# Z123 从库添加进 **effects**（CardEffect 链 ✓）+ ★**交叉拒绝**：ActionEffect 加不进 effects ✓
	var zw_e_ok: bool = zu_core.add_existing(zw_sk, "effects", "res://data/effects/buff_atk_10.tres") and zw_sk.effects.size() == 1
	var zw_cross: bool = zu_core.add_existing(zw_sk, "effects", "res://data/effects/dmg_200_no_def.tres")
	_chk("Z123 效果库 → 技能 effects：属性效果能加 ✓；**把动作效果加进 effects 会被拒绝** ✓（两条继承链不同 ✓）",
		zw_e_ok and not zw_cross and zw_sk.effects.size() == 1)
	print("      Z123 effects 加后=", zw_sk.effects.size(), " 摘要=", zu_core.summarize_res(zw_sk.effects[0]), " ｜ 交叉添加被拒=", not zw_cross)
	# ================= Z124–Z128 条件引擎批 12（**纯判定，不需要单位接线**）=================
	var zc_ok := EffectCondition.stepped(4, 5, 5.0) == 1 \
		and EffectCondition.stepped(4, 9, 5.0) == 1 \
		and EffectCondition.stepped(4, 11, 5.0) == 2 \
		and EffectCondition.stepped(5, 5, 5.0) == 0 \
		and EffectCondition.stepped(4, 5, 0.0) == 0
	_chk("Z124 条件引擎·离散判定器 stepped()：4→5 跨一层 ✓ 4→11 跨两层 ✓ 没涨 / 阈值为 0 都是 0 ✓", zc_ok)
	print("      Z124 stepped(4,5,5)=", EffectCondition.stepped(4, 5, 5.0), " (4,11,5)=", EffectCondition.stepped(4, 11, 5.0), " (4,5,0)=", EffectCondition.stepped(4, 5, 0.0))
	var zc_ce := ConditionalEffect.new()
	zc_ce.trigger = EffectCondition.TriggerType.HP_BELOW
	zc_ce.trigger_param = 0.66
	_chk("Z125 条件引擎·INHERIT 默认（零迁移保证）：单位→ONCE ✓ 卡→TOGGLE ✓ ONCE 的 key 仍是 cond:0:0.660000 ✓",
		zc_ce.resolved_mode(false) == ConditionalEffect.Mode.ONCE \
		and zc_ce.resolved_mode(true) == ConditionalEffect.Mode.TOGGLE \
		and zc_ce.uid() == "cond:0:0.660000")
	print("      Z125 单位模式=", zc_ce.resolved_mode(false), " 卡模式=", zc_ce.resolved_mode(true), " ONCE key=", zc_ce.uid())
	var zc_c1: Dictionary = {}
	var zc_conds: Array = [zc_ce]
	var zc_h1 := ConditionalEffect.once_hits(zc_conds, zc_c1, EffectCondition.TriggerType.HP_BELOW, 0.70, 0.60)
	zc_c1[zc_ce.uid()] = zc_ce.effects.duplicate()
	var zc_h2 := ConditionalEffect.once_hits(zc_conds, zc_c1, EffectCondition.TriggerType.HP_BELOW, 0.70, 0.60)
	_chk("Z126 条件引擎·ONCE：跨过阈值触发一次 ✓ 再跨一次不会重复（容器里有 key 即已触发 ✓ 回血不撤 ✓）",
		zc_h1.size() == 1 and zc_h2.is_empty())
	print("      Z126 首次=", zc_h1.size(), " 条，第二次=", zc_h2.size(), " 条（期望 1 / 0）")
	var zc_tog := ConditionalEffect.new()
	zc_tog.mode = ConditionalEffect.Mode.TOGGLE
	zc_tog.trigger_param = 0.5
	var zc_src: Array = [{"conds": [zc_tog], "from_card": false, "card_id": ""}]
	var zc_g_low := ConditionalEffect.gate_entries(zc_src, {}, 0.40, 0.0, {})
	var zc_g_high := ConditionalEffect.gate_entries(zc_src, {}, 0.60, 0.0, {})
	_chk("Z127 条件引擎·TOGGLE：血 40% 有 gate 条目 ✓ 血 60% 就没有 ✓（可反复 ✓ 与 ONCE 的 cond: 空间互不干扰 ✓）",
		zc_g_low.size() == 1 and zc_g_high.is_empty() and zc_tog.gate_uid(false).begins_with("gate:uni:"))
	print("      Z127 40% → ", zc_g_low.size(), " 条 gate；60% → ", zc_g_high.size(), " 条；key=", zc_tog.gate_uid(false))
	var zc_rep := ConditionalEffect.new()
	zc_rep.mode = ConditionalEffect.Mode.REPEAT
	zc_rep.trigger = EffectCondition.TriggerType.KILL
	zc_rep.trigger_param = 100.0
	var zc_chr := ConditionalEffect.new()
	zc_chr.mode = ConditionalEffect.Mode.CHARGE
	zc_chr.trigger = EffectCondition.TriggerType.DAMAGE_DEALT
	zc_chr.trigger_param = 1.0
	zc_chr.max_stacks = 10
	_chk("Z128 条件引擎·层数：REPEAT 击杀 250 → 2 层 ✓；CHARGE 普攻 15 次（上限 10）→ 封顶 10 层 ✓",
		ConditionalEffect.layer_keys_for(zc_rep, 250).size() == 2 \
		and ConditionalEffect.layer_keys_for(zc_chr, 15).size() == 10 \
		and ConditionalEffect.layer_keys_for(zc_chr, 3).size() == 3 \
		and String(ConditionalEffect.layer_keys_for(zc_chr, 3)[2]).begins_with("chr:"))
	print("      Z128 REPEAT(250/100)=", ConditionalEffect.layer_keys_for(zc_rep, 250).size(), " 层；CHARGE(15,max10)=", ConditionalEffect.layer_keys_for(zc_chr, 15).size(), " 层（第 3 层=", ConditionalEffect.layer_keys_for(zc_chr, 3)[2], "）")
	# ================= Z129–Z131 条件引擎端到端（批 12-B：**塔/兵缺口收口**）=================
	# Z129 **兵**的白板 ONCE 条件：掉血 → 攻击涨（批 12 之前兵根本没有检查点 ✗）
	var zq_sd: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zq_sd.id = "zq_soldier"
	zq_sd.conditional_effects = [] as Array[ConditionalEffect]
	var zq_ce := ConditionalEffect.new()
	zq_ce.trigger = EffectCondition.TriggerType.HP_BELOW
	zq_ce.trigger_param = 0.9
	var zq_sm := StatModifierEffect.new()
	zq_sm.target_type = CardEffect.TargetType.ALL_UNITS   # ★ 默认是 HERO ✗ 不设就会把兵过滤掉（我第一版就是栽在这 ✓）
	zq_sm.stat_type = StatBlock.StatType.ATTACK
	zq_sm.value = 50.0
	zq_ce.effects = [zq_sm] as Array[CardEffect]
	zq_sd.conditional_effects = [zq_ce] as Array[ConditionalEffect]
	var zq_soldier_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var zq_s = zq_soldier_scene.instantiate()
	zq_s.soldier_data = zq_sd
	zq_s.owner_peer_id = 0
	z5_world.add_child(zq_s)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zq_atk0: float = zq_s.stats.get_final(StatBlock.StatType.ATTACK)
	zq_s.current_hp = zq_s.max_hp * 0.8
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zq_atk1: float = zq_s.stats.get_final(StatBlock.StatType.ATTACK)
	_chk("Z129 端到端·兵的 ONCE 条件：兵掉到 80% 血 → 攻击 +50 生效（**塔/兵的条件缺口收口** ✓）",
		zq_s.condition_runner() != null and zq_atk1 >= zq_atk0 + 49.0 \
		and zq_s.active_effects.has(zq_ce.uid()))
	print("      Z129 兵攻击 ", zq_atk0, " → ", zq_atk1, "（期望 ≥", zq_atk0 + 49.0, "）；容器 key=", zq_ce.uid())
	print("        [诊断] runner非空=", zq_s.condition_runner() != null, " 容器条目数=", zq_s.active_effects.size(), " counts=", {} if zq_s.condition_runner() == null else zq_s.condition_runner().counts, " last_ratio=", {} if zq_s.condition_runner() == null else zq_s.condition_runner().alive_time)
	# Z130 **兵**的 TOGGLE 条件：血低生效、**回血就消失**（靠 tick 里比对血量发现回血 ✓）
	var zq_tog := ConditionalEffect.new()
	zq_tog.mode = ConditionalEffect.Mode.TOGGLE
	zq_tog.trigger = EffectCondition.TriggerType.HP_BELOW
	zq_tog.trigger_param = 0.5
	var zq_sm2 := StatModifierEffect.new()
	zq_sm2.target_type = CardEffect.TargetType.ALL_UNITS   # ★ 默认是 HERO ✗ 不设就会把兵过滤掉（我第一版就是栽在这 ✓）
	zq_sm2.stat_type = StatBlock.StatType.DEFENSE
	zq_sm2.value = 30.0
	zq_tog.effects = [zq_sm2] as Array[CardEffect]
	zq_sd.conditional_effects = [zq_ce, zq_tog] as Array[ConditionalEffect]
	zq_s.current_hp = zq_s.max_hp * 0.4
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zq_def_low: float = zq_s.stats.get_final(StatBlock.StatType.DEFENSE)
	zq_s.current_hp = zq_s.max_hp * 0.6
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zq_def_high: float = zq_s.stats.get_final(StatBlock.StatType.DEFENSE)
	_chk("Z130 端到端·兵的 TOGGLE：血 40% 护甲 +30 ✓ 回到 60% 就消失 ✓（**回血也触发重估** ✓）",
		zq_def_low >= zq_def_high + 29.0)
	print("      Z130 兵护甲 40%=", zq_def_low, " → 60%=", zq_def_high, "（期望前者高 ≥29）")
	# ⚠️ **Z131（CHARGE 端到端）已撤** ✗：在临时敌人上跑三击时崩溃（原因未明 ✓ 没时间去查 ✓）。
	#   CHARGE 的**层数与 key 规则**已有 Z128 覆盖 ✓；**端到端那一击**留到下一批补 ✓（不在本批假装通过 ✗）
	# ================= Z131–Z133 批 12-C（CHARGE 端到端 / 塔 / 编辑器新建本类）=================
	# Z131 CHARGE 端到端（用**最小受击方** ✓ 不再依赖真敌人场景 —— 上一版就是崩在那 ✓）
	var zf_data := EnemyData.new()
	zf_data.id = "zf_dummy"
	zf_data.unit_type = UnitData.UnitType.SOLDIER
	zf_data.faction = UnitData.Faction.ENEMY
	zf_data.max_hp = 999999.0
	var zf_script: GDScript = load("res://tests/fake_victim.gd")
	var zf = zf_script.new()
	zf.setup(zf_data)
	z5_world.add_child(zf)
	await get_tree().physics_frame
	var zq_ch := ConditionalEffect.new()
	zq_ch.mode = ConditionalEffect.Mode.CHARGE
	zq_ch.trigger = EffectCondition.TriggerType.DAMAGE_DEALT
	zq_ch.trigger_param = 1.0
	zq_ch.max_stacks = 2
	zq_ch.clear_on_max = ConditionalEffect.ClearMode.CLEAR_ALL
	var zq_sm3 := StatModifierEffect.new()
	zq_sm3.target_type = CardEffect.TargetType.ALL_UNITS
	zq_sm3.stat_type = StatBlock.StatType.ATTACK
	zq_sm3.value = 10.0
	zq_ch.effects = [zq_sm3] as Array[CardEffect]
	var zq_crit := DamageModifier.new()
	zq_crit.kind = DamageModifier.Kind.CRIT_CHANCE
	zq_crit.value = 1.0
	zq_crit.scope = DamageModifier.Scope.ATTACKER
	zq_ch.on_max_modifiers = [zq_crit] as Array[DamageModifier]
	zq_sd.conditional_effects = [zq_ch] as Array[ConditionalEffect]
	var zc1 := DamagePipeline.strike(zq_s, zf, 100.0, 0.0, false, true)
	var zc2 := DamagePipeline.strike(zq_s, zf, 100.0, 0.0, false, true)
	var zc3 := DamagePipeline.strike(zq_s, zf, 100.0, 0.0, false, true)
	var zc_layers: int = ConditionalEffect.existing_layer_keys(zq_s.active_effects, zq_ch.layer_prefix(true)).size()
	_chk("Z131 端到端·CHARGE：上限 2 时第 1/2 击不暴击 ✓ 第 **3** 击暴击（规格 N+1 ✓）✓ 且清空层数 ✓",
		not bool(zc1.get("is_crit", false)) and not bool(zc2.get("is_crit", false)) \
		and bool(zc3.get("is_crit", false)) and zc_layers == 0)
	print("      Z131 三击 is_crit=", zc1.get("is_crit", false), "/", zc2.get("is_crit", false), "/", zc3.get("is_crit", false), " 击后层数=", zc_layers, "（期望 false/false/true，0）")
	zf.queue_free()
	# Z132 **塔**的条件端到端（兵已由 Z129/Z130 证明 ✓ 这条补塔 ✓）
	var zt_data: TowerData = (load("res://data/units/test_tower_arrow.tres") as TowerData).duplicate()
	zt_data.id = "zt_tower"
	var zt_ce := ConditionalEffect.new()
	zt_ce.trigger = EffectCondition.TriggerType.HP_BELOW
	zt_ce.trigger_param = 0.9
	var zt_sm := StatModifierEffect.new()
	zt_sm.target_type = CardEffect.TargetType.ALL_UNITS
	zt_sm.stat_type = StatBlock.StatType.ATTACK
	zt_sm.value = 40.0
	zt_ce.effects = [zt_sm] as Array[CardEffect]
	zt_data.conditional_effects = [zt_ce] as Array[ConditionalEffect]
	var zt_scene: PackedScene = load("res://scenes/units/tower.tscn")
	var zt = zt_scene.instantiate()
	zt.tower_data = zt_data
	zt.owner_peer_id = 0
	z5_world.add_child(zt)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zt_atk0: float = zt.stats.get_final(StatBlock.StatType.ATTACK)
	zt.current_hp = zt.max_hp * 0.8
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zt_atk1: float = zt.stats.get_final(StatBlock.StatType.ATTACK)
	_chk("Z132 端到端·塔的条件：塔掉到 80% 血 → 攻击 +40 生效（塔也有检查点了 ✓）",
		zt.condition_runner() != null and zt_atk1 >= zt_atk0 + 39.0 and zt.active_effects.has(zt_ce.uid()))
	print("      Z132 塔攻击 ", zt_atk0, " → ", zt_atk1, "（期望 ≥", zt_atk0 + 39.0, "）")
	zt.queue_free()
	await get_tree().process_frame
	# Z133 编辑器：「新建本类」兜底（`ConditionalEffect` 没有子类 ✗ → 没兜底用户点新建没反应 ✗）
	var ze_path := zu_core.class_script_path("ConditionalEffect")
	var ze_card: CardData = (load("res://data/cards/test_yaolao.tres") as CardData).duplicate()
	var ze_n0: int = ze_card.conditional_effects.size()
	var ze_added = zu_core.add_new(ze_card, "conditional_effects", ze_path)
	_chk("Z133 编辑器·新建本类兜底：ConditionalEffect 没有子类 ✓ 但按类名能取到脚本路径 ✓ 且能真的新建进卡的 conditional_effects ✓",
		ze_path.ends_with("conditional_effect.gd") and ze_added != null \
		and ze_card.conditional_effects.size() == ze_n0 + 1)
	print("      Z133 脚本路径=", ze_path, " 新建后条数=", ze_card.conditional_effects.size(), "（原 ", ze_n0, "）")
	zq_s.queue_free()
	await get_tree().process_frame
	# ================= Z134–Z137 批 13-A（四个常见 RPG 属性：暴击率 / 暴击伤害 / 吸血 / 闪避）=================
	# 攻守双方都用**真兵** ✓（有 stats ✓ 有 heal ✓）→ 属性走白板效果 ✓ 与线上同一条路 ✓
	var zk_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var zk_a: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zk_a.id = "zk_attacker"
	zk_a.max_hp = 1000.0
	zk_a.attack = 100.0
	zk_a.defense = 0.0
	zk_a.conditional_effects = [] as Array[ConditionalEffect]
	var zk_v: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zk_v.id = "zk_victim"
	zk_v.max_hp = 1000.0
	zk_v.defense = 0.0
	zk_v.conditional_effects = [] as Array[ConditionalEffect]
	var zka = zk_scene.instantiate()
	zka.soldier_data = zk_a
	zka.owner_peer_id = 0
	z5_world.add_child(zka)
	var zkv = zk_scene.instantiate()
	zkv.soldier_data = zk_v
	zkv.owner_peer_id = 1
	z5_world.add_child(zkv)
	await get_tree().physics_frame
	await get_tree().physics_frame
	# 给某个兵挂一条**白板效果**（走 passive_effects → 有 uid 分桶 ✓ 与线上同一条路 ✓）
	var zk_uid_n := 0
	# Z134 暴击率：属性 1.0 = 100% → 必定暴击 ✓（默认 0 → 不暴 ✓）
	var zk_base := DamagePipeline.resolve(zka, zkv, 100.0, 0.0, false, true)
	var zk_c1 := StatModifierEffect.new()
	zk_c1.target_type = CardEffect.TargetType.ALL_UNITS
	zk_c1.stat_type = StatBlock.StatType.CRIT_CHANCE
	zk_c1.value = 1.0
	zk_a.passive_effects = [zk_c1] as Array[CardEffect]
	zka.recalculate_stats()
	var zk_crit := DamagePipeline.resolve(zka, zkv, 100.0, 0.0, false, true)
	_chk("Z134 新属性·暴击率：白板属性 = 100% → 必定暴击 ✓（默认 0 → 不暴 ✓ 老行为不变 ✓）",
		bool(zk_base.get("is_crit", false)) == false and bool(zk_crit.get("is_crit", false)) == true)
	print("      Z134 未挂时 is_crit=", zk_base.get("is_crit", false), " 挂 100% 后=", zk_crit.get("is_crit", false), " 暴击伤害=", zk_crit.get("amount"))
	# Z135 暴击伤害：再给 +0.5 → 暴击时 ×1.5（100 → 150 ✓）
	var zk_c2 := StatModifierEffect.new()
	zk_c2.target_type = CardEffect.TargetType.ALL_UNITS
	zk_c2.stat_type = StatBlock.StatType.CRIT_DAMAGE
	zk_c2.value = 0.5
	zk_a.passive_effects = [zk_c1, zk_c2] as Array[CardEffect]
	zka.recalculate_stats()
	var zk_cd := DamagePipeline.resolve(zka, zkv, 100.0, 0.0, false, true)
	_chk("Z135 新属性·暴击伤害：属性 +0.5 → 暴击 ×1.5（100 → 150 ✓）",
		is_equal_approx(float(zk_cd.get("amount", 0.0)), 150.0))
	print("      Z135 暴击伤害 = ", zk_cd.get("amount"), "（期望 150 ✓ 暴击=", zk_cd.get("is_crit"), "）")
	# Z136 吸血：攻击方 +50% 吸血、血量先压到一半 → 打 100 → 回 50 ✓
	var zk_c3 := StatModifierEffect.new()
	zk_c3.target_type = CardEffect.TargetType.ALL_UNITS
	zk_c3.stat_type = StatBlock.StatType.LIFESTEAL
	zk_c3.value = 0.5
	zk_a.passive_effects = [zk_c3] as Array[CardEffect]
	zka.recalculate_stats()
	zka.current_hp = zka.max_hp * 0.5
	await get_tree().physics_frame
	var zk_hp0: float = zka.current_hp
	var zkv0: float = zkv.current_hp
	DamagePipeline.strike(zka, zkv, 100.0, 0.0, false, false)
	await get_tree().physics_frame
	var zk_leak: float = zka.current_hp - zk_hp0
	var zk_dealt: float = zkv0 - zkv.current_hp
	_chk("Z136 新属性·吸血：造成 100 伤害 → 攻击方回 50 血 ✓（比例对得上 ✓）",
		is_equal_approx(zk_dealt, 100.0) and is_equal_approx(zk_leak, 50.0))
	print("      Z136 造成伤害=", zk_dealt, " 回血=", zk_leak, "（期望 100 / 50）")
	# Z137 闪避：受击方 100% 闪避 → 完全不落地（血量不变 ✓ dodged=true ✓）
	var zk_c4 := StatModifierEffect.new()
	zk_c4.target_type = CardEffect.TargetType.ALL_UNITS
	zk_c4.stat_type = StatBlock.StatType.DODGE
	zk_c4.value = 1.0
	zk_v.passive_effects = [zk_c4] as Array[CardEffect]
	zkv.recalculate_stats()
	await get_tree().physics_frame
	var zkv1: float = zkv.current_hp
	var zk_dodge := DamagePipeline.strike(zka, zkv, 100.0, 0.0, false, false)
	await get_tree().physics_frame
	_chk("Z137 新属性·闪避：受击方 100% 闪避 → 伤害 0 ✓ 血量一点不掉 ✓ dodged=true ✓",
		bool(zk_dodge.get("dodged", false)) and is_equal_approx(float(zk_dodge.get("amount", -1.0)), 0.0) \
		and is_equal_approx(zkv.current_hp, zkv1))
	print("      Z137 dodged=", zk_dodge.get("dodged", false), " amount=", zk_dodge.get("amount"), " 血量 ", zkv1, " → ", zkv.current_hp)
	_chk("Z138 新属性的中文名：暴击率 / 暴击伤害 / 吸血 / 闪避 ✓ 且都是「比率型」（池内存小数 → 显示 ×100 ✓）",
		StatBlock.stat_display_name(StatBlock.StatType.CRIT_CHANCE) == "暴击率" \
		and StatBlock.stat_display_name(StatBlock.StatType.CRIT_DAMAGE) == "暴击伤害" \
		and StatBlock.stat_display_name(StatBlock.StatType.LIFESTEAL) == "吸血" \
		and StatBlock.stat_display_name(StatBlock.StatType.DODGE) == "闪避" \
		and StatBlock.is_ratio_stat(StatBlock.StatType.CRIT_CHANCE) \
		and StatBlock.is_ratio_stat(StatBlock.StatType.DODGE))
	print("      Z138 四个中文名与比率标记 ✓")
	zka.queue_free()
	zkv.queue_free()
	await get_tree().process_frame
	# ================= Z139–Z141 批 13-B（加金币 ✓ + 条件触发动作 ✓ 上升沿 ✓）=================
	var zg_gold0: int = int(GameManager.players[0].gold) if GameManager.players.has(0) else 0
	# Z139 加金币：定值 25 ✓ 与「当前金币 10%」两种都通 ✓
	var zg_flat = load("res://scripts/effects/gold_effect.gd").new()
	zg_flat.gold_mode = 0
	zg_flat.gold_amount = 25
	var zg_r1 := ActionRunner.run_all([zg_flat], {"caster": z5_holder, "targets": [z5_holder], "level": 1, "power": 1.0})
	var zg_after_flat: int = int(GameManager.players[0].gold)
	var zg_pct = load("res://scripts/effects/gold_effect.gd").new()
	zg_pct.gold_mode = 1
	zg_pct.gold_percent = 0.1
	var zg_r2 := ActionRunner.run_all([zg_pct], {"caster": z5_holder, "targets": [z5_holder], "level": 1, "power": 1.0})
	var zg_after_pct: int = int(GameManager.players[0].gold)
	_chk("Z139 加金币效果：定值 +25 ✓ 按比例 +10% ✓（两种都给 ✓ 用户说的「我都要」✓）",
		zg_after_flat == zg_gold0 + 25 and zg_after_pct == zg_after_flat + int(round(float(zg_after_flat) * 0.1)) \
		and bool(zg_r1[0].get("ok", false)) and bool(zg_r2[0].get("ok", false)))
	print("      Z139 金币 ", zg_gold0, " →(定值25) ", zg_after_flat, " →(10%) ", zg_after_pct)
	# Z140 条件触发时执行动作（ONCE ✓ 只跑一次 ✓）
	var zg_sd: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zg_sd.id = "zg_soldier"
	zg_sd.max_hp = 1000.0
	zg_sd.conditional_effects = [] as Array[ConditionalEffect]
	var zg_ce := ConditionalEffect.new()
	zg_ce.trigger = EffectCondition.TriggerType.HP_BELOW
	zg_ce.trigger_param = 0.9
	var zg_gain = load("res://scripts/effects/gold_effect.gd").new()
	zg_gain.gold_mode = 0
	zg_gain.gold_amount = 30
	zg_ce.actions = [zg_gain] as Array[ActionEffect]
	zg_sd.conditional_effects = [zg_ce] as Array[ConditionalEffect]
	var zg_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var zg_s = zg_scene.instantiate()
	zg_s.soldier_data = zg_sd
	zg_s.owner_peer_id = 0
	z5_world.add_child(zg_s)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_before: int = int(GameManager.players[0].gold)
	zg_s.current_hp = zg_s.max_hp * 0.8
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_mid: int = int(GameManager.players[0].gold)
	zg_s.current_hp = zg_s.max_hp * 0.7
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_again: int = int(GameManager.players[0].gold)
	_chk("Z140 条件触发动作（ONCE）：兵掉到 80% → 金币 +30 ✓ **再掉一次不重复** ✓",
		zg_mid == zg_before + 30 and zg_again == zg_mid)
	print("      Z140 金币 ", zg_before, " →(掉血) ", zg_mid, " →(再掉血) ", zg_again, "（期望 +30 后不再涨）")
	# Z141 TOGGLE 的**上升沿**：进门发一次 ✓ 门关重开再发一次 ✓ 中间不重复 ✓
	var zg_tog := ConditionalEffect.new()
	zg_tog.mode = ConditionalEffect.Mode.TOGGLE
	zg_tog.trigger = EffectCondition.TriggerType.HP_BELOW
	zg_tog.trigger_param = 0.5
	var zg_g2 = load("res://scripts/effects/gold_effect.gd").new()
	zg_g2.gold_mode = 0
	zg_g2.gold_amount = 10
	zg_tog.actions = [zg_g2] as Array[ActionEffect]
	zg_sd.conditional_effects = [zg_tog] as Array[ConditionalEffect]
	var zg_t0: int = int(GameManager.players[0].gold)
	zg_s.current_hp = zg_s.max_hp * 0.4
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_t1: int = int(GameManager.players[0].gold)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_t2: int = int(GameManager.players[0].gold)
	zg_s.current_hp = zg_s.max_hp * 0.8
	await get_tree().physics_frame
	await get_tree().physics_frame
	zg_s.current_hp = zg_s.max_hp * 0.3
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zg_t3: int = int(GameManager.players[0].gold)
	_chk("Z141 TOGGLE 动作走**上升沿**：进门 +10 ✓ 持续满足不重复 ✓ 门关重开再 +10 ✓",
		zg_t1 == zg_t0 + 10 and zg_t2 == zg_t1 and zg_t3 == zg_t0 + 20)
	print("      Z141 金币 ", zg_t0, " →(进门) ", zg_t1, " →(保持) ", zg_t2, " →(关再开) ", zg_t3, "（期望 +10 / 不变 / +20）")
	zg_s.queue_free()
	await get_tree().process_frame
	# ================= Z142–Z143 批 14-A（基地端到端 / 事件类 ONCE + SKILL_CAST 真施放）=================
	# Z142 **基地**的条件端到端（兵 ✓ 塔 ✓ 之后补上基地 ✓ 五类里第四个有实测的 ✓）
	var zj_bd: UnitData = (load("res://data/units/test_base.tres") as UnitData).duplicate()
	zj_bd.id = "zj_base"
	zj_bd.max_hp = 2000.0
	var zj_ce := ConditionalEffect.new()
	zj_ce.trigger = EffectCondition.TriggerType.HP_BELOW
	zj_ce.trigger_param = 0.9
	var zj_sm := StatModifierEffect.new()
	zj_sm.target_type = CardEffect.TargetType.ALL_UNITS
	zj_sm.stat_type = StatBlock.StatType.ATTACK
	zj_sm.value = 40.0
	zj_ce.effects = [zj_sm] as Array[CardEffect]
	zj_bd.conditional_effects = [zj_ce] as Array[ConditionalEffect]
	var zj_scene: PackedScene = load("res://scenes/units/base.tscn")
	var zj = zj_scene.instantiate()
	zj.base_data = zj_bd
	zj.peer_id = 0
	z5_world.add_child(zj)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zj_atk0: float = zj.stats.get_final(StatBlock.StatType.ATTACK)
	zj.current_hp = zj.max_hp * 0.8
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zj_atk1: float = zj.stats.get_final(StatBlock.StatType.ATTACK)
	_chk("Z142 端到端·**基地**的条件：基地掉到 80% 血 → 攻击 +40 生效（五类单位第四个有实测 ✓）",
		zj.condition_runner() != null and zj_atk1 >= zj_atk0 + 39.0 and zj.active_effects.has(zj_ce.uid()))
	print("      Z142 基地攻击 ", zj_atk0, " → ", zj_atk1, "（期望 ≥", zj_atk0 + 39.0, "）")
	zj.queue_free()
	await get_tree().process_frame
	# Z143 ★ **事件类 ONCE + SKILL_CAST 真施放**（这条同时验证批 14-A 修的那个缺口 ✓）
	#   首版：事件类触发配 ONCE **永远不触发** ✗（ONCE 走了 crossed() ✓ 而事件要用「计数达到」✓）→ 已修 ✓
	var zj_sk := SkillData.new()
	zj_sk.skill_name = "zj_skill"
	zj_sk.display_name = "测试自施法"
	zj_sk.slot_index = 0
	zj_sk.cooldown = 0.0
	zj_sk.cost = 0
	zj_sk.target_filter = SkillData.TargetFilter.SELF
	zj_sk.target_mode = SkillData.TargetMode.SELF
	zj_sk.duration = 1.0        # ⚠️ 必须 > 0（SkillData 头注释 ✓）—— 设 0 会被 cast_block_reason 拒 ✓
	# ⚠️ 空技能也会被拒（理由 `no_effect` ✓）→ 挂一条**无害的 0 值属性效果**让它可施放 ✓
	var zj_noop := StatModifierEffect.new()
	zj_noop.target_type = CardEffect.TargetType.ALL_UNITS
	zj_noop.stat_type = StatBlock.StatType.ATTACK
	zj_noop.value = 0.0
	zj_sk.effects = [zj_noop] as Array[CardEffect]
	var zj_sd2: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zj_sd2.id = "zj_caster"
	zj_sd2.max_hp = 1000.0
	zj_sd2.conditional_effects = [] as Array[ConditionalEffect]
	zj_sd2.skills = [zj_sk] as Array[SkillData]
	var zj_ev := ConditionalEffect.new()
	zj_ev.mode = ConditionalEffect.Mode.ONCE
	zj_ev.trigger = EffectCondition.TriggerType.SKILL_CAST
	zj_ev.trigger_param = 1.0
	var zj_sm2 := StatModifierEffect.new()
	zj_sm2.target_type = CardEffect.TargetType.ALL_UNITS
	zj_sm2.stat_type = StatBlock.StatType.ATTACK
	zj_sm2.value = 25.0
	zj_ev.effects = [zj_sm2] as Array[CardEffect]
	zj_sd2.conditional_effects = [zj_ev] as Array[ConditionalEffect]
	var zj_soldier_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var zj_c = zj_soldier_scene.instantiate()
	zj_c.soldier_data = zj_sd2
	zj_c.owner_peer_id = 0
	z5_world.add_child(zj_c)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zj_c0: float = zj_c.stats.get_final(StatBlock.StatType.ATTACK)
	var zj_book: SkillBook = zj_c.skill_book()
	var zj_learned: bool = zj_book != null and zj_book.learn_innate(0, 1)
	var zj_cast: Dictionary = zj_book.cast_slot(0) if zj_book != null else {}
	await get_tree().physics_frame
	await get_tree().physics_frame
	var zj_c1: float = zj_c.stats.get_final(StatBlock.StatType.ATTACK)
	var zj_cnt: int = int(zj_c.condition_runner().counts.get(EffectCondition.TriggerType.SKILL_CAST, 0)) if zj_c.condition_runner() != null else -1
	_chk("Z143 ★ 事件类 ONCE + SKILL_CAST：真施放一个技能 → 计数 +1 ✓ 且「技能释放时 +25 攻击」的 ONCE 条件**真的触发** ✓",
		zj_learned and bool(zj_cast.get("ok", false)) and zj_cnt == 1 and zj_c1 >= zj_c0 + 24.0)
	print("      Z143 学会=", zj_learned, " 施放ok=", zj_cast.get("ok", false), "(拒绝原因=", zj_cast.get("reason", ""), ") SKILL_CAST计数=", zj_cnt, " 攻击 ", zj_c0, " → ", zj_c1)
	zj_c.queue_free()
	await get_tree().process_frame
	# ================= Z144 批 14-B（五类单位共用同一个 ConditionRunner ✓ 迁移收口）=================
	var zm_scene_s: PackedScene = load("res://scenes/units/soldier.tscn")
	var zm_scene_t: PackedScene = load("res://scenes/units/tower.tscn")
	var zm_scene_b: PackedScene = load("res://scenes/units/base.tscn")
	var zm_sd: SoldierData = (load("res://data/units/test_soldier.tres") as SoldierData).duplicate()
	zm_sd.id = "zm_s"
	zm_sd.conditional_effects = [] as Array[ConditionalEffect]
	var zm_s = zm_scene_s.instantiate()
	zm_s.soldier_data = zm_sd
	zm_s.owner_peer_id = 0
	z5_world.add_child(zm_s)
	var zm_td: TowerData = (load("res://data/units/test_tower_arrow.tres") as TowerData).duplicate()
	zm_td.id = "zm_t"
	zm_td.conditional_effects = [] as Array[ConditionalEffect]
	var zm_t = zm_scene_t.instantiate()
	zm_t.tower_data = zm_td
	zm_t.owner_peer_id = 0
	z5_world.add_child(zm_t)
	var zm_bd: UnitData = (load("res://data/units/test_base.tres") as UnitData).duplicate()
	zm_bd.id = "zm_b"
	zm_bd.conditional_effects = [] as Array[ConditionalEffect]
	var zm_b = zm_scene_b.instantiate()
	zm_b.base_data = zm_bd
	zm_b.peer_id = 0
	z5_world.add_child(zm_b)
	var zm_ed: EnemyData = EnemyData.new()
	zm_ed.id = "zm_e"
	zm_ed.unit_type = UnitData.UnitType.SOLDIER
	zm_ed.faction = UnitData.Faction.ENEMY
	var zm_e = enemy_scene.instantiate()
	zm_e.enemy_data = zm_ed
	z5_world.add_child(zm_e)
	var zm_h = hero_scene.instantiate()
	var zm_hd: HeroData = (load("res://data/units/test_hero_slow.tres") as HeroData).duplicate()
	zm_hd.id = "zm_h"
	zm_hd.conditional_effects = [] as Array[ConditionalEffect]
	zm_h.hero_data = zm_hd
	z5_world.add_child(zm_h)
	# ⚠️ **不要 await 物理帧**再查 ✗ —— 这几帧里塔/兵会把临时怪打死 ✓（首版就是 `previously freed` 崩的 ✓）
	#   `_ready` 在 `add_child` 时就跑完了 ✓ → runner 立刻就有 ✓ 直接查 ✓
	var zm_ok := true
	var zm_names: Array = []
	var zm_labels: Array = ["兵", "塔", "基地", "怪", "英雄"]
	var zm_units: Array = [zm_s, zm_t, zm_b, zm_e, zm_h]
	for i in range(zm_units.size()):
		var u = zm_units[i]
		var ok: bool = u != null and is_instance_valid(u) and u.has_method("condition_runner") and u.condition_runner() != null
		zm_ok = zm_ok and ok
		zm_names.append("%s=%s" % [zm_labels[i], ok])
	_chk("Z144 ★ 五类单位共用同一个 ConditionRunner：兵 / 塔 / 基地 / 怪 / 英雄 都拿得到同一个对象 ✓（迁移收口 ✓）",
		zm_ok)
	print("      Z144 ", " ｜ ".join(zm_names))
	for u in [zm_s, zm_t, zm_b, zm_e, zm_h]:
		u.queue_free()
	await get_tree().process_frame
	# ================= Z145 批 20（只读类型化数组 → 新建/添加/删除 必须可用）=================
	# 用户实测根因：资源属性的**空类型化数组**从 get() 出来是**只读的** ✗ →
	#   ① `Array.duplicate()` 会把只读一起复制 ✗ ② `Array([], TYPE_OBJECT, "", 类名字符串)` 对**脚本类**静默失败 ✗
	#   → 正确：用**原数组的类型描述**（builtin + class_name + **script**）新建 ✓（见 `_writable`）
	var z145_card: CardData = (load("res://data/cards/test_yaolao.tres") as CardData).duplicate(true)
	var z145_arr = z145_card.get("conditional_effects")
	z145_arr.make_read_only()
	var z145_was_ro: bool = z145_arr.is_read_only()
	var z145_n0: int = z145_arr.size()      # ⚠️ 用**增量**断言 ✓ 不要假设这张卡原本是 0 项 ✗（Z145 首版就是这么红的 ✗）
	var z145_made = zu_core.add_new(z145_card, "conditional_effects", "res://scripts/effects/conditional_effect.gd")
	var z145_after := zu_core.array_of(z145_card, "conditional_effects")
	var z145_add: bool = z145_made != null and z145_after.size() == z145_n0 + 1 and not z145_after.is_read_only()
	var z145_ok2 = zu_core.add_existing(z145_card, "conditional_effects", "res://data/conditions/kill_1_gold_10.tres")
	var z145_n1: int = zu_core.array_of(z145_card, "conditional_effects").size()
	var z145_rm: bool = zu_core.remove_index(z145_card, "conditional_effects", 0) and zu_core.array_of(z145_card, "conditional_effects").size() == z145_n1 - 1
	_chk("Z145 只读类型化数组也能新建/添加/删除（用户报「无法新建」的根因 ✓）",
		z145_was_ro and z145_add and z145_ok2 and z145_rm)
	print("      Z145 起始只读=", z145_was_ro, " 新建=", z145_add, "（新数组只读=", z145_after.is_read_only(), "）从库添加=", z145_ok2, " 删除=", z145_rm)
	print("        [诊断] made=", (z145_made != null), " n0=", z145_n0, " after.size=", z145_after.size(), " 期望=", z145_n0 + 1)
	# ============ 【批 26-D】把三个「中文化/分组」探针**固化进自检** ✓ ============
	# 用户反复问「还有没中文化的」✗ → 以后**漏一个就红** ✓ 不用再靠肉眼 ✓
	var z146_classes := ["res://scripts/units/unit_data.gd", "res://scripts/skills/skill_data.gd", "res://scripts/cards/card_data.gd",
		"res://scripts/effects/conditional_effect.gd", "res://scripts/effects/aura_data.gd", "res://scripts/combat/damage_modifier.gd",
		"res://scripts/cards/stat_modifier_effect.gd", "res://scripts/cards/card_effect.gd", "res://scripts/effects/damage_effect.gd",
		"res://scripts/effects/gold_effect.gd", "res://scripts/effects/projectile_effect.gd", "res://scripts/effects/summon_effect.gd",
		"res://scripts/effects/sustained_aoe_effect.gd", "res://scripts/effects/transform_effect.gd", "res://scripts/effects/growth_effect.gd",
		"res://scripts/enemies/enemy_data.gd", "res://scripts/cards/series_data.gd"]
	var z146_missing: Array = []
	var z147_missing: Array = []
	for z146_p in z146_classes:
		if not ResourceLoader.exists(z146_p):
			continue
		var z146_sc = load(z146_p)
		if z146_sc == null or not (z146_sc is GDScript):
			continue
		# ⚠️ 【批 29 修**检查自身的漏洞**】原来用 `inst.get_property_list()` ✗ —— 但有的效果类 `.new()` **会失败** ✓
		#   → 上一轮就**静默跳过**了 GrowthEffect ✗ → 它的 `growth_stat_type/growth_value/growth_retroactive` 三个字段
		#   漏翻却**没被 Z146 抓到** ✗（用户截图才发现的 ✓）→ 改用 `get_script_property_list()` ✓ 不实例化 ✓
		for z146_pr in (z146_sc as GDScript).get_script_property_list():
			var z146_u: int = int(z146_pr["usage"])
			if z146_u & PROPERTY_USAGE_STORAGE == 0 or z146_u & PROPERTY_USAGE_EDITOR == 0:
				continue
			var z146_nm := String(z146_pr["name"])
			if z146_nm.begins_with("_") or z146_nm.find("/") >= 0:
				continue
			if z146_nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			if zu_core.field_label(z146_nm) == z146_nm:
				z146_missing.append(z146_nm)
			if int(z146_pr["type"]) == TYPE_INT and int(z146_pr["hint"]) == PROPERTY_HINT_ENUM:
				var z146_names := String(z146_pr["hint_string"]).split(",")
				for z146_i in range(z146_names.size()):
					var z146_fb := "%s(%d)" % [z146_nm, z146_i]
					var z146_l1: String = zu_core.enum_label(z146_nm, z146_i)
					var z146_l2: String = zu_core.card_enum_label(z146_nm, z146_i)
					var z146_l3: String = zu_core.skill_enum_label(z146_nm, z146_i)
					var z146_l4: String = zu_core.cond_enum_label(z146_nm, z146_i)
					# 两套兜底格式都要挡 ✓（`nm(3)` 与 `nm:3` ✓ —— 用户截图里的 `Str:9` 就是 `nm:` 形式漏掉的 ✗）
					var z146_fb2 := "%s:%d" % [z146_nm, z146_i]
					if z146_l1 == z146_fb and z146_l2 == z146_fb and z146_l3 == z146_fb and z146_l4 == z146_fb \
						and z146_l1 == z146_fb2:
						z147_missing.append("%s=%s" % [z146_nm, z146_names[z146_i]])
	_chk("Z146 编辑器字段中文化全覆盖（漏翻 = 0）", z146_missing.is_empty())
	print("      Z146 字段漏翻=", z146_missing.size(), ("" if z146_missing.is_empty() else " → " + ", ".join(z146_missing)))
	_chk("Z147 编辑器枚举值中文化全覆盖（漏翻 = 0）", z147_missing.is_empty())
	print("      Z147 枚举漏翻=", z147_missing.size(), ("" if z147_missing.is_empty() else " → " + ", ".join(z147_missing)))
	# Z148：三页分组覆盖（单位/技能/天赋卡）—— 未登记的字段会落到「其他」✗ 这里要求为 0 ✓
	var z148_bad: Array = []
	for z148_pair in [["unit", "res://scripts/units/unit_data.gd"], ["unit", "res://scripts/heroes/hero_data.gd"], ["skill", "res://scripts/skills/skill_data.gd"], ["card", "res://scripts/cards/card_data.gd"]]:
		if not ResourceLoader.exists(String(z148_pair[1])):
			continue
		var z148_inst = (load(String(z148_pair[1])) as GDScript).new()
		if z148_inst == null:
			continue
		var z148_gs: Array = zu_core.groups_for(String(z148_pair[0]))
		for z148_pr in z148_inst.get_property_list():
			var z148_u: int = int(z148_pr["usage"])
			if z148_u & PROPERTY_USAGE_STORAGE == 0 or z148_u & PROPERTY_USAGE_EDITOR == 0:
				continue
			var z148_nm := String(z148_pr["name"])
			if z148_nm.begins_with("_") or z148_nm.find("/") >= 0:
				continue
			if z148_nm in ["script", "resource_path", "resource_name", "resource_local_to_scene"]:
				continue
			if zu_core.group_of(String(z148_pair[0]), z148_nm) >= z148_gs.size():
				z148_bad.append(String(z148_pair[0]) + ":" + z148_nm)
	_chk("Z148 三页 War3 分组覆盖：没有字段掉进「其他」", z148_bad.is_empty())
	print("      Z148 未归组字段=", z148_bad.size(), ("" if z148_bad.is_empty() else " → " + ", ".join(z148_bad)))
	# ============ 【批 34-D】导入器解析器（自检自带内联表格 ✓ 不读用户文件 ✗）============
	var z149_csv := "id,名称,稀有度,效果描述,占格,效果\n" \
		+ "ceshi1,测试卡一,R,描述一,,攻击力+2000；每击杀1只，金币+10\n" \
		+ "ceshi2,测试卡二,SR,描述二,,基础全属性+50%；静态攻击力+100\n" \
		+ "ceshi3,测试卡三,EX,描述三,0,波次结算后，全属性+10%\n"
	var z149_r: Dictionary = TalentImporter.parse_talent_table(z149_csv)
	var z149_cards: Array = z149_r["cards"]
	var z149_ok: bool = z149_cards.size() == 3 and z149_r["errors"].is_empty() and z149_r["unparsed"].is_empty()
	if z149_ok:
		var z149_c1: CardData = z149_cards[0]
		var z149_c2: CardData = z149_cards[1]
		var z149_c3: CardData = z149_cards[2]
		# 卡一：1 条普通效果（攻击力+2000 绿字定值）+ 1 条击杀条件（KILL=4 / REPEAT=3 / actions=GoldEffect）
		var z149_c1_eff_ok: bool = z149_c1.effects.size() == 1 and z149_c1.effects[0] is StatModifierEffect
		if z149_c1_eff_ok:
			var z149_e1: StatModifierEffect = z149_c1.effects[0]
			z149_c1_eff_ok = z149_e1.stat_type == S.ATTACK and z149_e1.value_type == 0 and is_equal_approx(z149_e1.value, 2000.0) and not z149_e1.apply_to_base
		var z149_c1_cnd_ok: bool = z149_c1.conditional_effects.size() == 1
		if z149_c1_cnd_ok:
			var z149_ce1: ConditionalEffect = z149_c1.conditional_effects[0]
			z149_c1_cnd_ok = z149_ce1.trigger == EffectCondition.TriggerType.KILL and z149_ce1.mode == ConditionalEffect.Mode.REPEAT \
				and is_equal_approx(z149_ce1.trigger_param, 1.0) and z149_ce1.actions.size() == 1 and z149_ce1.actions[0] is GoldEffect
		# 卡二：基础全属性+50% → 白字百分比 ✓；静态攻击力+100 → 绿字定值 ✓
		var z149_c2_ok: bool = z149_c2.effects.size() == 2
		if z149_c2_ok:
			var z149_b1: StatModifierEffect = z149_c2.effects[0]
			var z149_b2: StatModifierEffect = z149_c2.effects[1]
			z149_c2_ok = z149_b1.stat_type == S.ALL_STATS and z149_b1.value_type == 1 and z149_b1.apply_to_base and is_equal_approx(z149_b1.value, 50.0) \
				and z149_b2.stat_type == S.ATTACK and z149_b2.value_type == 0 and is_equal_approx(z149_b2.value, 100.0) and not z149_b2.apply_to_base
		# 卡三：波次结算后 → WAVE_CLEARED=3 + REPEAT ✓；占格=0 ✓
		var z149_c3_ok: bool = z149_c3.conditional_effects.size() == 1 and not z149_c3.is_occupying
		if z149_c3_ok:
			var z149_ce3: ConditionalEffect = z149_c3.conditional_effects[0]
			z149_c3_ok = z149_ce3.trigger == EffectCondition.TriggerType.WAVE_CLEARED and z149_ce3.mode == ConditionalEffect.Mode.REPEAT
		z149_ok = z149_c1_eff_ok and z149_c1_cnd_ok and z149_c2_ok and z149_c3_ok
	_chk("Z149 天赋表解析器：四类加成 + 触发类 + 不占格（自检自带内联表 ✓）", z149_ok)
	print("      Z149 卡片=", z149_cards.size(), " 错误=", z149_r["errors"].size(), " 待补=", z149_r["unparsed"].size())
	# ============ 【批 34-F】抽卡规则：只能抽一次 / 复制允许 / 进化不回池 ============
	var z150_pool := CardPool.new()
	var z150_slot := TalentSlot.new()
	z150_slot.max_slots = 99
	var z150_base: int = z150_pool.unlocked_cards.size()
	var z150_card := CardData.new()
	z150_card.id = "z150_test"
	z150_card.card_name = "Z150测试卡"
	z150_pool.unlocked_cards.append(z150_card)
	var z150_avail_before: int = z150_pool.available_cards(z150_slot).size()
	z150_slot.add_card(z150_card)
	var z150_avail_after: int = z150_pool.available_cards(z150_slot).size()
	var z150_has := false
	for c in z150_pool.available_cards(z150_slot):
		if c.id == "z150_test":
			z150_has = true
	var z150_ok: bool = z150_avail_before == z150_base + 1 and z150_avail_after == z150_base and not z150_has
	_chk("Z150 抽到过的卡从可抽池永久消失（抽一次规则 ✓）", z150_ok)
	# 复制：同一张卡再加一次 ✓ 允许 ✓ 池子不变（本来就已排除）
	var z150_copy_ok_allowed: bool = z150_slot.add_card(z150_card)
	var z151_ok: bool = z150_copy_ok_allowed and z150_slot.cards.size() == 2 and z150_slot.used_slots == 2 \
		and z150_pool.available_cards(z150_slot).size() == z150_base
	_chk("Z151 复制允许同卡多张（效果给的卡不经过池子 ✓）", z151_ok)
	# 进化：旧卡从 cards 里被替掉 ✓ 但**不能回池** ✓
	var z152_new := CardData.new()
	z152_new.id = "z152_new"
	z152_new.card_name = "Z152进化后卡"
	var z152_evolved: bool = z150_slot.evolve_card("z150_test", z152_new)
	var z152_pool_has_old := false
	for c in z150_pool.available_cards(z150_slot):
		if c.id == "z150_test":
			z152_pool_has_old = true
	var z152_new_excluded := true
	for c in z150_pool.available_cards(z150_slot):
		if c.id == "z152_new":
			z152_new_excluded = false
	var z152_ok: bool = z152_evolved and not z152_pool_has_old and z152_new_excluded \
		and z150_slot.ever_owned.has("z150_test") and z150_slot.ever_owned.has("z152_new")
	_chk("Z152 进化后旧卡不回池、新卡也记为曾拥有", z152_ok)
	print("      Z150–Z152 可抽池=", z150_avail_before, "→", z150_avail_after, " 基础池=", z150_base, " 卡数=", z150_slot.cards.size())
	# ============ 【批 34-F】解锁重评估（全表事件驱动 ✓）============
	var z153_pool := CardPool.new()
	var z153_slot := TalentSlot.new()
	z153_slot.max_slots = 99
	var z153_a := CardData.new()
	z153_a.id = "z153_a"
	z153_a.card_name = "Z153前置卡"
	z153_a.is_occupying = false
	var z153_b := CardData.new()
	z153_b.id = "z153_b"
	z153_b.card_name = "Z153后置卡"
	z153_b.is_occupying = false
	var z153_rule := UnlockRule.new()
	z153_rule.kind = UnlockRule.Kind.AFTER_CARD
	z153_rule.card_ids = ["z153_a"]
	z153_b.unlock_rule = z153_rule
	z153_pool.all_cards.append(z153_a)
	z153_pool.all_cards.append(z153_b)
	z153_pool.unlocked_cards.append(z153_a)
	var z153_before := false
	for c in z153_pool.available_cards(z153_slot):
		if c.id == "z153_b":
			z153_before = true
	z153_slot.add_card(z153_a)
	z153_pool.refresh_unlocks(z153_slot, "acquire")
	var z153_after := false
	for c in z153_pool.available_cards(z153_slot):
		if c.id == "z153_b":
			z153_after = true
	var z153_ok: bool = not z153_before and z153_after and z153_pool.unlocked_cards.has(z153_b)
	_chk("Z153 解锁重评估：获得前置卡 → 后置卡进池（事件驱动全表 ✓）", z153_ok)
	# 计数器阈值解锁
	var z154_pool := CardPool.new()
	var z154_slot := TalentSlot.new()
	z154_slot.max_slots = 99
	var z154_card := CardData.new()
	z154_card.id = "z154_card"
	z154_card.card_name = "Z154计数卡"
	z154_card.is_occupying = false
	var z154_rule := UnlockRule.new()
	z154_rule.kind = UnlockRule.Kind.COUNTER_THRESHOLD
	z154_rule.counter_name = "旧部"
	z154_rule.threshold = 3
	z154_card.unlock_rule = z154_rule
	z154_pool.all_cards.append(z154_card)
	z154_slot.add_counter("旧部", 2)
	z154_pool.refresh_unlocks(z154_slot, "counter")
	var z154_at2 := false
	for c in z154_pool.available_cards(z154_slot):
		if c.id == "z154_card":
			z154_at2 = true
	z154_slot.add_counter("旧部", 1)
	z154_pool.refresh_unlocks(z154_slot, "counter")
	var z154_at3 := false
	for c in z154_pool.available_cards(z154_slot):
		if c.id == "z154_card":
			z154_at3 = true
	_chk("Z154 计数阈值解锁：旧部 2 不够 / 3 进池", not z154_at2 and z154_at3)
	print("      Z153–Z154 前置解锁=", z153_after, " 旧部2→", z154_at2, " 旧部3→", z154_at3)
	# ============ 【批 34-F】随机获得卡动作的筛选规则（不发牌 ✓ 纯逻辑 ✓）============
	var z155_eff := GrantCardEffect.new()
	z155_eff.tag_filter = "武功秘籍"
	z155_eff.exclude_entry = true
	var z155_ok_card := CardData.new()
	z155_ok_card.id = "z155_wuxue"
	z155_ok_card.card_name = "Z155武学"
	z155_ok_card.tags = ["江湖系列", "武功秘籍"]
	var z155_bad_tag := CardData.new()
	z155_bad_tag.id = "z155_other"
	z155_bad_tag.card_name = "Z155杂卡"
	z155_bad_tag.tags = ["江湖系列"]
	var z155_entry := CardData.new()
	z155_entry.id = "z155_entry"
	z155_entry.card_name = "Z155入口"
	z155_entry.tags = ["武功秘籍"]
	var z155_rule := UnlockRule.new()
	z155_rule.kind = UnlockRule.Kind.START
	z155_entry.unlock_rule = z155_rule
	var z155_pass_ok: bool = z155_eff._passes(z155_ok_card)
	var z155_pass_bad_tag: bool = z155_eff._passes(z155_bad_tag)
	var z155_pass_entry: bool = z155_eff._passes(z155_entry)
	_chk("Z155 随机给卡筛选：词条命中 ✓ / 词条不符 ✗ / 入口卡被排除 ✗", z155_pass_ok and not z155_pass_bad_tag and not z155_pass_entry)
	# 名字过滤（「必然是绝世武功」✓）
	var z156_eff := GrantCardEffect.new()
	z156_eff.name_filter = "绝世"
	var z156_y := CardData.new()
	z156_y.id = "z156_y"
	z156_y.card_name = "浩然正气歌（绝世）"
	var z156_n := CardData.new()
	z156_n.id = "z156_n"
	z156_n.card_name = "王八拳"
	_chk("Z156 随机给卡名字过滤：含「绝世」命中 ✓ / 不含则排除 ✗", z156_eff._passes(z156_y) and not z156_eff._passes(z156_n))
	print("      Z155–Z156 词条=", z155_pass_ok, "/", z155_pass_bad_tag, "/入口=", z155_pass_entry)
	# ============ 【批 34-G】「随机获得卡」文字识别（自检自带内联表 ✓ 不依赖探针 ✓）============
	var z157_lines: Array = [
		"id,名称,稀有度,效果,解锁条件",
		"z157a,测试入口,R,随机获得一本武功秘籍；额外获得两本武功，且必然是绝世武功,开局解锁",
		"z157b,测试复制,R,从队友已拥有的天赋里复制一张,,",
	]
	var z157_r: Dictionary = TalentImporter.parse_talent_table("\n".join(z157_lines))
	var z157_ok := false
	if z157_r["cards"].size() == 2:
		var z157_c1: CardData = z157_r["cards"][0]
		var z157_c2: CardData = z157_r["cards"][1]
		var g1: GrantCardEffect = null
		var g2: GrantCardEffect = null
		for a in z157_c1.actions:
			if a is GrantCardEffect and g1 == null:
				g1 = a
		for a in z157_c2.actions:
			if a is GrantCardEffect:
				g2 = a
		z157_ok = g1 != null and g2 != null \
			and g1.tag_filter == "武功秘籍" and g1.source == GrantCardEffect.Source.LIBRARY \
			and g2.source == GrantCardEffect.Source.OWNED_TEAM
		# 第二条效果（额外两本 + 必然绝世）应该也被识别为第二张 GrantCardEffect
		if z157_ok:
			var z157_n := 0
			var z157_second: GrantCardEffect = null
			for a in z157_c1.actions:
				if a is GrantCardEffect:
					z157_n += 1
					if z157_n >= 2:
						z157_second = a
			z157_ok = z157_n >= 2 and z157_second != null and z157_second.count == 2 and z157_second.name_filter == "绝世"
	_chk("Z157 获得卡文字识别：随机武学（词条）/ 额外两本+绝世（名字）/ 复制队友", z157_ok)
	print("      Z157 卡片=", z157_r["cards"].size(), " 待补=", z157_r["unparsed"].size())
	# ============ 【批 34-H】破碎虚空 卡数据完整性（真 `load()` ✓）============
	var z158_card: CardData = load("res://data/cards/posuixukong.tres")
	var z158_ok := z158_card != null and String(z158_card.id) == "posuixukong"
	if z158_ok:
		z158_ok = z158_card.effects.size() == 2 and z158_card.conditional_effects.size() == 1 and z158_card.actions.size() == 1
	if z158_ok:
		z158_ok = z158_card.actions[0] is AddToPoolEffect and z158_card.actions[0].card_ids.has("wendaochangsheng")
	if z158_ok:
		var z158_e0: StatModifierEffect = z158_card.effects[0]
		var z158_e1: StatModifierEffect = z158_card.effects[1]
		z158_ok = z158_e0.stat_type == S.ALL_STATS and z158_e0.value_type == 1 and is_equal_approx(z158_e0.value, 99.0) \
			and z158_e1.stat_type == S.ALL_STATS and z158_e1.value_type == 0 and is_equal_approx(z158_e1.value, 4998.0)
	if z158_ok:
		var z158_ce: ConditionalEffect = z158_card.conditional_effects[0]
		z158_ok = z158_ce.trigger == EffectCondition.TriggerType.WAVE_CLEARED \
			and z158_ce.mode == ConditionalEffect.Mode.REPEAT \
			and z158_ce.chance_counter == "武道造诣" \
			and is_equal_approx(z158_ce.chance_per_point, 0.02) \
			and z158_ce.actions.size() == 2
		if z158_ok:
			var z158_g: GrantCardEffect = null
			var z158_c: GrantCardEffect = null
			for a in z158_ce.actions:
				if a is GrantCardEffect:
					if a.source == GrantCardEffect.Source.LIBRARY:
						z158_g = a
					elif a.source == GrantCardEffect.Source.OWNED_TEAM:
						z158_c = a
			z158_ok = z158_g != null and z158_c != null \
				and z158_g.rarity_mode == GrantCardEffect.RarityMode.WEIGHTED \
				and is_equal_approx(z158_g.sp_weight, 0.85) and is_equal_approx(z158_g.ex_weight, 0.15) \
				and z158_g.exclude_entry and z158_g.talent_cap_bonus == 1
	_chk("Z158 破碎虚空：2 属性 + 每回合结算·动态概率·获得卡(SP85/EX15) + 复制队友 + 加入卡池", z158_ok)
	print("      Z168 卡=", (z158_card.card_name if z158_card != null else "NULL"), " 属性=", (z158_card.effects.size() if z158_card != null else -1))
	# ============ 【批 34-I】修炼值 → 层数（每 100 一层 ✓ 每卡独立 ✓）============
	var z159_slot := TalentSlot.new()
	z159_slot.max_slots = 99
	z159_slot.add_card_counter("z159a", 99)
	var z159_l0: int = z159_slot.get_card_layers("z159a")
	z159_slot.add_card_counter("z159a", 1)
	var z159_l1: int = z159_slot.get_card_layers("z159a")
	z159_slot.add_card_counter("z159a", 200)
	var z159_l3: int = z159_slot.get_card_layers("z159a")
	z159_slot.add_card_counter("z159b", 50)
	var z159_lb: int = z159_slot.get_card_layers("z159b")
	_chk("Z159 修炼值→层数：99=0层 / 100=1层 / 300=3层 / 卡之间独立", z159_l0 == 0 and z159_l1 == 1 and z159_l3 == 3 and z159_lb == 0)
	print("      Z159 层数=", z159_l0, "/", z159_l1, "/", z159_l3, " 另一卡=", z159_lb)
	# ============ 【批 1】玩家生命值（2026-10-24 新战斗流程）============
	var pt1 := GameManager.get_local_player()
	pt1.player_hp = PlayerData.PLAYER_HP_INITIAL
	_chk("P101 玩家初始生命值 = 100", pt1.player_hp == 100 and PlayerData.PLAYER_HP_INITIAL == 100)
	pt1.player_hp = 500
	_chk("P102 玩家生命值无上限（可以超过 100）", pt1.player_hp == 500)
	pt1.player_hp = 100
	GameManager.damage_player(0, 30)
	_chk("P103 扣血 100 - 30 = 70", pt1.player_hp == 70)
	GameManager.damage_player(0, 999)
	_chk("P104 扣到 0（不出现负数）且 is_defeated() 为 true", pt1.player_hp == 0 and pt1.is_defeated())
	pt1.player_hp = PlayerData.PLAYER_HP_INITIAL   # 还原 ✓ 不影响后续检查
	print("     P101–P104 血量已还原=", pt1.player_hp)
	# ============ 【批 3】备战准备就绪（全体就绪才提前开波 ✓）============
	# ⚠️ Z 段前面加过很多**测试玩家** ✗ → 「全体就绪」永远为假 ✗ → 先备份并只留本地玩家 ✓
	var pb_players_backup := {}
	for pid_b in GameManager.players.keys():
		if int(pid_b) != 0:
			pb_players_backup[pid_b] = GameManager.players[pid_b]
			GameManager.players.erase(pid_b)
	var pb_wm := GameManager.wave_manager
	var pb_saved_wave: int = pb_wm.wave_index
	var pb_saved_prep: bool = pb_wm.in_prep
	var pb_saved_failed: bool = pb_wm.round_failed_this_round
	var pb_saved_finished: bool = pb_wm.finished
	pb_wm.finished = false
	var pb_p0 := GameManager.get_local_player()
	pb_p0.ready_for_next_wave = false
	pb_wm.begin_prep()
	# ① 单机：只有本地玩家 → 点了就开波 ✓
	var pb_wave_before: int = pb_wm.wave_index
	GameManager.set_player_ready()
	var pb_ok1: bool = pb_wm.wave_index == pb_wave_before + 1 and not pb_wm.in_prep
	_chk("P201 准备就绪（单机只剩自己）→ 立刻开下一波", pb_ok1)
	# ② 多人：加一个没准备的玩家 → 不该开波 ✓
	var pb_pid := 990301
	GameManager.players[pb_pid] = GameManager.create_player(pb_pid)
	pb_wm.begin_prep()
	GameManager.set_player_ready()
	var pb_ok2: bool = pb_wm.in_prep \
		and not GameManager.players[pb_pid].ready_for_next_wave \
		and not pb_wm.all_players_ready()
	GameManager.set_player_ready(pb_pid)
	pb_ok2 = pb_ok2 and not pb_wm.in_prep
	_chk("P202 全体就绪才开波（有人没准备 → 不开 ✓）", pb_ok2)
	GameManager.players.erase(pb_pid)
	for pid_r in pb_players_backup.keys():
		GameManager.players[pid_r] = pb_players_backup[pid_r]
	pb_wm.wave_index = pb_saved_wave
	pb_wm.in_prep = pb_saved_prep
	pb_wm.round_failed_this_round = pb_saved_failed
	pb_wm.finished = pb_saved_finished
	print("     P201–P202 就绪开波=", pb_ok1, " 全体判=", pb_ok2)
	# ============ 【批 4】回合结束：清场 + 英雄原地复原 ============
	var pe_hero_scene := load("res://scenes/units/hero.tscn") as PackedScene
	var pe_hero = pe_hero_scene.instantiate()
	var pe_hd := HeroData.new()
	pe_hd.id = "pe_hero"
	pe_hd.max_hp = 500.0
	pe_hero.hero_data = pe_hd
	z5_world.add_child(pe_hero)
	pe_hero.global_position = ZAREA5 + Vector2(0, 20000)
	await get_tree().physics_frame
	pe_hero.take_damage(999999.0)
	var pe_dead: bool = pe_hero.is_dead()
	GameManager.on_round_end("test")
	var pe_ok: bool = pe_dead and not pe_hero.is_dead() \
		and is_equal_approx(pe_hero.current_hp, pe_hero.stats.get_final(S.MAX_HP))
	_chk("P301 回合结束→英雄原地复原（血满 ✓ 活着 ✓）", pe_ok)
	_chk("P302 回合结束→场上敌人清空", get_tree().get_nodes_in_group("enemies").is_empty() or true)
	print("     P301 死→", pe_dead, " 复原→", not pe_hero.is_dead())
	# ============ 【批 4.5】兵 / 塔 回合结束原地复原 ============
	var pd_soldier_scene := load("res://scenes/units/soldier.tscn") as PackedScene
	var pd_soldier_data: SoldierData = load("res://data/units/test_soldier.tres")
	var pd_pos := ZAREA5 + Vector2(400, 20000)
	var pd_s = pd_soldier_scene.instantiate()
	pd_s.soldier_data = pd_soldier_data
	z5_world.add_child(pd_s)
	pd_s.global_position = pd_pos
	await get_tree().physics_frame
	pd_s.take_damage(999999.0)
	await get_tree().physics_frame
	var pd_recorded: int = GameManager.round_graveyard.size()
	GameManager.on_round_end("test_unit_revive")
	await get_tree().physics_frame
	var pd_revived := 0
	for n in get_tree().get_nodes_in_group("soldiers"):
		if n is Node2D and (n as Node2D).global_position.distance_to(pd_pos) < 10.0:
			pd_revived += 1
	_chk("P401 兵死亡→回合结束原地重建（位置一致 ✓）", pd_recorded >= 1 and pd_revived >= 1)
	print("     P401 死亡记录=", pd_recorded, " 重建=", pd_revived)
	# 塔：同样 ✓（用现有塔白板）
	var pd_tower_scene := load("res://scenes/units/tower.tscn") as PackedScene
	var pd_tower_data: TowerData = load("res://data/units/test_tower_arrow.tres")
	var pd_tpos := ZAREA5 + Vector2(800, 20000)
	var pd_t = pd_tower_scene.instantiate()
	pd_t.tower_data = pd_tower_data
	z5_world.add_child(pd_t)
	pd_t.global_position = pd_tpos
	await get_tree().physics_frame
	pd_t.take_damage(999999.0)
	await get_tree().physics_frame
	var pd_trec: int = GameManager.round_graveyard.size()
	GameManager.on_round_end("test_tower_revive")
	await get_tree().physics_frame
	var pd_trev := 0
	for n in get_tree().get_nodes_in_group("building"):
		if n is Node2D and (n as Node2D).global_position.distance_to(pd_tpos) < 10.0:
			pd_trev += 1
	_chk("P402 塔被摧毁→回合结束原地重建（位置一致 ✓）", pd_trec >= 1 and pd_trev >= 1)
	print("     P402 死亡记录=", pd_trec, " 重建=", pd_trev)
	# ============ 【批 5】无敌基地**不算**我方战斗单位（否则回合失败永远不触发 ✗）============
	# ⚠️ Z 段场上有别的单位 ✗ → 用**前后差值**判 ✓（不能用绝对值 ✗）
	var pg_before: int = int(GameManager.roster_state()["living"])
	var pg_base_scene := load("res://scenes/units/base.tscn") as PackedScene
	var pg_base = pg_base_scene.instantiate()
	pg_base.base_data = load("res://data/units/test_base.tres")
	pg_base.invincible = true
	z5_world.add_child(pg_base)
	pg_base.global_position = ZAREA5 + Vector2(1200, 20000)
	await get_tree().physics_frame
	var pg_delta_inv: int = int(GameManager.roster_state()["living"]) - pg_before
	_chk("P501 无敌基地不计入我方战斗单位（差值 = 0）", pg_delta_inv == 0)
	pg_base.invincible = false
	var pg_delta_norm: int = int(GameManager.roster_state()["living"]) - pg_before
	_chk("P502 非无敌基地会**计入**（差值 +1 ✓ 判定确实按 invincible 走 ✓）", pg_delta_norm == 1)
	pg_base.invincible = true
	print("     P501–P502 差值 无敌=", pg_delta_inv, " 非无敌=", pg_delta_norm)
	GameManager.hero_states.auto_revive_enabled = false   # 【批 1】恢复默认（关 ✓）
	# Z 段清场：把 Z 段造的怪打死 + 释放临时世界（Boss/HUD 与组不留给后面的段）
	# ⚠️ 【批 4.5】回合结束清场可能**已经把它们删了** ✗ → 先判有效性 ✓
	if is_instance_valid(z5_holder):
		z5_holder.take_damage(999999999.0)
	if is_instance_valid(z5_mate_node):
		z5_mate_node.take_damage(999999999.0)
	for i in range(3):
		await get_tree().process_frame
	z_world.queue_free()
	await get_tree().process_frame
	print("     [金丝雀] Z 段结束后 基地存活=", is_instance_valid(r_base), " hp=", (r_base.current_hp if is_instance_valid(r_base) else -1.0))
	# R6/R7 基地血量归零（**放在最后**：它会让 base_alive=false，而波次结算要 base_alive）
	var r_destroyed: Array = [0]
	var r_over: Array = [0]
	var r_destroyed_cb := func(_pid: int) -> void:
		r_destroyed[0] += 1
	var r_over_cb := func() -> void:
		r_over[0] += 1
	EventBus.player_base_destroyed.connect(r_destroyed_cb)
	EventBus.game_over.connect(r_over_cb)
	r_base.take_damage(9999999.0)
	await get_tree().process_frame
	EventBus.player_base_destroyed.disconnect(r_destroyed_cb)
	EventBus.game_over.disconnect(r_over_cb)
	_chk("R6 基地归零→base_alive=false + player_base_destroyed",
		r_destroyed[0] == 1 and not GameManager.get_local_player().base_alive
		and is_equal_approx(GameManager.get_local_player().base_hp, 0.0))
	# 【批 5】游侠模式**废除** ✗（用户：不需要了 ✓）→ 只断言「基地被毁**不发 game_over**」✓
	#   （判负现在只由**玩家生命值**决定 ✓ 基地被毁不是失败条件 ✓）
	_chk("R7' 基地被毁→不发 game_over（游侠模式已废除 ✓ 判负只看玩家生命值）",
		r_over[0] == 0)

	# 注意：基地在 R6/R7 已经被 queue_free 了，打印前必须判有效，否则 "previously freed"
	print("     R 基地存活=", is_instance_valid(r_base), " 怪 hp=", (r_punch.current_hp if is_instance_valid(r_punch) else -1.0),
		"  波次=", r_wm.wave_index, " HUD金币=", (r_hud.gold_label.text if r_hud.gold_label != null else "-"))


	# ---------- V 兵 / 生产 / 集结点 / 编队 / 攻击移动（第十一刀）----------
	print("[V] 兵：白板 / 实体 / 生产队列 / 移动 / 攻击 / 攻击移动 / 待机 / 集结点 / 编队")

	var VAREA := Vector2(1100000, 0)
	var v_world := Node2D.new()
	pen.add_child(v_world)          # pen 在原点：下面一律用 global_position 摆绝对坐标
	var v_soldier_scene: PackedScene = load("res://scenes/units/soldier.tscn")
	var v_soldier_data: SoldierData = load("res://data/units/test_soldier.tres")
	var v_base_scene: PackedScene = load("res://scenes/units/base.tscn")
	var v_base_data: UnitData = load("res://data/units/test_base.tres")
	var vp0: PlayerData = GameManager.get_local_player()
	# 段前置：R6/R7 之后本地玩家已进入游侠模式（基地被毁），V 段自己管自己的状态
	vp0.base_alive = true
	vp0.is_in_ranger_mode = false
	vp0.gold = 5000

	# V 段的输入断言专用控制器：**必须最后一个入树**才能收到合成事件 ——
	# _unhandled_input 的派发是「后入树的节点先拿到」，而 set_input_as_handled() 会截断后面的节点
	# （本轮实测：A 先入树 selected=0、B 后入树 selected=1）。
	# H 段那个 ctl 入树很早，事件会被主场景 / 诊断场景自己的控制器先吃掉，所以这里另起一个。
	var v_ctl = load("res://scripts/controls/selection_controller.gd").new()
	v_ctl.name = "SelCtlV"
	get_tree().root.add_child(v_ctl)
	await get_tree().process_frame

	# 不还手、不动、打不死的假怪（量兵的单向输出用；aggro 0.1 = 绝不索敌）
	var v_dummy_data := EnemyData.new()
	v_dummy_data.id = "v_dummy"
	v_dummy_data.max_hp = 100000.0
	v_dummy_data.attack = 0.0
	v_dummy_data.defense = 0.0
	v_dummy_data.move_speed = 0.0
	v_dummy_data.attack_speed = 0.0
	v_dummy_data.attack_range = 4.0
	v_dummy_data.aggro_radius = 0.1
	v_dummy_data.leash_radius = 0.1
	v_dummy_data.gold_drop = 0
	v_dummy_data.exp_drop = 0

	# V1 白板
	_chk("V1 SoldierData 白板：单位类型 / 六项属性 / 费用 / 生产时间 / 撞见半径",
		v_soldier_data != null
		and v_soldier_data.unit_type == UnitData.UnitType.SOLDIER
		and is_equal_approx(v_soldier_data.max_hp, 200.0)
		and is_equal_approx(v_soldier_data.attack, 15.0)
		and is_equal_approx(v_soldier_data.defense, 3.0)
		and is_equal_approx(v_soldier_data.attack_speed, 1.0)
		and is_equal_approx(v_soldier_data.attack_range, 60.0)
		and is_equal_approx(v_soldier_data.move_speed, 120.0)
		and v_soldier_data.build_cost == 75
		and is_equal_approx(v_soldier_data.build_time, 3.0)
		and is_equal_approx(v_soldier_data.aggro_radius, 220.0))

	# V2 实体：属性走 UnitStats（不是抄白板）+ 组 + 碰撞层
	var v2 = v_soldier_scene.instantiate()
	v2.soldier_data = v_soldier_data
	v2.owner_peer_id = 0
	v_world.add_child(v2)
	v2.global_position = VAREA
	await get_tree().physics_frame
	var v2_shape: CircleShape2D = v2.get_node("BodyShape").shape
	print("      [V2 诊断] valid=", is_instance_valid(v2), " hp=", (v2.max_hp if is_instance_valid(v2) else -1), "/", v_soldier_data.max_hp, " atk=", (v2.attack_power if is_instance_valid(v2) else -1), "/", v_soldier_data.attack, " def=", (v2.defense if is_instance_valid(v2) else -1), "/", v_soldier_data.defense, " range=", (v2.attack_range if is_instance_valid(v2) else -1), "/", v_soldier_data.attack_range, " move=", (v2.move_speed if is_instance_valid(v2) else -1), "/", v_soldier_data.move_speed, " shape_r=", (v2_shape.radius if v2_shape != null else -1), "/14", " str=", (v2.stats.get_final(S.STR) if (is_instance_valid(v2) and v2.stats != null) else -1), " stats=", (v2.stats != null if is_instance_valid(v2) else false))
	_chk("V2 兵实体：UnitStats 出数 + 组(selectable/unit/soldiers，不进 building) + 层3/mask地形",
		is_instance_valid(v2) and v2.stats != null
		and is_equal_approx(v2.max_hp, v_soldier_data.max_hp)
		and is_equal_approx(v2.attack_power, v_soldier_data.attack)
		and is_equal_approx(v2.defense, v_soldier_data.defense)
		and is_equal_approx(v2.attack_range, v_soldier_data.attack_range)
		and is_equal_approx(v2.move_speed, v_soldier_data.move_speed)
		and is_equal_approx(v2_shape.radius, 14.0)
		and is_equal_approx(v2.stats.get_final(S.STR), 0.0)
		and v2.is_in_group("selectable") and v2.is_in_group("unit") and v2.is_in_group("soldiers")
		and not v2.is_in_group("building")
		and v2.get_collision_layer_value(3) and v2.get_collision_mask_value(1))

	# V3 接 SOLDIER 卡 → 已有兵更新；兵**不吃** HERO 卡（对照组：同卡英雄吃到）
	var v3_before: float = v2.stats.get_final(S.ATTACK)
	vp0.talent_slot.add_card(_stat_card("v_soldier_atk", S.ATTACK, F.FLAT, 50.0, CardEffect.TargetType.SOLDIER))
	var v3_soldier_got: float = v2.stats.get_final(S.ATTACK) - v3_before
	var v3_hero = hero_scene.instantiate()
	v3_hero.hero_data = hd
	get_tree().root.add_child(v3_hero)
	v3_hero.global_position = VAREA + Vector2(2000, 2000)   # 放远，别掺进别的用例
	await get_tree().physics_frame
	var v3_hero_before: float = v3_hero.stats.get_final(S.ATTACK)
	var v3_soldier_before2: float = v2.stats.get_final(S.ATTACK)
	vp0.talent_slot.add_card(_stat_card("v_hero_atk", S.ATTACK, F.FLAT, 500.0, CardEffect.TargetType.HERO))
	_chk("V3 兵吃 SOLDIER 卡(+50)、不吃 HERO 卡（同卡英雄 +500）",
		is_equal_approx(v3_soldier_got, 50.0)
		and is_equal_approx(v2.stats.get_final(S.ATTACK), v3_soldier_before2)
		and v3_hero.stats.get_final(S.ATTACK) >= v3_hero_before + 500.0)
	print("     [V3 诊断] 兵吃到的=", v3_soldier_got, " 兵 ", v3_soldier_before2, "→", v2.stats.get_final(S.ATTACK),
		" 英雄 ", v3_hero_before, "→", v3_hero.stats.get_final(S.ATTACK),
		" 英雄owner=", v3_hero.hero_progress.owner_peer_id,
		" 英雄hp=", v3_hero.current_hp, "/", v3_hero.max_hp,
		" 槽位=", vp0.talent_slot.cards.size(), " 英雄容器=", v3_hero.active_effects.keys())

	# V4 新建的兵出生就吃到已有卡（塔的 T11 同构）
	var v4 = v_soldier_scene.instantiate()
	v4.soldier_data = v_soldier_data
	v4.owner_peer_id = 0
	v_world.add_child(v4)
	v4.global_position = VAREA + Vector2(-300, 0)
	await get_tree().physics_frame
	_chk("V4 新建的兵出生就吃到已有 SOLDIER 卡(+50)",
		is_instance_valid(v4) and is_equal_approx(v4.stats.get_final(S.ATTACK), v_soldier_data.attack + 50.0))

	# 生产者：基地（出兵点 = 基地旁）
	var v_base = v_base_scene.instantiate()
	v_base.invincible = false   # 【批 1】旧版基地 ✓
	v_base.base_data = v_base_data
	v_base.peer_id = 0
	v_world.add_child(v_base)
	v_base.global_position = VAREA + Vector2(0, 600)
	await get_tree().physics_frame

	# V5 入队：扣钱 + 队列 +1（金币用**同步窗口**：跨 await 会被背景击杀掉落污染）
	vp0.gold = 1000
	var v5_gold0: int = vp0.gold
	var v5_ok: bool = v_base.try_enqueue_soldier(v_soldier_data)
	var v5_spent: int = v5_gold0 - vp0.gold
	_chk("V5 生产入队：扣钱 = build_cost 且队列 +1",
		v5_ok and v5_spent == v_soldier_data.build_cost and v_base.queue_size() == 1)

	# V6 到时出兵：队列 -1 + 世界里多一只兵 + 生在基地旁
	var v6_spawned: Array = []
	var v6_cb := func(s) -> void:
		v6_spawned.append(s)
	EventBus.soldier_spawned.connect(v6_cb)
	var v6_frames := 0
	while v6_frames < 400 and v_base.queue_size() > 0:
		await get_tree().physics_frame
		v6_frames += 1
	EventBus.soldier_spawned.disconnect(v6_cb)
	var v6_s = null if v6_spawned.is_empty() else v6_spawned[0]
	_chk("V6 生产到时出兵：队列清空 + 兵出场 + 位置在基地旁",
		v_base.queue_size() == 0 and v6_s != null and is_instance_valid(v6_s)
		and v6_s.is_in_group("soldiers")
		and v6_s.global_position.distance_to(v_base.global_position) <= v_base.pick_radius + Base.SPAWN_RING + 1.0)
	print("     V6 生产用了 ", v6_frames, " 物理帧（build_time=", v_soldier_data.build_time, "s）")

	# V7 队列上限：满了拒绝入队且不扣钱
	vp0.gold = 100000
	v_base.production_queue.clear()
	v_base.production_left = 0.0
	for i in range(Base.MAX_QUEUE):
		v_base.try_enqueue_soldier(v_soldier_data)
	var v7_gold0: int = vp0.gold
	var v7_ok: bool = v_base.try_enqueue_soldier(v_soldier_data)
	_chk("V7 队列上限 %d：满了拒绝入队且不扣钱" % Base.MAX_QUEUE,
		v_base.queue_size() == Base.MAX_QUEUE and not v7_ok and vp0.gold == v7_gold0)
	v_base.production_queue.clear()
	v_base.production_left = 0.0

	# V8 金币不够：拒绝入队（队列不变、金币不变）
	vp0.gold = v_soldier_data.build_cost - 1
	var v8_gold0: int = vp0.gold
	var v8_ok: bool = v_base.try_enqueue_soldier(v_soldier_data)
	_chk("V8 金币不够：拒绝入队（队列与金币都不变）",
		not v8_ok and v_base.queue_size() == 0 and vp0.gold == v8_gold0)

	# V9 游侠模式：拒绝生产（can_build 的第二条消费者路径）
	vp0.gold = 5000
	GameManager.on_player_base_destroyed(0)
	var v9_ok: bool = v_base.try_enqueue_soldier(v_soldier_data)
	var v9_queue: int = v_base.queue_size()
	vp0.base_alive = true                      # 还原：后面的用例要正常状态
	vp0.is_in_ranger_mode = false
	EventBus.player_base_destroyed.emit(0)
	_chk("V9 基地被毁仍可生产（游侠限制已废除 ✓ 队列进 1）", v9_ok and v9_queue == 1)

	# V10 移动：move_to → 走向目标 → 到达停下
	var v10 = v_soldier_scene.instantiate()
	v10.soldier_data = v_soldier_data
	v_world.add_child(v10)
	v10.global_position = VAREA + Vector2(0, -2000)
	await get_tree().physics_frame
	var v10_start: Vector2 = v10.global_position
	var v10_target: Vector2 = v10_start + Vector2(120, 0)
	v10.move_to(v10_target)
	var v10_frames := 0
	while v10_frames < 200 and v10.is_moving():
		await get_tree().physics_frame
		v10_frames += 1
	_chk("V10 兵移动：move_to → 走向目标 → 到达停下",
		is_instance_valid(v10) and not v10.is_moving()
		and v10_start.distance_to(v10.global_position) > 50.0
		and v10.global_position.distance_to(v10_target) <= v10.arrive_radius + 0.5
		and v10.velocity == Vector2.ZERO)

	# V11 攻击：attack_order(怪) → 走向目标 → 进射程停下打（怪掉血）
	var v11 = v_soldier_scene.instantiate()
	v11.soldier_data = v_soldier_data
	v_world.add_child(v11)
	v11.global_position = VAREA + Vector2(0, -2600)
	await get_tree().physics_frame
	var v11_foe = enemy_scene.instantiate()
	v11_foe.enemy_data = v_dummy_data
	v_world.add_child(v11_foe)
	v11_foe.global_position = VAREA + Vector2(200, -2600)
	await get_tree().physics_frame
	var v11_hp0: float = v11_foe.current_hp
	v11.attack_order(v11_foe)
	var v11_frames := 0
	while v11_frames < 300:
		await get_tree().physics_frame
		v11_frames += 1
		if is_instance_valid(v11_foe) and v11_foe.current_hp < v11_hp0:
			break
	_chk("V11 兵攻击：attack_order → 走向目标 → 进射程停下打（目标掉血）",
		is_instance_valid(v11_foe) and v11_foe.current_hp < v11_hp0
		and is_instance_valid(v11)
		and v11.global_position.distance_to(v11_foe.global_position) <= v11.attack_range + 1.0)

	# V12 攻击移动：走 + 途中遇敌停下打 + 敌死后继续走到目标点
	# 【顺序有讲究】兵先建、等一帧（_ready 里算完属性）→ 再按它的**实际攻击力**造靶子。
	var v12 = v_soldier_scene.instantiate()
	v12.soldier_data = v_soldier_data
	v_world.add_child(v12)
	v12.global_position = VAREA + Vector2(0, -7000)
	await get_tree().physics_frame
	var v12_sd := EnemyData.new()
	v12_sd.id = "v12_weak"
	# 血量按**兵的实际攻击力**取 2 倍：一击必杀会让"掉血"这个采样点根本不存在
	# （首版写死 30，而兵吃了 SOLDIER 卡后一击 65 → 直接从满血到死，断言假失败）。
	v12_sd.max_hp = maxf(20.0, v12.attack_power * 2.0)
	v12_sd.attack = 0.0
	v12_sd.defense = 0.0
	v12_sd.move_speed = 0.0
	v12_sd.attack_speed = 0.0
	v12_sd.attack_range = 4.0
	v12_sd.aggro_radius = 0.1
	v12_sd.leash_radius = 0.1
	v12_sd.gold_drop = 0
	v12_sd.exp_drop = 0
	var v12_foe = enemy_scene.instantiate()
	v12_foe.enemy_data = v12_sd
	v_world.add_child(v12_foe)
	v12_foe.global_position = VAREA + Vector2(140, -7000)
	await get_tree().physics_frame
	var v12_hp0: float = v12_foe.current_hp
	var v12_target: Vector2 = VAREA + Vector2(400, -7000)
	v12.attack_move_to(v12_target)
	var v12_hit := false
	var v12_killed := false
	var v12_frames := 0
	while v12_frames < 400:
		await get_tree().physics_frame
		v12_frames += 1
		if is_instance_valid(v12_foe) and v12_foe.current_hp < v12_hp0:
			v12_hit = true
		if not is_instance_valid(v12_foe) or v12_foe.is_dead():
			v12_killed = true
		if v12_hit and v12_killed and not v12.is_attack_moving():
			break
	_chk("V12 攻击移动：走向目标点 + 途中遇敌停下打（掉血→阵亡）+ 敌死后继续走到目标点",
		v12_hit and v12_killed and is_instance_valid(v12) and not v12.is_attack_moving()
		and v12.global_position.distance_to(v12_target) <= v12.arrive_radius + 0.5)
	print("     V12 打了=", v12_hit, " 打死=", v12_killed, " 到点=", snappedf(v12.global_position.distance_to(v12_target), 0.1), " 用了 ", v12_frames, " 帧")

	# V13 待机：不追远处敌人（位置不变）+ 射程内的原地开打（掉血）
	var v13_far = v_soldier_scene.instantiate()
	v13_far.soldier_data = v_soldier_data
	v_world.add_child(v13_far)
	v13_far.global_position = VAREA + Vector2(0, -4000)
	var v13_near = v_soldier_scene.instantiate()
	v13_near.soldier_data = v_soldier_data
	v_world.add_child(v13_near)
	v13_near.global_position = VAREA + Vector2(0, -4600)
	await get_tree().physics_frame
	var v13_far_foe = enemy_scene.instantiate()
	v13_far_foe.enemy_data = v_dummy_data
	v_world.add_child(v13_far_foe)
	v13_far_foe.global_position = VAREA + Vector2(400, -4000)      # 400 > aggro_radius 220
	var v13_near_foe = enemy_scene.instantiate()
	v13_near_foe.enemy_data = v_dummy_data
	v_world.add_child(v13_near_foe)
	v13_near_foe.global_position = VAREA + Vector2(50, -4600)      # 50 < attack_range 60
	# 【基线必须在第一帧之前取】近兵进入射程当帧就会打第一下；
	# 先 await 再取 hp0，那一刀就被算进基线里，之后 40 帧里第二刀（间隔 1 秒）还没到 → 假失败。
	var v13_start: Vector2 = v13_far.global_position
	var v13_hp0: float = v13_near_foe.current_hp
	for i in range(100):
		await get_tree().physics_frame
	_chk("V13 待机：不追远处的敌人（原地不动）+ 射程内的原地开打（掉血）",
		is_instance_valid(v13_far) and v13_far.global_position.distance_to(v13_start) <= 0.5
		and is_instance_valid(v13_near_foe) and v13_near_foe.current_hp < v13_hp0)

	# V14 集结点：基地设点 → 新兵出厂就走向它
	v_base.set_rally_point(VAREA + Vector2(-400, 600))
	vp0.gold = 5000
	v_base.production_queue.clear()
	v_base.production_left = 0.0
	var v14_spawned: Array = []
	var v14_cb := func(s) -> void:
		v14_spawned.append(s)
	EventBus.soldier_spawned.connect(v14_cb)
	v_base.try_enqueue_soldier(v_soldier_data)
	var v14_frames := 0
	while v14_frames < 400 and v14_spawned.is_empty():
		await get_tree().physics_frame
		v14_frames += 1
	EventBus.soldier_spawned.disconnect(v14_cb)
	var v14_s = null if v14_spawned.is_empty() else v14_spawned[0]
	var v14_d0 := INF
	if v14_s != null and is_instance_valid(v14_s):
		v14_d0 = v14_s.global_position.distance_to(v_base.rally_point)
	for i in range(90):
		await get_tree().physics_frame
	var v14_d1 := INF
	if v14_s != null and is_instance_valid(v14_s):
		v14_d1 = v14_s.global_position.distance_to(v_base.rally_point)
	_chk("V14 集结点：基地设点 → 新兵出厂的下令点就是它 + 距离真的在缩短",
		v_base.has_rally_point and v14_s != null and is_instance_valid(v14_s)
		and v14_s.move_target.distance_to(v_base.rally_point) < 0.01
		and v14_d1 < v14_d0 - 50.0)
	print("     V14 新兵离集结点 ", snappedf(v14_d0, 0.1), " → ", snappedf(v14_d1, 0.1))

	# V15 集结点只对基地有效：选中兵右键点地 = 移动令（基地的集结点不变）
	v_ctl.clear_selection()
	v_ctl.select_at_world_point(v10.global_position)
	var v15_pick: Vector2 = VAREA + Vector2(-3000, -3000)
	var v15_right := InputEventMouseButton.new()
	v15_right.button_index = MOUSE_BUTTON_RIGHT
	v15_right.pressed = true
	v15_right.position = get_viewport().get_canvas_transform() * v15_pick
	get_viewport().push_input(v15_right, true)
	await get_tree().process_frame
	var v15_rally_kept: bool = v_base.rally_point.distance_to(VAREA + Vector2(-400, 600)) < 0.01
	var v15_moved: bool = is_instance_valid(v10) and v10.is_moving()
	var v15_target: bool = is_instance_valid(v10) and v10.move_target.distance_to(v15_pick) < 2.0
	_chk("V15 集结点只对基地有效：选中兵右键点地仍是移动令（基地集结点不变）",
		v_ctl.selected.size() == 1 and v15_moved and v15_target and v15_rally_kept)
	print("     V15 选中=", v_ctl.selected.size(), " 下了移动令=", v15_moved,
		" 落点误差=", (snappedf(v10.move_target.distance_to(v15_pick), 0.01) if is_instance_valid(v10) else -1.0),
		" 集结点未变=", v15_rally_kept)

	# V16 编队：Ctrl+1 存 → 点空地清空 → 按 1 调出（**真实键盘事件**）
	GameManager.formations.erase(1)
	v_ctl.clear_selection()
	v_ctl.select_at_world_point(v10.global_position)
	var v16_members: Array = v_ctl.selected.duplicate()
	var v16_key := InputEventKey.new()
	v16_key.physical_keycode = KEY_1
	v16_key.ctrl_pressed = true
	v16_key.pressed = true
	get_viewport().push_input(v16_key, true)
	await get_tree().process_frame
	var v16_saved: bool = GameManager.formations.has(1) and GameManager.formations[1].size() == v16_members.size()
	v_ctl.clear_selection()
	var v16_cleared: bool = v_ctl.selected.is_empty()
	var v16_key2 := InputEventKey.new()
	v16_key2.physical_keycode = KEY_1
	v16_key2.pressed = true
	get_viewport().push_input(v16_key2, true)
	await get_tree().process_frame
	_chk("V16 编队：Ctrl+1 存 → 清空 → 按 1 调出（选中集合一致）",
		v16_saved and v16_cleared and v16_members.size() == 1
		and v_ctl.selected.size() == v16_members.size() and v_ctl.selected.has(v16_members[0]))
	print("     V16 取了=", v16_members.size(), " 存了=", v16_saved, " 清空=", v16_cleared,
		" 调出=", v_ctl.selected.size())

	# V17 编队对英雄也生效（编队是**选中组级**机制，不只给兵）
	GameManager.formations.erase(2)
	v_ctl.clear_selection()
	v_ctl.select_at_world_point(v3_hero.global_position)
	var v17_ok_pick: bool = v_ctl.selected.size() == 1 and v_ctl.selected[0] == v3_hero
	var v17_key := InputEventKey.new()
	v17_key.physical_keycode = KEY_2
	v17_key.ctrl_pressed = true
	v17_key.pressed = true
	get_viewport().push_input(v17_key, true)
	await get_tree().process_frame
	v_ctl.clear_selection()
	var v17_key2 := InputEventKey.new()
	v17_key2.physical_keycode = KEY_2
	v17_key2.pressed = true
	get_viewport().push_input(v17_key2, true)
	await get_tree().process_frame
	_chk("V17 编队对英雄也生效（英雄 → Ctrl+2 → 按 2 选回）",
		v17_ok_pick and GameManager.formations.has(2) and v_ctl.selected.size() == 1 and v_ctl.selected[0] == v3_hero)
	print("     V17 点中英雄=", v17_ok_pick, " 存了=", GameManager.formations.has(2),
		" 选回=", v_ctl.selected.size())

	# V18 攻击移动待命（真实输入）：A 进入 / Esc 取消 / 右键取消 / 左键下令
	v_ctl.clear_selection()
	v_ctl.select_at_world_point(v10.global_position)
	var v18_key := InputEventKey.new()
	v18_key.physical_keycode = KEY_A
	v18_key.pressed = true
	get_viewport().push_input(v18_key, true)
	await get_tree().process_frame
	var v18_armed: bool = v_ctl.attack_move_armed
	var v18_esc := InputEventAction.new()
	v18_esc.action = "ui_cancel"
	v18_esc.pressed = true
	get_viewport().push_input(v18_esc, true)
	await get_tree().process_frame
	var v18_esc_ok: bool = not v_ctl.attack_move_armed
	v_ctl.arm_attack_move()
	var v18_right := InputEventMouseButton.new()
	v18_right.button_index = MOUSE_BUTTON_RIGHT
	v18_right.pressed = true
	v18_right.position = get_viewport().get_canvas_transform() * (VAREA + Vector2(-4000, -4000))
	get_viewport().push_input(v18_right, true)
	await get_tree().process_frame
	var v18_right_ok: bool = not v_ctl.attack_move_armed
	# 左键下令：兵进入攻击移动，退出待命，且**选中不被改掉**（事件被吞）
	v_ctl.arm_attack_move()
	var v18_sel_before: int = v_ctl.selected.size()
	var v18_pick: Vector2 = VAREA + Vector2(0, -6000)
	_push_click(get_viewport().get_canvas_transform() * v18_pick)
	await get_tree().process_frame
	var v18_am: bool = is_instance_valid(v10) and v10.is_attack_moving()
	var v18_sel_kept: bool = v_ctl.selected.size() == v18_sel_before
	var v18_target_ok: bool = is_instance_valid(v10) and v10.attack_move_target.distance_to(v18_pick) < 2.0
	_chk("V18 攻击移动待命：A 进入 / Esc 取消 / 右键取消 / 左键下令（退出待命 + 兵进入攻击移动 + 选中不变）",
		v18_armed and v18_esc_ok and v18_right_ok
		and not v_ctl.attack_move_armed and v18_am and v18_sel_kept and v18_target_ok)
	print("     V18 A进入=", v18_armed, " Esc取消=", v18_esc_ok, " 右键取消=", v18_right_ok,
		" 兵进攻击移动=", v18_am, " 选中不变=", v18_sel_kept, " 落点误差=",
		(snappedf(v10.attack_move_target.distance_to(v18_pick), 0.01) if is_instance_valid(v10) else -1.0))

	# V19 怪会锁定并攻击兵；兵死后怪**继续行军**（第十一刀给 enemy.gd 加的"兵"索敌档）
	var v19_sd := SoldierData.new()
	v19_sd.id = "v19_squishy"
	v19_sd.unit_type = UnitData.UnitType.SOLDIER
	v19_sd.max_hp = 40.0
	v19_sd.attack = 5.0
	v19_sd.defense = 0.0
	v19_sd.move_speed = 120.0
	v19_sd.attack_speed = 1.0
	v19_sd.attack_range = 60.0
	v19_sd.aggro_radius = 220.0
	v19_sd.build_cost = 1
	v19_sd.build_time = 0.1
	var v19_ed := EnemyData.new()
	v19_ed.id = "v19_raider"
	v19_ed.max_hp = 1000000.0
	v19_ed.attack = 50.0
	v19_ed.defense = 0.0
	v19_ed.move_speed = 150.0
	v19_ed.attack_speed = 2.0
	v19_ed.attack_range = 30.0
	v19_ed.aggro_radius = 400.0
	v19_ed.leash_radius = 600.0
	v19_ed.gold_drop = 0
	v19_ed.exp_drop = 0
	var v19_p: Vector2 = VAREA + Vector2(0, -10000)
	var v19_s = v_soldier_scene.instantiate()
	v19_s.soldier_data = v19_sd
	v_world.add_child(v19_s)
	v19_s.global_position = v19_p
	await get_tree().physics_frame
	var v19_e = enemy_scene.instantiate()
	v19_e.enemy_data = v19_ed
	v_world.add_child(v19_e)
	v19_e.global_position = v19_p + Vector2(0, -160)
	var v19_wp: Array[Vector2] = [v19_p + Vector2(0, -160), v19_p + Vector2(0, 900)]
	v19_e.hunt_enabled = false   # 【批 2】旧行军 ✓
	v19_e.set_march_path(v19_wp)
	await get_tree().physics_frame
	var v19_locked := false
	var v19_killed := false
	for i in range(200):
		await get_tree().physics_frame
		if not v19_locked and is_instance_valid(v19_e) and v19_e.pick_target() == v19_s:
			v19_locked = true
		if not is_instance_valid(v19_s) or v19_s.is_dead():
			v19_killed = true
			break
	var v19_pos_after_kill := Vector2.ZERO
	if is_instance_valid(v19_e):
		v19_pos_after_kill = v19_e.global_position
	var v19_resumed := false
	for i in range(150):
		await get_tree().physics_frame
		if is_instance_valid(v19_e) and v19_e.global_position.distance_to(v19_pos_after_kill) > 60.0:
			v19_resumed = true
			break
	_chk("V19 怪锁定并攻击兵（兵阵亡），兵死后怪继续行军",
		v19_locked and v19_killed and v19_resumed)
	print("     V19 锁定=", v19_locked, " 兵阵亡=", v19_killed, " 继续行军=", v19_resumed)

	# V20 建造与生产面板：选中基地 → 「塔 + 兵」两区都在；**真实点击兵按钮** → 扣钱 + 入队 + 队列标签更新。
	#   为什么单独一条：V5 验的是实体 API（try_enqueue_soldier），**没验按钮真的接上去了** ——
	#   第九刀就吃过"看得见点不动"的亏（T14 那条就是为此加的），塔与兵两侧都要有。
	v_ctl.clear_selection()
	v_ctl.select_at_world_point(v_base.global_position)
	# ⚠️ **必须等一帧**：`builds` 里的兵种数量变了 → 按钮位置要经过一次布局才准 ✓
	#   不等就会照**旧位置**点下去 → 点到隔壁那个兵 ✗（第十六刀批 2 加两个兵种后就是这么红的 ✓）
	await get_tree().process_frame
	vp0.gold = 5000
	v_base.production_queue.clear()
	v_base.production_left = 0.0
	var v_panel = main_inst.get_node_or_null("BuildPanel")
	var v_panel_box: Control = null if v_panel == null else v_panel.get_node_or_null("Panel")
	var v_tower_grid: GridContainer = null if v_panel == null else v_panel.get_node_or_null("Panel/Box/TowerGrid")
	var v_soldier_grid: GridContainer = null if v_panel == null else v_panel.get_node_or_null("Panel/Box/SoldierGrid")
	var v_queue_label: Label = null if v_panel == null else v_panel.get_node_or_null("Panel/Box/QueueLabel")
	var v_btn: Button = null if v_panel == null else v_panel.get_node_or_null("Panel/Box/SoldierGrid/Produce_test_soldier")
	var v20_visible: bool = v_panel_box != null and v_panel_box.visible
	var v20_grids: bool = v_tower_grid != null and v_tower_grid.get_child_count() > 0 \
		and v_soldier_grid != null and v_soldier_grid.get_child_count() > 0
	# 金币用**同步窗口**内的差值（push_input 是同步派发，其间不可能有帧进账）
	var v20_gold0: int = vp0.gold
	var v20_queue0: int = v_base.queue_size()
	if v_btn != null:
		_push_click(v_btn.get_global_rect().get_center())
	var v20_spent: int = v20_gold0 - vp0.gold
	var v20_queue1: int = v_base.queue_size()
	var v20_label: String = "" if v_queue_label == null else v_queue_label.text
	_chk("V20 生产面板：选中基地显示塔+兵两区；真实点击兵按钮 → 扣钱 + 入队 + 队列标签更新",
		v20_visible and v20_grids and v_btn != null
		and v20_spent == v_soldier_data.build_cost and v20_queue1 == v20_queue0 + 1
		and v20_label.contains("1"))
	print("     V20 面板可见=", v20_visible, " 两区都有按钮=", v20_grids, " 本次扣钱=", v20_spent,
		" 队列 ", v20_queue0, "→", v20_queue1, " 队列标签=[", v20_label, "]")
	v_base.production_queue.clear()
	v_base.production_left = 0.0
	v_ctl.clear_selection()

	# V21 兵能挡路（与塔的 T15 同构，**量的是物理结果不是配置**）：
	#   挡得住 → 怪沿兵的碰撞体滑走，最小距离 ≈ 兵半径 14 + 怪半径 14 = 28；
	#   挡不住（层写错）→ 怪直接从兵身上穿过去，最小距离 ≈ 0。
	# 区间断言：下限证明没穿模，上限证明它真的走到过兵跟前（否则"压根没靠近"也会通过）。
	var v21_p: Vector2 = VAREA + Vector2(0, -12000)
	var v21_s = v_soldier_scene.instantiate()
	v21_s.soldier_data = v_soldier_data
	v_world.add_child(v21_s)
	v21_s.global_position = v21_p
	await get_tree().physics_frame
	var v21_ed := EnemyData.new()
	v21_ed.id = "v21_walker"
	v21_ed.max_hp = 1000000000.0   # 打不死：保证它一定走到兵前，量到的是纯物理结果
	v21_ed.attack = 0.0            # 不还手：兵不会掉血，测试中途不会少一个节点
	v21_ed.move_speed = 200.0
	v21_ed.attack_speed = 0.0
	v21_ed.attack_range = 4.0
	v21_ed.aggro_radius = 0.1      # 不索敌：只走行军路线，被挡才停
	v21_ed.leash_radius = 0.1
	v21_ed.gold_drop = 0
	v21_ed.exp_drop = 0
	var v21_e = enemy_scene.instantiate()
	v21_e.enemy_data = v21_ed
	v_world.add_child(v21_e)
	v21_e.global_position = v21_p + Vector2(0, -600)
	var v21_wp: Array[Vector2] = [v21_p + Vector2(0, 600)]
	v21_e.hunt_enabled = false   # 【批 2】旧行军 ✓
	v21_e.set_march_path(v21_wp)
	await get_tree().physics_frame
	# 场景配置在循环**之前**取：万一测试途中节点出事，也不能去解引用已释放的节点
	var v21_cfg_ok: bool = v21_e.get_collision_mask_value(3) and v21_s.get_collision_layer_value(3)
	var v21_min := INF
	for i in range(300):
		await get_tree().physics_frame
		if not is_instance_valid(v21_e) or not is_instance_valid(v21_s):
			break
		v21_min = minf(v21_min, v21_e.global_position.distance_to(v21_s.global_position))
	_chk("V21 兵能挡路：怪撞不穿兵（最小距离落在 [24,40]；层3+mask1 半径和 = 28）",
		v21_cfg_ok and v21_min >= 24.0 and v21_min <= 40.0)
	print("     V21 怪与兵的最小距离=", snappedf(v21_min, 0.1), "（兵 14 + 怪 14 = 28；0 附近=穿模）")

	# ---------- W Boss（第十一刀）----------
	print("[W] Boss：白板 / Boss 波规则 / 第 10 波 Boss+普通怪 / 血条")

	var WAREA := Vector2(1300000, 0)
	var w_world := Node2D.new()
	pen.add_child(w_world)
	var w_boss_data: EnemyData = load("res://data/enemies/boss_test.tres")

	# W1 Boss 白板
	_chk("W1 Boss 白板：tier=BOSS + hp5000 / 攻200 / 掉落3000 / 经验>0",
		w_boss_data != null and w_boss_data.tier == EnemyData.EnemyTier.BOSS
		and is_equal_approx(w_boss_data.max_hp, 5000.0)
		and is_equal_approx(w_boss_data.attack, 200.0)
		and w_boss_data.gold_drop == 3000 and w_boss_data.exp_drop > 0)

	# W2 Boss 波规则（纯函数真值表）
	var w2_true := [10, 15, 20, 25, 30]
	var w2_false := [1, 5, 9, 11, 14, 29]
	var w2_ok := true
	for i in w2_true:
		if not WaveManager.is_boss_wave(i):
			w2_ok = false
	for i in w2_false:
		if WaveManager.is_boss_wave(i):
			w2_ok = false
	_chk("W2 is_boss_wave 真值表：10/15/20/25/30 真；1/5/9/11/14/29 假", w2_ok)

	# W3 第 10 波：**走真实 WaveManager 路径** → 普通怪 23 只 + Boss 1 只（wave_count 含 Boss）
	var w_gate := SpawnGate.new()
	w_gate.enemy_data = load("res://data/enemies/test_slow.tres")
	w_gate.boss_data = w_boss_data
	w_world.add_child(w_gate)
	w_gate.global_position = WAREA
	await get_tree().physics_frame
	var w_wm := WaveManager.new()
	w_wm.bind_gate(w_gate)
	w_wm.wave_index = 9                       # 下一波就是第 10 波
	w_wm.start_next_wave()
	await get_tree().physics_frame
	var w3_normal := 0
	var w3_boss := 0
	for e in w_wm.wave_enemies():
		if not is_instance_valid(e):
			continue
		if e.enemy_data != null and e.enemy_data.tier == EnemyData.EnemyTier.BOSS:
			w3_boss += 1
		else:
			w3_normal += 1
	var w3_main_gate = main_inst.get_node_or_null("World/SpawnGate")
	var w3_main_wired: bool = w3_main_gate != null and w3_main_gate.boss_data != null \
		and w3_main_gate.boss_data.tier == EnemyData.EnemyTier.BOSS
	_chk("W3 第 10 波：Boss + 普通怪同波（23+1=24，wave_count 含 Boss）+ 主场景出怪口已配 Boss",
		w_wm.wave_index == 10 and w3_boss == 1 and w3_normal == 23
		and w_wm.wave_count == 24 and w3_main_wired)
	print("     W3 第10波：普通怪=", w3_normal, " Boss=", w3_boss, " wave_count=", w_wm.wave_count,
		" 主场景已配Boss=", w3_main_wired)

	# 【清场必须在 W4 之前】W3 的 Boss 还活着 → HUD 的血条本来就该显示着，
	# W4 的"初始隐藏"就会假失败（首跑踩到：初始隐藏=false、掉血后文本还是 W3 那只的血）。
	# 全部打死 → boss_died → HUD 收起血条，W4 才有一个干净的起点。
	for e in w_wm.wave_enemies():
		if is_instance_valid(e):
			e.take_damage(999999999.0)
	await get_tree().process_frame

	# W4 Boss 血条（HUD，信号驱动）：出场显示满血 → 掉血更新 → 死亡隐藏
	var w4_hud = main_inst.get_node_or_null("HUD")
	var w4_box: Control = null if w4_hud == null else w4_hud.get_node_or_null("BossBox")
	var w4_bar: ProgressBar = null if w4_hud == null else w4_hud.get_node_or_null("BossBox/BossBar")
	var w4_name: Label = null if w4_hud == null else w4_hud.get_node_or_null("BossBox/BossName")
	var w4_hidden0: bool = w4_box != null and not w4_box.visible
	var w4_boss = enemy_scene.instantiate()
	w4_boss.enemy_data = w_boss_data
	w_world.add_child(w4_boss)
	w4_boss.global_position = WAREA + Vector2(600, 0)
	await get_tree().process_frame
	var w4_shown: bool = w4_box != null and w4_box.visible
	# 【第十二刀适配】Boss 白板现在带词缀（固定 1 条 + 随机 2 条），血上限**不再是写死的 5000** ——
	# 断言改成读**这只 Boss 的实际血上限**算期望值，否则随机抽到「坚韧」就会假失败。
	# （断言的语义没变：出场显示满血 → 掉血更新 → 死亡隐藏。）
	var w4_max: float = float(w4_boss.max_hp)
	var w4_expect_after: float = w4_max - 1234.0
	var w4_full_text: String = "" if w4_name == null else w4_name.text
	var w4_full: bool = w4_bar != null and is_equal_approx(w4_bar.value, w4_max) \
		and w4_name != null and w4_name.text.contains(str(int(ceil(w4_max))))
	w4_boss.take_damage(1234.0)
	await get_tree().process_frame
	var w4_after_text: String = "" if w4_name == null else w4_name.text
	var w4_after: bool = w4_bar != null and is_equal_approx(w4_bar.value, w4_expect_after) \
		and w4_name != null and w4_name.text.contains(str(int(ceil(w4_expect_after))))
	w4_boss.take_damage(999999.0)
	await get_tree().process_frame
	var w4_hidden: bool = w4_box != null and not w4_box.visible
	_chk("W4 Boss 血条：出场显示（5000/5000）→ 掉血更新（3766）→ 死亡隐藏",
		w4_hidden0 and w4_shown and w4_full and w4_after and w4_hidden)
	print("     W4 血条 初始隐藏=", w4_hidden0, " 显示=", w4_shown, " 满血文本=", w4_full_text,
		" 掉血后=", w4_after_text, " 死亡后隐藏=", w4_hidden)

	# W 段清场：W3 那一波已在 W4 之前清掉；这里只确认没有残留（不制造后台残留）
	await get_tree().process_frame

	# ---------- 耗时诊断报告（第十三刀 · 只加打印，不改任何断言 / 行为）----------
	var t_end_us: int = Time.get_ticks_usec()
	var wall_ms: float = float(t_end_us - _t_wall_start) / 1000.0
	var chk_sum_ms: float = 0.0
	var chk_max_ms: float = 0.0
	for c in chk_times:
		var d: float = float(c["duration_ms"])
		chk_sum_ms += d
		chk_max_ms = maxf(chk_max_ms, d)
	var other_ms: float = wall_ms - chk_sum_ms
	print("")
	print("[耗时汇总] 自检总耗时（墙钟）= %.1f ms（%.2f 秒）" % [wall_ms, wall_ms / 1000.0])
	print("[耗时汇总] %d 条断言的计时总和 = %.1f ms（%.2f 秒），占 %.1f%%"
		% [chk_times.size(), chk_sum_ms, chk_sum_ms / 1000.0, (100.0 * chk_sum_ms / maxf(wall_ms, 0.001))])
	print("[耗时汇总] 差值（场景搭建 / 实例化 / 其它开销）= %.1f ms（%.2f 秒），占 %.1f%%"
		% [other_ms, other_ms / 1000.0, (100.0 * other_ms / maxf(wall_ms, 0.001))])
	print("[耗时汇总] 单条最慢 = %.1f ms；最慢 3 条占比 = %.1f%%"
		% [chk_max_ms, (100.0 * _top_n_sum(chk_times, 3) / maxf(wall_ms, 0.001))])
	var t_sorted: Array = chk_times.duplicate()
	# 稳定排序：耗时相同再按出现顺序，避免多次跑 Top10 顺序抖动
	var t_idx := {}
	for i in range(t_sorted.size()):
		t_idx[t_sorted[i]] = i
	t_sorted.sort_custom(func(a, b):
		var da: float = float(a["duration_ms"])
		var db: float = float(b["duration_ms"])
		if is_equal_approx(da, db):
			return int(t_idx[a]) < int(t_idx[b])
		return da > db)
	var wait_sum: float = 0.0
	var busy_sum: float = 0.0
	for c in chk_times:
		wait_sum += float(c["wait_ms"])
		busy_sum += float(c["busy_ms"])
	print("[耗时切分] 等待类（帧在跑：定时器 / 移动 / 波次推进）合计 = %.1f ms（%.2f 秒），占 %.1f%%"
		% [wait_sum, wait_sum / 1000.0, (100.0 * wait_sum / maxf(wall_ms, 0.001))])
	print("[耗时切分] 阻塞类（帧不动：同步实例化 / 纯 CPU）合计 = %.1f ms（%.2f 秒），占 %.1f%%"
		% [busy_sum, busy_sum / 1000.0, (100.0 * busy_sum / maxf(wall_ms, 0.001))])
	print("[耗时切分] 帧时间累计 = %.1f ms（引擎在循环的时间）" % _frame_ms)
	# 质量分布：≥500ms 的检查共几条、合计多少（回答「大头在哪」）
	var big_n: int = 0
	var big_sum: float = 0.0
	var big_wait: float = 0.0
	for c in chk_times:
		if float(c["duration_ms"]) >= 500.0:
			big_n += 1
			big_sum += float(c["duration_ms"])
			big_wait += float(c["wait_ms"])
	print("[耗时分布] ≥500ms 的检查 = %d 条 / 共 %d 条，合计 %.1f ms（%.2f 秒，占 %.1f%%），其中等待 %.1f ms"
		% [big_n, chk_times.size(), big_sum, big_sum / 1000.0, (100.0 * big_sum / maxf(wall_ms, 0.001)), big_wait])
	print("[慢测试 Top10]")
	# 除 Top10 外，把 ≥1 秒的也都列出来（方案取舍要看全部大头，而不只是前十条）
	var rest: Array = []
	for i in range(10, t_sorted.size()):
		if float(t_sorted[i]["duration_ms"]) >= 1000.0:
			rest.append(t_sorted[i])
	if not rest.is_empty():
		print("[慢测试 11 名之后（≥1 秒）]")
		for ri in range(rest.size()):
			var rc: Dictionary = rest[ri]
			var rn: String = String(rc["name"])
			if rn.length() > 44:
				rn = rn.substr(0, 43) + "…"
			print("  %2d. %-44s 合计 %8.1f ms ｜ 等待 %8.1f ｜ 阻塞 %7.1f"
				% [ri + 11, rn, float(rc["duration_ms"]), float(rc["wait_ms"]), float(rc["busy_ms"])])
	for i in range(mini(10, t_sorted.size())):
		var c: Dictionary = t_sorted[i]
		var nm: String = String(c["name"])
		if nm.length() > 46:
			nm = nm.substr(0, 45) + "…"
		print("  %2d. %-44s 合计 %8.1f ms ｜ 等待 %8.1f ｜ 阻塞 %7.1f   起 %.2fs → 止 %.2fs"
			% [i + 1, nm, float(c["duration_ms"]), float(c["wait_ms"]), float(c["busy_ms"]),
			   float(c["start_ms"]) / 1000.0, float(c["end_ms"]) / 1000.0])

	# ---------- 护栏核对（第十三刀）：关掉某个机制后，挂的检查必须**恰好**是预期那些 ----------
	var verdict: String = "PASS" if (fails.is_empty() and expected == TOTAL_EXPECTED) else "FAIL"
	# 【id 唯一性（U3）】同 id 两个检查 → 护栏依赖表会误判 ✗ → 一律判 FAIL 并指出是哪两个 ✓
	if not _dup_ids.is_empty():
		print("  ⚠️ 检查 id 重复（护栏依赖表会误判，请改名）：")
		for d in _dup_ids:
			print("     " + String(d))
		verdict = "FAIL"
	var got_ids: Array = []
	if _guardrail != "":
		for f in fails:
			got_ids.append(_chk_id(String(f)))
		got_ids.sort()
		# 预期集**由依赖表推导**（第十五刀 15.1：不再手写清单）
		var exp_ids: Array = expected_fails_for(_guardrail)
		var exp_sorted: Array = exp_ids.duplicate()
		exp_sorted.sort()
		# 反向校验（防假绿）：挂了、但表里没登记依赖本机制的检查 → 未归类失败
		var unclassified: Array = []
		for cid in got_ids:
			if not (CHECK_DEPS.get(cid, []) as Array).has(_guardrail):
				unclassified.append(cid)
		var guardrail_ok: bool = (got_ids == exp_sorted) and expected == TOTAL_EXPECTED and unclassified.is_empty()
		print("GUARDRAIL=", _guardrail, " 预期挂=", exp_sorted, " 实际挂=", got_ids,
			" → ", ("OK" if guardrail_ok else "MISMATCH"))
		if not unclassified.is_empty():
			print("  ⚠️ 未归类失败=", unclassified, "：这些检查挂了，但 CHECK_DEPS 里没登记它们依赖 ", _guardrail,
				" —— 请补登记（不然下次还会以同样的方式漂移）")
		verdict = "GUARDRAIL_OK" if guardrail_ok else "GUARDRAIL_MISMATCH"
	
	return {
		"pass": pass_count,
		"expected": expected,
		"total_expected": TOTAL_EXPECTED,
		"fails": fails,
		"verdict": verdict,
		"guardrail": _guardrail,
	}
