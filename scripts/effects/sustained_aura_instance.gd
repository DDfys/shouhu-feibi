# scripts/effects/sustained_aura_instance.gd
# **限时光环区**（第十五刀 A1）：落点一个圈，圈内友军获得属性类效果，`duration` 到整圈消失。
#
# 【为什么复用 AuraEmitter 而不是把属性效果塞进 SustainedAoe】
#   持续 AOE 的 `payload` 只收 `ActionEffect`（行为类）✗，而「圈内友军 +20% 攻击」是**属性类**（CardEffect）✓。
#   AuraEmitter 早就把「进圈写 / 出圈撤 / 死亡清」全做完了（Z1–Z7 验过）✓ →
#   这里只是给它**加一个生命周期**：一个 Node2D 落点 + 一个 AuraEmitter + 一个倒计时 ✓ 零重复。
# 【数量上限】进 `periodic_actions` 组，与投射物 / AOE 共用 `PeriodicActionInstance.can_spawn()` 的池子 ✓
class_name SustainedAuraInstance
extends Node2D

var emitter: AuraEmitter = null
var aura: AuraData = null          # 运行时构造（不在 .tres 里；名字带唯一后缀，两个圈不会互相覆盖）
var radius := 150.0
var duration := 4.0
var friend_only := true

# **美术插口**（批次 D）：圈内底图（不挂就用纯色圆 ✓）
@export var texture: Texture2D = null

var _life := 0.0

# uid_suffix：让两个同时存在的圈各有各的 key（`aura:zone_<n>`）
func setup_aura_zone(point: Vector2, r: float, dur: float, effs: Array, friends_only: bool, uid_suffix: String) -> void:
	radius = r
	duration = maxf(0.05, dur)
	friend_only = friends_only
	global_position = point                      # 落点 = 点击位置（进树后再设，父节点不一定在原点）
	aura = AuraData.new()
	aura.aura_name = "zone_" + uid_suffix
	aura.range = r
	aura.faction_filter = AuraData.FactionFilter.FRIENDLY if friends_only else AuraData.FactionFilter.ENEMY
	aura.effects = effs
	emitter = AuraEmitter.new()
	emitter.setup(self, [aura])

func _ready() -> void:
	add_to_group(PeriodicActionInstance.GROUP)   # 与周期实例共用数量上限 ✓

func _physics_process(delta: float) -> void:
	_life += delta
	if emitter != null:
		emitter.tick(delta)                      # 进圈写 / 出圈撤，全在 emitter 里 ✓
	queue_redraw()
	if _life >= duration:
		_expire()

# 到期：先把写出去的 aura:* 全部撤掉，再释放自己
func _expire() -> void:
	if emitter != null:
		emitter.clear_all()
	queue_free()

func affected_count() -> int:
	return 0 if emitter == null else emitter.affected_count()

func _draw() -> void:
	var body: Color = Color(0.34, 0.85, 0.45, 0.18) if friend_only else Color(0.9, 0.3, 0.3, 0.18)
	var rim: Color = Color(0.62, 1.0, 0.70, 0.8) if friend_only else Color(1.0, 0.5, 0.5, 0.8)
	if texture != null:
		draw_texture_rect(texture, Rect2(-Vector2(radius, radius), Vector2(radius * 2.0, radius * 2.0)), false)
	else:
		draw_circle(Vector2.ZERO, radius, body)
	draw_arc(Vector2.ZERO, radius, 0.0, TAU, 48, rim, 2.0)
	draw_circle(Vector2.ZERO, 6.0, rim)
