# DumpsterCoopUnlock

《[浣熊模拟器 / Dumpster Gang](https://store.steampowered.com/app/2870790)》Steam Windows 版的 UE4SS Lua Mod。把默认要求全员的合作锁改为开局实际参赛人数的 **75%（向上取整）**：4 人需 3 人，5 人需 4 人，8 人需 6 人，16 人需 12 人。房主计入，非活跃玩家和纯观战者不计入。本局人数门槛不会随后续加入、离开而变化。

## 安装

1. 退出游戏。按 [UE4SS v4.0.0 安装文档](https://docs.ue4ss.com/installation-guide.html)安装运行时；已有 UE4SS 时不要覆盖现有配置。
2. 把 `Mods/DumpsterCoopUnlock` 复制到房主的 UE4SS `Mods` 目录，在现有 `mods.txt` 加一行 `DumpsterCoopUnlock : 1`。
3. 可选：修改安装目录 `scripts/config.lua` 中的 `RequiredPercent`（1–100），然后重启游戏。超过原版 4 人的房间仍由 [DumpsterMultiplayer](https://github.com/azmiao/DumpsterMutiPlayer) 创建。

## 影响范围

只调整谷仓锁门、住宅地下室门、保险箱、安保区门和金库门中**启用原版合作模式且没有预设人数**的实例。不会把钥匙门或非合作实例改成合作锁，不改钥匙、道具、开锁时长、任务和撤离条件。单机保持原样。

针对 Steam 构建 `27058657`。修改发生在房主；未修改客户端界面，原版客户端的等人提示可能仍显示原版人数。尚未验证原版客户端能否完整同步开锁流程。

## 验证

- 从仓库根目录运行 `lua tests/coop_unlock.lua`（Lua 5.4）。
- 房主开 4 人房，默认配置下找一把原版合作锁。房主的 `UE4SS.log` 应有 `COOP_LOCK players=4 required=3 vanilla=4`。先让 2 人尝试，确认不启动；再让第 3 人加入，确认原版开锁进度正常完成。让第 4 人始终不参与，并检查原版客户端能看到锁打开、任务仍会推进。重开后再测一次。
- 排查没生效时，在房主的 `UE4SS.log` 比较 `COOP_WORLD`（等待开局）、`COOP_ROUND`（开局人数和扫描结果）、`COOP_TARGET`（锁实例的原始字段及是否跳过）和 `COOP_ATTEMPT`（实际加入开锁时的锁实例与服务端人数门槛）。

[MIT 许可证](LICENSE)
