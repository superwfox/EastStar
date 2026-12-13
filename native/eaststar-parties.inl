#include <mutex>
#include <algorithm>
#include <unordered_map>
#include <chrono>

namespace
{
std::mutex partyMutex;
std::unordered_map<std::string, std::string> parties;
using PresenceFn = int64_t (*)(int64_t, unsigned, const unsigned char*);
using JoinRoomFn = int64_t (*)(const char*);
PresenceFn originalPresence = nullptr;
JoinRoomFn originalRoom = nullptr;
bool partyReady = false;

bool ValidParty(std::string_view room)
{
	return room.size() > 5 && room.size() < 128 && room.starts_with("p_PC_") &&
		std::all_of(room.begin(), room.end(), [](unsigned char c) { return c >= 33 && c <= 126; });
}

// Origin owns these buffers. A missing presence clears the entry, an unreadable snapshot does not.
bool CopyPresence(const unsigned char* record, int64_t& uid, char (&room)[128])
{
	auto read = [](const void* src, auto& dst) {
		return ReadProcessMemory(GetCurrentProcess(), src, &dst, sizeof(dst), nullptr) != FALSE;
	};
	const unsigned char* game = nullptr;
	const char* value = nullptr;
	if (!read(record, uid) || !read(record + 0x30, game)) return false;
	if (!game) return true;
	if (!read(game + 0x20, value)) return false;
	if (!value) return true;
	for (size_t i = 0; i < sizeof(room); ++i)
		if (!read(value + i, room[i])) return false;
		else if (!room[i]) return true;
	return false;
}

int64_t CaptureParty(int64_t user, unsigned state, const unsigned char* record)
{
	int64_t uid = 0;
	char room[128]{};
	bool copied = record && CopyPresence(record, uid, room);
	bool valid = copied && ValidParty(room);
	{
		std::lock_guard guard(partyMutex);
		auto key = std::to_string(uid);
		auto old = parties.find(key);
		bool changed = valid ? (old == parties.end() || old->second != room) : copied && old != parties.end();
		static unsigned samples = 0;
		if (samples < 12 || (changed && samples < 100))
		{
			++samples;
			spdlog::info("[EastStar friends] presence arg={} uid={} prefix={} length={} accepted={}", user, uid,
				!copied ? "unreadable" : !strncmp(room, "p_PC_", 5) ? "p_PC_" : "other", copied ? strlen(room) : 0, valid);
		}
		if (uid > 0 && copied)
		{
			if (valid) parties[key] = room;
			else parties.erase(key);
		}
	}
	return originalPresence(user, state, record);
}

int64_t EnterOfficialRoom(const char* room)
{
	PrepareEastStarOfficialConnection();
	return originalRoom(room);
}

template<class T, size_t N>
bool CheckedPartyHook(void* address, const unsigned char (&signature)[N], T detour, T& original)
{
	unsigned char bytes[N]{};
	if (!ReadProcessMemory(GetCurrentProcess(), address, bytes, N, nullptr) ||
		memcmp(bytes, signature, N) || MH_CreateHook(address, reinterpret_cast<void*>(detour),
		reinterpret_cast<void**>(&original)) != MH_OK || MH_EnableHook(address) != MH_OK)
		return false;
	return true;
}

void InstallPartyHooks(CModule module)
{
	const unsigned char join[] = {0x40,0x57,0x48,0x83,0xec,0x20,0x48,0x8b,0xf9,0xe8,0x22,0x77,0xe8,0xff};
	const unsigned char presence[] = {0x48,0x89,0x5c,0x24,0x08,0x48,0x89,0x74,0x24,0x10,0x57,0x48,0x83,0xec,0x70};
	bool j = CheckedPartyHook(module.Offset(0x187C70).RCast<void*>(), join, EnterOfficialRoom, originalRoom);
	bool p = CheckedPartyHook(module.Offset(0x185AE0).RCast<void*>(), presence, CaptureParty, originalPresence);
	partyReady = j && p;
	if (partyReady) spdlog::info("[EastStar friends] Engine presence and party hooks ready");
	else spdlog::warn("[EastStar friends] Party support unavailable: presence={}, join={}", p, j);
}

struct PendingFriendJoin
{
	int kind = 0;
	std::string target;
	std::chrono::steady_clock::time_point expires;
};
PendingFriendJoin pendingFriend;
void ExpireFriend()
{
	if (std::chrono::steady_clock::now() >= pendingFriend.expires) pendingFriend = {};
}
}

ADD_SQFUNC("table<string, string>", NSEastStarGetOfficialFriendParties, "", "", ScriptContext::UI)
{
	auto* vm = g_pSquirrel[context];
	vm->newtable(sqvm);
	if (partyReady)
	{
		std::lock_guard guard(partyMutex);
		for (const auto& [id, room] : parties)
		{
			vm->pushstring(sqvm, id.c_str(), -1);
			vm->pushstring(sqvm, room.c_str(), -1);
			vm->newslot(sqvm, -3, false);
		}
	}
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarJoinOfficialParty, "string roomId", "", ScriptContext::UI)
{
	std::string room = g_pSquirrel[context]->getstring(sqvm, 1);
	bool allowed = false;
	if (!partyReady)
		spdlog::warn("[EastStar friends] Join rejected: party hooks unavailable");
	else if (!ValidParty(room))
		spdlog::warn("[EastStar friends] Join rejected: invalid room identifier (length={})", room.size());
	else if (!g_pVanillaCompatibility || !g_pVanillaCompatibility->GetVanillaCompatibility())
		spdlog::warn("[EastStar friends] Join rejected: official mode not active");
	else
	{
		std::lock_guard guard(partyMutex);
		for (const auto& entry : parties)
			if (entry.second == room) { allowed = true; break; }
		if (!allowed) spdlog::warn("[EastStar friends] Join rejected: room absent from current friend presence cache");
	}
	if (allowed) EnterOfficialRoom(room.c_str());
	g_pSquirrel[context]->pushbool(sqvm, allowed);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarSetPendingFriendJoin, "int kind, string targetId", "", ScriptContext::UI)
{
	int kind = static_cast<int>(g_pSquirrel[context]->getinteger(sqvm, 1));
	std::string id = g_pSquirrel[context]->getstring(sqvm, 2);
	pendingFriend = {};
	if ((kind == 1 && ValidParty(id)) || (kind == 2 && id.size() == 32 && id.find_first_not_of("0123456789abcdef") == id.npos))
		pendingFriend = {kind, id, std::chrono::steady_clock::now() + std::chrono::seconds(40)};
	return SQRESULT_NULL;
}
ADD_SQFUNC("void", NSEastStarClearPendingFriendJoin, "", "", ScriptContext::UI)
{
	pendingFriend = {};
	return SQRESULT_NULL;
}
ADD_SQFUNC("int", NSEastStarGetPendingFriendJoinKind, "", "", ScriptContext::UI)
{
	ExpireFriend();
	g_pSquirrel[context]->pushinteger(sqvm, pendingFriend.kind);
	return SQRESULT_NOTNULL;
}
ADD_SQFUNC("string", NSEastStarGetPendingFriendJoinTarget, "", "", ScriptContext::UI)
{
	ExpireFriend();
	g_pSquirrel[context]->pushstring(sqvm, pendingFriend.target.c_str(), -1);
	return SQRESULT_NOTNULL;
}
