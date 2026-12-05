# EastStar

EastStar 是基于 Northstar 的《泰坦陨落 2》社区项目。玩家可以从同一个主菜单进入 EastStar 社区服、官方多人或边境防御。首次进入 EastStar 的新玩家默认获得 5000 购买点数。

## 安装游戏客户端

从 [Releases](https://github.com/superwfox/EastStar/releases/latest) 下载 LTS ZIP，将包中的 `EastStar` 和 `bin` 文件夹一起解压到含有 `Titanfall2.exe` 的游戏根目录，合并现有的 `bin` 文件夹。安装完成后的主要文件如下。

```text
Titanfall 2/
├── Titanfall2.exe
├── bin/x64_retail/wsock32.dll
├── r2/
└── EastStar/
    ├── EastStar Client.exe
    ├── NorthstarLauncher.exe
    ├── EastStarDedicatedServerStart.bat
    ├── prepare-dedicated.ps1
    ├── sweep.bat
    ├── bin/x64_dedi/
    └── R2Northstar/
```

`EastStar` 文件夹与 `Titanfall2.exe` 同级。双击子目录中的 `EastStar Client.exe` 启动游戏。

LTS ZIP 已包含 Northstar 的 `bin/x64_retail/wsock32.dll`。在 Windows 上，`EastStar Client.exe` 可通过它使用 `Titanfall2.exe` 加载 EastStar。也可在 EA App 填写以下启动参数，从游戏库或邀请启动 EastStar。

```text
-northstar -profile=EastStar/R2Northstar -eaststar-menu -multiple
```

退出游戏和专用服后，可将新版 ZIP 覆盖到游戏根目录。若已有其他启动器的同名 `wsock32.dll`，请先备份该文件。旧版文件仍散放在游戏根目录，或旧安装包留下了白图标的快捷方式时，先运行新版 `sweep.bat`，再解压 LTS ZIP。脚本会列出旧启动组件和实验目录，输入 Y 后移至游戏目录旁的 `EastStar-Sweep-*` 备份。恢复时按备份中的相对路径移回即可。原版游戏文件及旧 `R2Northstar` 中的 Mod 和插件会原地保留，脚本会列出 Mod 和插件的迁移命令。

## 运行专用服

安装 EastStar 后，在 Windows 的《泰坦陨落 2》游戏根目录运行下面的命令。脚本会在桌面生成 `EastStar-Dedicated-Slim`。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EastStar\prepare-dedicated.ps1
```

在群里联系维护者申请上架并领取开服码。[QQ 交流群](https://qm.qq.com/q/bg0fiK1Yl2)

已有 Slim 专用服时，先关服，再将 Release 中的 `EastStar.dedicated-upgrade.*.zip` 解压到 Slim 根目录并覆盖。升级包保留原有开服码、启动参数、`/config` 配置、`autoexec_ns_server.cfg` 和第三方 Mod。 [下载专服升级包](https://github.com/superwfox/EastStar/releases/latest)

放行开服码指定的 UDP 端口，打开专用服目录里的 `EastStarDedicatedServerStart.bat`，首次启动时粘贴 `ID:端口:Key` 格式的开服码。凭据会保存在 BAT 同目录的 `token.json`，请妥善保管。同机游玩时，通过 `EastStar Client.exe` 启动客户端。

终端日志可以用鼠标滚轮翻阅。拖选日志后按 `Ctrl+C` 复制，按 `Esc` 取消选区。没有选区时按 `Ctrl+C` 正常关服。命令按 `Tab` 补全，聊天以全角 `：` 开头。低 TPS 自动重启默认启用，可通过 `/config` 切换。最近 60 秒的平均 TPS 降至目标值的 90% 时，专用服会预约本局结算后重启。例如目标为 60 TPS 时，阈值为 54 TPS。

泰坦争斗的「对局平衡」默认开启，下一局开场前根据上一局净贡献排名蛇形分队。`/config` 提供对局平衡开关。专用服配置文件中的承伤扣分系数和危险窗口伤害阈值继续生效。

双队 PvP 的「自由换边」默认开启。玩家可在对局内的聊天或控制台输入 `!switch` 或 `！switch`。泰坦争斗满房时，开局满 3 分钟、比分差至少 4 分才能发起全场换边。服务器按命均为两队分别排名，以同名次配对，按比分差和房间人数决定交换对数。只有总伤害至少 2000 的真人参赛者纳入排名。每人每局最多参与一次全场交换，两次全场交换至少间隔 3 分钟。其他双队模式满房时沿用当局 K/D 规则。命令提示和结果会出现在聊天里。

「挂机检测」默认开启，有至少 4 名真人参赛时才计时。存活玩家连续 100 秒没有上下移动视角时，服务器会发出私人聊天提醒，此后每 5 秒提醒一次，共四次。第四次提醒后再等 5 秒，视角仍未变化才会移出服务器。参赛人数降到 3 人或更少时清空计时。

「手感增强」默认开启。专用服加载多人地图时应用滑行、蹬墙、攀爬、空中加速、铁驭计量表倍率和铁驭碰撞预设。通过 `/config` 切换并重启专用服后生效，无需编辑启动参数。

「泰坦种类平衡」默认开启。泰坦争斗每队最多两名浪人、两名北极星。落地 15 秒内，始终离落地点不超过 128 游戏单位且未造成或受到伤害时，可在原版菜单选好泰坦，再按下蹲原地换机。

「重生保护」默认开启。泰坦争斗玩家在落地换机窗口内免疫伤害，持续最多 15 秒。离落地点超过 128 游戏单位或对外造成伤害会提前结束保护，下蹲换机沿用原来的截止时间。

「暖服缓冲」默认开启。双队 PvP 开局前如果刚加入的玩家让所在队多出一人，且两队都有真人，他会先观战。两队可配平或正式开局时自动入场。

专用服默认向玩家分发实时 TPS，玩家按 `Tab` 可在计分板的 Ping 右侧查看。服主可在终端输入 `/config`，选中「向玩家分发 TPS」后按 `Enter` 切换。玩家可通过 `ns_eaststar_show_tps 0` 关闭自己的显示。

`/config` 默认开启对局举报。玩家在对局内打开控制台，输入 `!report <玩家名> <原因>`，按 `Tab` 可补全玩家名。请用一句话描述原因，官网维护者可查看举报。

`/config` 默认开启反作弊。专用服根据铁驭常用直射武器的命中和视角记录识别魔法子弹、暴力自瞄与持续锁定。首次记录会在聊天中提示。同局同一类型达到 5 条记录，或提示后收到对该目标的一条有效举报，已登记专用服会提交全网封禁。封禁确认后会踢出玩家并显示公告。

上线服可在 `/config` 启用 TTDM 对局上传，默认关闭。专用服使用自己的开服凭据，每服 10 分钟最多上传 3 次。配置会在下一局录制时生效，关掉后会停止本局录制。

更多 Windows 和 Mac 开服步骤见 [EastStar 开服文档](https://github.com/superwfox/EastStar-Document/tree/main/server)。

## 官网页面与开服申请

官网源码位于相邻的 `EastStar-Web` 工作区。源码在其他位置时，将 `EASTSTAR_WEB_DIR` 指向对应检出目录。运行 `npm run build` 会重建 `dist/cloudflare/`，其中 `worker/` 存放主服入口和服务端模块，`assets/` 存放可公开访问的官网资源。生成的 `.wrangler/worker.jsonc` 指向这两个目录。

Cloudflare 直接提供静态文件，`/client/*`、`/server/*`、`/accounts/*` 和 `/api/site/*` 优先进入 Worker。Worker 通过 `DB` 使用原有 D1，读取申请、审核记录和运行登记。Workers Logs 收集应用日志，调用日志和自动追踪保持关闭，避免记录包含游戏令牌和 OAuth 回调参数的完整 URL。

品牌长名、简称、链接和轮播内容集中在 `EastStar-Web/site.config.js`。将截图或视频放到 `EastStar-Web/assets/`，为对应轮播项填写 `media`。图片使用 `type: 'image'` 与 `src`，视频使用 `type: 'video'` 与 `src`，可增加 `poster`。

在 Worker 运行环境配置以下值，再用同一 HTTPS 域名注册 GitHub OAuth App。回调末尾为 `/api/site/auth/callback`。

- `EASTSTAR_SITE_ORIGIN` 为官网 HTTPS origin，例如 `https://example.com`。
- `GITHUB_OAUTH_CLIENT_ID` 和 `GITHUB_OAUTH_CLIENT_SECRET` 为 GitHub OAuth App 的客户端 ID 和密钥。将密钥配置为运行时 Secret。
- `EASTSTAR_REVIEWER_GITHUB_IDS` 为逗号分隔的维护者 GitHub 数字 ID。
- `EASTSTAR_SITE_SERVER_KEY` 为单独生成的 32 字节随机值，以 64 位十六进制字符串配置为运行时 Secret。官网开服码依赖此值，变更时已发放的官网开服码需要重新领取。
- 从 Pages 转移时沿用现有开服码密钥，并核对旧环境中配置的 `PUBLIC_HOST` 和 `SERVER_KEYS`。将 `SERVER_KEYS` 作为 Secret 配置。

玩家从「我要开服」登录、提交申请并管理自己的服务器。审核通过后，服主可查看 `ID:端口:Key` 开服码。正式服可写入共享对局数据，娱乐服只确认离服结算顺序。官网生产构建从空的旧清单开始，测试服通过官网申请并领取新开服码。

在「我的服务器」编辑名称、简介和 QQ 群，保存后同步到官网和游戏服务器列表。名称计数器按专用服登记的 UTF-8 字节上限显示。填写的 QQ 群会附在游戏简介末尾。专用服控制台用 `/password` 设置并启用密码，或在 `/config` 中开关。密码由当前 Windows 用户加密保存在本机，同步到主服后即可生效。

## 发布 CNB 客户端

发布新版前提醒维护者将客户端 ZIP 的 CNB 上传副本命名为 `EastStar.release.zip`。固定直链会在最新的 Release 中按这个附件名查找。发布后打开直链确认能下载本版。[CNB 最新版 ZIP](https://cnb.cool/EastStarCNB/EastStar/-/releases/latest/download/EastStar.release.zip)

## 上游与许可证

EastStar 基于 [Northstar](https://github.com/R2Northstar/Northstar)，初始玩家存档来自 [Atlas](https://github.com/R2Northstar/Atlas)。[Northstar 许可证](src/upstream/LICENSE-Northstar.txt) · [Atlas 许可证](src/upstream/LICENSE-Atlas.txt)
