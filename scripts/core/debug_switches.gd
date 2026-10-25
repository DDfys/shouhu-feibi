# scripts/core/debug_switches.gd
# 【只给自检的「护栏回退」用】运行时开关（第十三刀）。
#
# 【它解决什么问题】护栏回退原本的做法是「改产品代码 → 跑一遍 → 改回来 → 再跑一遍」：
#   每次 2~3 次引擎启动（一次 ~65 秒），而且手改代码本身有改错的风险（改漏、改回来时改坏）。
#   有了这里的开关，「关掉某个机制」变成一行运行时设置 —— **一次启动就能跑完护栏**。
#
# ⚠️ 三条规矩（新增开关前先读）：
#   1. **默认全部关闭**：正常游戏一次都不会命中，行为与没有这个文件时逐字一致；
#   2. 只能由自检脚本打开（`--guardrail <名字>`），且**每个开关都必须在 selfcheck 的
#      GUARDRAILS 表里有对应的「预期失败清单」** —— 否则关了也证明不了任何事；
#   3. 新增开关前先问：能不能用**现有数据**表达？（例如「抽 0 条词缀」可以直接把
#      `random_affix_count` 设成 0，不该加开关）只有「必须让代码分支不执行」才加。
class_name DebugSwitches
extends RefCounted

# 关掉「条件效果触发」的入口（Enemy / Hero 两处 _check_conditions）
static var disable_condition_triggers := false

# 词缀一条都不抽（Enemy._draw_affixes 直接返回空）
static var force_empty_affixes := false

# 关掉光环刷新（AuraEmitter.tick 直接返回；光环就永远不会写 key）
static var disable_aura_tick := false

# 关掉技能施放（SkillBook.cast_slot 一律返回 false；技能就永远放不出来）
static var disable_skill_cast := false

# 关掉行为类效果（ActionRunner.run_all 直接返回空；伤害 / 召唤都不会发生）
static var disable_action_effects := false

# 关掉持续行为实例（PeriodicActionInstance.can_spawn 一律 false；投射物 / AOE / 方向都不会生成）
static var disable_periodic_actions := false

# 关掉变身（TransformEffect.execute 一律拒绝；形态永远不会换）
static var disable_transform := false

# 关掉伤害数字（第十五刀批次 D 表现层：DamageNumber.spawn 直接返回；**只影响表现，不影响伤害**）
static var disable_damage_numbers := false

# 关掉伤害修正器（第十六刀：`DamagePipeline.modifiers_of()` 一律返回空 → 穿透/倍率/暴击/反伤全部失效 ✓
#   **公式本身不变** ✓ 挂了修正器也只是「等于没挂」✓ —— 与属性层完全无关 ✓）
static var disable_damage_modifiers := false

# **护栏名单 = 单一来源**：`tests/selfcheck_boot.gd` 用它算看门狗预算（`--guardrail all` 要跑几轮），
# `tests/selfcheck.gd` 按它遍历，并在自己那本 GUARDRAILS 表里查「预期会挂哪几条」。
# ⚠️ 新增护栏：**这里加名字** + 在 selfcheck 的 GUARDRAILS 里加预期清单，两处名字必须一致。
# 【为什么要有这个名单】首版启动器把 `all` 的轮数写死成 2，加到 4 个护栏后 `--guardrail all`
#   跑一半就被看门狗掐了（退出码 2）—— 写死的数字必然会与真实护栏数漂移。
const GUARDRAIL_NAMES := ["conditions", "affixes", "auras", "skills", "actions", "periodic", "transform", "damage_numbers", "damage_modifiers"]

# 复位（每次 run 之前调用；保证重复跑之间不互相污染）
static func reset_all() -> void:
	disable_condition_triggers = false
	force_empty_affixes = false
	disable_aura_tick = false
	disable_skill_cast = false
	disable_action_effects = false
	disable_periodic_actions = false
	disable_transform = false
	disable_damage_numbers = false
	disable_damage_modifiers = false
