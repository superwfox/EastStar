using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public sealed class EastStarDedicatedTui
{
    private static readonly string[] ConfigKeys = { "low_tps_restart", "share_tps", "report", "ttdm_upload", "anticheat", "password_enabled",
        "team_balance", "team_switch", "afk", "handling", "titan_limit", "warmup_bench", "spawn_protection", "vote_skip", "dynamic_titan_spawn" };
    private static readonly string[] ConfigLabels = { "低 TPS 自动重启", "向玩家分发 TPS", "对局举报", "上传 TTDM 对局", "反作弊", "启用密码",
        "对局平衡", "自由换边", "挂机检测", "手感增强", "泰坦种类平衡", "暖服缓冲", "重生保护", "投票跳过地图", "动态泰坦出生点（实验）" };
    private static readonly int[] ConfigOrder = Enumerable.Range(0, ConfigLabels.Length)
        .OrderByDescending(index => ConfigLabels[index].Length).ToArray();
    private static readonly string[] ConfigCommands = { "", "ns_eaststar_share_tps", "ns_eaststar_report", "ns_eaststar_ttdm_upload", "ns_eaststar_anticheat", "",
        "ns_eaststar_team_balance", "ns_eaststar_team_switch", "ns_eaststar_afk", "", "ns_eaststar_titan_limit", "ns_eaststar_warmup_bench",
        "ns_eaststar_spawn_protection", "ns_eaststar_vote_skip", "ns_dynspawn_enabled" };
    private static readonly string[] ConfigMods = { "EastStar.LowTpsRestart", "EastStar.TpsBroadcast", "", "EastStar.TtdmRecorder",
        "EastStar.AntiCheat", "", "EastStar.TeamBalance", "EastStar.TeamSwitch", "EastStar.AFK", "EastStar.Handling",
        "EastStar.TitanLimit", "EastStar.WarmupBench", "EastStar.TitanLimit", "", "EastStar.DynamicTitanSpawn" };
    private const int VoteSkipOption = 13;
    private const string ModeInitializedSetting = "mode_initialized";
    private const string ModeSetting = "mode";
    private const string MapPoolSetting = "map_pool";
    private const int PasswordOption = 5;
    private const int HandlingOption = 9;
    private const int PasswordCharacterLimit = 32;
    private const string PasswordCommand = "/password";
    private const string PasswordSetting = "password_dpapi";
    private readonly bool[] config = { true, true, true, false, true, false, true, true, true, true, true, true, true, true, false };
    private HashSet<string> loadedServerMods;
    private bool restartOnLowTps { get { return config[0] && loadedServerMods != null && loadedServerMods.Contains(ConfigMods[0]); } }
    private const string Protocol = "\u001eEASTSTAR-TUI\t";
    private const string ChatPrefix = "\uff1a";
    private const int ScrollbackLimit = 2500;
    private const string IdleStatus = "模式：待机  人数：--/--  平均 TPS：--  上行：-- Mbps";
    private const string NoMatchClock = "--:-- / --:--";
    private const string DefaultLogColor = "\x1b[39;49m";
    private static readonly Regex AnsiSequence = new Regex(@"\x1b\[[0-?]*[ -/]*[@-~]");
    private static readonly Regex TerminalControls = new Regex(@"\x1b\[[0-?]*[ -/]*[@-~]|[\x00-\x1f\x7f-\x9f]");
    private static readonly Regex LogColor = new Regex(@"\A\x1b\[(?:39;49|38;2;(?:[0-9]{1,3};){3}49)m\z");
    // Keys come from the Northstar playlist and game mode IDs.
    private static readonly Dictionary<string, string> ModeNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
    {
        { "private_match", "私人比赛" }, { "mp_lobby", "多人大厅" }, { "lobby", "多人大厅" }, { "solo", "战役" },
        { "aitdm", "消耗战" }, { "at", "赏金猎人" }, { "coliseum", "竞技场" }, { "cp", "强化据点" },
        { "ctf", "夺旗" }, { "tdm", "小规模冲突" }, { "ps", "铁驭对决" }, { "ttdm", "泰坦争斗" },
        { "lts", "泰坦殊死战" }, { "mfd", "死亡标记" }, { "fw", "边境战争" },
        { "lf", "实弹演习" }, { "speedball", "实弹演习" }, { "ffa", "自由混战" }, { "fra", "自由特工" },
        { "fd", "边境防御" }, { "fd_easy", "边境防御（简单）" }, { "fd_normal", "边境防御（普通）" },
        { "fd_hard", "边境防御（困难）" }, { "fd_master", "边境防御（大师）" }, { "fd_insane", "边境防御（疯狂）" },
        { "alts", "神盾泰坦殊死战" }, { "attdm", "神盾泰坦争斗" },
        { "turbo_lts", "极速泰坦殊死战" }, { "turbo_ttdm", "极速泰坦争斗" },
        { "holopilot_lf", "幻影迷局" }, { "rocket_lf", "火箭竞技场" },
        { "ctf_comp", "竞技夺旗" }, { "gg", "枪械竞赛" }, { "inf", "感染" }, { "hs", "捉迷藏" },
        { "chamber", "弹膛一发" }, { "fastball", "快速攻防" }, { "hidden", "隐形猎手" },
        { "kr", "击杀竞速" }, { "sns", "棍棒与石块" }, { "tffa", "泰坦自由混战" },
        { "tt", "泰坦追逐" }, { "arena", "回合竞技场" }, { "sp_coop", "合作战役" },
    };
    private readonly ConcurrentQueue<string> incoming = new ConcurrentQueue<string>();
    private readonly List<string> output = new List<string>();
    private readonly List<string> logRows = new List<string>();
    private string[] commands = new string[0];
    private string[] completions = new string[0];
    private int completionIndex;
    private string input = "";
    private int caret;
    private int scroll;
    private int logWidth;
    private string[] visibleLogRows = new string[0];
    private int visibleLogWidth;
    private LogSelection logSelection;
    private string copyHint = "";
    private bool active;
    private bool stopping;
    private bool restart;
    private bool restartPending;
    private bool configOpen;
    private bool passwordEditing;
    private bool passwordManaged;
    private bool hasLegacyPassword;
    private string protectedPassword = "";
    private string passwordHex = "";
    private int configSelection;
    private bool dirty = true;
    private bool restored;
    private bool supportsLogColor;
    private string status = IdleStatus;
    private string matchClock = NoMatchClock;
    private string configPath;
    private double targetTps;
    private readonly List<string> configuredMapPool = new List<string>();
    private readonly List<ModeOption> modeChoices = BuildModeChoices();
    private readonly List<MapOption> step2Maps = new List<MapOption>();
    private readonly List<bool> step2Selected = new List<bool>();
    private List<ModeOption> modeTabSnapshot;
    private int modeTabIndex;
    private bool hasMapManagementMod;
    private string mapModNamesText = "";
    private bool modeInitialized;
    private string configuredMode = "";
    private bool modeOpen;
    private bool modeWizard;
    private int modeStep = 1;
    private string modeFilter = "";
    private int modeSelection;
    private string pendingMode = "";
    private int mapSelection;
    private string modeError = "";
    private string currentRoomMap = "";
    private int currentHumanCount;
    private bool roomKnown;
    private bool pendingApplyOnReady;
    private string mode;
    private string players;
    private string averageTps;
    private double uplink;

    public static int Run(string launcher, string directory, string id, string key, int port)
    {
        if (Console.IsInputRedirected || Console.IsOutputRedirected)
            throw new InvalidOperationException("Open EastStarDedicatedServerStart.bat in an interactive console.");
        Encoding originalOutputEncoding = Console.OutputEncoding;
        using (var terminal = new DedicatedConsole())
        {
            try
            {
                Console.OutputEncoding = new UTF8Encoding(false);
                return new EastStarDedicatedTui().RunServer(launcher, directory, id, key, port, terminal);
            }
            finally
            {
                Console.ResetColor();
                Console.CursorVisible = true;
                Console.WriteLine();
                Console.OutputEncoding = originalOutputEncoding;
            }
        }
    }

    private int RunServer(string launcher, string directory, string id, string key, int port, DedicatedConsole terminal)
    {
        supportsLogColor = terminal.SupportsLogColor;
        var start = new ProcessStartInfo(launcher);
        start.WorkingDirectory = directory;
        start.UseShellExecute = false;
        start.RedirectStandardInput = true;
        start.RedirectStandardOutput = true;
        start.RedirectStandardError = true;
        start.StandardOutputEncoding = Encoding.UTF8;
        start.StandardErrorEncoding = Encoding.UTF8;
        start.EnvironmentVariables["EASTSTAR_SERVER_ID"] = id;
        start.EnvironmentVariables["EASTSTAR_SERVER_KEY"] = key;

        configPath = Path.Combine(directory, "eaststar-dedicated-" + port + ".cfg");
        if (File.Exists(configPath))
        {
            foreach (string setting in File.ReadLines(configPath))
            {
                string[] parts = setting.Trim().Split(new[] { '=' }, 2);
                if (parts.Length != 2)
                    continue;
                if (parts[0] == PasswordSetting)
                    protectedPassword = parts[1];
                else if (parts[0] == ModeInitializedSetting)
                    modeInitialized = parts[1] == "1";
                else if (parts[0] == ModeSetting)
                    configuredMode = NormalizeModeId(parts[1]);
                else if (parts[0] == MapPoolSetting)
                    SetConfiguredMapPool(parts[1]);
                int index = Array.IndexOf(ConfigKeys, parts[0]);
                if (index >= 0 && (parts[1] == "0" || parts[1] == "1"))
                {
                    config[index] = parts[1] == "1";
                    if (index == PasswordOption)
                        passwordManaged = true;
                }
            }
            if (protectedPassword.Length > 0)
            {
                try
                {
                    byte[] encrypted = Convert.FromBase64String(protectedPassword);
                    passwordHex = EncodePassword(ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser));
                }
                catch (Exception error)
                {
                    if (!(error is CryptographicException) && !(error is FormatException))
                        throw;
                    throw new InvalidOperationException("无法读取专用服密码。请使用保存该密码的 Windows 用户启动。");
                }
            }
        }
        DetectMapManagementMods(directory);
        AddLine("Starting EastStar dedicated server on UDP " + port + ".");
        if (hasMapManagementMod)
            AddLine(MapModNotice);
        else if (!modeInitialized && ShouldAutoTriggerModeWizard(directory, port))
            OpenModeConfig(true);
        int code;
        do
        {
            start.Arguments = "-dedicated -multiple -eaststar-tui -port " + port.ToString(CultureInfo.InvariantCulture);
            for (int index = 1; index < ConfigCommands.Length; index++)
                if (ConfigCommands[index].Length > 0 && !(hasMapManagementMod && index == VoteSkipOption))
                    start.Arguments += " +" + ConfigCommands[index] + " " + ConfigValue(index);
            start.EnvironmentVariables["EASTSTAR_TUI_PASSWORD"] = passwordManaged ? PasswordMode(config[PasswordOption], passwordHex) : "legacy";
            start.EnvironmentVariables["EASTSTAR_TUI_HANDLING"] = ConfigValue(HandlingOption);
            start.Arguments += BuildModePoolStartupArgs();
            loadedServerMods = null;
            active = stopping = restart = restartPending = restored = false;
            lowTpsHits = 0;
            targetTps = 0;
            engineCompletion = false;
            completionRequest++;
            completions = new string[0];
            commands = new string[0];
            status = IdleStatus;
            matchClock = NoMatchClock;
            currentRoomMap = "";
            currentHumanCount = 0;
            roomKnown = false;
            using (var process = new Process())
            {
                process.StartInfo = start;
                process.OutputDataReceived += CollectOutput;
                process.ErrorDataReceived += CollectOutput;
                process.Start();
                using (var stdin = new StreamWriter(process.StandardInput.BaseStream, new UTF8Encoding(false), 1024, true))
                {
                    stdin.AutoFlush = true;
                    process.BeginOutputReadLine();
                    process.BeginErrorReadLine();
                    int width = 0, height = 0, top = -1;
                    while (!process.HasExited)
                    {
                        DrainOutput(stdin);
                        CheckLowTps(stdin);
                        terminal.Read(pressed => HandleKey(pressed, stdin), (row, delta) =>
                        {
                            int logBottom = Console.WindowTop + LogHeight(Console.WindowHeight);
                            if (logSelection == null && row < logBottom)
                                ScrollLogs(delta);
                        }, HandleLogSelection);
                        if (dirty || width != Console.WindowWidth || height != Console.WindowHeight || top != Console.WindowTop)
                        {
                            width = Console.WindowWidth;
                            height = Console.WindowHeight;
                            top = Console.WindowTop;
                            try
                            {
                                Render(width, height, top);
                                dirty = false;
                            }
                            catch (ArgumentOutOfRangeException)
                            {
                                dirty = true;
                            }
                        }
                        Thread.Sleep(35);
                    }
                    process.WaitForExit();
                    DrainOutput(null);
                    code = process.ExitCode;
                }
            }
            if (restart && code == 0)
                AddLine("Server shut down. Restarting on UDP " + port + ".");
        } while (restart && code == 0);

        AddLine("Dedicated server exited with code " + code + ".");
        Render(Console.WindowWidth, Console.WindowHeight, Console.WindowTop);
        return code;
    }

    private void CollectOutput(object sender, DataReceivedEventArgs e)
    {
        if (e.Data != null)
            incoming.Enqueue(e.Data);
    }

    private void DrainOutput(StreamWriter stdin)
    {
        string line;
        while (incoming.TryDequeue(out line))
        {
            if (!line.StartsWith(Protocol, StringComparison.Ordinal))
            {
                AddLine(line);
                continue;
            }
            string[] fields = line.Substring(Protocol.Length).Split('\t');
            if (fields[0] == "completion_ready")
                engineCompletion = true;
            else if (fields[0] == "complete" && fields.Length >= 2)
            {
                if (fields[1] == completionRequest.ToString())
                    SetCompletions(fields.Skip(2).Concat(localMatches));
            }
            else if (fields[0] == "commands" && fields.Length == 2)
            {
                commands = fields[1].Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)
                    .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(name => name, StringComparer.OrdinalIgnoreCase).ToArray();
            }
            else if (fields[0] == "server_mods")
            {
                loadedServerMods = new HashSet<string>(fields.Skip(1), StringComparer.Ordinal);
                CancelDisabledRestart(stdin);
                UpdateStatus();
            }
            else if (fields[0] == "idle")
            {
                active = false;
                lowTpsHits = 0;
                targetTps = 0;
                status = IdleStatus;
                matchClock = NoMatchClock;
            currentRoomMap = "";
            currentHumanCount = 0;
            roomKnown = false;
                dirty = true;
            }
            else if (fields[0] == "room" && fields.Length == 3)
            {
                if (currentRoomMap != fields[1].Trim()) lowTpsHits = 0;
                currentRoomMap = fields[1].Trim();
                int humans;
                currentHumanCount = int.TryParse(fields[2], NumberStyles.None, CultureInfo.InvariantCulture, out humans) ? humans : 0;
                active = true;
                roomKnown = true;
                dirty = true;
                if (pendingApplyOnReady && stdin != null && !hasMapManagementMod)
                {
                    pendingApplyOnReady = false;
                    ApplyModePoolReady(stdin);
                }
            }
            else if (fields[0] == "password_state" && fields.Length == 3)
            {
                hasLegacyPassword = fields[2] == "1";
                if (!passwordManaged)
                    config[PasswordOption] = fields[1] == "1";
                dirty = true;
            }
            else if (fields[0] == "password_wait")
                AddLine("密码已保存，MS 尚未确认，正在重试。");
            else if (fields[0] == "password_synced")
                AddLine("MS 已同步专用服密码设置。");
            else if (fields[0] == "progress" && fields.Length == 3)
            {
                int elapsed, duration;
                matchClock = int.TryParse(fields[1], NumberStyles.None, CultureInfo.InvariantCulture, out elapsed) &&
                    int.TryParse(fields[2], NumberStyles.None, CultureInfo.InvariantCulture, out duration) && duration > 0
                    ? FormatMatchTime(Math.Min(elapsed, duration)) + " / " + FormatMatchTime(duration)
                    : NoMatchClock;
                dirty = true;
            }
            else if (fields[0] == "status" && fields.Length == 7)
            {
                double nowTarget, nowUplink;
                if (!ReadNumber(fields[5], out nowTarget) || !ReadNumber(fields[6], out nowUplink))
                {
                    lowTpsHits = 0;
                    continue;
                }

                active = true;
                if (targetTps != Math.Round(nowTarget, 3)) lowTpsHits = 0;
                targetTps = Math.Round(nowTarget, 3);
                uplink = nowUplink;
                string modeId = fields[1].Trim();
                string displayName;
                mode = ModeNames.TryGetValue(modeId, out displayName) ? displayName : modeId.Length > 0 ? modeId : "--";
                players = fields[2] + "/" + fields[3];
                double tps;
                bool windowReady = ReadNumber(fields[4], out tps);
                averageTps = windowReady ? tps.ToString("0.#") : "--";

                ObserveTps(windowReady, tps);
                UpdateStatus();
            }
            else if (fields[0] == "restart_ready" && restartOnLowTps && restartPending && !stopping && stdin != null)
            {
                AddLine("本局已结算，正在关服并重启。");
                StopServer(stdin, true);
            }
        }
    }

    private const int LowTpsIntervalMs = 5000;
    private readonly Stopwatch lowTpsClock = Stopwatch.StartNew();
    private long lastLowSample;
    private long nextLowCheck;
    private int lowTpsHits;
    private double lowTpsValue;

    private void ObserveTps(bool valid, double tps)
    {
        long now = lowTpsClock.ElapsedMilliseconds;
        if (!valid || !restartOnLowTps || restartPending || stopping || targetTps <= 0 || tps > targetTps * 0.9)
        {
            lowTpsHits = 0;
            return;
        }
        if (lowTpsHits == 0 || now - lastLowSample >= LowTpsIntervalMs)
        {
            lowTpsHits = 1;
            nextLowCheck = now + LowTpsIntervalMs;
        }
        lastLowSample = now;
        lowTpsValue = tps;
    }

    // Status arrives about every two seconds. Only count a fresh reading at each deadline.
    private void CheckLowTps(StreamWriter stdin)
    {
        if (lowTpsHits == 0) return;
        long now = lowTpsClock.ElapsedMilliseconds;
        if (!restartOnLowTps || stopping || restartPending || now - lastLowSample >= LowTpsIntervalMs)
        {
            lowTpsHits = 0;
            return;
        }
        if (now < nextLowCheck) return;
        nextLowCheck = now + LowTpsIntervalMs;
        if (++lowTpsHits < 3) return;
        lowTpsHits = 0;
        if (Send(stdin, Protocol + "restart_arm"))
        {
            restartPending = true;
            AddLine(String.Format("连续 3 次命中低 TPS 阈值（间隔 5 秒），最近 5 秒平均 TPS 为 {0:0.###}，阈值 {1:0.###}。等待本局结算。", lowTpsValue, targetTps * 0.9));
        }
    }

    private void UpdateStatus()
    {
        string limit = restartOnLowTps && targetTps > 0 ? " (" + (targetTps * 0.9).ToString("0.##") + ")" : "";
        status = active ? String.Format("模式：{0}  人数：{1}  平均 TPS：{2}{3}  上行：{4:0.00} Mbps",
            mode, players, averageTps, limit, uplink) : IdleStatus;
        dirty = true;
    }

    private string MapModNotice
    {
        get { return "已检测到 " + mapModNamesText + "，内置 /mode、/skip 和投票跳图已停用。"; }
    }

    private string MissingConfigMod(int option)
    {
        string mod = ConfigMods[option];
        if (loadedServerMods == null || mod.Length == 0)
            return "";
        if (!loadedServerMods.Contains(mod))
            return mod;
        if (mod == "EastStar.TeamBalance" && !loadedServerMods.Contains("EastStar.TtdmMetrics"))
            return "EastStar.TtdmMetrics";
        return "";
    }

    private void ToggleConfig(StreamWriter stdin)
    {
        int option = ConfigOrder[configSelection];
        string missing = MissingConfigMod(option);
        if (missing.Length > 0)
        {
            AddLine(missing + " 未加载，请启用对应 Mod 后重启专用服。");
            return;
        }
        bool enabled = !config[option];
        if (option == VoteSkipOption && hasMapManagementMod)
        {
            AddLine(MapModNotice);
            return;
        }
        if (option == PasswordOption)
        {
            if (enabled && passwordHex.Length == 0 && !hasLegacyPassword)
                OpenPasswordPrompt();
            else
                ApplyPassword(stdin, enabled, passwordHex, protectedPassword);
            return;
        }
        if (!SaveConfig(option, enabled, passwordManaged, protectedPassword))
            return;
        config[option] = enabled;
        if (option == HandlingOption)
            AddLine("手感增强设置已保存，专用服重启后生效。");
        else if (ConfigCommands[option].Length > 0)
            Send(stdin, ConfigCommands[option] + " " + (enabled ? "1" : "0"));
        CancelDisabledRestart(stdin);
        UpdateStatus();
    }

    private void CancelDisabledRestart(StreamWriter stdin)
    {
        if (!restartOnLowTps && restartPending && Send(stdin, Protocol + "restart_cancel"))
        {
            restartPending = false;
            AddLine("已取消本局后的自动重启。");
        }
    }

    private bool SaveConfig(int changed, bool enabled, bool managePassword, string encrypted)
    {
        var settings = new List<string>();
        for (int index = 0; index < ConfigKeys.Length; index++)
        {
            if (index != PasswordOption || managePassword)
                settings.Add(ConfigKeys[index] + "=" + (index == changed ? (enabled ? "1" : "0") : ConfigValue(index)));
        }
        if (encrypted.Length > 0)
            settings.Add(PasswordSetting + "=" + encrypted);
        settings.Add(ModeInitializedSetting + "=" + (modeInitialized ? "1" : "0"));
        settings.Add(ModeSetting + "=" + configuredMode);
        settings.Add(MapPoolSetting + "=" + String.Join(",", configuredMapPool.ToArray()));
        string temporary = configPath + ".tmp-" + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllLines(temporary, settings);
            if (File.Exists(configPath))
                File.Replace(temporary, configPath, null);
            else
                File.Move(temporary, configPath);
        }
        catch (Exception error)
        {
            if (!(error is IOException) && !(error is UnauthorizedAccessException))
                throw;
            AddLine("保存专用服配置失败。" + error.Message);
            try { File.Delete(temporary); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            return false;
        }
        return true;
    }

    private string ConfigValue(int index)
    {
        return config[index] ? "1" : "0";
    }

    private static string EncodePassword(byte[] bytes)
    {
        return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
    }

    private static string PasswordMode(bool enabled, string hex)
    {
        return !enabled ? "off" : hex.Length == 0 ? "legacy" : hex;
    }

    private bool ApplyPassword(StreamWriter stdin, bool enabled, string hex, string encrypted)
    {
        if (!SaveConfig(PasswordOption, enabled, true, encrypted))
            return false;
        config[PasswordOption] = enabled;
        passwordManaged = true;
        passwordHex = hex;
        protectedPassword = encrypted;
        if (Send(stdin, Protocol + "password\t" + PasswordMode(enabled, hex)))
            AddLine("密码设置已保存，正在同步至 MS。");
        return true;
    }

    private void OpenPasswordPrompt()
    {
        passwordEditing = true;
        input = "";
        caret = 0;
    }

    private void SubmitPassword(StreamWriter stdin)
    {
        if (input.Length == 0 || input.Length > PasswordCharacterLimit || input.Any(char.IsControl))
        {
            AddLine("密码须符合游戏输入限制：1 至 32 个字符，不含控制字符。");
            return;
        }
        byte[] bytes = Encoding.UTF8.GetBytes(input);
        try
        {
            string encrypted = Convert.ToBase64String(ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser));
            if (ApplyPassword(stdin, true, EncodePassword(bytes), encrypted))
            {
                passwordEditing = false;
                input = "";
                caret = 0;
            }
        }
        catch (CryptographicException)
        {
            AddLine("Windows 无法加密保存专用服密码。");
        }
        finally
        {
            Array.Clear(bytes, 0, bytes.Length);
        }
    }

    private static bool ReadNumber(string value, out double number)
    {
        return double.TryParse(value, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out number)
            && !double.IsNaN(number) && !double.IsInfinity(number);
    }

    private static string FormatMatchTime(int seconds)
    {
        return String.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}", seconds / 60, seconds % 60);
    }

    private void AddLine(string line)
    {
        string clean = TerminalControls.Replace(line.Replace("\t", "    "),
            match => supportsLogColor && LogColor.IsMatch(match.Value) ? match.Value : "");
        if (output.Count == ScrollbackLimit)
        {
            if (logWidth > 0)
                logRows.RemoveRange(0, Wrap(output[0], logWidth).Count);
            output.RemoveAt(0);
        }
        output.Add(clean);
        if (logWidth > 0)
        {
            List<string> rows = Wrap(clean, logWidth);
            logRows.AddRange(rows);
            if (scroll > 0)
                ScrollLogs(rows.Count);
        }
        dirty = true;
    }

    private void ScrollLogs(int rows)
    {
        scroll = Math.Max(0, Math.Min(Math.Max(0, logRows.Count - 1), scroll + rows));
        dirty = true;
    }

    private void HandleLogSelection(int column, int screenRow, LogMouseAction action)
    {
        int row = screenRow - Console.WindowTop;
        if (action == LogMouseAction.Start)
        {
            ClearLogSelection();
            if (column >= 0 && column < visibleLogWidth && row >= 0 &&
                row < Math.Min(visibleLogRows.Length, LogHeight(Console.WindowHeight)))
                logSelection = new LogSelection(visibleLogRows, visibleLogWidth, row, column);
        }
        else if (logSelection != null)
        {
            logSelection.Move(row, column);
            copyHint = "";
            if (action == LogMouseAction.End && !logSelection.HasRange)
                ClearLogSelection();
        }
        dirty = true;
    }

    private void ClearLogSelection()
    {
        logSelection = null;
        copyHint = "";
    }

    private void StopServer(StreamWriter stdin, bool shouldRestart)
    {
        if (stopping)
        {
            if (!shouldRestart)
                restart = false;
            return;
        }
        stopping = true;
        restart = Send(stdin, "quit") && shouldRestart;
        dirty = true;
    }

    private static bool Send(StreamWriter stdin, string line)
    {
        if (stdin == null)
            return false;
        try { stdin.WriteLine(line); return true; }
        catch (IOException) { return false; }
    }

    private void HandleKey(ConsoleKeyInfo key, StreamWriter stdin)
    {
        dirty = true;
        bool controlC = key.Key == ConsoleKey.C && (key.Modifiers & ConsoleModifiers.Control) != 0;
        if (logSelection != null)
        {
            if (key.Key == ConsoleKey.Escape)
                ClearLogSelection();
            else if (controlC)
            {
                string selected = logSelection.GetText();
                copyHint = selected.Length > 0 && DedicatedConsole.CopyText(selected) ? "已复制" : "未复制";
            }
            return;
        }
        if (controlC)
        {
            StopServer(stdin, false);
            return;
        }
        if (key.Key == ConsoleKey.PageUp || key.Key == ConsoleKey.PageDown)
        {
            int page = Math.Max(1, LogHeight(Console.WindowHeight));
            ScrollLogs(key.Key == ConsoleKey.PageUp ? page : -page);
            return;
        }
        if (stopping)
            return;
        if (modeOpen)
        {
            HandleModeKey(key, stdin);
            return;
        }
        if (configOpen && !passwordEditing)
        {
            if (key.Key == ConsoleKey.Escape)
                configOpen = false;
            else if (key.Key == ConsoleKey.UpArrow)
                configSelection = (configSelection + ConfigOrder.Length - 1) % ConfigOrder.Length;
            else if (key.Key == ConsoleKey.DownArrow)
                configSelection = (configSelection + 1) % ConfigOrder.Length;
            else if (key.Key == ConsoleKey.Enter || key.Key == ConsoleKey.Spacebar)
                ToggleConfig(stdin);
            return;
        }
        if (key.Key == ConsoleKey.Tab && !passwordEditing)
        {
            CompleteCommand((key.Modifiers & ConsoleModifiers.Shift) != 0, stdin);
            return;
        }
        completionRequest++;
        completions = new string[0];
        switch (key.Key)
        {
            case ConsoleKey.Enter:
                if (passwordEditing)
                {
                    SubmitPassword(stdin);
                    break;
                }
                string line = input.Trim();
                if (line.Equals("/mode", StringComparison.OrdinalIgnoreCase))
                    TryOpenModeConfig();
                else if (line.Equals("/skip", StringComparison.OrdinalIgnoreCase))
                    ExecuteSkipCommand(stdin);
                else if (line.Equals("/config", StringComparison.OrdinalIgnoreCase))
                    configOpen = true;
                else if (line.Equals(PasswordCommand, StringComparison.OrdinalIgnoreCase) ||
                    line.StartsWith(PasswordCommand + " ", StringComparison.OrdinalIgnoreCase))
                    OpenPasswordPrompt();
                else if (line.StartsWith(ChatPrefix, StringComparison.Ordinal))
                {
                    string message = line.Substring(1).Trim();
                    if (message.Length > 0 && (!active || Encoding.UTF8.GetByteCount(message) > 254))
                        AddLine("Server chat requires an active match and 1-254 UTF-8 bytes.");
                    else if (message.Length > 0)
                        Send(stdin, ChatPrefix + message);
                }
                else if (line.Length > 0)
                    Send(stdin, line);
                input = "";
                caret = scroll = 0;
                break;
            case ConsoleKey.Escape: passwordEditing = false; input = ""; caret = 0; break;
            case ConsoleKey.LeftArrow: caret = Math.Max(0, caret - 1); break;
            case ConsoleKey.RightArrow: caret = Math.Min(input.Length, caret + 1); break;
            case ConsoleKey.Home: caret = 0; break;
            case ConsoleKey.End: caret = input.Length; break;
            case ConsoleKey.Backspace:
                if (caret > 0) input = input.Remove(--caret, 1);
                break;
            case ConsoleKey.Delete:
                if (caret < input.Length) input = input.Remove(caret, 1);
                break;
            default:
                if (!passwordEditing && key.KeyChar == ' ' && caret == input.Length &&
                    input.Equals(PasswordCommand, StringComparison.OrdinalIgnoreCase))
                    OpenPasswordPrompt();
                else if (!char.IsControl(key.KeyChar) && input.Length < (passwordEditing ? 128 : 1024))
                {
                    input = input.Insert(caret, key.KeyChar.ToString());
                    caret++;
                }
                break;
        }
    }

    private bool engineCompletion;
    private int completionRequest;
    private string completionTail = "";
    private bool reverseCompletion;
    private string[] localMatches = new string[0];

    private IEnumerable<string> ArgumentChoices(string command, int position)
    {
        switch (command.ToLowerInvariant())
        {
            case "map": case "changelevel": case "changelevel2": case "map_background":
                if (position == 1)
                    return AllMaps.Select(m => m.Id).Concat(configuredMapPool).Concat(new[] { "mp_lobby" });
                break;
            case "playlist": case "mp_gamemode": case "ns_eaststar_mode":
                if (position == 1) return modeChoices.Select(m => m.Id).Where(id => id != "none");
                break;
            case "help": case "find": case "toggle": case "incrementvar": case "cvarlist":
                if (position == 1) return commands;
                break;
            case "bind":
                if (position == 2) return commands;
                break;
        }
        return new string[0];
    }

    private void CompleteCommand(bool backwards, StreamWriter stdin)
    {
        if (input.StartsWith(ChatPrefix, StringComparison.Ordinal) || caret == 0)
            return;
        if (completions.Length != 0)
        {
            completionIndex = (completionIndex + (backwards ? completions.Length - 1 : 1)) % completions.Length;
            ApplyCompletion();
            return;
        }

        string partial = input.Substring(0, caret);
        int start = partial.LastIndexOf(' ') + 1;
        string head = partial.Substring(0, start);
        string[] words = head.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
        string prefix = partial.Substring(start);
        int end = input.IndexOf(' ', caret);
        completionTail = end < 0 ? "" : input.Substring(end);
        reverseCompletion = backwards;
        IEnumerable<string> candidates = commands;
        if (words.Length != 0)
            candidates = ArgumentChoices(words[0], words.Length);
        else if (prefix.StartsWith("/", StringComparison.Ordinal))
            candidates = new[] { "/config", "/mode", "/password", "/skip" }.Concat(commands);
        else if (prefix.Length == 0)
            return;
        localMatches = candidates.Where(name => name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            .Select(name => head + name).ToArray();
        int request = ++completionRequest;
        if (engineCompletion && words.Length != 0 && !words[0].StartsWith("/", StringComparison.Ordinal)
            && partial.Length < 128 && !partial.Any(char.IsControl)
            && Send(stdin, Protocol + "complete\t" + request + "\t" + partial))
            return;
        SetCompletions(localMatches);
    }

    private void SetCompletions(IEnumerable<string> matches)
    {
        completions = matches.Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(name => name, StringComparer.OrdinalIgnoreCase).ToArray();
        if (completions.Length == 0) return;
        completionIndex = reverseCompletion ? completions.Length - 1 : 0;
        ApplyCompletion();
    }

    private void ApplyCompletion()
    {
        string value = completions[completionIndex];
        input = value + completionTail;
        caret = value.Length;
        dirty = true;
    }

    private void Render(int width, int height, int top)
    {
        int cells = width - 1;
        if (cells < 4 || height < 2)
            return;
        if (!restored)
        {
            Console.Clear();
            restored = true;
            top = Console.WindowTop;
        }
        Console.CursorVisible = false;
        if (logWidth != cells)
        {
            logWidth = cells;
            logRows.Clear();
            foreach (string line in output)
                logRows.AddRange(Wrap(line, cells));
            ScrollLogs(0);
        }
        int configRows = ConfigRows(height);
        int modeRows = ModeRows(height);
        int logHeight = LogHeight(height);
        var renderedLogRows = new string[logHeight];
        for (int row = 0; row < logHeight; row++)
        {
            int index = logRows.Count - scroll - logHeight + row;
            if (logSelection == null)
            {
                string line = index >= 0 ? logRows[index] : "";
                renderedLogRows[row] = line;
                DrawLogRow(top + row, line, cells);
            }
            else
                renderedLogRows[row] = logSelection.DrawRow(row, top + row, cells);
        }
        visibleLogRows = renderedLogRows;
        visibleLogWidth = cells;
        if (configRows > 0)
        {
            string target = targetTps > 0 ? targetTps.ToString("0.###") : "--";
            string heading = Fit("配置    目标 TPS " + target + "（base_tickinterval_mp）", cells);
            int configWidth = Width(heading);
            DrawRow(top + logHeight, heading, cells);
            int first = Math.Max(0, configSelection - configRows + 2);
            for (int row = 0; row < configRows - 1; row++)
            {
                int position = first + row;
                int option = ConfigOrder[position];
                string value = config[option] ? "开启" : "关闭";
                if (MissingConfigMod(option).Length > 0)
                    value = "未加载";
                else if (option == VoteSkipOption && hasMapManagementMod)
                    value = "模组接管";
                string state = Fit("[" + value + "]", configWidth);
                int stateColumn = configWidth - Width(state);
                string label = Fit((position == configSelection ? "› " : "  ") + ConfigLabels[option],
                    Math.Max(0, stateColumn - 2));
                string help = option == PasswordOption ? "  （使用 /password 设置密码）" : "";
                if (option == HandlingOption)
                    help = "  （重启生效）";
                DrawRow(top + logHeight + 1 + row, label + new string(' ', stateColumn - Width(label)) + state + help, cells);
            }
        }

        if (modeRows > 0)
            DrawModeOverlay(top + logHeight, modeRows, cells);
        int inputRow = top + height - (FooterRows(height) == 4 ? 3 : 2);
        if (FooterRows(height) == 4)
        {
            Console.ForegroundColor = ConsoleColor.DarkGray;
            string divider = new string('─', cells);
            DrawRow(inputRow - 1, divider, cells);
            DrawRow(inputRow + 1, divider, cells);
            Console.ResetColor();
        }

        string hint = stopping ? "正在关服…" : passwordEditing ? "Enter 保存并启用 · Esc 取消" :
            modeOpen ? (modeStep == 1
                ? "↑↓ 选择 · Tab 补全 · Enter 下一步 · Esc " + (modeWizard ? "跳过引导" : "退出")
                : "↑↓ 移动 · Space 开关 · A 全选 · R 默认 · Enter 保存 · Esc 上一步") :
            configOpen ? "↑↓ 选择 · Enter 切换 · Esc 返回" :
            input.Length > 0 && !input.StartsWith(ChatPrefix, StringComparison.Ordinal) ? "按 Tab 补全命令" : "";
        if (logSelection != null)
            hint = (copyHint.Length > 0 ? copyHint + " · " : "") + "Ctrl+C 复制 · Esc 取消选区";
        string prompt = passwordEditing && cells >= 8 ? "密码> " :
            modeOpen && modeStep == 1 ? (cells >= 24 ? "你想要开启的模式：" : "模式> ") :
            modeOpen ? (cells >= 14 ? "地图池> " : "> ") : "> ";
        int promptWidth = Width(prompt);
        string shown = passwordEditing ? new string('*', input.Length) :
            modeOpen ? (modeStep == 1 ? modeFilter : "") : input;
        int editCaret = modeOpen ? (modeStep == 1 ? modeFilter.Length : 0) : caret;
        hint = Fit(hint, Math.Max(0, cells - promptWidth - 2));
        int hintWidth = Width(hint);
        int editCells = cells - promptWidth - (hintWidth > 0 ? hintWidth + 1 : 0);
        int start = 0;
        while (start < editCaret && Width(shown.Substring(start, editCaret - start)) >= editCells)
            start++;
        string visible = Fit(shown.Substring(start), editCells);
        DrawRow(inputRow, prompt + visible, cells);
        Console.ForegroundColor = ConsoleColor.DarkGray;
        if (input.Length == 0 && !stopping && !configOpen && !passwordEditing && !modeOpen)
        {
            Console.SetCursorPosition(2, inputRow);
            const string startupHint = "输入命令，或用「：」广播聊天   /config 配置  /mode 模式  /skip 跳图";
            Console.Write(Fit(Width(startupHint) <= editCells ? startupHint : "输入命令  /config  /mode  /skip", editCells));
        }
        if (hintWidth > 0)
        {
            Console.SetCursorPosition(cells - hintWidth, inputRow);
            Console.Write(hint);
        }
        DrawRow(top + height - 1, FormatStatusRow(cells), cells);
        Console.ResetColor();
        Console.SetCursorPosition(promptWidth + Width(shown.Substring(start, editCaret - start)), inputRow);
        Console.CursorVisible = logSelection == null && (!configOpen || passwordEditing) && (!modeOpen || modeStep == 1);
    }

    private string FormatStatusRow(int cells)
    {
        string clock = "游戏进度：" + matchClock;
        string text = status + "  " + clock;
        if (Width(text) > cells)
        {
            string compact = status.Replace("  ", " ").Replace(" Mbps", "Mbps");
            if (Width(compact) + Width(clock) + 1 > cells)
                clock = clock.Replace(" / ", "/");
            string left = Fit(compact, Math.Max(0, cells - Width(clock) - 1)).TrimEnd();
            text = left.Length > 0 ? left + " " + clock : Fit(clock, cells);
        }
        return new string(' ', Math.Max(0, cells - Width(text))) + text;
    }

    private int LogHeight(int height)
    {
        return height - FooterRows(height) - ConfigRows(height) - ModeRows(height);
    }

    private static int FooterRows(int height)
    {
        return height >= 5 ? 4 : 2;
    }

    private int ModeRows(int height)
    {
        int available = height - FooterRows(height) - 1;
        if (!modeOpen || available < 2)
            return 0;
        if (modeStep == 1)
            return Math.Min(2 + Math.Max(1, GetFilteredModes().Count), available);
        return Math.Min(1 + step2Maps.Count, available);
    }

    private void DrawModeOverlay(int startRow, int overlayRows, int cells)
    {
        if (modeStep == 1)
        {
            string currentNote = configuredMode.Length > 0 ? "  （当前：" + GetModeDisplayLabel(configuredMode) + "）" : "";
            DrawRow(startRow, Fit("模式配置 (1/2) · 你想要开启的模式：" + currentNote, cells), cells);
            if (overlayRows >= 2)
            {
                string filterText = modeFilter.Length > 0 ? modeFilter : "输入中文名或代码筛选，Tab 补全";
                DrawRow(startRow + 1, Fit("  筛选：" + filterText, cells), cells);
            }
            int listRows = Math.Max(0, overlayRows - 2);
            List<ModeOption> filtered = GetFilteredModes();
            if (filtered.Count == 0)
                modeSelection = 0;
            else if (modeSelection >= filtered.Count)
                modeSelection = filtered.Count - 1;
            else if (modeSelection < 0)
                modeSelection = 0;
            int first = listRows > 0 && filtered.Count > listRows
                ? Math.Max(0, Math.Min(filtered.Count - listRows, modeSelection - listRows + 1)) : 0;
            for (int row = 0; row < listRows; row++)
            {
                if (filtered.Count == 0)
                {
                    DrawRow(startRow + 2 + row, row == 0 ? Fit("  （未找到匹配模式）", cells) : "", cells);
                    continue;
                }
                int idx = first + row;
                if (idx < filtered.Count)
                {
                    ModeOption item = filtered[idx];
                    string mark = idx == modeSelection ? "› " : "  ";
                    DrawRow(startRow + 2 + row, Fit(mark + item.Label + "  (" + item.Id + ")", cells), cells);
                }
                else
                    DrawRow(startRow + 2 + row, "", cells);
            }
            return;
        }

        int selectedCount = 0;
        for (int i = 0; i < step2Selected.Count; i++)
            if (step2Selected[i]) selectedCount++;
        string errText = modeError.Length > 0 ? "  [" + modeError + "]" : "";
        DrawRow(startRow, Fit(String.Format("地图池配置 (2/2) · {0}  （已选 {1}/{2}）{3}",
            GetModeDisplayLabel(pendingMode), selectedCount, step2Maps.Count, errText), cells), cells);
        int mapRows = Math.Max(0, overlayRows - 1);
        if (step2Maps.Count == 0)
            mapSelection = 0;
        else
            mapSelection = Math.Max(0, Math.Min(step2Maps.Count - 1, mapSelection));
        int mapFirst = mapRows > 0 && step2Maps.Count > mapRows
            ? Math.Max(0, Math.Min(step2Maps.Count - mapRows, mapSelection - mapRows + 1)) : 0;
        for (int row = 0; row < mapRows; row++)
        {
            int idx = mapFirst + row;
            if (idx < step2Maps.Count)
            {
                MapOption item = step2Maps[idx];
                string prefix = (idx == mapSelection ? "› " : "  ") + (step2Selected[idx] ? "[x] " : "[ ] ");
                string tag = item.Recommended ? "  (推荐)" : "";
                DrawRow(startRow + 1 + row, Fit(prefix + item.Name + "  " + item.Id + tag, cells), cells);
            }
            else
                DrawRow(startRow + 1 + row, "", cells);
        }
    }

    private void TryOpenModeConfig()
    {
        if (hasMapManagementMod)
        {
            AddLine(MapModNotice);
            return;
        }
        OpenModeConfig(false);
    }

    private void OpenModeConfig(bool wizard)
    {
        configOpen = false;
        passwordEditing = false;
        modeOpen = true;
        modeWizard = wizard;
        modeStep = 1;
        modeFilter = "";
        modeError = "";
        modeTabSnapshot = null;
        modeTabIndex = 0;
        modeSelection = 0;
        if (configuredMode.Length > 0)
        {
            for (int i = 0; i < modeChoices.Count; i++)
            {
                if (string.Equals(modeChoices[i].Id, configuredMode, StringComparison.OrdinalIgnoreCase))
                {
                    modeSelection = i;
                    break;
                }
            }
        }
        dirty = true;
    }

    private void HandleModeKey(ConsoleKeyInfo key, StreamWriter stdin)
    {
        if (modeStep == 1)
        {
            List<ModeOption> filtered = GetFilteredModes();
            if (key.Key == ConsoleKey.Escape)
            {
                modeOpen = false;
                modeTabSnapshot = null;
                if (modeWizard)
                {
                    modeWizard = false;
                    modeInitialized = true;
                    SaveConfig(-1, false, passwordManaged, protectedPassword);
                    AddLine("已跳过首次开服模式引导，后续可随时输入 /mode 配置。");
                }
                return;
            }
            if (key.Key == ConsoleKey.Tab)
            {
                bool backwards = (key.Modifiers & ConsoleModifiers.Shift) != 0;
                if (modeTabSnapshot == null)
                {
                    modeTabSnapshot = filtered;
                    modeTabIndex = modeTabSnapshot.Count > 0 ? (backwards ? modeTabSnapshot.Count - 1 : 0) : 0;
                }
                else if (modeTabSnapshot.Count > 0)
                    modeTabIndex = (modeTabIndex + (backwards ? modeTabSnapshot.Count - 1 : 1)) % modeTabSnapshot.Count;
                if (modeTabSnapshot != null && modeTabSnapshot.Count > 0)
                {
                    modeFilter = modeTabSnapshot[modeTabIndex].Id;
                    modeSelection = 0;
                }
                return;
            }
            modeTabSnapshot = null;
            if (key.Key == ConsoleKey.UpArrow || key.Key == ConsoleKey.DownArrow)
            {
                if (filtered.Count > 0)
                {
                    int delta = key.Key == ConsoleKey.UpArrow ? filtered.Count - 1 : 1;
                    modeSelection = (Math.Max(0, Math.Min(filtered.Count - 1, modeSelection)) + delta) % filtered.Count;
                }
                return;
            }
            if (key.Key == ConsoleKey.Backspace)
            {
                if (modeFilter.Length > 0)
                {
                    modeFilter = modeFilter.Substring(0, modeFilter.Length - 1);
                    modeSelection = 0;
                }
                return;
            }
            if (key.Key == ConsoleKey.Enter)
            {
                if (filtered.Count == 0)
                    return;
                ModeOption chosen = filtered[Math.Max(0, Math.Min(filtered.Count - 1, modeSelection))];
                if (string.Equals(chosen.Id, "none", StringComparison.OrdinalIgnoreCase))
                {
                    SaveAndApplyModePool(stdin, "", new List<string>());
                    return;
                }
                pendingMode = chosen.Id;
                PrepareStep2Maps(pendingMode);
                modeStep = 2;
                mapSelection = 0;
                modeError = "";
                return;
            }
            if (!char.IsControl(key.KeyChar) && modeFilter.Length < 48)
            {
                modeFilter += key.KeyChar;
                modeSelection = 0;
            }
            return;
        }

        if (key.Key == ConsoleKey.Escape)
        {
            modeStep = 1;
            modeError = "";
            modeTabSnapshot = null;
            return;
        }
        if (key.Key == ConsoleKey.UpArrow || key.Key == ConsoleKey.DownArrow)
        {
            if (step2Maps.Count > 0)
            {
                int delta = key.Key == ConsoleKey.UpArrow ? step2Maps.Count - 1 : 1;
                mapSelection = (Math.Max(0, Math.Min(step2Maps.Count - 1, mapSelection)) + delta) % step2Maps.Count;
            }
            modeError = "";
            return;
        }
        if (key.Key == ConsoleKey.Spacebar)
        {
            if (step2Selected.Count > 0)
            {
                int idx = Math.Max(0, Math.Min(step2Selected.Count - 1, mapSelection));
                step2Selected[idx] = !step2Selected[idx];
            }
            modeError = "";
            return;
        }
        if (key.Key == ConsoleKey.A)
        {
            for (int i = 0; i < step2Selected.Count; i++)
                step2Selected[i] = true;
            modeError = "";
            return;
        }
        if (key.Key == ConsoleKey.R)
        {
            for (int i = 0; i < step2Maps.Count; i++)
                step2Selected[i] = step2Maps[i].Recommended;
            modeError = "";
            return;
        }
        if (key.Key == ConsoleKey.Enter)
        {
            var chosenMaps = new List<string>();
            for (int i = 0; i < step2Maps.Count; i++)
                if (step2Selected[i]) chosenMaps.Add(step2Maps[i].Id);
            if (chosenMaps.Count == 0)
            {
                modeError = "至少保留 1 张地图";
                AddLine("地图池至少保留 1 张地图。");
                return;
            }
            SaveAndApplyModePool(stdin, pendingMode, chosenMaps);
        }
    }

    private void SaveAndApplyModePool(StreamWriter stdin, string modeId, List<string> mapPool)
    {
        configuredMode = NormalizeModeId(modeId);
        configuredMapPool.Clear();
        for (int i = 0; i < mapPool.Count; i++)
        {
            string clean = SanitizeConVarValue(mapPool[i]).ToLowerInvariant();
            if (clean.Length > 0 && !configuredMapPool.Contains(clean))
                configuredMapPool.Add(clean);
        }
        modeInitialized = true;
        modeOpen = false;
        modeWizard = false;
        modeStep = 1;
        modeError = "";
        SaveConfig(-1, false, passwordManaged, protectedPassword);
        ApplyOrDeferModePool(stdin);
    }

    private void ApplyOrDeferModePool(StreamWriter stdin)
    {
        if (hasMapManagementMod)
            return;
        if (!active || !roomKnown || stdin == null)
        {
            pendingApplyOnReady = true;
            AddLine(configuredMode.Length > 0
                ? "模式与地图池配置已保存，服务器就绪后自动生效。"
                : "已重置为默认私人大厅（无），服务器就绪后自动生效。");
            return;
        }
        ApplyModePoolReady(stdin);
    }

    private void ApplyModePoolReady(StreamWriter stdin)
    {
        PushModePoolConVars(stdin);
        bool canImmediate = string.Equals(currentRoomMap, "mp_lobby", StringComparison.OrdinalIgnoreCase) || currentHumanCount == 0;
        if (canImmediate)
        {
            Send(stdin, "eaststar_map_pool_apply");
            AddLine(configuredMode.Length > 0
                ? String.Format("模式与地图池配置已保存并立即生效：{0}（{1} 张地图）。",
                    GetModeDisplayLabel(configuredMode), configuredMapPool.Count)
                : "已重置为默认私人大厅（无），配置已立即生效。");
            return;
        }
        AddLine("当前正处于对局中，新模式与地图池将在本局结束后自动生效");
    }

    private void PushModePoolConVars(StreamWriter stdin)
    {
        bool enabled = configuredMode.Length > 0 && configuredMapPool.Count > 0 && !hasMapManagementMod;
        Send(stdin, "ns_eaststar_map_mod_active " + (hasMapManagementMod ? "1" : "0"));
        Send(stdin, "ns_eaststar_mode \"" + SanitizeConVarValue(configuredMode) + "\"");
        Send(stdin, "ns_eaststar_map_pool \"" + SanitizeConVarValue(String.Join(",", configuredMapPool.ToArray())) + "\"");
        Send(stdin, "ns_eaststar_map_pool_enabled " + (enabled ? "1" : "0"));
        Send(stdin, "ns_eaststar_vote_skip " + (hasMapManagementMod ? "0" : ConfigValue(VoteSkipOption)));
        if (!hasMapManagementMod)
            Send(stdin, "ns_should_return_to_lobby " + (enabled ? "0" : "1"));
    }

    private string BuildModePoolStartupArgs()
    {
        if (hasMapManagementMod)
            return " +ns_eaststar_map_mod_active 1 +ns_eaststar_vote_skip 0 +ns_eaststar_map_pool_enabled 0";
        bool enabled = configuredMode.Length > 0 && configuredMapPool.Count > 0;
        return String.Format(" +ns_eaststar_map_mod_active 0 +ns_eaststar_mode \"{0}\" +ns_eaststar_map_pool \"{1}\" +ns_eaststar_map_pool_enabled {2}",
            SanitizeConVarValue(configuredMode),
            SanitizeConVarValue(String.Join(",", configuredMapPool.ToArray())),
            enabled ? "1" : "0");
    }

    private void ExecuteSkipCommand(StreamWriter stdin)
    {
        if (hasMapManagementMod)
        {
            AddLine(MapModNotice);
            return;
        }
        if (configuredMode.Length == 0 || configuredMapPool.Count == 0)
        {
            AddLine("当前尚未配置自定义模式与地图池，请先输入 /mode 配置。");
            return;
        }
        if (!active || !roomKnown || string.Equals(currentRoomMap, "mp_lobby", StringComparison.OrdinalIgnoreCase))
        {
            AddLine("当前处于大厅或服务器尚未就绪，请先输入 /mode 配置或等待对局开始。");
            return;
        }
        PushModePoolConVars(stdin);
        if (Send(stdin, "eaststar_skip"))
            AddLine("正在跳过当前地图，切换至下一张地图池地图…");
    }

    private static string NormalizeModeId(string value)
    {
        string clean = SanitizeConVarValue(value).ToLowerInvariant();
        return clean == "none" ? "" : clean;
    }

    private static string SanitizeConVarValue(string value)
    {
        if (string.IsNullOrEmpty(value))
            return "";
        var sb = new StringBuilder(value.Length);
        for (int i = 0; i < value.Length; i++)
        {
            char ch = value[i];
            if (!char.IsControl(ch) && ch != '"' && ch != ';')
                sb.Append(ch);
        }
        return sb.ToString().Trim();
    }

    private void SetConfiguredMapPool(string raw)
    {
        configuredMapPool.Clear();
        if (string.IsNullOrEmpty(raw))
            return;
        string[] items = raw.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
        for (int i = 0; i < items.Length; i++)
        {
            string clean = SanitizeConVarValue(items[i]).ToLowerInvariant();
            if (clean.Length > 0 && clean != "mp_lobby" && !configuredMapPool.Contains(clean))
                configuredMapPool.Add(clean);
        }
    }

    private string GetModeDisplayLabel(string modeId)
    {
        if (string.IsNullOrEmpty(modeId))
            return "无";
        string label;
        return ModeNames.TryGetValue(modeId, out label) ? label + " (" + modeId + ")" : modeId;
    }

    private List<ModeOption> GetFilteredModes()
    {
        string q = (modeFilter ?? "").Trim();
        if (q.Length == 0)
            return new List<ModeOption>(modeChoices);
        var prefixMatches = new List<ModeOption>();
        var containsMatches = new List<ModeOption>();
        for (int i = 0; i < modeChoices.Count; i++)
        {
            ModeOption item = modeChoices[i];
            if (item.Id.StartsWith(q, StringComparison.OrdinalIgnoreCase) || item.Label.StartsWith(q, StringComparison.OrdinalIgnoreCase))
                prefixMatches.Add(item);
            else if (item.Id.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0
                || item.Label.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0)
                containsMatches.Add(item);
        }
        prefixMatches.AddRange(containsMatches);
        return prefixMatches;
    }

    private void PrepareStep2Maps(string modeId)
    {
        step2Maps.Clear();
        step2Selected.Clear();
        bool useExisting = string.Equals(configuredMode, modeId, StringComparison.OrdinalIgnoreCase) && configuredMapPool.Count > 0;
        var existingSet = new HashSet<string>(configuredMapPool, StringComparer.OrdinalIgnoreCase);

        var recommended = new List<MapOption>();
        var other = new List<MapOption>();
        for (int i = 0; i < AllMaps.Length; i++)
        {
            bool rec = IsRecommendedMap(modeId, AllMaps[i]);
            var opt = new MapOption(AllMaps[i].Id, AllMaps[i].Name, rec);
            if (rec)
                recommended.Add(opt);
            else
                other.Add(opt);
        }
        step2Maps.AddRange(recommended);
        step2Maps.AddRange(other);
        if (useExisting)
        {
            for (int i = 0; i < configuredMapPool.Count; i++)
            {
                string id = configuredMapPool[i];
                bool found = false;
                for (int j = 0; j < step2Maps.Count; j++)
                {
                    if (string.Equals(step2Maps[j].Id, id, StringComparison.OrdinalIgnoreCase))
                    {
                        found = true;
                        break;
                    }
                }
                if (!found)
                    step2Maps.Add(new MapOption(id, id, false));
            }
        }
        for (int i = 0; i < step2Maps.Count; i++)
            step2Selected.Add(useExisting ? existingSet.Contains(step2Maps[i].Id) : step2Maps[i].Recommended);
    }

    private static List<ModeOption> BuildModeChoices()
    {
        var result = new List<ModeOption>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var excluded = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "private_match", "mp_lobby", "lobby", "solo", "sp_coop"
        };
        result.Add(new ModeOption("none", "无（默认私人大厅）"));
        seen.Add("none");
        string[] priority =
        {
            "aitdm", "ttdm", "tdm", "ps",
            "at", "ctf", "cp", "lts", "mfd", "fw", "lf", "speedball", "ffa", "fra",
            "fd", "fd_easy", "fd_normal", "fd_hard", "fd_master", "fd_insane", "coliseum",
            "alts", "attdm", "turbo_lts", "turbo_ttdm", "holopilot_lf", "rocket_lf",
            "ctf_comp", "gg", "inf", "hs", "chamber", "fastball", "hidden", "kr", "sns", "tffa", "tt", "arena"
        };
        for (int i = 0; i < priority.Length; i++)
        {
            string id = priority[i];
            string label;
            if (!excluded.Contains(id) && !seen.Contains(id) && ModeNames.TryGetValue(id, out label))
            {
                result.Add(new ModeOption(id, label));
                seen.Add(id);
            }
        }
        foreach (KeyValuePair<string, string> pair in ModeNames)
        {
            if (!excluded.Contains(pair.Key) && !seen.Contains(pair.Key))
            {
                result.Add(new ModeOption(pair.Key, pair.Value));
                seen.Add(pair.Key);
            }
        }
        return result;
    }

    private static bool IsRecommendedMap(string modeId, MapDef map)
    {
        if (string.IsNullOrEmpty(modeId))
            return false;
        string clean = modeId.ToLowerInvariant();
        if (clean == "lf" || clean == "speedball" || clean == "holopilot_lf" || clean == "rocket_lf")
            return map.Category == MapCategory.LiveFire;
        if (clean == "fd" || clean.StartsWith("fd_", StringComparison.Ordinal))
            return map.FdSupported;
        if (clean == "coliseum")
            return map.Category == MapCategory.Coliseum;
        if (clean == "fw")
            return map.FwSupported;
        return map.Category == MapCategory.Standard;
    }

    private void DetectMapManagementMods(string directory)
    {
        hasMapManagementMod = false;
        mapModNamesText = "";
        string r2Dir = Path.Combine(directory, "R2Northstar");
        var disabledMods = LoadDisabledMods(Path.Combine(r2Dir, "enabledmods.json"));
        var foundNames = new List<string>();
        var modDirectories = new List<string>();
        foreach (string folder in new[] { "mods", "ServerMods" })
        {
            try { modDirectories.AddRange(Directory.GetDirectories(Path.Combine(r2Dir, folder))); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        string[] directories = modDirectories.ToArray();

        Array.Sort(directories, StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < directories.Length; i++)
        {
            string modDir = directories[i];
            string dirName = Path.GetFileName(modDir);
            if (IsBuiltinPrefix(dirName))
                continue;
            string manifestPath = Path.Combine(modDir, "mod.json");
            if (!File.Exists(manifestPath))
                continue;

            Dictionary<string, object> manifest = null;
            try { manifest = SimpleJson.ParseObject(File.ReadAllText(manifestPath, Encoding.UTF8)); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }

            string modName = GetJsonString(manifest, "Name");
            if (modName.Length == 0)
                modName = dirName;
            if (IsBuiltinPrefix(modName))
                continue;
            if (disabledMods.Contains(modName) || disabledMods.Contains(dirName))
                continue;

            if (IsMapManagementMod(modDir, manifest, modName, GetJsonString(manifest, "Description")))
            {
                if (!foundNames.Contains(modName))
                    foundNames.Add(modName);
            }
        }

        if (foundNames.Count > 0)
        {
            hasMapManagementMod = true;
            mapModNamesText = String.Join("、", foundNames.ToArray());
        }
    }

    private static bool IsBuiltinPrefix(string name)
    {
        return name.StartsWith("Northstar.", StringComparison.OrdinalIgnoreCase)
            || name.StartsWith("EastStar.", StringComparison.OrdinalIgnoreCase);
    }

    private static HashSet<string> LoadDisabledMods(string enabledModsPath)
    {
        var disabled = new HashSet<string>(StringComparer.Ordinal);
        if (!File.Exists(enabledModsPath))
            return disabled;
        try
        {
            Dictionary<string, object> root = SimpleJson.ParseObject(File.ReadAllText(enabledModsPath, Encoding.UTF8));
            if (root == null)
                return disabled;
            foreach (KeyValuePair<string, object> pair in root)
            {
                if (pair.Value is bool && !(bool)pair.Value)
                    disabled.Add(pair.Key);
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        return disabled;
    }

    private static bool IsMapManagementMod(string modDir, Dictionary<string, object> manifest, string modName, string description)
    {
        try
        {
            if (Directory.GetFiles(modDir, "playlists_v2.txt", SearchOption.AllDirectories).Length > 0)
                return true;
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }

        if (ContainsAnyMarker(modName, ModManifestMarkers) || ContainsAnyMarker(description, ModManifestMarkers))
            return true;

        var scriptRunOn = BuildScriptRunOnMap(manifest);
        string[] scriptFiles;
        try
        {
            scriptFiles = Directory.GetFiles(modDir, "*.*nut", SearchOption.AllDirectories);
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }

        for (int i = 0; i < scriptFiles.Length; i++)
        {
            string filePath = scriptFiles[i];
            if (!filePath.EndsWith(".nut", StringComparison.OrdinalIgnoreCase)
                && !filePath.EndsWith(".gnut", StringComparison.OrdinalIgnoreCase))
                continue;
            if (!IsServerOrOverrideScript(modDir, filePath, scriptRunOn))
                continue;
            try
            {
                string content = File.ReadAllText(filePath, Encoding.UTF8);
                if (ContainsAnyMarker(content, ServerScriptMarkers))
                    return true;
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        return false;
    }

    private static Dictionary<string, string> BuildScriptRunOnMap(Dictionary<string, object> manifest)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (manifest == null || !manifest.ContainsKey("Scripts"))
            return map;
        var list = manifest["Scripts"] as List<object>;
        if (list == null)
            return map;
        for (int i = 0; i < list.Count; i++)
        {
            var entry = list[i] as Dictionary<string, object>;
            if (entry == null)
                continue;
            string relPath = GetJsonString(entry, "Path").Replace('\\', '/').TrimStart('/');
            string runOn = GetJsonString(entry, "RunOn");
            if (relPath.Length > 0 && runOn.Length > 0)
                map[relPath] = runOn;
        }
        return map;
    }

    private static bool IsServerOrOverrideScript(string modDir, string fullPath, Dictionary<string, string> scriptRunOn)
    {
        if (scriptRunOn.Count == 0)
            return true;
        string rel = fullPath.Substring(modDir.Length).TrimStart('\\', '/').Replace('\\', '/');
        const string prefix = "mod/scripts/vscripts/";
        string vscriptRel = rel.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) ? rel.Substring(prefix.Length) : rel;
        string runOn;
        if (scriptRunOn.TryGetValue(vscriptRel, out runOn) || scriptRunOn.TryGetValue(rel, out runOn))
            return runOn.IndexOf("SERVER", StringComparison.OrdinalIgnoreCase) >= 0;
        return true;
    }

    private static string GetJsonString(Dictionary<string, object> obj, string key)
    {
        object value;
        if (obj != null && obj.TryGetValue(key, out value) && value is string)
            return (string)value;
        return "";
    }

    private static bool ContainsAnyMarker(string text, string[] markers)
    {
        if (string.IsNullOrEmpty(text))
            return false;
        for (int i = 0; i < markers.Length; i++)
            if (text.IndexOf(markers[i], StringComparison.OrdinalIgnoreCase) >= 0)
                return true;
        return false;
    }

    private static bool ShouldAutoTriggerModeWizard(string directory, int port)
    {
        string startupPath = Path.Combine(directory, "ns_startup_args_dedi.txt");
        if (!File.Exists(startupPath))
            startupPath = Path.Combine(directory, "R2Northstar", "ns_startup_args_dedi.txt");
        if (!File.Exists(startupPath) || !IsDefaultDediStartupArgs(File.ReadAllText(startupPath, Encoding.UTF8), port))
            return false;

        string returnToLobby = null;
        string[] cfgCandidates =
        {
            Path.Combine(directory, "R2Northstar", "mods", "Northstar.CustomServers", "mod", "cfg", "autoexec_ns_server.cfg"),
            Path.Combine(directory, "r2", "cfg", "autoexec_ns_server.cfg")
        };
        for (int i = 0; i < cfgCandidates.Length; i++)
        {
            if (!File.Exists(cfgCandidates[i]))
                continue;
            foreach (string rawLine in File.ReadLines(cfgCandidates[i]))
            {
                int commentIndex = rawLine.IndexOf("//", StringComparison.Ordinal);
                string trimmed = (commentIndex >= 0 ? rawLine.Substring(0, commentIndex) : rawLine).Trim();
                if (trimmed.Length == 0)
                    continue;
                List<string> lineTokens = TokenizeArgs(trimmed);
                if (lineTokens.Count >= 2 && string.Equals(lineTokens[0], "ns_should_return_to_lobby", StringComparison.OrdinalIgnoreCase))
                    returnToLobby = lineTokens[1];
            }
        }
        return string.Equals(returnToLobby, "1", StringComparison.OrdinalIgnoreCase)
            || string.Equals(returnToLobby, "true", StringComparison.OrdinalIgnoreCase);
    }

    private static bool IsDefaultDediStartupArgs(string content, int port)
    {
        List<string> tokens = TokenizeArgs(content);
        if (tokens.Count == 0)
            return false;
        bool hasPrivateMatch = false;
        for (int i = 0; i < tokens.Count; i++)
        {
            string token = tokens[i];
            if (string.Equals(token, "-port", StringComparison.OrdinalIgnoreCase))
            {
                if (i + 1 >= tokens.Count)
                    return false;
                int parsedPort;
                if (!int.TryParse(tokens[++i], NumberStyles.None, CultureInfo.InvariantCulture, out parsedPort) || parsedPort <= 0)
                    return false;
                continue;
            }
            if (string.Equals(token, "+setplaylist", StringComparison.OrdinalIgnoreCase)
                || string.Equals(token, "-setplaylist", StringComparison.OrdinalIgnoreCase))
            {
                if (i + 1 >= tokens.Count)
                    return false;
                if (!string.Equals(tokens[++i], "private_match", StringComparison.OrdinalIgnoreCase))
                    return false;
                hasPrivateMatch = true;
                continue;
            }
            return false;
        }
        return hasPrivateMatch;
    }

    private static List<string> TokenizeArgs(string text)
    {
        var tokens = new List<string>();
        if (string.IsNullOrEmpty(text))
            return tokens;
        var current = new StringBuilder();
        bool inQuotes = false;
        bool hasToken = false;
        for (int i = 0; i < text.Length; i++)
        {
            char ch = text[i];
            if (ch == '"')
            {
                inQuotes = !inQuotes;
                hasToken = true;
                continue;
            }
            if (!inQuotes && char.IsWhiteSpace(ch))
            {
                if (hasToken)
                {
                    tokens.Add(current.ToString());
                    current.Length = 0;
                    hasToken = false;
                }
                continue;
            }
            current.Append(ch);
            hasToken = true;
        }
        if (hasToken)
            tokens.Add(current.ToString());
        return tokens;
    }

    private static readonly string[] ModManifestMarkers =
    {
        "MapVote", "AutoRotation", "MapRotation", "GameRules_ChangeMap", "SetNextMap",
        "MapChooser", "VoteSkip", "VoteMap", "SkipMap", "NextMap"
    };

    private static readonly string[] ServerScriptMarkers =
    {
        "MapVote", "AutoRotation", "MapRotation", "GameRules_ChangeMap", "SetNextMap",
        "AdvanceToNextMap", "ServerChangeMap", "MapChooser", "VoteSkip", "VoteMap", "SkipMap"
    };

    private enum MapCategory { Standard, LiveFire, Coliseum }

    private sealed class ModeOption
    {
        public readonly string Id;
        public readonly string Label;
        public ModeOption(string id, string label) { Id = id; Label = label; }
    }

    private sealed class MapDef
    {
        public readonly string Id;
        public readonly string Name;
        public readonly MapCategory Category;
        public readonly bool FdSupported;
        public readonly bool FwSupported;
        public MapDef(string id, string name, MapCategory category, bool fdSupported, bool fwSupported)
        {
            Id = id;
            Name = name;
            Category = category;
            FdSupported = fdSupported;
            FwSupported = fwSupported;
        }
    }

    private sealed class MapOption
    {
        public readonly string Id;
        public readonly string Name;
        public readonly bool Recommended;
        public MapOption(string id, string name, bool recommended)
        {
            Id = id;
            Name = name;
            Recommended = recommended;
        }
    }

    private static readonly MapDef[] AllMaps =
    {
        new MapDef("mp_forwardbase_kodai", "前哨基地柯代", MapCategory.Standard, true, true),
        new MapDef("mp_grave", "新兴城镇", MapCategory.Standard, true, true),
        new MapDef("mp_homestead", "家园", MapCategory.Standard, true, true),
        new MapDef("mp_thaw", "系外行星", MapCategory.Standard, true, true),
        new MapDef("mp_black_water_canal", "黑水运河", MapCategory.Standard, true, false),
        new MapDef("mp_eden", "伊甸", MapCategory.Standard, false, true),
        new MapDef("mp_drydock", "干船坞", MapCategory.Standard, true, false),
        new MapDef("mp_crashsite3", "坠机现场", MapCategory.Standard, false, true),
        new MapDef("mp_complex3", "综合设施", MapCategory.Standard, false, true),
        new MapDef("mp_angel_city", "天使城", MapCategory.Standard, true, false),
        new MapDef("mp_colony02", "殖民地", MapCategory.Standard, true, false),
        new MapDef("mp_glitch", "故障", MapCategory.Standard, true, false),
        new MapDef("mp_relic02", "遗迹", MapCategory.Standard, true, false),
        new MapDef("mp_wargames", "战争游戏", MapCategory.Standard, true, false),
        new MapDef("mp_rise", "崛起", MapCategory.Standard, true, false),
        new MapDef("mp_lf_stacks", "货栈", MapCategory.LiveFire, false, false),
        new MapDef("mp_lf_deck", "甲板", MapCategory.LiveFire, false, false),
        new MapDef("mp_lf_meadow", "草地", MapCategory.LiveFire, false, false),
        new MapDef("mp_lf_traffic", "交通要道", MapCategory.LiveFire, false, false),
        new MapDef("mp_lf_township", "乡镇", MapCategory.LiveFire, false, false),
        new MapDef("mp_lf_uma", "乌玛", MapCategory.LiveFire, false, false),
        new MapDef("mp_coliseum", "竞技场", MapCategory.Coliseum, false, false),
        new MapDef("mp_coliseum_column", "支柱竞技场", MapCategory.Coliseum, false, false),
    };

    private static class SimpleJson
    {
        public static Dictionary<string, object> ParseObject(string text)
        {
            if (string.IsNullOrEmpty(text))
                return null;
            int index = 0;
            SkipTrivia(text, ref index);
            if (index >= text.Length || text[index] != '{')
                return null;
            return ReadObject(text, ref index);
        }

        private static object ReadValue(string text, ref int index)
        {
            SkipTrivia(text, ref index);
            if (index >= text.Length)
                return null;
            char ch = text[index];
            if (ch == '{')
                return ReadObject(text, ref index);
            if (ch == '[')
                return ReadArray(text, ref index);
            if (ch == '"')
                return ReadString(text, ref index);
            if (MatchLiteral(text, ref index, "true"))
                return true;
            if (MatchLiteral(text, ref index, "false"))
                return false;
            if (MatchLiteral(text, ref index, "null"))
                return null;
            return ReadNumberLiteral(text, ref index);
        }

        private static Dictionary<string, object> ReadObject(string text, ref int index)
        {
            var obj = new Dictionary<string, object>(StringComparer.Ordinal);
            index++;
            while (index < text.Length)
            {
                SkipTrivia(text, ref index);
                if (index >= text.Length)
                    break;
                if (text[index] == '}')
                {
                    index++;
                    return obj;
                }
                if (text[index] == ',')
                {
                    index++;
                    continue;
                }
                if (text[index] != '"')
                    return null;
                string key = ReadString(text, ref index);
                SkipTrivia(text, ref index);
                if (index >= text.Length || text[index] != ':')
                    return null;
                index++;
                obj[key] = ReadValue(text, ref index);
                SkipTrivia(text, ref index);
                if (index < text.Length && text[index] == ',')
                    index++;
            }
            return obj;
        }

        private static List<object> ReadArray(string text, ref int index)
        {
            var list = new List<object>();
            index++;
            while (index < text.Length)
            {
                SkipTrivia(text, ref index);
                if (index >= text.Length)
                    break;
                if (text[index] == ']')
                {
                    index++;
                    return list;
                }
                if (text[index] == ',')
                {
                    index++;
                    continue;
                }
                list.Add(ReadValue(text, ref index));
                SkipTrivia(text, ref index);
                if (index < text.Length && text[index] == ',')
                    index++;
            }
            return list;
        }

        private static string ReadString(string text, ref int index)
        {
            var sb = new StringBuilder();
            index++;
            while (index < text.Length)
            {
                char ch = text[index++];
                if (ch == '"')
                    return sb.ToString();
                if (ch == '\\' && index < text.Length)
                {
                    char esc = text[index++];
                    switch (esc)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (index + 4 <= text.Length)
                            {
                                int code;
                                if (int.TryParse(text.Substring(index, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code))
                                    sb.Append((char)code);
                                index += 4;
                            }
                            break;
                        default: sb.Append(esc); break;
                    }
                    continue;
                }
                sb.Append(ch);
            }
            return sb.ToString();
        }

        private static object ReadNumberLiteral(string text, ref int index)
        {
            int start = index;
            while (index < text.Length)
            {
                char ch = text[index];
                if ("0123456789+-.eE".IndexOf(ch) < 0)
                    break;
                index++;
            }
            if (index == start)
            {
                index++;
                return null;
            }
            double val;
            if (double.TryParse(text.Substring(start, index - start), NumberStyles.Float, CultureInfo.InvariantCulture, out val))
                return val;
            return null;
        }

        private static bool MatchLiteral(string text, ref int index, string literal)
        {
            if (index + literal.Length <= text.Length
                && string.Compare(text, index, literal, 0, literal.Length, StringComparison.Ordinal) == 0)
            {
                index += literal.Length;
                return true;
            }
            return false;
        }

        private static void SkipTrivia(string text, ref int index)
        {
            while (index < text.Length)
            {
                char ch = text[index];
                if (char.IsWhiteSpace(ch) || ch == '\ufeff')
                {
                    index++;
                    continue;
                }
                if (ch == '/' && index + 1 < text.Length)
                {
                    if (text[index + 1] == '/')
                    {
                        index += 2;
                        while (index < text.Length && text[index] != '\n')
                            index++;
                        continue;
                    }
                    if (text[index + 1] == '*')
                    {
                        index += 2;
                        while (index + 1 < text.Length && !(text[index] == '*' && text[index + 1] == '/'))
                            index++;
                        index = Math.Min(text.Length, index + 2);
                        continue;
                    }
                }
                break;
            }
        }
    }

    private int ConfigRows(int height)
    {
        int available = height - FooterRows(height) - 1;
        return configOpen && available >= 2 ? Math.Min(ConfigOrder.Length + 1, available) : 0;
    }

    private static void DrawRow(int row, string text, int cells)
    {
        Console.SetCursorPosition(0, row);
        Console.Write(text);
        Console.Write(new string(' ', Math.Max(0, cells - Width(text))));
    }

    private static void DrawLogRow(int row, string text, int cells)
    {
        if (text.IndexOf('\x1b') < 0)
        {
            DrawRow(row, text, cells);
            return;
        }
        Console.SetCursorPosition(0, row);
        int width = Width(AnsiSequence.Replace(text, ""));
        Console.Write(text + DefaultLogColor + new string(' ', Math.Max(0, cells - width)));
    }

    private static List<string> Wrap(string line, int cells)
    {
        var result = new List<string>();
        var row = new StringBuilder();
        string color = "";
        int used = 0;
        for (int index = 0; index < line.Length; index++)
        {
            char character = line[index];
            if (character == '\x1b')
            {
                // AddLine retains only foreground colors and the reset sequence.
                int end = line.IndexOf('m', index);
                string style = line.Substring(index, end - index + 1);
                row.Append(style);
                color = style == DefaultLogColor ? "" : style;
                index = end;
                continue;
            }
            int length = Char.IsSurrogatePair(line, index) ? 2 : 1;
            int width = length == 2 ? 2 : CellWidth(character);
            if (used + width > cells)
            {
                result.Add(row.ToString());
                row.Clear().Append(color);
                used = 0;
            }
            row.Append(line, index, length);
            index += length - 1;
            used += width;
        }
        result.Add(row.ToString());
        return result;
    }

    private static string Fit(string text, int limit)
    {
        int count = 0, cells = 0;
        while (count < text.Length && cells + CellWidth(text[count]) <= limit)
            cells += CellWidth(text[count++]);
        return text.Substring(0, count);
    }

    private static int Width(string text)
    {
        int cells = 0;
        foreach (char character in text)
            cells += CellWidth(character);
        return cells;
    }

    private static int CellWidth(char character)
    {
        if ((character >= 0x2e80 && character <= 0xa4cf) || (character >= 0xac00 && character <= 0xd7a3)
            || (character >= 0xff01 && character <= 0xff60))
            return 2;
        return 1;
    }

    private sealed class LogSelection
    {
        private readonly string[] rows;
        private readonly int width;
        private readonly int anchor;
        private int end;

        public LogSelection(string[] rows, int width, int row, int column)
        {
            this.rows = rows;
            this.width = width;
            anchor = end = row * width + column;
        }

        public bool HasRange { get { return anchor != end; } }

        public void Move(int row, int column)
        {
            end = row < 0 ? 0 : row >= rows.Length ? rows.Length * width - 1 :
                row * width + Math.Max(0, Math.Min(width - 1, column));
        }

        public string GetText()
        {
            var selected = new List<string>();
            for (int row = Math.Min(anchor, end) / width; row <= Math.Max(anchor, end) / width; row++)
            {
                int column;
                selected.Add(GetSlice(row, width, out column));
            }
            return String.Join("\r\n", selected);
        }

        public string DrawRow(int row, int screenRow, int cells)
        {
            string line = row < rows.Length ? rows[row] : "";
            if (cells < width)
                line = Wrap(line, cells)[0];
            DrawLogRow(screenRow, line, cells);
            int column;
            string selected = GetSlice(row, cells, out column);
            if (selected.Length == 0)
                return line;
            Console.SetCursorPosition(column, screenRow);
            Console.ForegroundColor = ConsoleColor.Black;
            Console.BackgroundColor = ConsoleColor.Gray;
            Console.Write(selected);
            Console.ResetColor();
            return line;
        }

        private string GetSlice(int row, int cells, out int column)
        {
            int first = Math.Min(anchor, end) - row * width;
            int last = Math.Max(anchor, end) - row * width + 1;
            column = 0;
            if (last <= 0 || first >= Math.Min(width, cells) || row >= rows.Length)
                return "";
            string line = AnsiSequence.Replace(rows[row], "");
            int position = 0, start = 0;
            while (start < line.Length && position < last)
            {
                int length = Char.IsSurrogatePair(line, start) ? 2 : 1;
                int size = length == 2 ? 2 : CellWidth(line[start]);
                if (position + size > first)
                    break;
                position += size;
                start += length;
            }
            column = position;
            int index = start;
            while (index < line.Length && position < last)
            {
                int length = Char.IsSurrogatePair(line, index) ? 2 : 1;
                int size = length == 2 ? 2 : CellWidth(line[index]);
                if (position + size > cells)
                    break;
                position += size;
                index += length;
            }
            return line.Substring(start, index - start);
        }
    }
}

internal enum LogMouseAction { Start, Move, End }

internal sealed class DedicatedConsole : IDisposable
{
    private const uint ProcessedInput = 0x0001;
    private const uint MouseInput = 0x0010;
    private const uint QuickEdit = 0x0040;
    private const uint ExtendedFlags = 0x0080;
    private const uint VirtualTerminalInput = 0x0200;
    private const uint ProcessedOutput = 0x0001;
    private const uint VirtualTerminalOutput = 0x0004;
    private const ushort KeyEvent = 0x0001;
    private const ushort MouseEvent = 0x0002;
    private const uint LeftButton = 0x0001;
    private const uint MouseMoved = 0x0001;
    private const uint MouseWheel = 0x0004;

    private readonly IntPtr handle = GetStdHandle(-10);
    private readonly IntPtr outputHandle = GetStdHandle(-11);
    private readonly uint originalMode;
    private readonly uint originalOutputMode;
    private readonly InputRecord[] buffer = new InputRecord[32];
    private bool leftButtonDown;
    public bool SupportsLogColor { get; private set; }

    public DedicatedConsole()
    {
        if (!GetConsoleMode(handle, out originalMode) ||
            !SetConsoleMode(handle, (originalMode & ~(QuickEdit | ProcessedInput | VirtualTerminalInput)) | MouseInput | ExtendedFlags))
            throw new IOException("Could not configure the dedicated server console input.");
        SupportsLogColor = GetConsoleMode(outputHandle, out originalOutputMode) &&
            SetConsoleMode(outputHandle, originalOutputMode | ProcessedOutput | VirtualTerminalOutput);
    }

    public void Dispose()
    {
        SetConsoleMode(handle, originalMode);
        if (SupportsLogColor)
            SetConsoleMode(outputHandle, originalOutputMode);
    }

    public void Read(Action<ConsoleKeyInfo> onKey, Action<int, int> onScroll, Action<int, int, LogMouseAction> onSelection)
    {
        uint available, count;
        if (!GetNumberOfConsoleInputEvents(handle, out available) || available == 0 ||
            !ReadConsoleInputW(handle, buffer, Math.Min(available, (uint)buffer.Length), out count))
            return;

        for (int index = 0; index < count; index++)
        {
            InputRecord record = buffer[index];
            if (record.Type == KeyEvent && record.KeyDown != 0 && record.VirtualKey <= 255)
            {
                var key = new ConsoleKeyInfo((char)record.UnicodeChar, (ConsoleKey)record.VirtualKey,
                    (record.KeyState & 0x10) != 0, (record.KeyState & 0x03) != 0, (record.KeyState & 0x0c) != 0);
                for (int repeat = 0; repeat < record.RepeatCount; repeat++)
                    onKey(key);
            }
            else if (record.Type == MouseEvent && record.MouseFlags == MouseWheel)
            {
                int wheelDelta = unchecked((short)(record.MouseButtons >> 16));
                if (wheelDelta != 0)
                    onScroll(record.MouseY, Math.Sign(wheelDelta) * Math.Max(1, Math.Abs(wheelDelta) / 120) * 3);
            }
            else if (record.Type == MouseEvent)
            {
                bool pressed = (record.MouseButtons & LeftButton) != 0;
                if (pressed != leftButtonDown)
                {
                    leftButtonDown = pressed;
                    onSelection(record.MouseX, record.MouseY, pressed ? LogMouseAction.Start : LogMouseAction.End);
                }
                else if (pressed && record.MouseFlags == MouseMoved)
                    onSelection(record.MouseX, record.MouseY, LogMouseAction.Move);
            }
        }
    }

    // INPUT_RECORD has a union at byte 4 containing either a KEY_EVENT_RECORD or a MOUSE_EVENT_RECORD.
    [StructLayout(LayoutKind.Explicit, Size = 20)]
    private struct InputRecord
    {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(4)] public int KeyDown;
        [FieldOffset(8)] public ushort RepeatCount;
        [FieldOffset(10)] public ushort VirtualKey;
        [FieldOffset(14)] public ushort UnicodeChar;
        [FieldOffset(16)] public uint KeyState;
        [FieldOffset(4)] public short MouseX;
        [FieldOffset(6)] public short MouseY;
        [FieldOffset(8)] public uint MouseButtons;
        [FieldOffset(16)] public uint MouseFlags;
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int handle);

    [DllImport("kernel32.dll")]
    private static extern bool GetConsoleMode(IntPtr handle, out uint mode);

    [DllImport("kernel32.dll")]
    private static extern bool SetConsoleMode(IntPtr handle, uint mode);

    [DllImport("kernel32.dll")]
    private static extern bool GetNumberOfConsoleInputEvents(IntPtr handle, out uint count);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern bool ReadConsoleInputW(IntPtr handle, [Out] InputRecord[] records, uint length, out uint count);

    public static bool CopyText(string text)
    {
        const uint movableMemory = 0x0002;
        const uint unicodeText = 13;
        byte[] bytes = Encoding.Unicode.GetBytes(text + "\0");
        IntPtr block = GlobalAlloc(movableMemory, (UIntPtr)bytes.Length);
        if (block == IntPtr.Zero)
            return false;
        try
        {
            IntPtr data = GlobalLock(block);
            if (data == IntPtr.Zero)
                return false;
            try { Marshal.Copy(bytes, 0, data, bytes.Length); }
            finally { GlobalUnlock(block); }

            IntPtr window = GetConsoleWindow();
            if (window == IntPtr.Zero || !OpenClipboard(window))
                return false;
            try
            {
                if (!EmptyClipboard() || SetClipboardData(unicodeText, block) == IntPtr.Zero)
                    return false;
                block = IntPtr.Zero; // The clipboard owns the memory after SetClipboardData succeeds.
                return true;
            }
            finally { CloseClipboard(); }
        }
        finally
        {
            if (block != IntPtr.Zero)
                GlobalFree(block);
        }
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetConsoleWindow();
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalAlloc(uint flags, UIntPtr size);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalLock(IntPtr memory);
    [DllImport("kernel32.dll")]
    private static extern bool GlobalUnlock(IntPtr memory);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalFree(IntPtr memory);
    [DllImport("user32.dll")]
    private static extern bool OpenClipboard(IntPtr window);
    [DllImport("user32.dll")]
    private static extern bool EmptyClipboard();
    [DllImport("user32.dll")]
    private static extern IntPtr SetClipboardData(uint format, IntPtr memory);
    [DllImport("user32.dll")]
    private static extern bool CloseClipboard();
}
