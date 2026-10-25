# scripts/core/network_bridge.gd
# 联机桥接占位（Autoload）。单机时是空操作（no-op）。
# 以后联机时，游戏逻辑层只调用这里的请求接口，由它通过 RPC 转发给 Host；
# 现在只写单机版本，函数结构预留网络层接口。见 ARCHITECTURE「七、联机友好架构」。
extends Node

# 请求转发入口。
# 单机：请求函数直接执行本地逻辑。
# 联机：这里改成「指令 → Host → 广播」。
# 第十二步只做占位，不实现任何网络代码。
func request(_action: String, _payload: Dictionary = {}) -> void:
	pass
