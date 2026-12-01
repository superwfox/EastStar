# EastStar

EastStar 是基于 Northstar 的《泰坦陨落 2》社区项目。玩家可以从同一个主菜单进入 EastStar 社区服、官方多人或边境防御。首次进入 EastStar 的新玩家默认获得 5000 购买点数。

## 安装游戏客户端

从 [Releases](https://github.com/superwfox/EastStar/releases/latest) 下载 LTS ZIP，解压到含有 `Titanfall2.exe` 的游戏根目录。保留解压出来的 `EastStar` 文件夹。安装完成后的主要文件如下。

```text
Titanfall 2/
├── Titanfall2.exe
├── bin/x64_retail/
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

退出游戏和专用服后，可直接覆盖更新 `EastStar` 子目录。旧版文件仍散放在游戏根目录，或旧安装包留下了白图标的快捷方式时，先运行新版 `sweep.bat`。脚本会列出旧启动组件和实验目录，输入 Y 后移至游戏目录旁的 `EastStar-Sweep-*` 备份。恢复时按备份中的相对路径移回即可。原版游戏文件及旧 `R2Northstar` 中的 Mod 和插件会原地保留，脚本会列出 Mod 和插件的迁移命令。

## 运行专用服

安装 EastStar 后，在 Windows 的《泰坦陨落 2》游戏根目录运行下面的命令。脚本会在桌面生成 `EastStar-Dedicated-Slim`。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EastStar\prepare-dedicated.ps1
```

在群里联系维护者申请上架并领取开服码。[QQ 交流群](https://qm.qq.com/q/bg0fiK1Yl2)

放行开服码指定的 UDP 端口，打开专用服目录里的 `EastStarDedicatedServerStart.bat`，首次启动时粘贴 `ID:端口:Key` 格式的开服码。凭据会保存在 BAT 同目录的 `token.json`，请妥善保管。同机游玩时，通过 `EastStar Client.exe` 启动客户端。

终端日志可以用鼠标滚轮翻阅，命令按 `Tab` 补全，聊天以全角 `：` 开头，`Ctrl+C` 正常关服。低 TPS 自动重启默认启用，可通过 `/config` 切换。最近 60 秒的平均 TPS 降至目标值的 90% 时，专用服会预约本局结算后重启。例如目标为 60 TPS 时，阈值为 54 TPS。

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

### 私有登记仓通知

在生产 Worker 添加 Secret `EASTSTAR_REGISTRY_ISSUES_TOKEN`。使用仅授权私有仓库 `superwfox/EastStar-Registry` 的 GitHub fine-grained personal access token，仓库权限为 **Issues → Read and write**。新申请会在私有仓创建并分派一条 Issue，内容只有随机申请编号和官网审核入口。审核通过、驳回或撤回时关闭 Issue。申请者登录官网查看自己的进度。

迁移 `0003_registry_issues.sql` 启用通知队列，只登记迁移后新增的申请。GitHub 请求失败时会保留待处理任务，维护者再次打开官网审核列表时可重试。若 Token 属于 `superwfox`，在 GitHub 通知设置启用 **Include your own updates**，并在登记仓 **Watch** 设置订阅 Issues。

### 服务器状态与 QQBot

`GET https://eaststar.top/api/site/servers` 返回服务器状态。只有用 GitHub 登录的维护者能在此接口和状态页看到主机名或 IP 与端口。`runtime` 是登记状态。`reachability` 可为 `unknown`（暂无结果）、`reachable`（已确认可达）、`no_response`（该轮未收到有效回执）或 `stale`（上次结果已过期）。连续三轮无有效回执时，`online` 变为 `false`，收到有效回执后恢复。专用服正常关服后直接标为离线。`lastProbedAt` 和 `lastReachableAt` 为 Unix 秒数，暂无记录时为 `null`。

Worker Cron 按 UTC+8 在 08:00–次日 01:00 前每 5 分钟开一个探测窗口，其余时间每 30 分钟开一个。每轮对所有仍在登记的专用服生成探测任务。联网的 Windows 或其他 Node.js 24 电脑可运行 `node scripts/probe-game-servers.mjs`，通过 HTTPS 领取任务，再向认证专用服登记的公网游戏端口发送签名 UDP 包。新版专用服收到后向 Worker 回执。探测电脑关机或睡眠时，当轮任务也会按未收到回执处理。

Worker 与探测电脑使用同一个 `EASTSTAR_PROBE_TOKEN`。值为 32 字节随机数的 64 位小写十六进制字符串，Worker 侧使用运行时 Secret，电脑侧使用环境变量。探测电脑需要出站 HTTPS 和 UDP。默认 Worker 地址是 `https://eaststar.top`，本地预览时可通过 `EASTSTAR_PROBE_ORIGIN` 指定。

### Worker 本地运行与发布

在 `EastStar` 根目录构建后运行以下命令。`--local` 将迁移应用到 Wrangler 本地的 D1。省略 `EASTSTAR_WORKER_NAME` 和 `EASTSTAR_D1_ID` 时，构建会生成供本地使用的配置。

```sh
npm run build
npx --yes wrangler@4 d1 migrations apply DB --local --config .wrangler/worker.jsonc
npx --yes wrangler@4 dev --config .wrangler/worker.jsonc
```

生产发布读取 `EastStar` 和 `EastStar-Web` 的 `main`。在 GitHub `production` 环境配置 `EASTSTAR_WORKER_NAME`、现有 D1 的 `EASTSTAR_D1_ID`、`CLOUDFLARE_ACCOUNT_ID`，以及具备 Workers 和 D1 权限的 `CLOUDFLARE_API_TOKEN` Secret。工作流先执行语法检查、服务端测试、上游产物校验和 Wrangler dry-run，再核对 Worker 的必需 Secrets、应用 D1 迁移并发布。

生产域名 `eaststar.top` 是 `eaststar-pilot` Worker 的自定义域名。LTS 打包使用 `https://eaststar.top` 作为主服地址。

### API 防刷

Cloudflare WAF 在边缘对这四组 API 路径合计按来源 IP 限速，每 10 秒 150 次，超出后拦截 10 秒。

`/client/*`、`/server/*`、`/accounts/*` 和 `/api/site/*` 在鉴权前按来源地址限流。每个 Cloudflare 节点的基础额度为每分钟 600 次。服务器列表和举报列表每个接口每分钟 120 次。EA 登录和 GitHub OAuth 每种服务每个来源每分钟 30 次，每个节点每种服务合计每分钟 300 次。IPv6 按 `/64` 计数。触发 Worker 限流返回 `429` 和 `Retry-After: 60`。

需要为自用脚本豁免 Worker 限流时，在 `eaststar-pilot` Worker 添加运行时 Secret `EASTSTAR_RATE_LIMIT_BYPASS_KEY`，值为 32 字节随机值对应的 64 位小写十六进制。调用时通过 HTTPS 发送 `X-EastStar-Rate-Limit-Key` 请求头。WAF、登录和接口权限照常检查，已有业务额度仍生效。

## 上游与许可证

EastStar 基于 [Northstar](https://github.com/R2Northstar/Northstar)，初始玩家存档来自 [Atlas](https://github.com/R2Northstar/Atlas)。[Northstar 许可证](src/upstream/LICENSE-Northstar.txt) · [Atlas 许可证](src/upstream/LICENSE-Atlas.txt)
