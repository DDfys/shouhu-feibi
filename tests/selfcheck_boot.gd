# tests/selfcheck_boot.gd
# 自检启动器（第十三刀）：唯一职责 = 把自检脚本跑起来，并且**绝不让宿主挂住**。
#
# 【为什么需要它】原本 selfcheck_scene.tscn 的根节点直接挂 selfcheck.gd —— 那份脚本一旦有语法错误，
#   Godot 只打一行 Parse Error，节点就等于没有脚本：`_ready` 永不执行 → `quit()` 永不调用 →
#   进程一直跑到 `--quit-after` 的帧上限（**实测 100000 帧 ≈ 27 分钟**）才被杀。
#   本文件**不引用 selfcheck.gd 的任何符号**（不 preload、不用它的 class_name），所以它自己永远能编译，
#   用 `load()` 取结果：拿不到就立刻退出。
#
# 【两层保险】
#   ① 加载失败（语法错误）→ 立刻 quit(1)，1 秒内结束；
#   ② 看门狗（默认 150 秒 + 每次重复加 150 秒）→ 自检卡在某个 await 上时强制 quit(2)。
#   ⚠️ 看门狗抓不到「同步死循环」（主线程被占住，任何回调都不会执行）—— 那种情况仍然要靠外层的
#      `WaitForExit(超时)` 兜底，所以外层的超时值要设成「正常单跑时长 × 次数 + 余量」，别设成几百秒。
#
# 【命令行用法】用户参数放在 `--` 之后：
#   godot --headless --path <项目> res://tests/selfcheck_scene.tscn
#   godot --headless --path <项目> res://tests/selfcheck_scene.tscn -- --repeat 3
#   godot --headless --path <项目> res://tests/selfcheck_scene.tscn -- --guardrail conditions
#   godot --headless --path <项目> res://tests/selfcheck_scene.tscn -- --selfcheck res://tests/xxx.gd   # 只为验证失败路径
extends Node

const SELFCHECK_PATH := "res://tests/selfcheck.gd"
const BASE_BUDGET_SECONDS := 100.0      # 单轮预算（正常一轮 ~63 秒；留 37 秒余量）
const PER_RUN_BUDGET_SECONDS := 100.0   # 每多一轮加这么多

func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	# ⚠️ 开关名**不要用 `--script`**：那是 Godot 自己的引擎参数，即使写在 `--` 之后也会被引擎先吃掉
	#   （实测：命令行给 `-- --script xxx.gd`，引擎会去执行 xxx.gd 而不是交给本脚本）。
	var path := _arg(args, "--selfcheck", SELFCHECK_PATH)
	var repeat := maxi(1, int(_arg(args, "--repeat", "1")))
	var rounds: int = repeat
	if _arg(args, "--guardrail", "") == "all":
		# 每个护栏一轮 —— 数量从 DebugSwitches.GUARDRAIL_NAMES 取（**不要写死数字**，见那里的注释）
		rounds = maxi(rounds, DebugSwitches.GUARDRAIL_NAMES.size())
	var budget: float = BASE_BUDGET_SECONDS + PER_RUN_BUDGET_SECONDS * float(rounds - 1)
	print("[自检启动] 脚本=", path, " 重复=", repeat, " 轮数=", rounds, " 看门狗=", budget, "s 用户参数=", args)
	_start_watchdog(budget)

	# 加载自检脚本 —— **拿不到有效脚本就立刻退出**（这里是「防挂死」的关键一段）
	# ⚠️⚠️ 坑（实测踩到、必须留档）：**解析失败时 `load()` 不返回 null**，
	#   它返回一个「坏的 GDScript 对象」——对它调 `.new()` 会抛 "Nonexistent function 'new'"，
	#   而 GDScript 的**运行期错误会中断当前函数**：后面的 `quit()` 永远执行不到，于是又变成挂死
	#   （首版就是这样：进程活到看门狗 100 秒才退）。所以必须先 `can_instantiate()` 判有效性，
	#   **碰都别碰**那个坏对象。
	var script: Script = load(path)
	var script_ok: bool = script != null and script.can_instantiate()
	print("[自检启动] 脚本有效性=", script_ok)
	if not script_ok:
		push_error("[自检启动] 自检脚本无效（多半是 Parse Error，看它上面那几行）：" + path)
		print("SELFCHECK_BOOT_FAIL=", path)
		get_tree().quit(1)
		return
	var inst = script.new()
	if inst == null or not (inst is Node):
		push_error("[自检启动] 自检脚本不是 Node，无法挂进场景树：" + path)
		print("SELFCHECK_BOOT_FAIL=", path, " (not a Node)")
		get_tree().quit(1)
		return
	add_child(inst)   # 自检自己的 _ready 会跑完全部检查并 quit()

func _start_watchdog(seconds: float) -> void:
	var t := Timer.new()
	t.name = "Watchdog"
	t.one_shot = true
	t.wait_time = seconds
	add_child(t)
	t.timeout.connect(_on_watchdog_timeout)
	t.start()

func _on_watchdog_timeout() -> void:
	push_error("[自检启动] 看门狗超时：自检卡住了（某个 await 没返回 / 运行期异常中断了流程）→ 强制退出")
	print("SELFCHECK_BOOT_TIMEOUT")
	get_tree().quit(2)

# `--key value` 取值；没有就给默认值（用户参数里也可能是 `--key` 单独出现，那种返回空串）
func _arg(args: PackedStringArray, key: String, def: String) -> String:
	for i in range(args.size()):
		if args[i] == key and i + 1 < args.size():
			return args[i + 1]
	return def
