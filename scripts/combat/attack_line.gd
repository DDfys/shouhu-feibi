# scripts/combat/attack_line.gd
# 攻击可视化的一半：从自己画一条线到目标，0.12 秒后自动隐藏。
# 另一半「目标闪一下」在 Combat.flash_hit()。
# **只负责画**，不含任何战斗逻辑。
class_name AttackLine
extends Node2D

const COLOR := Color(1.0, 0.85, 0.35)
const WIDTH := 2.0
const DEFAULT_DURATION := 0.12

var _to := Vector2.ZERO
var _ttl := 0.0

func _ready() -> void:
	z_index = 50
	visible = false
	set_process(false)   # 不画的时候不进 _process，场上 50 只怪也不亏

# 从自己画到目标的**世界坐标**（内部换算成本地坐标）
func flash_to(target_global: Vector2, duration: float = DEFAULT_DURATION) -> void:
	_to = to_local(target_global)
	_ttl = duration
	visible = true
	set_process(true)
	queue_redraw()

func _process(delta: float) -> void:
	_ttl -= delta
	if _ttl <= 0.0:
		visible = false
		set_process(false)
		return
	queue_redraw()

func _draw() -> void:
	draw_line(Vector2.ZERO, _to, COLOR, WIDTH)
