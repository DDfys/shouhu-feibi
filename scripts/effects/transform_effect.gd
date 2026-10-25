# scripts/effects/transform_effect.gd
# 变身效果（第十四刀批 2B）：把施法者换成**另一份白板**（数值 / 技能集 / 光环集 / 视觉一起换），灵魂不动。
#
# 【两种变身只看 duration】> 0 临时（到期恢复快照）；= 0 永久（换英雄，不恢复）。
# 【临时变身的技能集】`skill_mode`：REPLACE = 原技能被覆盖（快照里存原列表）；ADD = 原技能保留 + 新技能附加到空闲槽。
# 【它不绑定槽位】任何技能都能带这个效果，填哪一槽是数据配置（与 TransformEffect 本身无关）。
# 【谁来实现】真正的换形态逻辑在 `Hero.transform_to()` —— 效果只负责「把参数转交过去」，
#   这样 TransformEffect 不需要认识 Hero 的字段，将来天赋触发（第十五刀）也能走同一个入口。
# 【本刀只做技能触发】天赋带变身 / 光环改成效果 / 抽 EffectContainer 全部留到第十五刀。
class_name TransformEffect
extends ActionEffect

# 临时变身时怎么处理原有技能集
enum SkillMode {
	REPLACE,   # 原技能被覆盖（快照里存原列表，到期恢复）
	ADD,       # 原技能保留 + 变身技能附加到空闲槽（到期删掉附加的）
}

@export var target_data: UnitData              # 变身目标白板（必须是 HeroData）
@export var duration: float = 0.0              # > 0 临时；= 0 永久
@export var skill_mode: SkillMode = SkillMode.REPLACE

func execute(ctx: Dictionary) -> Dictionary:
	if DebugSwitches.disable_transform:   # 护栏开关（默认关，见 debug_switches.gd）
		return {"ok": false, "reason": "guardrail"}
	var caster = ctx.get("caster")
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	if target_data == null:
		return {"ok": false, "reason": "no_target_data"}
	if not (target_data is HeroData):
		return {"ok": false, "reason": "not_hero_data"}     # 只有英雄能变身（兵 / 塔 / 怪不在本刀范围）
	if not caster.has_method("transform_to"):
		return {"ok": false, "reason": "not_transformable"}
	return caster.transform_to(target_data, duration, skill_mode)
