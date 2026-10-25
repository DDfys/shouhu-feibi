# scripts/effects/action_effect.gd
# **行为类效果**基类（第十四刀）：不改属性，而是「触发一次行为」—— 造成伤害、生成单位（本刀）、
# 将来的投射物 / 变身 / 击退 / 传送也都挂这里。
#
# 【为什么刻意不继承 CardEffect】
#   · `CardEffect` = **属性类**：进 `active_effects` 容器 → StatBlock 计算 → 改数值；
#   · `ActionEffect` = **行为类**：**一次性触发**，不进容器、不走属性层。
#   两者是平行的两个基类。三条硬证据（第十四刀核对得出）：
#     ① StatBlock 对陌生东西天然免疫：`_matches` 第一行 `not (effect is CardEffect)` 就过滤掉，
#        `_calc` 对非 StatModifierEffect 也返回空池 → **行为类效果根本进不了属性层，StatBlock 一行不用改**；
#     ② 类型安全落在**数据侧**：`Array[CardEffect]` 与 `Array[ActionEffect]` 是不同类型化数组，
#        作者把行为效果拖进 `passive_effects` / `effects` 在编辑器里就报错（方案 B 同类型，错放只会静默失效）；
#     ③ 行为类不需要 `target_scope / target_type / target_unit_id` 那三个字段（它用的是技能的目标集合），
#        继承过来就是三个不起作用的冗余字段。
#
# 【唯一执行入口】`ActionRunner.run_all(actions, ctx)`（SkillBook.cast_slot 里调一次）。
#   加新行为效果 = **新建一个子类实现 execute()**，不改基类、不改 runner、不改 SkillBook。
class_name ActionEffect
extends Resource

@export var description: String = ""     # 显示 / 调试用文本

# 执行（子类必须覆写）。ctx 由 ActionRunner 统一构造：
#   { caster: 施法者节点, skill: SkillData, level: int, power: float, targets: Array }
# 返回 { ok: bool, ... } —— 自检与日志都看这个字典，不要在别处再猜。
func execute(_ctx: Dictionary) -> Dictionary:
	return {"ok": false, "reason": "not_implemented"}
