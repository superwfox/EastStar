# Changelog

All notable changes to EastStar will be documented in this file.

## [Unreleased] - 2026-11-28

### Added
- 官网「我要开服」支持服主删除自己的已认证服务器，撤销开服码并保留历史对局。
- 专服控制台支持用 Tab 和 Shift+Tab 补全命令参数，包括地图、模式和引擎提供的候选。
- 专服新增默认关闭的「动态泰坦出生点（实验）」。仅在泰坦争斗中尝试动态选点，保留开局出生点与无合适落点时的回退。
- EastStar 专用服在赛前预备、撤离和赛后结算开放点赞。离开这些阶段后有 3 秒缓冲。玩家可在记分板用滚轮或方向键选人，也可在聊天中输入 `!like 玩家名`。每名玩家每局限赞一次。
- 大厅收件箱显示战地嘉奖和待领数量。每封嘉奖可领取 200 点，邮件领取与存档余额在主服中一起保存。
- 记分板聚焦后，原版底栏常驻点赞提示。键鼠使用近战键（未绑定时用 F），手柄使用十字键右。无法操作时，个人聊天栏会用简体中文说明原因。已赞玩家名前显示 `[+]`，嘉奖领取前可用同一按键撤回并恢复本局名额。

### Changed
- 游戏发布和 Worker（含官网）部署改为在 EastStar Actions 手动勾选。游戏发布后同步 CNB 正式版固定下载地址，并校验完整包大小和 SHA-256。
- 13 个内置专服 Mod 移至 `R2Northstar/ServerMods/`，只由专服加载。升级后首次启动会归档旧目录中的匹配副本。客户端保存设置时保留这些 Mod 的启用状态。
- 修复低 TPS 重启和反作弊同时未加载时，兜底脚本在函数实现后声明全局函数导致的编译错误。
- 专服启动器每隔 5 秒复查最近 5 秒的平均 TPS，连续 3 次不超过目标值的 90% 才预约重启，避免换图后首位玩家入服时的短暂低读数触发重启。
- 泰坦争斗的落地换机和重生保护范围扩大到 450 单位，增加保护结束提示和换机失败回退。暖服缓冲仅在泰坦争斗中生效，改为奇数人数时限制多出一人的双向玩家伤害，每次 1 点。
- 泰坦争斗统计按整点护盾吸收量和剩余生命上限计算伤害。战绩上传过滤空名和重复玩家名，限制数值范围并统一地图名大小写，沿用原生上传和权重同步。
- 专服功能拆为 [13 个服务端 Mod](mods/)，随完整发行包、Slim 和专服升级包分发。自由换边与对局平衡共用泰坦争斗统计，玩家无需额外安装。
- 低 TPS 自动重启与记分板 TPS 分发可独立停用。专服 `/config` 标明未加载的功能并保留原有配置。
- 控制台的 `Lucida Console` 使用 Noto Sans TC 字库，补齐中文字符。
- 举报用法和处理反馈改为聊天消息。`report` 和 `switch` 同时支持半角 `!` 与全角 `！` 前缀。
- EastStar 多人大厅「開始遊戲」沿用原商店的金色标题。
- `EastStar Client.exe` 优先启动同目录的 `Titanfall2.exe` 并加载 EastStar 配置，兼容保留游戏根目录中的 Northstar CN。LTS 保留 `NorthstarLauncher.exe` 供专用服使用。
- 双模式主菜单取消本地连接后可重新发起 EastStar 大厅认证。退出 EastStar 后切换到官服多人或边境防御时，主动刷新 Respawn 多人许可。
- EastStar 游戏窗口使用启动器内嵌的金色图标，适用于从 EA App 载入 EastStar 的启动方式。
- 移除 EastStar 多人大厅的「商店」及其三个子入口。
- 移除 EastStar 多人大厅「設定」下的「模组设置」按钮。
- 简体兼容 Mod 使用 Noto Sans SC Bold 覆盖繁中模式的原版字体资源，欢迎弹窗和头衔输入框也共用该字库。
- 游戏主菜单标题下方换用金属像素版 EastStar Banner，沿用现有透明 VGUI 材质和位置。
- 服务器状态页按现有周期探测登记服。最近三次有效的定时巡检均已发包且到期无回执时标记离线，收到新的定时巡检回执后恢复在线。正常关服后直接显示离线。
- 专用服每 60 秒向主服发送认证心跳。UDP 巡检没有近期结果时，官网、游戏列表和加入校验在连续 180 秒未收到登记或心跳后判为离线。
- 官网页面适配手机全宽视口。首页顶部安全区随滚动区段切换颜色。
- 官网与游戏列表采用主服审核后的名称和简介，QQ 群附在游戏简介末尾。官网状态页默认展示在线服，可切换到娱乐服、正式服或离线服。服务器地址只在维护者登录时返回。
- 专用服 TUI 增加密码开关与 `/password`。密码输入时遮掩，按 Windows 用户加密保存，并同步到当前登记。
- 专用服 `/config` 保留对局平衡开关。旧配置中的 `balance_received_penalty` 和 `balance_danger_min_damage` 已停用。
- 开局简要说明换边、投票跳图和举报命令。未满足条件时单独提醒玩家，撤离或结算时只提示一次点赞用法。
- 终端支持拖选并复制日志。低 TPS 重启和反作弊封禁横幅使用繁体中文。
- Cloudflare 发布目标改为 Workers。服务端模块与官网公开静态文件分别构建，API 按原有路径进入 Worker，发布前检查 D1 绑定、Worker Secrets 和 Wrangler 打包结果。
- 官网首页更新轮播擦写、切页动画、安装指引和社区入口；撤回开服申请后永久删除申请记录。
- 官网新增举报和封禁列表。管理员可处理单条举报、搜索玩家、封禁和解封；封禁拦截后续加入认证服的请求。
- EastStar 主服为没有存档的新玩家提供 5000 购买点数，适用于客户端本地大厅和专用服。
- **主界面标题区与 Mod 选单定制调整（[`native/northstar-menu-v1.31.16.patch`](native/northstar-menu-v1.31.16.patch)）**
  - [`main.menu`](native/northstar-menu-v1.31.16.patch)、[`menu_main.nut`](native/northstar-menu-v1.31.16.patch) 与 [`menu_ns_setversionlabel.nut`](native/northstar-menu-v1.31.16.patch)：移除主菜单 `+ NORTHSTAR` 副标题（`TrialLabel`）和蓝紫色两行版本号（`NSVersion`），将 `480x120` 的 `EastStarLogo` 对齐到原商标数字「2」正下方。
  - [`modlist.menu`](native/northstar-menu-v1.31.16.patch) 与 [`menu_ns_modmenu.nut`](native/northstar-menu-v1.31.16.patch)：将 `Core` / `Launcher` 具体版本信息移至 Mod 选单（`ModListMenu` 右上角 `EastStarVersionLabel`）展示。
  - 首页通过底栏进入 Mod 列表，Mod 配置入口移至列表底栏。主菜单显示时注册手柄的 `BUTTON_START`（三条横线菜单键），离开主菜单时解除绑定。

### Added
- 专用服 `/config` 新增默认开启的「重生保护」。泰坦争斗复用落地换机窗口免疫伤害，离开落地区域或造成伤害会提前结束保护。
- 专用服 `/config` 新增默认开启的「泰坦种类平衡」。泰坦争斗每队分别限制两名浪人和两名北极星，落地后的短暂换机窗口可用下蹲确认。
- 专用服 `/config` 新增默认开启的「暖服缓冲」。双队 PvP 正式开局前，多出一人的队伍让刚加入的玩家先观战，人数可配平或开局时自动入场。
- LTS Release 同时提供专服升级 ZIP。已有 Slim 关服后可直接覆盖更新，保留开服码、启动参数、`/config` 和自定义 autoexec 配置。
- 专用服 `/config` 新增默认开启的「手感增强」。内置 Mod 在多人地图初始化前加载移动与对局预设，开关按端口保存，重启后生效。
- Windows LTS ZIP 内置 Northstar 的 `bin/x64_retail/wsock32.dll`，首次安装即可配置 EA App 启动参数。Slim 生成时跳过该客户端组件。
- 专用服 `/config` 新增默认开启的「挂机检测」，至少 4 名真人参赛时才计时。对局中存活玩家的视角 Pitch 连续 100 秒不变后，每 5 秒收到一次私人聊天提醒，四次提醒后仍无变化会被移出服务器。
- 专用服 `/config` 新增默认开启的「自由换边」。泰坦争斗满房时，`!switch` 按分差和队内相对强度发起全场调队，交换对数随房间容量调整。其他双队 PvP 满房时沿用当局 K/D 规则。
- 专用服 `/config` 新增默认开启的「对局平衡」。泰坦争斗按上一局每分钟净贡献排名，在下一局开场前蛇形分队。净贡献为加权伤害减去承伤，参赛不足 2 分钟按 2 分钟算。
- Windows 专服可用 `/mode` 选模式和地图池，用 `/skip` 直接跳图。玩家用 `!skip` 投票跳图。检测到地图管理 Mod 时，终端提示由哪个 Mod 接管。
- EastStar 大厅的「自訂」新增「頭銜」。头衔随账号保存，下次连接时使用原生战队标签位显示，最多 15 个 UTF-8 字节。网络菜单保留收件匣。
- LTS 使用带金色图标的 `EastStar Client.exe` 作为客户端入口，启动时带上 EastStar 菜单和多实例参数。
- 专用服 BAT 打开终端界面。日志支持鼠标滚轮和翻页键，ChatBar 支持 Tab 补全、以 `：` 开头广播聊天，以及通过 `/config` 修改当前端口的重启设置。预约重启后，游戏 Mod 在局末发出公告，等结算完成后关服重启。
- 专用服终端保留 Northstar 日志配色，状态栏右对齐，游戏进度使用对局或回合的实际计时。
- **新增 EastStar 定制欢迎公告弹窗与自定义 VGUI Banner 图片资产**
  - **图片资产与构建集成（[`native/eaststar_welcome.vtf`](native/eaststar_welcome.vtf)、[`scripts/prepare-upstream.mjs`](scripts/prepare-upstream.mjs)）**：
    - 将用户提供的 EastStar Banner（PNG）编码为 `1024x256` 的 Titanfall 2 VTF v7.5，并保留 Alpha 通道（DXT5 + 11 级 mipmaps + 16x16 DXT1 缩略图，[`native/eaststar_welcome.vtf`](native/eaststar_welcome.vtf)，SHA-256: `1299693559A634927A27B348817E4E0026721B65DC312166AC3F57CB3749283F`），并在 [`scripts/prepare-upstream.mjs`](scripts/prepare-upstream.mjs) 中自动复制至 `mods/Northstar.Client/mod/materials/vgui/eaststar_welcome.vtf`，配套材质 [`eaststar_welcome.vmt`](native/northstar-menu-v1.31.16.patch)。
  - **定制弹窗 UI 与触发控制（[`native/northstar-menu-v1.31.16.patch`](native/northstar-menu-v1.31.16.patch)）**：
    - [`eaststar_welcome.menu`](native/northstar-menu-v1.31.16.patch) 继承游戏原生公告对话框，通过 [`Northstar.Client/mod.json`](native/northstar-menu-v1.31.16.patch) 注册为独立的欢迎弹窗。标题、正文和 QQ 交流群文案由 [`menu_eaststar_welcome.nut`](native/northstar-menu-v1.31.16.patch) 提供。
    - 修改 [`menu_lobby.nut`](native/northstar-menu-v1.31.16.patch) 的 `UpdateAnnouncementDialog()`：在 `#if !VANILLA` 且 `ns_eaststar_enabled` 开启时，用 `OpenEastStarWelcomeDialog()` 替代上游 Northstar 原版 `#PROGRESSION_ANNOUNCEMENT_BODY` 公告；关闭弹窗时发送 `SetAnnouncementVersionSeen` 并在延迟 2 帧后调用 `NSEastStarSyncLocalInbox()` 将已读标记同步写回 Cloudflare D1。
    - 同步微调 [`masterserver.cpp`](native/northstar-menu-v1.31.16.patch) 本地持久化日志文案以兼容多触发入口。

- **支持客户端本地大厅开完 Inbox（Advocate Gifts）后在关闭菜单时自动同步存档至 Cloudflare D1**
  - **背景机制**：EastStar 的客户端 `InboxFrontMenu` 仅运行在玩家本地单人 `mp_lobby` 中（不会连接专用服 `EastStarGameServer()`），此前在本地大厅开完 Inbox 礼包后关闭菜单不会回写 D1，导致下次重进大厅或加入专用服时未保留开包结果。
  - **Pages Worker 改动（[`src/master.mjs`](src/master.mjs)、[`tests/master.test.mjs`](tests/master.test.mjs)）**：
    - 新增 `POST /client/write_persistence?id=<uid>` 接口，校验玩家 `Authorization: Bearer <playerToken>`（`clientAuth`）及 `pdata` 大小范围（抽取出共享的 `readPersistence` 与 `bearerToken` 辅助函数）。
    - 通过 D1/SQLite 原子条件插入（`INSERT INTO saves ... SELECT ... WHERE NOT EXISTS (...) ON CONFLICT (uid) DO UPDATE`）确保玩家当前在任何存活游戏服（`server_runs.stopped_at IS NULL`）存在 `active` 或未过期的 `pending`/`preparing`/`ready` 会话时直接拒绝本地覆盖（`409 SAVE_PENDING`），仅在完全离线于游戏服时更新 `saves` 表。
    - 在 [`tests/master.test.mjs`](tests/master.test.mjs) 新增集成测试，覆盖无效 Token（`401`）、在线游戏服期间写拦截（`409`）、无效载荷（`400`）、退服后本地同步成功（`200`）及后续 `/client/auth_with_self` 与 `/server/connect` 读取最新存档。
  - **Native / LTS 改动（[`native/eaststar.inl`](native/eaststar.inl)、[`native/northstar-menu-v1.31.16.patch`](native/northstar-menu-v1.31.16.patch)）**：
    - [`eaststar.inl`](native/eaststar.inl)：为 `EastStarRequest` 增加可选 `timeoutMs` 参数（默认保持 `2500L`），并新增 `eastStarLocalSaveMutex` / `eastStarLocalSaveFlagMutex` / `eastStarLocalSaveInFlight` 序列化客户端本地同步请求。
    - [`masterserver.h`](native/northstar-menu-v1.31.16.patch) 与 [`masterserver.cpp`](native/northstar-menu-v1.31.16.patch)：新增 `MasterServerManager::SyncEastStarLocalPersistence()`，严格校验 `!IsDedicatedServer() && EastStarEnabled() && !g_pVanillaCompatibility->GetVanillaCompatibility()`、有效 32 位 `m_sOwnClientAuthToken`、本地引擎处于 `*g_pServerState == server_state_t::ss_active` 且地图为 `"mp_lobby"`，再从 `m_PlayerAuthenticationData` 匹配本地 `uid`（`READY_REMOTE`、`FULL`、`!usingLocalPdata`、`eastStarSession.empty()`）快照 `m_PersistenceBuffer`，设置 `m_bSavingPersistentData = true` 并在独立线程以 `5000L` 超时上传至 `/client/write_persistence`；同时在 `AuthenticateWithOwnServer`（EastStar 模式）也等待 `m_bSavingPersistentData` 清零，与 `AuthenticateWithServer` 一致避免竞态。
    - [`scriptserverbrowser.cpp`](native/northstar-menu-v1.31.16.patch)：向 UI VM 注册 `NSEastStarSyncLocalInbox()`。
    - [`_menus.nut`](native/northstar-menu-v1.31.16.patch)：在 `OpenMenuWrapper` 打开 `InboxFrontMenu` 时记录 `PlayerRandomUnlock_GetTotal( GetUIPlayer() )`（在 `UICodeCallback_LevelInit` 重置状态），待玩家打开全部随机礼包并在 `CloseMenuWrapper` 关闭 `InboxFrontMenu`（打开前计数 `> 0` 且关闭时剩余 `== 0`）后触发一次 `NSEastStarSyncLocalInbox()`。

### Fixed
- EastStar 本地多人大厅在装备有变更时同步存档，离开大厅和加入服务器前保存铁驭及泰坦配置。
- 官服派对邀请、匹配及自动连接时应用官服兼容模式，避免沿用 EastStar 会话状态；同时按模式动态切换服务端命令限制（官服模式放开引擎命令分发以修复私房/匹配转服卡住，EastStar 模式保持限制开启）。
- EastStar 主菜单跳过 Northstar 自定义宣传数据请求，避免切换到官服模式后出现无关的 JSON 格式报错。
- 修复进入 EastStar 多人大厅时的脚本编译错误。对局平衡和自由换边在对局脚本初始化时注册回调。
- 声明游戏进程的每屏 DPI 感知，避免 Windows 按桌面缩放比例放大窗口化的游戏画面。
- 修复对局举报脚本的全局声明顺序与 UTF-8 字节编码类型，恢复客户端和专用服加载举报功能。
- 修复 TTDM 记录器在专用服启动时调用未定义的 `clampint` 导致脚本编译中止的问题。
- 多人大厅初始化时从启动模式识别 EastStar，确保头衔入口出现并隐藏旧的网络和模组设置入口。
- 游戏列表和加入请求复用官网的定时巡检判定。未发包的巡检不计入失败。
- 移除 Slim 启动时的公网 UDP 自检与终端提示。
- LTS 安装包和新生成的 Slim 专服包不再附带启动时报错的 `DiscordRPC.dll`、`ranim.dll` 和 `serialized_io.dll`。
- 主菜单在旧版界面资源缺少 `ServiceStatus` 或 `WhatsNew` 时继续完成初始化，后续底栏信号可以正常注册。
- 补齐 [`eaststar_welcome.vmt`](native/northstar-menu-v1.31.16.patch) 的 VGUI 材质定义，使主菜单能引用现有的透明 Banner 贴图。
- 欢迎弹窗使用与「啟用個人進度」相同的布局、插画和原生「确定」按钮。简体兼容 Mod 适配了原生公告的字号。
- 启动时预载 EastStar 模式，首次点击「啓動 EastStar」直接认证。EA / Pages 认证和连接大厅共用同一个原生「正在连线」弹窗。官方多人、边境防御与 EastStar 之间的模式切换仍在同一进程内执行。
- 切到官服时跳过 `loadPlaylists`，避免卡在配对名单。已在临时客户端反复验证 EastStar、官方多人和边境防御三个入口。

- **修复玩家从游戏内退出后再次加入报 `409 SAVE_PENDING` 与退出后数据不同步的问题**
  - **问题根因**：
    - 玩家在匹配/大厅中通过菜单退出（`LeaveMatch` -> `NSEarlyWritePlayerPersistenceForLeave`）时，[`miscserverscript.cpp`](native/northstar-menu-v1.31.16.patch) 原先会将 `needPersistenceWriteOnLeave` 置为 `false` 却仅触发一次默认 `finalSave = false`（`final=0`）的保存，导致随后真正断线进入 `h_CBaseClient__Disconnect` 时完全跳过了 `final=1` 关账请求，D1 `joins` 表长期停留在 `active` 状态，从而在复连时触发 Pages `409 SAVE_PENDING`（客户端重试 ~6 秒后报 `got fastify error response`）。
    - 同时，EastStar 的 `WritePlayerPersistentData` 将存档写入本地磁盘 Outbox（`eaststar-saves`）即返回，未同步设置等待状态，`NSIsWritingPlayerPersistence()` 恒返回 `false`；[`ServiceEastStarOutbox`](native/eaststar.inl) 还会无条件等待 `2s` 节流冷却。导致客户端未等 D1 写入完成就立刻请求 `/client/auth_with_self` 返回本地大厅（读到旧存档），并且 `final=1` 也可能滞后最多 2 秒才开始上传。
    - `h_CBaseClient__Disconnect` 二次重入时，原先的 `m_PlayerAuthenticationData[self].pdataSize` 还会隐式插入空表项。
  - **修复实现**：
    - [`miscserverscript.cpp`](native/northstar-menu-v1.31.16.patch)：在 `EastStarGameServer()` 下保留 `needPersistenceWriteOnLeave = true` 以确保真实断开时仍发出 `final=1`；让 `NSIsWritingPlayerPersistence()` 纳入 `MasterServerManager::IsEastStarOutboxSaving()`，使退回本地大厅前真正等待此次 `final=0` 存档写入 D1。
    - [`eaststar.inl`](native/eaststar.inl)、[`masterserver.h`](native/northstar-menu-v1.31.16.patch) 与 [`masterserver.cpp`](native/northstar-menu-v1.31.16.patch)：`ServiceEastStarOutbox` 仅在刷新失败或超时退避时施加 `2s` 冷却；新增 `WritePlayerPersistentData` 落盘后立即唤醒异步上传、并在 [`hoststate.cpp`](native/northstar-menu-v1.31.16.patch) `h_CHostState__FrameUpdate` 中持续推进队列；对返回 `400`、`409` 或已失效旧 `boot` 的 `403` 文件转为 `.rejected`，防止旧启动残片阻塞后续保存。
    - [`serverauthentication.h`](native/northstar-menu-v1.31.16.patch)、[`serverauthentication.cpp`](native/northstar-menu-v1.31.16.patch) 与 [`hoststate.cpp`](native/northstar-menu-v1.31.16.patch)：新增 `EastStarGameServer()` 专用服增量脏检查定期同步（`SyncEastStarPersistence`），对处于 `eSignonState::FULL` 且 `READY_REMOTE` 的玩家按 10 秒周期计算 `m_PersistenceBuffer` 64 位 FNV-1a 哈希，仅当实际发生变化时触发非终态（`final=0`）落盘并立即上传 D1；同时修复 `h_CBaseClient__Disconnect` 在 `entry == end()` 时误插入空记录的问题，并新增 `[EastStar save] Queuing final persistence save` 日志。

- **修复客户端重发握手包导致连接刚建立即被踢断的问题 (`ticket already used` / `NetChannel removed.`)**
  - **问题根因**：Titanfall 2 客户端在首次连接时（`CBaseClientState::CheckForResend` 处于 `m_nConnectRetryCount == 0`）会连续发出两个 `getchallenge`（`'H'`）UDP 包，服务端回复两次 `S2C_CHALLENGE`（`'I'`），导致客户端紧接着向专用服发出两个携带同一来源地址、`uid` 与单次 EastStar `ticket` 的 `C2S_CONNECT`（`'A'`）包。
    - 首个 `'A'` 包被服务端正常接受，`AddPlayer` 将 `ticket` 标记为 `consumed` 并通知 Pages 激活会话，客户端槽位处于 `eSignonState::CONNECTED`（`2`）。
    - 第二个 `'A'` 包紧接着触发另一次 `CBaseServer::ConnectClient`（`engine.dll + 0x114430`）；由于槽位尚未进入 `NEW`（`< 3`），原生引擎在 `LookupClientByAdr` 命中同一槽位后直接 `Shutdown` 原 `NetChannel` 并调用 `CBaseClient::Clear` 清空 `m_Name`、`m_UID`、`m_Signon` 和 `m_iPersistenceReady`，随后创建新 `NetChannel` 再次进入 `h_CBaseClient__Connect`，从而在 `CheckAuthentication` 被 `ticket already used` 拒绝并断开 `"NetChannel removed."`；同时因持久化标记已清零，断开时无法发送 `final=1`，引发 Pages 侧后续 `409 SAVE_PENDING`。
  - **修复实现**（[`native/northstar-menu-v1.31.16.patch`](native/northstar-menu-v1.31.16.patch) -> `launcher/primedev/server/auth/serverauthentication.cpp`）：
    - 在 `ServerAuthentication` 初始化阶段解析 `CBaseServer::LookupClientByAdr`（`engine.dll + 0x115530`）与 `CBaseServer::SendConnectionPacket`（`engine.dll + 0x1189E0`）。
    - 新增受 `EastStarGameServer()` 严格门控的 `FindDuplicateEastStarClient` 与 `h_CBaseServer__ConnectClient` 前置判定：在原生 `ConnectClient` 关闭现役通道与清空槽位之前，识别同地址（`LookupClientByAdr`）、同 `uid` 且 `m_PlayerAuthenticationData` 中 `eastStarSession` 一致的重复 `C2S_CONNECT` 包并直接复用原 `CBaseClient*` 槽位；若原槽位仍处于 `eSignonState::CONNECTED` 则补发一次 `S2C_CONNECTION`（`'J'`）以防首个 `'J'` 包丢包，并记录 `[EastStar join] Ignored duplicate connect packet ...` 日志。
    - 清理原先错误假设重复回调发生在单次 `ConnectClient` 内的 `acceptedClient` / `acceptedChannel` 判断，保留 `thread_local` 的 `ClientConnectRequest` 作用域传递及拒绝原因诊断日志。
    - 将 `ServerAuthenticationManager::AddPlayer` 中对 `m_PlayerAuthenticationData` 的写入由 `insert` 改为 `insert_or_assign`，防止客户端槽位被合法重建时残留旧会话元数据。

### Compatibility & Isolation
- 专用服侧的连接去重与增量持久化逻辑均限定在 `EastStarGameServer()`（同时满足 `ns_eaststar_enabled 1` 与 `-dedicated` 启动参数）执行；客户端 Inbox 同步逻辑则限定在 `!IsDedicatedServer() && EastStarEnabled() && !g_pVanillaCompatibility->GetVanillaCompatibility()` 且本地处于 `mp_lobby`（`*g_pServerState == server_state_t::ss_active`）时执行，并在服务端受活跃会话围栏保护，不影响原版 EA 官方多人 / 边境防卫模式与 `-vanilla` 模式。

### Verification & Local Deployment
- 本地使用 CMake / Ninja（MSVC `14.44.35207`）重新编译最新 `NorthstarDLL`（`Northstar.dll` SHA-256: `33C8A09BF5AAC9F5DB80D9CDF58D0E010495C5B209F214BCC32A79432C9A991E`），并已将全部最新 DLL、脚本、菜单与贴图文件部署至本地测试客户端 `D:\EA GAMES\Titanfall2-NS\R2EastStarMenuTest`；本地调试专用服 `C:\Users\Sudark\Desktop\EastStar-Dedicated-Slim\R2Northstar\Northstar.dll`（`FD1B5E9E3AF18250DDD2AA4DD7AEEDBE37D7930E05D41642D777A9755346AFF5`）保持运行。
- 需同步将最新构建的 `dist/` 部署至 Cloudflare Pages（`eaststar-pilot.pages.dev`），以启用 `POST /client/write_persistence` 接口接收本地 Inbox 与首次欢迎弹窗的 D1 存档回写。
- 已同步更新 [`native/eaststar.inl`](native/eaststar.inl)、[`native/eaststar_welcome.vtf`](native/eaststar_welcome.vtf) 与 [`native/northstar-menu-v1.31.16.patch`](native/northstar-menu-v1.31.16.patch)，并验证后者与 [`native/northstar-v1.31.16.patch`](native/northstar-v1.31.16.patch) 可按顺序干净应用至上游 Northstar `v1.31.16`（`1320095352372a20fce273709b1ab1c71a00a17f`）。
- 仓库静态检查、单元测试与构建（`npm run check`、`npm test`、`npm run build`）均通过（2 项测试全部通过）。
