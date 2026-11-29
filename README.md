# EastStar

EastStar 将 Northstar 主服接入 Cloudflare Pages 和 D1。客户端用 Pages 登录 EA 和发现社区游戏服，连接前将 Pages 签名的通知送到目标游戏服。游戏服验签后读取该玩家的存档，客户端确认游戏服准备好才发起原版 UDP 连接。空服只在启动和正常关闭时登记状态。

## 上游来源与许可证

EastStar 是基于 [R2Northstar/Northstar](https://github.com/R2Northstar/Northstar) 的独立社区项目。客户端和游戏服补丁基于 [`v1.31.16`](https://github.com/R2Northstar/Northstar/releases/tag/v1.31.16)，构建时从上游获取源码。补丁所在仓库保留了 [Northstar 的版权声明和 MIT 许可](src/upstream/LICENSE-Northstar.txt)。通过上游流程打包时，发行包中的 `R2Northstar/LEGAL.txt` 会保留 Northstar 和相关第三方组件的许可声明。

新玩家的默认存档来自 [R2Northstar/Atlas](https://github.com/R2Northstar/Atlas) 的 `placeholder_playerdata.pdata`，来自提交 `0b5733298018278f436be368096e2dad60fa4164`。EastStar 为这份默认存档设置 5000 购买点数，已有存档继续使用已保存的余额。对应的 [Atlas 版权声明和 MIT 许可](src/upstream/LICENSE-Atlas.txt) 随本仓库保存。

## 准备游戏客户端和游戏服

使用 Node.js 24 和原生 Git。把下方示例域名换成 EastStar 主服 HTTPS 域名，再从仓库中运行该命令。

```sh
node scripts/prepare-upstream.mjs --origin https://master.example.org
```

脚本固定 Northstar `v1.31.16` 到 `1320095352372a20fce273709b1ab1c71a00a17f`，在 `.upstream/v1.31.16` 应用客户端和游戏服补丁，准备上游子模块并写入主服配置。在该目录使用 [Northstar 上游构建流程](https://github.com/R2Northstar/Northstar/blob/v1.31.16/.github/workflows/release.yml) 打包。

设置仓库变量 `EASTSTAR_MASTER_ORIGIN` 后，推送原生补丁或打包配置到 `main` 会自动运行 **Build EastStar LTS package**，也可以从该分支手动运行。Actions 的 Artifacts 提供 `EastStar.release.v1.31.16.zip` 和 `SHA256SUMS` 两个独立下载，均保留原文件格式。需要公开分发时，可把两个文件发到 Releases。名单更新直接发布到 Pages。

旧版文件散放在游戏根目录时，建议先在解压后的 LTS 中运行 `sweep.bat`。按提示指定游戏根目录并确认清理，再把 `EastStar` 文件夹放进游戏目录。脚本会保留旧 Mod 和插件，并列出迁移命令。已经采用 `EastStar` 子目录的安装，关闭游戏和专用服后可直接覆盖更新。

打开游戏目录下的 `EastStar` 子目录。玩家双击金黄色图标的 `EastStarClient.exe`，也可使用同目录下的 `EastStar Client.lnk`。服主运行 `EastStarDedicatedServerStart.bat`。

在同一台电脑上同时运行专用服和客户端时，可在客户端目录运行 `.\NorthstarLauncher.exe -multiple`。如果从 Steam 或 EA App 启动客户端，在原有的游戏启动参数后追加 `-multiple`。

服主首次双击 BAT 时粘贴维护者提供的开服码，格式为 `ID:端口:Key`，端口需与审核名单一致。启动器把凭据保存到 BAT 同目录的 `token.json`，之后双击会选择下一条空闲记录。所有记录都在使用时，可输入另一台专用服的开服码。`token.json` 是本机明文配置，请与服主密钥一起保管。游戏服进程内执行验票和取档。

专用服终端上方显示 Northstar 原配色日志，可用鼠标滚轮或 `Page Up` 和 `Page Down` 翻阅。带分隔线的 ChatBar 位于日志下方，可执行控制台命令，用 `Tab` 或 `Shift+Tab` 循环补全命令名。输入全角 `：` 加正文，回车向游戏内所有玩家广播。`Ctrl+C` 正常关服。

ChatBar 下方右对齐显示中文游戏模式、人数/上限、最近 60 秒平均 TPS、游戏 UDP 上行速率和游戏进度。进度读取对局时钟，回合制显示当前回合，等待开局或无计时的模式显示 `--:-- / --:--`。第三方模式没有对应翻译时显示其原始名称。目标 TPS 来自服务器加载配置后的 `base_tickinterval_mp`。低 TPS 自动重启默认启用，可在 ChatBar 输入 `/config`，按 `Enter` 切换，按 `Esc` 返回。设置保存在对应端口的 `eaststar-dedicated-<端口>.cfg`。

启用后，最近 60 秒的平均 TPS 达到或低于目标的 90% 才预约重启。游戏 Mod 在预计局末 15 秒内显示公告，比分提前结束时在结算阶段补发。启动器等公告至少显示 15 秒且本局结算完毕后正常关服，并沿用同一配置重新启动。

安装 EastStar 后，在 Windows 的 Titanfall 2 游戏根目录运行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EastStar\prepare-dedicated.ps1`。脚本使用当前安装的 EastStar 核心文件，在桌面生成 `EastStar-Dedicated-Slim`。开服 BAT 使用开服码中的 UDP 端口。旧版 LTS 可通过仓库脚本的 `-LtsZip` 参数手动指定 ZIP。 [Northstar 专用服精简清单](https://github.com/pg9182/northstar-dedicated#reducing-the-size)

## 名单和 Pages

受邀服主通过私有 `EastStar-Registry` 仓库的 `registry/servers.json` 提交名单更新。每条记录包含服务器 ID、GitHub 用户名、域名和游戏端口。

```json
{
  "id": "00000000000000000000000000000001",
  "owner": "github-login",
  "host": "game.example.org",
  "port": 37015
}
```

维护者分配稳定 ID，审核服主和域名归属。域名应直接解析到玩家可连接的公网 IPv4。名单是静态批准记录，启动登记和正常关服更新显示状态。名单显示最近登记时间。异常退出的服务器可能继续可见，玩家入服超时只影响该次尝试。

在私有名单仓库保护 `main` 并要求维护者审核。将指向 API 仓库 `main` 的 Cloudflare Deploy Hook 配置为名单仓库的 Actions secret `EASTSTAR_PAGES_DEPLOY_HOOK`。名单更新合并后，仓库工作流会触发 Pages 构建。

### Cloudflare Pages 自动部署

在 Cloudflare 创建 Git 集成类型的 Pages 项目并连接 EastStar API 仓库。现有 Direct Upload 项目需要保留其入口，供仍使用该地址的 LTS 客户端连接。

| Pages 设置 | 值 |
| --- | --- |
| Production branch | `main` |
| Framework preset | `None` |
| Root directory | 留空，使用仓库根目录 |
| Build command | `npm run check && npm test && npm run build` |
| Build output directory | `dist` |
| Build environment variable | `NODE_VERSION=24` |
| Functions compatibility date | `2026-08-04` 或更新 |

在 Cloudflare Production 配置 `EASTSTAR_REGISTRY_REPOSITORY=superwfox/EastStar-Registry`，并设置加密变量 `EASTSTAR_REGISTRY_TOKEN`，使用仅对名单仓库有 `Contents: Read` 权限的 GitHub 令牌。构建读取并校验该仓库 `main` 的名单。拉取或校验失败时构建会失败，现有部署继续使用上一份名单。两项均未配置时，本地构建使用 API 仓库里的默认名单。

在 Cloudflare 的 Production 设置中，将 `DB` 绑定到已初始化的现有 D1 数据库，并把 `SERVER_KEYS` 设为以服务器 ID 为键、服主凭据为值的 JSON secret。首次设置或更新绑定后重新部署，再访问 `/client/servers` 验证返回 HTTP 200 和 JSON 数组。预览环境可关闭，或使用单独的 D1 数据库和测试服凭据。

可在切换完成后设置 `PUBLIC_HOST`，将 API 请求限制在正式主服域名。为该域名启用 Cloudflare 代理和接口限速，确保 API 路径可直接返回协议响应。

### D1 迁移与手动发布

Cloudflare 的 Git 构建负责更新 Pages。新建数据库或增加 SQL 迁移时，在发布依赖新结构的代码前，先用 Wrangler 对目标 D1 应用迁移。沿用已经完成迁移的数据库时，可直接绑定。

设置 `EASTSTAR_PAGES_PROJECT` 和 `EASTSTAR_D1_ID` 后，从仓库根目录生成 Wrangler 配置并应用迁移。

```powershell
npm.cmd run build
npx.cmd --yes wrangler@4 d1 migrations apply eaststar --remote --config .wrangler/wrangler.jsonc
```

维护现有 Direct Upload 试点时，可运行 `npx.cmd --yes wrangler@4 pages deploy --cwd .wrangler --branch main`。也可在 GitHub 手动运行 **Publish EastStar Pages (Direct Upload)**，通过 `production` 环境提供 `EASTSTAR_PAGES_PROJECT`、`EASTSTAR_D1_ID`、`CLOUDFLARE_ACCOUNT_ID` 和 `CLOUDFLARE_API_TOKEN`，并把凭据权限限制在目标 Cloudflare 账号的 Pages 和 D1。

项目启用密码房时，密码与玩家票据仍通过 HTTPS 传输。主服返回的调试信息和日志应避开这些字段。

## 存档与试点

共享存档只接受审核通过的游戏服凭据和当前玩家会话。旧服的最终存档未确认时，新服暂缓入服。暂时无法送达的存档保存在游戏 profile 的 `eaststar-saves`。游戏服会重试，重新启动时先补发旧运行实例的待保存文件，再登记新实例。被拒绝的快照改为 `.rejected`，供管理员核对和恢复。永久退出的服可通过名单下架释放其玩家会话，并撤销 Pages secret 中对应的服务器凭据。

先用测试 Pages、真实 EA 账号和两台独立游戏服验证进大厅、一次点击入服、A 服保存后 B 服读回。再覆盖授权撤销、过期票据、重复存档、异常退出和写入故障。正式发布前完成项目检查，并在中国大陆不同运营商线路上验收登录、下载和实际入服。TTDM 战绩接入留到主链路试点通过后。
