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
        "team_balance", "team_switch", "afk", "handling", "titan_limit", "warmup_bench", "spawn_protection", "balance_received_penalty", "balance_danger_min_damage" };
    private static readonly string[] ConfigLabels = { "低 TPS 自动重启", "向玩家分发 TPS", "对局举报", "上传 TTDM 对局", "反作弊", "启用密码",
        "对局平衡", "自由换边", "挂机检测", "手感增强", "泰坦种类平衡", "暖服缓冲", "重生保护" };
    private static readonly int[] ConfigOrder = Enumerable.Range(0, ConfigLabels.Length)
        .OrderByDescending(index => ConfigLabels[index].Length).ToArray();
    private static readonly string[] ConfigCommands = { "", "ns_eaststar_share_tps", "ns_eaststar_report", "ns_eaststar_ttdm_upload", "ns_eaststar_anticheat", "",
        "ns_eaststar_team_balance", "ns_eaststar_team_switch", "ns_eaststar_afk", "", "ns_eaststar_titan_limit", "ns_eaststar_warmup_bench",
        "ns_eaststar_spawn_protection", "ns_eaststar_balance_received_penalty", "ns_eaststar_balance_danger_min_damage" };
    private const int PasswordOption = 5;
    private const int HandlingOption = 9;
    private static readonly int FirstBalanceNumber = ConfigLabels.Length;
    private const int BalanceNumberLength = 16;
    private const int PasswordCharacterLimit = 32;
    private const string PasswordCommand = "/password";
    private const string PasswordSetting = "password_dpapi";
    private readonly bool[] config = { true, true, true, false, true, false, true, true, true, true, true, true, true };
    private readonly string[] balanceNumbers = { "1.0", "0" };
    private bool restartOnLowTps { get { return config[0]; } }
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
                int index = Array.IndexOf(ConfigKeys, parts[0]);
                if (index >= FirstBalanceNumber)
                {
                    if (IsBalanceNumber(parts[1]))
                        balanceNumbers[index - FirstBalanceNumber] = parts[1];
                }
                else if (index >= 0 && (parts[1] == "0" || parts[1] == "1"))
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
        AddLine("Starting EastStar dedicated server on UDP " + port + ".");
        int code;
        do
        {
            start.Arguments = "-dedicated -multiple -eaststar-tui -port " + port.ToString(CultureInfo.InvariantCulture);
            for (int index = 1; index < ConfigCommands.Length; index++)
                if (ConfigCommands[index].Length > 0)
                    start.Arguments += " +" + ConfigCommands[index] + " " + ConfigValue(index);
            start.EnvironmentVariables["EASTSTAR_TUI_PASSWORD"] = passwordManaged ? PasswordMode(config[PasswordOption], passwordHex) : "legacy";
            start.EnvironmentVariables["EASTSTAR_TUI_HANDLING"] = ConfigValue(HandlingOption);
            active = stopping = restart = restartPending = restored = false;
            targetTps = 0;
            commands = new string[0];
            status = IdleStatus;
            matchClock = NoMatchClock;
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
            if (fields[0] == "commands" && fields.Length == 2)
            {
                commands = fields[1].Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)
                    .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(name => name, StringComparer.OrdinalIgnoreCase).ToArray();
            }
            else if (fields[0] == "idle")
            {
                active = false;
                targetTps = 0;
                status = IdleStatus;
                matchClock = NoMatchClock;
                dirty = true;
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
                    continue;

                active = true;
                targetTps = Math.Round(nowTarget, 3);
                uplink = nowUplink;
                string modeId = fields[1].Trim();
                string displayName;
                mode = ModeNames.TryGetValue(modeId, out displayName) ? displayName : modeId.Length > 0 ? modeId : "--";
                players = fields[2] + "/" + fields[3];
                double tps;
                bool windowReady = ReadNumber(fields[4], out tps);
                averageTps = windowReady ? tps.ToString("0.#") : "--";

                if (restartOnLowTps && windowReady && targetTps > 0 && tps <= targetTps * 0.9 && !restartPending && !stopping
                    && Send(stdin, Protocol + "restart_arm"))
                {
                    restartPending = true;
                    AddLine(String.Format("最近 60 秒平均 TPS 为 {0:0.###}，达到重启阈值 {1:0.###}。等待本局结算。", tps, targetTps * 0.9));
                }
                UpdateStatus();
            }
            else if (fields[0] == "restart_ready" && restartOnLowTps && restartPending && !stopping && stdin != null)
            {
                AddLine("本局已结算，正在关服并重启。");
                StopServer(stdin, true);
            }
        }
    }

    private void UpdateStatus()
    {
        string limit = restartOnLowTps && targetTps > 0 ? " (" + (targetTps * 0.9).ToString("0.##") + ")" : "";
        status = active ? String.Format("模式：{0}  人数：{1}  平均 TPS：{2}{3}  上行：{4:0.00} Mbps",
            mode, players, averageTps, limit, uplink) : IdleStatus;
        dirty = true;
    }

    private void ToggleConfig(StreamWriter stdin)
    {
        int option = ConfigOrder[configSelection];
        bool enabled = !config[option];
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
        if (!restartOnLowTps && restartPending && Send(stdin, Protocol + "restart_cancel"))
        {
            restartPending = false;
            AddLine("已取消本局后的自动重启。");
        }
        UpdateStatus();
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
        if (index >= FirstBalanceNumber)
            return balanceNumbers[index - FirstBalanceNumber];
        return config[index] ? "1" : "0";
    }

    private static bool IsBalanceNumber(string value)
    {
        double parsed;
        return value.Length <= BalanceNumberLength && ReadNumber(value, out parsed) && parsed >= 0;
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
            CompleteCommand((key.Modifiers & ConsoleModifiers.Shift) != 0);
            return;
        }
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
                if (line.Equals("/config", StringComparison.OrdinalIgnoreCase))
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

    private void CompleteCommand(bool backwards)
    {
        if (input.StartsWith(ChatPrefix, StringComparison.Ordinal))
            return;
        int firstSpace = input.IndexOf(' ');
        int wordEnd = firstSpace < 0 ? input.Length : firstSpace;
        if (caret > wordEnd)
            return;
        if (completions.Length == 0)
        {
            if (caret == 0)
                return;
            string prefix = input.Substring(0, caret);
            completions = commands.Where(name => name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)).ToArray();
            if (completions.Length == 0)
                return;
            completionIndex = backwards ? completions.Length - 1 : 0;
        }
        else
            completionIndex = (completionIndex + (backwards ? completions.Length - 1 : 1)) % completions.Length;

        string command = completions[completionIndex];
        input = command + input.Substring(wordEnd);
        caret = command.Length;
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
            configOpen ? "↑↓ 选择 · Enter 切换 · Esc 返回" :
            input.Length > 0 && !input.StartsWith(ChatPrefix, StringComparison.Ordinal) ? "按 Tab 补全命令" : "";
        if (logSelection != null)
            hint = (copyHint.Length > 0 ? copyHint + " · " : "") + "Ctrl+C 复制 · Esc 取消选区";
        string prompt = passwordEditing && cells >= 8 ? "密码> " : "> ";
        int promptWidth = Width(prompt);
        string shown = passwordEditing ? new string('*', input.Length) : input;
        hint = Fit(hint, Math.Max(0, cells - promptWidth - 2));
        int hintWidth = Width(hint);
        int editCells = cells - promptWidth - (hintWidth > 0 ? hintWidth + 1 : 0);
        int start = 0;
        while (start < caret && Width(shown.Substring(start, caret - start)) >= editCells)
            start++;
        string visible = Fit(shown.Substring(start), editCells);
        DrawRow(inputRow, prompt + visible, cells);
        Console.ForegroundColor = ConsoleColor.DarkGray;
        if (input.Length == 0 && !stopping && !configOpen && !passwordEditing)
        {
            Console.SetCursorPosition(2, inputRow);
            const string startupHint = "输入命令，或用「：」广播聊天   /config 配置";
            Console.Write(Fit(Width(startupHint) <= editCells ? startupHint : "「：」广播聊天", editCells));
        }
        if (hintWidth > 0)
        {
            Console.SetCursorPosition(cells - hintWidth, inputRow);
            Console.Write(hint);
        }
        DrawRow(top + height - 1, FormatStatusRow(cells), cells);
        Console.ResetColor();
        Console.SetCursorPosition(promptWidth + Width(shown.Substring(start, caret - start)), inputRow);
        Console.CursorVisible = logSelection == null && (!configOpen || passwordEditing);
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
        return height - FooterRows(height) - ConfigRows(height);
    }

    private static int FooterRows(int height)
    {
        return height >= 5 ? 4 : 2;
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
