#include "mods/modmanager.h"
#include "server/serverchathooks.h"
#include "squirrel/squirrel.h"
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <deque>
#include <future>
#include <limits>
#include <mutex>
#include <string_view>

std::future<long> SyncEastStarDedicatedPassword(std::string password);

namespace
{
constexpr std::string_view chatPrefix = "\xEF\xBC\x9A";
constexpr std::string_view tuiControl = "\x1e" "EASTSTAR-TUI\t";
constexpr double averageSeconds = 5;
std::mutex tuiInputMutex;
std::deque<std::string> tuiInput;
std::atomic<uint64_t> tuiBytesSent = 0;
NET_SendToType originalTuiSendTo = nullptr;
bool tuiRestartArmed = false;
bool tuiRestartReadySent = false;
double tuiRestartNotBefore = 0;
std::future<long> tuiPasswordSync;
bool tuiPasswordDirty = false;
bool tuiPasswordWaiting = false;
double tuiPasswordRetryAt = 0;

void WriteTuiRecord(std::string_view payload)
{
	std::string line(tuiControl);
	line.append(payload).push_back('\n');
	DWORD written = 0;
	WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), line.data(), static_cast<DWORD>(line.size()), &written, nullptr);
}

bool DedicatedTuiEnabled()
{
	return CommandLine()->CheckParm("-eaststar-tui") != nullptr;
}

std::string& TuiPasswordSetting()
{
	static std::string setting = [] {
		const char* value = std::getenv("EASTSTAR_TUI_PASSWORD");
		return std::string(value ? value : "legacy");
	}();
	return setting;
}

std::string ResolveTuiPassword(std::string_view legacy)
{
	const std::string& setting = TuiPasswordSetting();
	if (setting == "legacy")
		return std::string(legacy);
	if (setting == "off")
		return {};
	constexpr std::string_view digits = "0123456789abcdef";
	std::string password;
	for (size_t i = 0; i + 1 < setting.size(); i += 2)
		password.push_back(static_cast<char>(digits.find(setting[i]) * 16 + digits.find(setting[i + 1])));
	return password;
}

void UpdateTuiPassword(double now, const ServerPresence* presence)
{
	if (tuiPasswordSync.valid())
	{
		if (tuiPasswordSync.wait_for(std::chrono::seconds(0)) != std::future_status::ready)
			return;
		long status = 0;
		try { status = tuiPasswordSync.get(); }
		catch (const std::exception&) { }
		if (status != 200)
		{
			if (!tuiPasswordWaiting)
				WriteTuiRecord("password_wait");
			tuiPasswordWaiting = true;
			tuiPasswordRetryAt = now + 5;
			tuiPasswordDirty = true;
		}
		else if (!tuiPasswordDirty)
			WriteTuiRecord("password_synced");
	}
	if (tuiPasswordDirty && presence && now >= tuiPasswordRetryAt)
	{
		try { tuiPasswordSync = SyncEastStarDedicatedPassword(ResolveTuiPassword(presence->m_Password)); }
		catch (const std::system_error&) { tuiPasswordRetryAt = now + 5; }
		if (tuiPasswordSync.valid())
			tuiPasswordDirty = false;
	}
}

int32_t __fastcall CountTuiUplink(
	void* context, SOCKET socket, const void* data, int length, netadr_s* address, __int64 flags, bool encrypt)
{
	const int32_t sent = originalTuiSendTo(context, socket, data, length, address, flags, encrypt);
	if (sent > 0)
		tuiBytesSent.fetch_add(static_cast<uint64_t>(sent), std::memory_order_relaxed);
	return sent;
}

void ReadTuiInput()
{
	const HANDLE input = GetStdHandle(STD_INPUT_HANDLE);
	std::string line;
	char buffer[512];
	DWORD read = 0;
	while (ReadFile(input, buffer, sizeof(buffer), &read, nullptr) && read > 0)
	{
		for (DWORD index = 0; index < read; ++index)
		{
			if (buffer[index] != '\n')
			{
				if (line.size() <= 4096)
					line.push_back(buffer[index]);
				continue;
			}
			if (!line.empty() && line.back() == '\r')
				line.pop_back();
			std::lock_guard lock(tuiInputMutex);
			if (line.size() <= 4096 && tuiInput.size() < 256)
				tuiInput.push_back(std::move(line));
			line.clear();
		}
	}
	std::lock_guard lock(tuiInputMutex);
	tuiInput.emplace_back("quit");
}

void CompleteTuiCommand(std::string_view request, bool active)
{
	const auto split = request.find('\t');
	if (split == std::string_view::npos || split > 11)
		return;
	std::string result = "complete\t";
	result.append(request.substr(0, split));
	const std::string partial(request.substr(split + 1));
	const auto space = partial.find(' ');
	if (active && space != std::string::npos && space > 0 && partial.size() < COMMAND_COMPLETION_ITEM_LENGTH &&
		partial.find_first_of(";\t\r\n") == std::string::npos)
	{
		auto* cmd = g_pCVar->FindCommand(partial.substr(0, space).c_str());
		if (cmd && cmd->m_pCompletionCallback && !cmd->IsFlagSet(FCVAR_HIDDEN | FCVAR_DEVELOPMENTONLY))
		{
			char rows[COMMAND_COMPLETION_MAXITEMS][COMMAND_COMPLETION_ITEM_LENGTH] {};
			const int count = cmd->m_pCompletionCallback(partial.c_str(), rows);
			for (int i = 0; i < count && i < COMMAND_COMPLETION_MAXITEMS; ++i)
			{
				rows[i][COMMAND_COMPLETION_ITEM_LENGTH - 1] = '\0';
				const std::string_view row(rows[i]);
				if (!row.empty() && row.find_first_of("\t\r\n;") == std::string_view::npos)
					result.append("\t").append(row);
			}
		}
	}
	WriteTuiRecord(result);
}

void DispatchTuiInput(bool active)
{
	std::deque<std::string> pending;
	{
		std::lock_guard lock(tuiInputMutex);
		pending.swap(tuiInput);
	}
	for (auto& line : pending)
	{
		if (line.starts_with(tuiControl))
		{
			const auto command = std::string_view(line).substr(tuiControl.size());
			if (command.starts_with("complete\t"))
				CompleteTuiCommand(command.substr(9), active);
			else if (command == "restart_arm")
				tuiRestartArmed = true;
			else if (command == "restart_cancel")
			{
				tuiRestartArmed = tuiRestartReadySent = false;
				tuiRestartNotBefore = 0;
			}
			else if (command.starts_with("password\t"))
			{
				const auto setting = command.substr(9);
				if (setting == "off" || setting == "legacy" || (!setting.empty() && setting.size() <= 256 &&
					setting.size() % 2 == 0 && setting.find_first_not_of("0123456789abcdef") == std::string_view::npos))
				{
					TuiPasswordSetting() = setting;
					tuiPasswordDirty = true;
					tuiPasswordWaiting = false;
					tuiPasswordRetryAt = 0;
				}
			}
		}
		else if (line.starts_with(chatPrefix))
		{
			const std::string_view message = std::string_view(line).substr(chatPrefix.size());
			if (!active || message.empty() || message.size() > 254)
			{
				spdlog::warn("Server chat requires an active match and 1-254 UTF-8 bytes.");
				continue;
			}
			ChatBroadcastMessage(-1, -1, line.c_str() + chatPrefix.size(), false, false, CustomMessageType::Chat);
		}
		else if (!line.empty())
		{
			line += '\n';
			Cbuf_AddText(Cbuf_GetCurrentPlayer(), line.c_str(), cmd_source_t::kCommandSrcCode);
		}
	}
}

// Report what Northstar actually loaded, including version-specific enabledmods.json choices.
void SendTuiServerMods()
{
	static std::string lastRecord;
	std::string record = "server_mods";
	if (g_pModManager)
	{
		for (const Mod& mod : g_pModManager->m_LoadedMods)
		{
			if (mod.m_bEnabled && mod.Name.starts_with("EastStar.") && mod.Name.find_first_of("\t\r\n") == std::string::npos)
				record.append("\t").append(mod.Name);
		}
	}
	if (record != lastRecord)
	{
		WriteTuiRecord(record);
		lastRecord = record;
	}
}

void PrintTuiCommands()
{
	std::string names;
	auto* iterator = g_pCVar->FactoryInternalIterator();
	for (iterator->SetFirst(); iterator->IsValid(); iterator->Next())
	{
		const auto* command = iterator->Get();
		if (!command->IsFlagSet(FCVAR_HIDDEN) && !command->IsFlagSet(FCVAR_DEVELOPMENTONLY))
		{
			names.push_back(' ');
			names += command->m_pszName;
		}
	}
	delete iterator;
	WriteTuiRecord("completion_ready");
	WriteTuiRecord("commands\t" + names);
}

int CountDedicatedHumanPlayers()
{
	if (!g_pClientArray || !g_pGlobals)
		return 0;
	int count = 0;
	for (int i = 0; i < g_pGlobals->m_nMaxClients; i++)
	{
		const auto& client = g_pClientArray[i];
		if (!client.m_bFakePlayer && client.m_Signon >= eSignonState::CONNECTED)
			count++;
	}
	return count;
}

void UpdateDedicatedTui(double now)
{
	static double lastSample = 0;
	static uint32_t lastTick = 0;
	static uint64_t lastBytes = 0;
	static std::string lastMap;
	static std::string lastRoomMap;
	static int lastHumanCount = -1;
	struct TickSample { double time; uint32_t ticks; };
	static std::deque<TickSample> samples;
	const auto* presence = g_pServerPresence->GetActivePresence();
	const bool active = presence && *g_pServerState == server_state_t::ss_active;
	DispatchTuiInput(active);
	UpdateTuiPassword(now, active ? presence : nullptr);
	if (!active)
	{
		if (lastSample != 0)
		{
			WriteTuiRecord("idle");
			lastSample = 0;
			lastRoomMap.clear();
			lastHumanCount = -1;
			samples.clear();
		}
		return;
	}
	const uint32_t tick = g_pGlobals->m_nTickCount;
	const uint64_t bytes = tuiBytesSent.load(std::memory_order_relaxed);
	if (lastSample == 0 || tick < lastTick || lastMap != presence->m_MapName)
	{
		if (lastSample != 0)
			WriteTuiRecord("idle");
		if (!tuiRestartReadySent && !lastMap.empty() && lastMap != presence->m_MapName)
			tuiRestartNotBefore = 0;
		samples.clear();
		lastSample = now;
		lastTick = tick;
		lastBytes = bytes;
		lastMap = presence->m_MapName;
		SendTuiServerMods();
		PrintTuiCommands();
		WriteTuiRecord(fmt::format("password_state\t{}\t{}", ResolveTuiPassword(presence->m_Password).empty() ? 0 : 1,
			*presence->m_Password ? 1 : 0));
		const int humanCount = CountDedicatedHumanPlayers();
		lastRoomMap = presence->m_MapName;
		lastHumanCount = humanCount;
		WriteTuiRecord(fmt::format("room\t{}\t{}", lastRoomMap, lastHumanCount));
		return;
	}
	const int humanCount = CountDedicatedHumanPlayers();
	if (lastRoomMap != presence->m_MapName || humanCount != lastHumanCount)
	{
		lastRoomMap = presence->m_MapName;
		lastHumanCount = humanCount;
		WriteTuiRecord(fmt::format("room\t{}\t{}", lastRoomMap, lastHumanCount));
	}
	const double elapsed = now - lastSample;
	if (elapsed < 2.0)
		return;
	SendTuiServerMods();
	const auto* mode = g_pCVar->FindVar("mp_gamemode");
	const auto* interval = g_pCVar->FindVar("base_tickinterval_mp");
	const double tickInterval = interval ? interval->GetFloat() : 0;
	std::string average = "-";
	const int statusPlayerCount = presence->m_iPlayerCount > humanCount ? presence->m_iPlayerCount : humanCount;
	if (statusPlayerCount > 0)
	{
		samples.push_back({ now, tick });
		const double windowStart = now - averageSeconds;
		while (samples.size() > 1 && samples[1].time <= windowStart)
			samples.pop_front();
		if (samples.size() > 1 && samples.front().time <= windowStart)
		{
			const auto& before = samples[0];
			const auto& after = samples[1];
			const double startTicks = before.ticks + (after.ticks - before.ticks) *
				(windowStart - before.time) / (after.time - before.time);
			average = fmt::format("{:.6f}", (tick - startTicks) / averageSeconds);
		}
	}
	else
	{
		samples.clear();
	}
	WriteTuiRecord(fmt::format("status\t{}\t{}\t{}\t{}\t{:.6f}\t{:.3f}",
		mode && *mode->GetString() ? mode->GetString() : presence->m_PlaylistName,
		statusPlayerCount, presence->m_iMaxPlayers, average, tickInterval > 0 ? 1.0 / tickInterval : 0.0,
		(bytes - lastBytes) * 8.0 / elapsed / 1000000.0));
	lastSample = now;
	lastTick = tick;
	lastBytes = bytes;
}
}

std::string EastStarDedicatedPassword(std::string_view legacy)
{
	return IsDedicatedServer() && DedicatedTuiEnabled() ? ResolveTuiPassword(legacy) : std::string(legacy);
}

ADD_SQFUNC("string", NSEastStarSwapBalanceRanks, "string ranks", "", ScriptContext::SERVER)
{
	// The server VM is recreated between maps. Keep only the last completed match in memory.
	static std::string previous;
	auto* squirrel = g_pSquirrel[context];
	std::string ranks = squirrel->getstring(sqvm, 1);
	if (IsDedicatedServer() && ranks.size() <= 4096)
		previous.swap(ranks);
	else
		ranks.clear();
	squirrel->pushstring(sqvm, ranks.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarTuiMatchClock, "float elapsed, float duration", "", ScriptContext::SERVER)
{
	if (!DedicatedTuiEnabled())
		return SQRESULT_NULL;

	const double elapsed = g_pSquirrel[context]->getfloat(sqvm, 1);
	const double duration = g_pSquirrel[context]->getfloat(sqvm, 2);
	static int lastElapsed = 0;
	static int lastDuration = 0;
	int durationSeconds = 0;
	int elapsedSeconds = 0;
	if (std::isfinite(elapsed) && duration >= 1 && duration < (std::numeric_limits<int>::max)())
	{
		durationSeconds = static_cast<int>(std::lround(duration));
		elapsedSeconds = static_cast<int>(std::clamp(elapsed, 0.0, duration));
	}
	if (elapsedSeconds != lastElapsed || durationSeconds != lastDuration)
	{
		WriteTuiRecord(fmt::format("progress\t{}\t{}", elapsedSeconds, durationSeconds));
		lastElapsed = elapsedSeconds;
		lastDuration = durationSeconds;
	}
	return SQRESULT_NULL;
}

ADD_SQFUNC("int", NSEastStarMeasureTps, "", "", ScriptContext::SERVER)
{
	static double lastTime = 0;
	static uint32_t lastTick = 0;
	int tenths = -1;
	if (IsDedicatedServer() && EastStarEnabled() && g_pGlobals && g_pServerState && *g_pServerState == server_state_t::ss_active)
	{
		const double now = Plat_FloatTime();
		const uint32_t tick = g_pGlobals->m_nTickCount;
		const double elapsed = now - lastTime;
		if (lastTime > 0 && elapsed >= 0.1 && tick >= lastTick)
		{
			const double rate = (tick - lastTick) / elapsed;
			if (rate <= 1000.0)
				tenths = static_cast<int>(std::lround(rate * 10));
		}
		lastTime = now;
		lastTick = tick;
	}
	else
		lastTime = 0;

	g_pSquirrel[context]->pushinteger(sqvm, tenths);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarRestartArmed, "", "", ScriptContext::SERVER)
{
	g_pSquirrel[context]->pushbool(sqvm, tuiRestartArmed);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarRestartBeginWarning, "int seconds", "", ScriptContext::SERVER)
{
	const bool show = tuiRestartArmed && tuiRestartNotBefore == 0;
	if (show)
	{
		const int seconds = g_pSquirrel[context]->getinteger(sqvm, 1);
		tuiRestartNotBefore = Plat_FloatTime() + seconds;
	}
	g_pSquirrel[context]->pushbool(sqvm, show);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarRestartMatchSettled, "", "", ScriptContext::SERVER)
{
	if (tuiRestartArmed && !tuiRestartReadySent && tuiRestartNotBefore > 0 && Plat_FloatTime() >= tuiRestartNotBefore)
	{
		tuiRestartReadySent = true;
		WriteTuiRecord("restart_ready");
	}
	return SQRESULT_NULL;
}

ADD_SQFUNC("bool", NSEastStarRestartWaitingForWarning, "", "", ScriptContext::SERVER)
{
	g_pSquirrel[context]->pushbool(sqvm, tuiRestartArmed && Plat_FloatTime() < tuiRestartNotBefore);
	return SQRESULT_NOTNULL;
}
