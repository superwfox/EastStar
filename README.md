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
    ├── EastStarClient.exe
    ├── EastStar Client.lnk
    ├── NorthstarLauncher.exe
    ├── EastStarDedicatedServerStart.bat
    ├── prepare-dedicated.ps1
    ├── sweep.bat
    ├── bin/x64_dedi/
    └── R2Northstar/
```

`EastStar` 文件夹与 `Titanfall2.exe` 同级。打开子目录中的 `EastStarClient.exe` 或 `EastStar Client.lnk` 启动游戏。

已采用 `EastStar` 子目录的安装，退出游戏和专用服后可直接覆盖更新。旧版文件散放在游戏根目录时，建议先在解压后的 LTS 中运行 `sweep.bat`。按提示指定游戏根目录并确认清理，再把新版 `EastStar` 文件夹放进游戏目录。脚本会保留旧 Mod 和插件，并列出迁移命令。

## 运行专用服

安装 EastStar 后，在 Windows 的《泰坦陨落 2》游戏根目录运行下面的命令。脚本会在桌面生成 `EastStar-Dedicated-Slim`。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\EastStar\prepare-dedicated.ps1
```

在群里联系维护者申请上架并领取开服码。[QQ 交流群](https://qm.qq.com/q/bg0fiK1Yl2)

放行开服码指定的 UDP 端口，打开专用服目录里的 `EastStarDedicatedServerStart.bat`，首次启动时粘贴 `ID:端口:Key` 格式的开服码。凭据会保存在 BAT 同目录的 `token.json`，请妥善保管。同机游玩时，通过 `EastStarClient.exe` 启动客户端。

终端日志可以用鼠标滚轮翻阅，命令按 `Tab` 补全，聊天以全角 `：` 开头，`Ctrl+C` 正常关服。低 TPS 自动重启默认启用，可通过 `/config` 切换。最近 60 秒的平均 TPS 降至目标值的 90% 时，专用服会预约本局结算后重启。例如目标为 60 TPS 时，阈值为 54 TPS。

更多 Windows 和 Mac 开服步骤见 [EastStar 开服文档](https://github.com/superwfox/EastStar-Document/tree/main/server)。

## 上游与许可证

EastStar 基于 [Northstar](https://github.com/R2Northstar/Northstar)，初始玩家存档来自 [Atlas](https://github.com/R2Northstar/Atlas)。[Northstar 许可证](src/upstream/LICENSE-Northstar.txt) · [Atlas 许可证](src/upstream/LICENSE-Atlas.txt)
