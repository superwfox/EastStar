# EastStar

EastStar 将 Northstar 主服接入 Cloudflare Pages 和 D1。客户端用 Pages 登录 EA 和发现社区游戏服，连接前将 Pages 签名的通知送到目标游戏服。游戏服验签后读取该玩家的存档，客户端确认游戏服准备好才发起原版 UDP 连接。空服只在启动和正常关闭时登记状态。

## 上游来源与许可证

EastStar 是基于 [R2Northstar/Northstar](https://github.com/R2Northstar/Northstar) 的独立社区项目。客户端和游戏服补丁基于 [`v1.31.16`](https://github.com/R2Northstar/Northstar/releases/tag/v1.31.16)，构建时从上游获取源码。补丁所在仓库保留了 [Northstar 的版权声明和 MIT 许可](src/upstream/LICENSE-Northstar.txt)。通过上游流程打包时，发行包中的 `R2Northstar/LEGAL.txt` 会保留 Northstar 和相关第三方组件的许可声明。

新玩家的默认存档来自 [R2Northstar/Atlas](https://github.com/R2Northstar/Atlas) 的 `placeholder_playerdata.pdata`，来自提交 `0b5733298018278f436be368096e2dad60fa4164`。对应的 [Atlas 版权声明和 MIT 许可](src/upstream/LICENSE-Atlas.txt) 随本仓库保存。

## 准备游戏客户端和游戏服

使用 Node.js 24 和原生 Git。把下方示例域名换成 EastStar 主服 HTTPS 域名，再从仓库中运行该命令。

```sh
node scripts/prepare-upstream.mjs --origin https://master.example.org
```

脚本固定 Northstar `v1.31.16` 到 `1320095352372a20fce273709b1ab1c71a00a17f`，在 `.upstream/v1.31.16` 应用客户端和游戏服补丁，准备上游子模块并写入主服配置。在该目录使用 [Northstar 上游构建流程](https://github.com/R2Northstar/Northstar/blob/v1.31.16/.github/workflows/release.yml) 打包。

设置仓库变量 `EASTSTAR_MASTER_ORIGIN` 后，推送原生补丁或打包配置到 `main` 会自动运行 **Build EastStar LTS package**，也可以从该分支手动运行。ZIP 和 SHA-256 校验文件可从 Actions 的 Artifacts 下载，再将两者发到公开 Releases。名单更新直接发布到 Pages。

同一个 LTS ZIP 包含两种启动入口。玩家运行 `NorthstarLauncher.exe`，服主运行 `EastStarDedicatedServerStart.bat`。

公网专用服的游戏端口必须与审核名单一致。启动进程前设置 `EASTSTAR_SERVER_ID` 和 `EASTSTAR_SERVER_KEY`。前者取自名单，后者是维护者单独发给服主的 64 位十六进制随机凭据。客户端安装包和配置只包含主服地址。游戏服进程内执行验票和取档。

## 名单和 Pages

`registry/servers.json` 由受邀服主提交 PR。每条记录包含服务器 ID、GitHub 用户名、域名和游戏端口。

```json
{
  "id": "00000000000000000000000000000001",
  "owner": "github-login",
  "host": "game.example.org",
  "port": 37015
}
```

维护者分配稳定 ID，审核服主和域名归属。域名应直接解析到玩家可连接的公网 IPv4。名单是静态批准记录，启动登记和正常关服更新显示状态。名单显示最近登记时间。异常退出的服务器可能继续可见，玩家入服超时只影响该次尝试。

创建独立 Pages Direct Upload 项目和 D1 数据库。用仓库的 `migrations` 初始化数据库，在 Pages 项目中设置 `DB` 绑定，并把 `SERVER_KEYS` 设为以服务器 ID 为键、服主凭据为值的 JSON secret。可设置 `PUBLIC_HOST` 限制 API 只接收正式主服域名的请求。正式发布配置如下。

- 私有仓库使用 GitHub Pro 分支保护。创建 `.github/CODEOWNERS`，以你的 GitHub 用户名作为默认负责人，并要求 `main` 通过负责人审核和 **Review server registry** 检查。有新提交时重新审核。PR 反馈工作流只运行正式分支上的名单校验器。
- 在 GitHub `production` environment 中只允许 `main` 部署。设置变量 `EASTSTAR_PAGES_PROJECT`、`EASTSTAR_D1_ID`、`CLOUDFLARE_ACCOUNT_ID` 和环境 secret `CLOUDFLARE_API_TOKEN`。让发布凭据只拥有目标 Cloudflare 账号所需的 Pages 和 D1 权限。
- 为正式 HTTPS 域名启用 Cloudflare 代理和接口限速。让默认 Pages 地址转到正式域名。游戏客户端的 API 请求需要接收协议响应，避免对这些路径送出浏览器验证页面。

设置 `EASTSTAR_PAGES_PROJECT` 和 `EASTSTAR_D1_ID` 后，`npm run build` 生成 `dist` 和 `.wrangler/wrangler.jsonc`。在仓库根目录运行以下命令。Pages 从 `.wrangler` 自动读取标准文件名的配置及其中的 `../dist`，D1 迁移则使用这个配置文件的路径。

```powershell
npm.cmd run build
npx.cmd --yes wrangler@4 d1 migrations apply eaststar --remote --config .wrangler/wrangler.jsonc
npx.cmd --yes wrangler@4 pages deploy --cwd .wrangler --branch main
```

本地模板中的 D1 ID 是占位值。项目启用密码房时，密码与玩家票据仍通过 HTTPS 传输。主服返回的调试信息和日志应避开这些字段。

## 存档与试点

共享存档只接受审核通过的游戏服凭据和当前玩家会话。旧服的最终存档未确认时，新服暂缓入服。暂时无法送达的存档保存在游戏 profile 的 `eaststar-saves`。游戏服会重试，重新启动时先补发旧运行实例的待保存文件，再登记新实例。被拒绝的快照改为 `.rejected`，供管理员核对和恢复。永久退出的服可通过名单下架释放其玩家会话，并撤销 Pages secret 中对应的服务器凭据。

先用测试 Pages、真实 EA 账号和两台独立游戏服验证进大厅、一次点击入服、A 服保存后 B 服读回。再覆盖授权撤销、过期票据、重复存档、异常退出和写入故障。正式发布前完成项目检查，并在中国大陆不同运营商线路上验收登录、下载和实际入服。TTDM 战绩接入留到主链路试点通过后。
