# EastStar

EastStar 是基于 Northstar 的《泰坦陨落 2》社区项目。玩家可以从同一个主菜单进入 EastStar 社区服、官方多人或边境防御。首次进入 EastStar 的新玩家默认获得 5000 购买点数。

## 如果有一天我不再这个世界上了。希望EastStar的心脏可以永远跳下去，为各位铁驭指引方向。

## 文档：https://eaststar-document.pages.dev

## 中国地区镜像 [CNB 正式版 ZIP](https://cnb.cool/EastStarCNB/EastStar/-/releases/download/%E6%AD%A3%E5%BC%8F%E7%89%88/EastStar.release.zip)

### 手动发布

在 EastStar 仓库的 Actions → EastStar 手动构建与发布 → Run workflow 选择 main，至少勾选一项。推送 EastStar 或 EastStar-Web 不会自动发布。

- **更新 Worker** 使用本次选定的 EastStar 提交和 EastStar-Web 的 main，执行检查、构建官网、迁移 D1 并部署 Worker。
- **更新 EastStar** 编译完整包和专服升级包，按已有 LTS 标签递增版本，发布 GitHub Release 后同步完整包至 CNB。两项同时选中时独立运行。

在 EastStar 仓库配置 Actions Secret `CNB_TOKEN`，授权 `EastStarCNB/EastStar` 的 `repo-release` 读写权限。同步仅覆盖已有「正式版」的 `EastStar.release.zip`，并从固定链接回读校验。若仅镜像失败，修复后选择 Re-run failed jobs，无需重新发布游戏版本。

### 专用服 Mod

[mods/](mods/) 下的 13 个 Mod 随新版完整发行包、Slim 和专服升级包安装到 `R2Northstar/ServerMods/`。仅专用服务器额外扫描这个目录。基础 Mod、简体中文和普通玩家 Mod 仍放在 `R2Northstar/mods/`。

旧服请关服后覆盖完整的专服升级包，确保启动器、Northstar.dll 和基础 Mod 一起更新。首次启动新版客户端或专服时，加载器会将旧 `mods/` 下目录名和清单名称均匹配的内置专服 Mod 移至 `R2Northstar/LegacyServerMods/`。已有备份会保留，重名时追加数字。归档失败时旧副本会被跳过并记录警告。若修改过旧脚本，请手动对照备份合并改动。用旧版发行包生成 Slim 时仍沿用该版本的目录布局。

| Mod | 功能 |
| --- | --- |
| `EastStar.TeamSwitch` | 聊天换队与满房调队。控制台 `!switch` 仍由客户端转发。 |
| `EastStar.TeamBalance` | 按上一局泰坦争斗的贡献分配队伍。 |
| `EastStar.TtdmMetrics` | 提供泰坦争斗统计。禁用后，跨局平衡和泰坦争斗满房调队停用，对局记录省略详细伤害统计。 |
| `EastStar.TtdmRecorder` | 记录和上传对局。 |
| `EastStar.LowTpsRestart` | 最近 5 秒平均 TPS 连续 3 次不超过目标值的 90%（每次间隔 5 秒）才预约重启。局末通知玩家，结算后重启。 |
| `EastStar.TpsBroadcast` | 向记分板分发 TPS。停发后客户端恢复只显示 Ping。 |
| `EastStar.AFK` | 挂机提醒和移出。 |
| `EastStar.AntiCheat` | 反作弊与举报证据关联。禁用后仍可举报。 |
| `EastStar.TitanLimit` | 仅泰坦争斗。落地后 15 秒内、距落点 450 单位以内可下蹲确认换机一次。交火、离开落点或超时会结束换机窗口和重生保护。 |
| `EastStar.WarmupBench` | 仅泰坦争斗对局中生效。参战人数为至少 3 人的奇数时，人数较多一队最后加入的玩家与其他真人玩家之间每次伤害固定为 1 点，配平后恢复。 |
| `EastStar.DynamicTitanSpawn` | 仅泰坦争斗，默认关闭。在 /config 开启「动态泰坦出生点（实验）」后，重生时尝试在队友附近选取安全落点。开局或找不到安全位置时沿用原出生点。 |
| `EastStar.Handling` | 加载手感增强配置。 |
| `EastStar.InboxLobby` | 在多人大厅同步已领取的嘉奖点数。 |

专服控制台在光标处按 `Tab` 正向补全，`Shift+Tab` 反向切换。输入 `map mp_a` 可补全到 `mp_angel_city`。地图、模式和部分引用命令名的参数有本地候选，其他参数取决于命令是否提供引擎补全回调。补全不会执行命令。

服主登录官网后，可在「我要开服」自己的已认证记录中选择「删除服务器」。请先关服，确保玩家存档完成。确认后服务器下架、原开服码失效，历史对局保留。重新开服需重新申请。

日常开关沿用 `/config`。要停用整个 Mod，关服后在 `R2Northstar/enabledmods.json` 中把对应名称下的当前版本设为 `false`，再启动专服。未加载的 Mod 不会因已保存的开关而启用。低 TPS 自动重启和 TPS 分发可以分别停用。

### 上游与许可证

EastStar 基于 [Northstar](https://github.com/R2Northstar/Northstar)，初始玩家存档来自 [Atlas](https://github.com/R2Northstar/Atlas)。[Northstar 许可证](src/upstream/LICENSE-Northstar.txt) · [Atlas 许可证](src/upstream/LICENSE-Atlas.txt)
