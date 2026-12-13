// Included by masterserver.cpp to share the existing curl and engine interfaces.
#include "config/profile.h"
#include "core/vanilla.h"
#include <algorithm>
#include <atomic>
#include <bcrypt.h>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>
#include <thread>
#include <tuple>
#include <unordered_map>

namespace
{
constexpr std::string_view EastStarHex = "0123456789abcdef";

bool IsHex(std::string_view value, size_t length)
{
	return value.size() == length && value.find_first_not_of(EastStarHex) == std::string_view::npos;
}

std::string EastStarRandomId()
{
	unsigned char bytes[16];
	if (BCryptGenRandom(nullptr, bytes, sizeof(bytes), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0)
		return {};
	std::string id;
	for (unsigned char byte : bytes)
	{
		id += EastStarHex[byte >> 4];
		id += EastStarHex[byte & 15];
	}
	return id;
}

std::string EastStarEnv(const char* name)
{
	const char* value = std::getenv(name);
	return value ? value : "";
}

std::mutex eastStarRunMutex;
std::string eastStarBootId;
std::string eastStarSigningKey;
std::mutex eastStarJoinMutex;
std::unordered_map<std::string, time_t> eastStarJoinsInFlight;

struct EastStarHeaders
{
	curl_slist* values = nullptr;

	~EastStarHeaders() { curl_slist_free_all(values); }

	void Add(const std::string& header)
	{
		if (curl_slist* updated = curl_slist_append(values, header.c_str()))
			values = updated;
	}

	bool Server(CURL* curl, const std::string& boot)
	{
		const std::string id = EastStarEnv("EASTSTAR_SERVER_ID");
		const std::string key = EastStarEnv("EASTSTAR_SERVER_KEY");
		if (!IsHex(id, 32) || !IsHex(key, 64) || !IsHex(boot, 32))
			return false;
		Add("Authorization: Bearer " + key);
		Add("X-EastStar-Server: " + id);
		Add("X-EastStar-Boot: " + boot);
		curl_easy_setopt(curl, CURLOPT_HTTPHEADER, values);
		return true;
	}
};

struct EastStarResponse
{
	long status = 0;
	CURLcode curlCode = CURLE_OK;
	std::string body;
};

EastStarResponse EastStarRequest(const std::string& url, const char* method, const std::string& boot = {},
	const std::string& playerToken = {}, const std::string* pdata = nullptr, long timeoutMs = 2500L, const std::string* json = nullptr)
{
	EastStarResponse response;
	if (!url.starts_with("https://"))
	{
		response.curlCode = CURLE_UNSUPPORTED_PROTOCOL;
		return response;
	}
	CURL* curl = curl_easy_init();
	if (!curl)
	{
		response.curlCode = CURLE_FAILED_INIT;
		return response;
	}
	EastStarHeaders headers;
	curl_mime* mime = nullptr;
	ScopeGuard cleanup([&]
	{
		curl_easy_cleanup(curl);
		if (mime) curl_mime_free(mime);
	});
	if (!boot.empty() && !headers.Server(curl, boot))
	{
		response.curlCode = CURLE_BAD_FUNCTION_ARGUMENT;
		return response;
	}
	if (!playerToken.empty())
	{
		headers.Add("Authorization: Bearer " + playerToken);
		curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers.values);
	}
	SetCommonHttpClientOptions(curl);
	curl_easy_setopt(curl, CURLOPT_TIMEOUT_MS, timeoutMs);
	curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, method);
	curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
	curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, CurlWriteToStringBufferCallback);
	curl_easy_setopt(curl, CURLOPT_WRITEDATA, &response.body);
	if (json)
	{
		curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L);
		headers.Add("Content-Type: application/json");
		curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers.values);
		curl_easy_setopt(curl, CURLOPT_POSTFIELDS, json->data());
		curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, static_cast<long>(json->size()));
	}
	if (pdata)
	{
		mime = curl_mime_init(curl);
		curl_mimepart* part = curl_mime_addpart(mime);
		if (!part)
		{
			response.curlCode = CURLE_OUT_OF_MEMORY;
			return response;
		}
		curl_mime_name(part, "pdata");
		curl_mime_filename(part, "file.pdata");
		curl_mime_type(part, "application/octet-stream");
		curl_mime_data(part, pdata->data(), pdata->size());
		curl_easy_setopt(curl, CURLOPT_MIMEPOST, mime);
	}
	response.curlCode = curl_easy_perform(curl);
	if (response.curlCode == CURLE_OK)
		response.curlCode = curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &response.status);
	return response;
}

using EastStarJoinClock = std::chrono::steady_clock;
constexpr auto EastStarServerPreparationBudget = 12s;
constexpr long EastStarReadyTimeoutMs = 4000L;

long EastStarTimeoutBefore(EastStarJoinClock::time_point deadline, long maximumMs)
{
	const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - EastStarJoinClock::now());
	return remaining > 0ms ? static_cast<long>(std::min(remaining, std::chrono::milliseconds(maximumMs)).count()) : 0L;
}

std::string EastStarJoinHttpResult(const EastStarResponse& response)
{
	if (response.status == 0)
		return fmt::format("HTTP 0 (curl={}: {})", static_cast<int>(response.curlCode), curl_easy_strerror(response.curlCode));
	return fmt::format("HTTP {}", response.status);
}

EastStarResponse EastStarRequestJoinStage(const std::string& url, const char* method, const std::string& boot,
	long maximumMs, EastStarJoinClock::time_point deadline)
{
	constexpr int maxAttempts = 3;
	constexpr auto retryDelay = 350ms;
	EastStarResponse response {.curlCode = CURLE_OPERATION_TIMEDOUT};
	for (int attempt = 1; attempt <= maxAttempts; ++attempt)
	{
		const long timeoutMs = EastStarTimeoutBefore(deadline, maximumMs);
		if (!timeoutMs)
			break;
		response = EastStarRequest(url, method, boot, {}, nullptr, timeoutMs);
		const bool retryable = response.status == 0 || response.status == 429 || response.status >= 500;
		if (!retryable || attempt == maxAttempts || EastStarJoinClock::now() + retryDelay >= deadline)
			break;
		spdlog::debug("[EastStar join] {} attempt {} failed, retrying: {}", method, attempt, EastStarJoinHttpResult(response));
		std::this_thread::sleep_for(retryDelay);
	}
	return response;
}

const char* ReadEastStarTitle(const rapidjson_document& body)
{
	if (!body.IsObject() || !body.HasMember("title") || !body["title"].IsString())
		return "";
	const auto& title = body["title"];
	const std::string_view bytes(title.GetString(), title.GetStringLength());
	if (bytes.size() > 15 || std::any_of(bytes.begin(), bytes.end(), [](unsigned char byte) { return byte < 32 || byte == 127; }))
		return "";
	return title.GetString();
}

std::future<EastStarResponse> eastStarTitleRequest;

ADD_SQFUNC("bool", NSEastStarRequestTitle, "bool save, string title", "", ScriptContext::UI)
{
	auto* squirrel = g_pSquirrel[context];
	const bool save = squirrel->getbool(sqvm, 1);
	const std::string title = squirrel->getstring(sqvm, 2);
	if (eastStarTitleRequest.valid() && eastStarTitleRequest.wait_for(0ms) == std::future_status::ready)
		eastStarTitleRequest = {};
	const bool allowed = EastStarEnabled() && !g_pVanillaCompatibility->GetVanillaCompatibility() &&
		g_pLocalPlayerUserID && *g_pLocalPlayerUserID && g_pMasterServerManager &&
		IsHex(g_pMasterServerManager->m_sOwnClientAuthToken, 32) &&
		!eastStarTitleRequest.valid() && title.size() <= 15;
	if (!allowed)
	{
		squirrel->pushbool(sqvm, false);
		return SQRESULT_NOTNULL;
	}
	const auto url = fmt::format("{}/client/title?id={}", Cvar_ns_masterserver_hostname->GetString(), g_pLocalPlayerUserID);
	const std::string token = g_pMasterServerManager->m_sOwnClientAuthToken;
	try
	{
		eastStarTitleRequest = std::async(std::launch::async, [url, token, save, title] {
			if (!save)
				return EastStarRequest(url, "GET", {}, token);
			rapidjson::StringBuffer body;
			rapidjson::Writer<rapidjson::StringBuffer> writer(body);
			writer.StartObject();
			writer.Key("title");
			writer.String(title.data(), static_cast<rapidjson::SizeType>(title.size()));
			writer.EndObject();
			const std::string json(body.GetString(), body.GetSize());
			return EastStarRequest(url, "POST", {}, token, nullptr, 5000L, &json);
		});
	}
	catch (const std::system_error&) {}
	squirrel->pushbool(sqvm, eastStarTitleRequest.valid());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarPollTitle, "", "", ScriptContext::UI)
{
	std::string result;
	if (eastStarTitleRequest.valid() && eastStarTitleRequest.wait_for(0ms) == std::future_status::ready)
	{
		result = "error";
		try
		{
			const auto response = eastStarTitleRequest.get();
			rapidjson_document body;
			body.Parse(response.body.c_str());
			if (response.status == 200 && body.IsObject() && body.HasMember("title") && body["title"].IsString())
				result = std::string("ok:") + ReadEastStarTitle(body);
		}
		catch (const std::exception&) {}
	}
	g_pSquirrel[context]->pushstring(sqvm, result.c_str());
	return SQRESULT_NOTNULL;
}

// Use the engine's ordinary connectionless transport for the Pages-signed notice.
bool SendEastStarPreparation(const RemoteServerConnectionInfo& info, std::string_view signature, std::string_view payload)
{
	if (!IsHex(signature, 64) || payload.empty() || payload.size() > 512 || info.ip.S_un.S_addr == INADDR_NONE || !info.port)
		return false;
	netadr_t address{};
	address.type = NA_IP;
	address.ip[10] = address.ip[11] = 0xff;
	std::memcpy(address.ip + 12, &info.ip, 4);
	address.port = htons(info.port);

	std::string message("\xff\xff\xff\xff" "Tsigreq1\0", 13);
	for (size_t i = 0; i < signature.size(); i += 2)
		message.push_back(static_cast<char>(16 * EastStarHex.find(signature[i]) + EastStarHex.find(signature[i + 1])));
	message.append(payload);
	const SOCKET sock = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP);
	if (sock == INVALID_SOCKET)
		return false;
	ScopeGuard closeSocket([&] { closesocket(sock); });
	const DWORD ipv6Only = 0;
	if (setsockopt(sock, IPPROTO_IPV6, IPV6_V6ONLY, reinterpret_cast<const char*>(&ipv6Only), sizeof(ipv6Only)) != 0)
		return false;
	return NET_SendTo(nullptr, sock, message.data(), static_cast<int>(message.size()), &address, 0, true) > 0;
}

bool AwaitEastStarPreparation(const std::string& base, const std::string& uid, const std::string& playerToken,
	const RemoteServerConnectionInfo& info, const rapidjson_document::ValueType& notice, std::string& failure)
{
	if (!notice.IsObject() || !notice.HasMember("signature") || !notice["signature"].IsString() ||
		!notice.HasMember("payload") || !notice["payload"].IsString() || !IsHex(info.authToken, 31))
		return false;
	const std::string url = fmt::format("{}/client/join_status?id={}&ticket={}", base, uid, info.authToken);
	const std::string_view signature = notice["signature"].GetString();
	const std::string_view payload = notice["payload"].GetString();
	const auto deadline = EastStarJoinClock::now() + 15s;
	if (!SendEastStarPreparation(info, signature, payload))
	{
		failure = "Could not send an EastStar join request to the game server.";
		return false;
	}

	// Resend on schedule even if a join_status HTTP request is still waiting.
	std::condition_variable_any resendWake;
	std::mutex resendMutex;
	std::jthread resend([&](std::stop_token stop)
	{
		std::unique_lock lock(resendMutex);
		for (auto next = EastStarJoinClock::now() + 2s; next < deadline; next += 2s)
		{
			resendWake.wait_until(lock, stop, next, [] { return false; });
			if (stop.stop_requested() || EastStarJoinClock::now() >= deadline)
				return;
			SendEastStarPreparation(info, signature, payload);
		}
	});

	for (auto nextPoll = EastStarJoinClock::now() + 500ms; nextPoll < deadline; nextPoll = EastStarJoinClock::now() + 500ms)
	{
		std::this_thread::sleep_until(nextPoll);
		const long timeoutMs = EastStarTimeoutBefore(deadline, 4000L);
		if (!timeoutMs)
			break;
		const auto response = EastStarRequest(url, "POST", {}, playerToken, nullptr, timeoutMs);
		if (response.status != 200)
			continue;
		rapidjson_document body;
		body.Parse(response.body.c_str());
		if (!body.IsObject() || !body.HasMember("state") || !body["state"].IsString())
			continue;
		const std::string_view state = body["state"].GetString();
		if (state == "ready")
			return true;
		if (state == "rejected" || state == "closed")
		{
			failure = body.HasMember("reason") && body["reason"].IsString() && body["reason"].GetStringLength() ?
				body["reason"].GetString() : "The game server rejected the join request.";
			return false;
		}
	}
	failure = "The game server did not confirm your EastStar join request.";
	return false;
}

std::filesystem::path EastStarOutbox()
{
	return std::filesystem::path(GetNorthstarPrefix()) / "eaststar-saves" / EastStarEnv("EASTSTAR_SERVER_ID");
}

bool SaveToEastStarOutbox(const std::string& boot, const char* uid, const std::string& session, uint64_t seq,
	bool finalSave, const char* data, size_t size)
{
	static const std::regex uidPattern("[1-9][0-9]{0,19}");
	if (!IsHex(EastStarEnv("EASTSTAR_SERVER_ID"), 32) || !IsHex(boot, 32) || !IsHex(session, 31) ||
		!std::regex_match(uid, uidPattern) || !size || size > PERSISTENCE_MAX_SIZE)
		return false;
	const auto dir = EastStarOutbox();
	std::error_code error;
	std::filesystem::create_directories(dir, error);
	if (error)
		return false;
	const auto path = dir / fmt::format("{}.{}.{}.{}.{}.pending", boot, uid, session, seq, finalSave ? 1 : 0);
	auto temporary = path;
	temporary += ".tmp";
	std::ofstream file(temporary, std::ios::binary | std::ios::trunc);
	file.write(data, size);
	file.close();
	if (!file)
		return false;
	std::filesystem::rename(temporary, path, error);
	return !error;
}

bool FlushEastStarOutbox(const std::string& base, const std::string& currentBoot = {})
{
	static const std::regex name("([a-f0-9]{32})\\.([1-9][0-9]{0,19})\\.([a-f0-9]{31})\\.([1-9][0-9]{0,15})\\.([01])\\.pending");
	const auto directory = EastStarOutbox();
	std::error_code error;
	if (!std::filesystem::exists(directory, error))
		return !error;
	std::filesystem::directory_iterator files(directory, error);
	if (error)
		return false;
	struct PendingSave
	{
		std::filesystem::path path;
		std::string boot, uid, session;
		uint64_t sequence;
		bool finalSave;
	};
	std::vector<PendingSave> pending;
	for (auto it = files; it != std::filesystem::directory_iterator(); it.increment(error))
	{
		if (error) return false;
		const auto filename = it->path().filename().string();
		std::smatch fields;
		if (!std::regex_match(filename, fields, name) || !it->is_regular_file(error) || it->is_symlink(error))
			continue;
		pending.push_back({it->path(), fields[1].str(), fields[2].str(), fields[3].str(), std::stoull(fields[4].str()), fields[5].str() == "1"});
	}
	if (error) return false;
	std::sort(pending.begin(), pending.end(), [](const PendingSave& a, const PendingSave& b)
	{
		return std::tie(a.boot, a.session, a.sequence) < std::tie(b.boot, b.session, b.sequence);
	});
	const auto deadline = std::chrono::steady_clock::now() + 4s;
	for (const auto& entry : pending)
	{
		if (std::chrono::steady_clock::now() >= deadline) return false;
		const auto size = std::filesystem::file_size(entry.path, error);
		if (error || size == 0 || size > PERSISTENCE_MAX_SIZE)
			return false;
		std::ifstream file(entry.path, std::ios::binary);
		const std::string data((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
		file.close();
		if (data.size() != size)
			return false;
		const auto response = EastStarRequest(fmt::format("{}/accounts/write_persistence?id={}&serverId={}&session={}&seq={}&final={}",
			base, entry.uid, EastStarEnv("EASTSTAR_SERVER_ID"), entry.session, entry.sequence, entry.finalSave ? 1 : 0),
			"POST", entry.boot, {}, &data);
		if (response.status == 200)
			std::filesystem::remove(entry.path, error);
		else if (response.status == 409 || response.status == 400 ||
			(response.status == 403 && !currentBoot.empty() && entry.boot != currentBoot))
		{
			auto rejected = entry.path;
			rejected.replace_extension(".rejected");
			std::filesystem::rename(entry.path, rejected, error);
			spdlog::warn("EastStar retained a rejected save for manual recovery.");
		}
		else
			return false;
		if (error)
			return false;
	}
	return true;
}

std::future<bool> eastStarOutboxTask;
bool eastStarOutboxPending = false;
bool eastStarOutboxSaving = false;
std::chrono::steady_clock::time_point eastStarNextFlush;

void ServiceEastStarHeartbeat(const std::string& base, const std::string& boot)
{
	static std::future<void> request;
	static std::chrono::steady_clock::time_point nextBeat;
	const auto currentTime = std::chrono::steady_clock::now();
	if (currentTime < nextBeat || (request.valid() && request.wait_for(0ms) != std::future_status::ready))
		return;
	nextBeat = currentTime + 60s;
	try
	{
		request = std::async(std::launch::async, [base, boot] {
			const std::string body = "{}";
			const auto response = EastStarRequest(base + "/server/heartbeat", "POST", boot, {}, nullptr, 2500L, &body);
			if (response.status < 200 || response.status >= 300)
				spdlog::warn("[EastStar] Fallback HTTP heartbeat failed (HTTP {}).", response.status);
		});
	}
	catch (const std::system_error& error)
	{
		spdlog::warn("Could not start EastStar heartbeat: {}", error.what());
	}
}

struct EastStarLiveState
{
	bool valid = false;
	int playerCount = 0;
	int maxPlayers = 1;
	std::string map;
	std::string playlist;

	bool operator==(const EastStarLiveState& other) const = default;
};

std::mutex eastStarWsMutex;
std::string eastStarWsBase;
std::string eastStarWsBoot;
EastStarLiveState eastStarWsDesiredState;
std::atomic<bool> eastStarWsRunning = false;
std::atomic<bool> eastStarWsStop = false;
std::atomic<bool> eastStarWsConnected = false;
std::atomic<int64_t> eastStarWsLastAckSec{ 0 };
std::atomic<bool> eastStarWsFallbackLogged = false;

struct EastStarWsThreadGuard
{
	std::thread thread;

	~EastStarWsThreadGuard()
	{
		eastStarWsStop = true;
		if (thread.joinable())
		{
			const HANDLE handle = static_cast<HANDLE>(thread.native_handle());
			if (handle && WaitForSingleObject(handle, 2000) == WAIT_OBJECT_0)
				thread.join();
			else
				thread.detach();
		}
	}
};

EastStarWsThreadGuard eastStarWsThread;

int64_t EastStarSteadyNowSec()
{
	const int64_t sec = std::chrono::duration_cast<std::chrono::seconds>(
		std::chrono::steady_clock::now().time_since_epoch()).count();
	return sec > 0 ? sec : 1;
}

std::mutex eastStarKickMutex;
std::deque<std::string> eastStarPendingKicks;

std::string EastStarSanitizeField(std::string_view input, size_t maxBytes)
{
	std::string out;
	out.reserve(std::min(input.size(), maxBytes));
	size_t i = 0;
	while (i < input.size())
	{
		const unsigned char lead = static_cast<unsigned char>(input[i]);
		if (lead < 32 || lead == 127)
		{
			++i;
			continue;
		}
		size_t seqLen = 1;
		if ((lead & 0x80) == 0)
			seqLen = 1;
		else if ((lead & 0xE0) == 0xC0)
			seqLen = 2;
		else if ((lead & 0xF0) == 0xE0)
			seqLen = 3;
		else if ((lead & 0xF8) == 0xF0)
			seqLen = 4;
		else
		{
			++i;
			continue;
		}
		if (i + seqLen > input.size() || out.size() + seqLen > maxBytes)
			break;
		out.append(input.substr(i, seqLen));
		i += seqLen;
	}
	return out;
}

EastStarLiveState EastStarCapturePresenceState(const ServerPresence* presence)
{
	EastStarLiveState state;
	if (!presence || presence->m_iMaxPlayers <= 0)
		return state;
	state.valid = true;
	state.playerCount = std::clamp(presence->m_iPlayerCount, 0, 255);
	state.maxPlayers = std::clamp(presence->m_iMaxPlayers, 1, 255);
	state.map = EastStarSanitizeField(presence->m_MapName, 31);
	state.playlist = EastStarSanitizeField(presence->m_PlaylistName, 31);
	return state;
}

std::string EastStarBuildStateJson(const EastStarLiveState& state)
{
	rapidjson::StringBuffer body;
	rapidjson::Writer<rapidjson::StringBuffer> writer(body);
	writer.StartObject();
	writer.Key("type");
	writer.String("state");
	writer.Key("playerCount");
	writer.Int(state.playerCount);
	writer.Key("maxPlayers");
	writer.Int(state.maxPlayers);
	writer.Key("map");
	writer.String(state.map.data(), static_cast<rapidjson::SizeType>(state.map.size()));
	writer.Key("playlist");
	writer.String(state.playlist.data(), static_cast<rapidjson::SizeType>(state.playlist.size()));
	writer.EndObject();
	return std::string(body.GetString(), body.GetSize());
}

bool EastStarValidKickUid(std::string_view uid)
{
	if (uid.empty() || uid.size() > 20 || uid[0] < '1' || uid[0] > '9' ||
		uid.find_first_not_of("0123456789") != std::string_view::npos)
		return false;
	const std::string copy(uid);
	errno = 0;
	char* end = nullptr;
	std::strtoull(copy.c_str(), &end, 10);
	return errno == 0 && end == copy.c_str() + copy.size();
}

unsigned int EastStarRandomJitterMs(unsigned int maxMs)
{
	if (maxMs == 0)
		return 0;
	uint32_t value = 0;
	if (BCryptGenRandom(nullptr, reinterpret_cast<PUCHAR>(&value), sizeof(value), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0)
		return 0;
	return value % (maxMs + 1);
}

struct EastStarWsProgressCtx
{
	std::chrono::steady_clock::time_point deadline;
};

int EastStarWsProgress(void* clientp, curl_off_t, curl_off_t, curl_off_t, curl_off_t)
{
	if (eastStarWsStop.load())
		return 1;
	const auto* ctx = static_cast<const EastStarWsProgressCtx*>(clientp);
	if (ctx && std::chrono::steady_clock::now() >= ctx->deadline)
		return 1;
	return 0;
}

bool EastStarSendWsFrame(CURL* curl, curl_socket_t sock, std::string_view payload, unsigned int flags,
	const char* label = "frame", bool abortOnStop = true)
{
	const char* ptr = payload.data();
	size_t remaining = payload.size();
	const auto deadline = std::chrono::steady_clock::now() + (abortOnStop ? 5s : 500ms);
	while (true)
	{
		if ((abortOnStop && eastStarWsStop.load()) || std::chrono::steady_clock::now() >= deadline)
		{
			if (abortOnStop && !eastStarWsStop.load())
				spdlog::warn("[EastStar WS] Send {} failed (timeout); reconnecting.", label);
			return false;
		}
		size_t sent = 0;
		const CURLcode res = curl_ws_send(curl, ptr, remaining, &sent, 0, flags);
		if (res == CURLE_OK && (remaining == 0 || sent > 0))
		{
			const size_t step = std::min(sent, remaining);
			ptr += step;
			remaining -= step;
			if (remaining == 0)
				return true;
			continue;
		}
		const bool zeroProgressOk = (res == CURLE_OK && sent == 0 && remaining > 0);
		if (res == CURLE_AGAIN || zeroProgressOk)
		{
			if ((abortOnStop && eastStarWsStop.load()) || std::chrono::steady_clock::now() >= deadline)
			{
				if (abortOnStop && !eastStarWsStop.load())
					spdlog::warn("[EastStar WS] Send {} failed (timeout); reconnecting.", label);
				return false;
			}
			if (!zeroProgressOk && sock != CURL_SOCKET_BAD)
			{
				fd_set wfds;
				FD_ZERO(&wfds);
				FD_SET(sock, &wfds);
				timeval tv{ 0, 200000 };
				if (select(0, nullptr, &wfds, nullptr, &tv) < 0)
				{
					if (abortOnStop && !eastStarWsStop.load())
						spdlog::warn("[EastStar WS] Send {} failed (select WSA error {}); reconnecting.", label, WSAGetLastError());
					return false;
				}
			}
			else
				std::this_thread::sleep_for(50ms);
			continue;
		}
		if (abortOnStop && !eastStarWsStop.load())
			spdlog::warn("[EastStar WS] Send {} failed ({}); reconnecting.", label, curl_easy_strerror(res));
		return false;
	}
}

void EastStarWebsocketLoop()
{
	std::string base;
	std::string boot;
	{
		std::lock_guard<std::mutex> lock(eastStarWsMutex);
		base = eastStarWsBase;
		boot = eastStarWsBoot;
	}
	if (!base.starts_with("https://") || !IsHex(boot, 32))
	{
		eastStarWsConnected = false;
		eastStarWsRunning = false;
		return;
	}
	const std::string wsUrl = "wss://" + base.substr(8) + "/server/ws";
	constexpr int backoffSec[] = { 2, 4, 8, 15, 30 };
	int attempt = 0;
	std::chrono::steady_clock::time_point lastFailLog{};
	CURLcode lastFailCode = CURLE_OK;
	long lastFailStatus = -1;

	while (!eastStarWsStop.load())
	{
		CURL* curl = curl_easy_init();
		if (curl)
		{
			EastStarHeaders headers;
			if (headers.Server(curl, boot))
			{
				SetCommonHttpClientOptions(curl);
				curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "wss");
				curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 0L);
				curl_easy_setopt(curl, CURLOPT_TIMEOUT, 0L);
				curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT_MS, 10000L);
				curl_easy_setopt(curl, CURLOPT_CONNECT_ONLY, 2L);
				curl_easy_setopt(curl, CURLOPT_URL, wsUrl.c_str());

				EastStarWsProgressCtx progress{ std::chrono::steady_clock::now() + 10s };
				curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 0L);
				curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, EastStarWsProgress);
				curl_easy_setopt(curl, CURLOPT_XFERINFODATA, &progress);

				const CURLcode perfRes = curl_easy_perform(curl);
				if (perfRes == CURLE_OK && !eastStarWsStop.load())
				{
					curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 1L);
					curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, nullptr);
					curl_easy_setopt(curl, CURLOPT_XFERINFODATA, nullptr);

					curl_socket_t sock = CURL_SOCKET_BAD;
					curl_easy_getinfo(curl, CURLINFO_ACTIVESOCKET, &sock);
					eastStarWsConnected = true;
					eastStarWsLastAckSec.store(EastStarSteadyNowSec());
					lastFailLog = {};
					lastFailCode = CURLE_OK;
					lastFailStatus = -1;
					spdlog::info("[EastStar WS] Connected.");

					const auto connectedAt = std::chrono::steady_clock::now();
					auto lastStateCheck = connectedAt;
					auto lastStateSent = connectedAt;
					auto lastPingSent = connectedAt;
					bool awaitPong = false;
					bool stableConnection = false;
					EastStarLiveState lastSentState;
					{
						std::lock_guard<std::mutex> lock(eastStarWsMutex);
						lastSentState = eastStarWsDesiredState;
					}
					bool linkBroken = false;
					if (lastSentState.valid)
					{
						if (!EastStarSendWsFrame(curl, sock, EastStarBuildStateJson(lastSentState), CURLWS_TEXT, "state"))
							linkBroken = true;
						else
							lastStateSent = std::chrono::steady_clock::now();
					}

					std::string recvBuf;
					bool recvOverflow = false;
					char chunk[1024];

					while (!eastStarWsStop.load() && !linkBroken)
					{
						const auto drainDeadline = std::chrono::steady_clock::now() + 200ms;
						for (int drainCount = 0; drainCount < 64 && !eastStarWsStop.load(); ++drainCount)
						{
							if (drainCount > 0 && std::chrono::steady_clock::now() >= drainDeadline)
								break;

							size_t rlen = 0;
							const struct curl_ws_frame* meta = nullptr;
							const CURLcode recvRes = curl_ws_recv(curl, chunk, sizeof(chunk), &rlen, &meta);
							if (recvRes == CURLE_AGAIN)
								break;
							if (recvRes != CURLE_OK)
							{
								spdlog::warn("[EastStar WS] Recv failed ({}); reconnecting.", curl_easy_strerror(recvRes));
								linkBroken = true;
								break;
							}
							if (!meta || (rlen == 0 && (meta->flags & (CURLWS_TEXT | CURLWS_BINARY | CURLWS_PING | CURLWS_PONG | CURLWS_CLOSE)) == 0))
							{
								spdlog::warn("[EastStar WS] Empty recv / unexpected EOF; reconnecting.");
								linkBroken = true;
								break;
							}
							if (meta->flags & CURLWS_CLOSE)
							{
								if (rlen >= 2)
								{
									const unsigned closeCode = (static_cast<unsigned>(static_cast<unsigned char>(chunk[0])) << 8) |
										static_cast<unsigned char>(chunk[1]);
									spdlog::warn("[EastStar WS] Peer closed connection (CURLWS_CLOSE, code {}); reconnecting.", closeCode);
								}
								else
									spdlog::warn("[EastStar WS] Peer closed connection (CURLWS_CLOSE); reconnecting.");
								linkBroken = true;
								break;
							}
							if (meta->flags & CURLWS_PING)
							{
								if (meta->bytesleft == 0 &&
									!EastStarSendWsFrame(curl, sock, std::string_view(chunk, std::min<size_t>(rlen, 125)), CURLWS_PONG, "pong"))
								{
									linkBroken = true;
									break;
								}
								continue;
							}
							if (meta->flags & CURLWS_PONG)
								continue;
							if (meta->flags & CURLWS_TEXT)
							{
								if (rlen > 0)
								{
									if (!recvOverflow && recvBuf.size() + rlen <= 4096)
										recvBuf.append(chunk, rlen);
									else
										recvOverflow = true;
								}
								if (meta->bytesleft == 0 && !(meta->flags & CURLWS_CONT))
								{
									if (!recvOverflow && !recvBuf.empty())
									{
										rapidjson_document doc;
										doc.Parse(recvBuf.data(), recvBuf.size());
										if (!doc.HasParseError() && doc.IsObject() && doc.HasMember("type") && doc["type"].IsString())
										{
											const std::string_view type(doc["type"].GetString(), doc["type"].GetStringLength());
											if (type == "pong")
											{
												awaitPong = false;
												eastStarWsLastAckSec.store(EastStarSteadyNowSec());
											}
											else if (type == "kick" && doc.HasMember("uid") && doc["uid"].IsString())
											{
												const std::string_view uid(doc["uid"].GetString(), doc["uid"].GetStringLength());
												if (EastStarValidKickUid(uid))
												{
													std::lock_guard<std::mutex> lock(eastStarKickMutex);
													if (eastStarPendingKicks.size() < 256)
														eastStarPendingKicks.emplace_back(uid);
												}
											}
										}
									}
									recvBuf.clear();
									recvOverflow = false;
								}
							}
							else if (meta->bytesleft == 0 && !(meta->flags & CURLWS_CONT))
							{
								recvBuf.clear();
								recvOverflow = false;
							}
						}
						if (linkBroken || eastStarWsStop.load())
							break;

						const auto loopNow = std::chrono::steady_clock::now();
						if (!stableConnection && !awaitPong && (loopNow - connectedAt >= 5s))
						{
							attempt = 0;
							stableConnection = true;
						}

						if (loopNow - lastStateCheck >= 1s)
						{
							lastStateCheck = loopNow;
							EastStarLiveState desired;
							{
								std::lock_guard<std::mutex> lock(eastStarWsMutex);
								desired = eastStarWsDesiredState;
							}
							if (desired.valid && (!lastSentState.valid || (desired != lastSentState && loopNow - lastStateSent >= 3s)))
							{
								if (!EastStarSendWsFrame(curl, sock, EastStarBuildStateJson(desired), CURLWS_TEXT, "state"))
								{
									linkBroken = true;
									break;
								}
								lastSentState = std::move(desired);
								lastStateSent = loopNow;
							}
						}

						if (awaitPong && (loopNow - lastPingSent >= 10s))
						{
							spdlog::warn("[EastStar WS] Pong timeout; reconnecting.");
							linkBroken = true;
							break;
						}
						if (!awaitPong && (loopNow - lastPingSent >= 30s))
						{
							if (!EastStarSendWsFrame(curl, sock, R"({"type":"ping"})", CURLWS_TEXT, "ping"))
							{
								linkBroken = true;
								break;
							}
							lastPingSent = loopNow;
							awaitPong = true;
						}

						if (sock != CURL_SOCKET_BAD)
						{
							fd_set rfds;
							FD_ZERO(&rfds);
							FD_SET(sock, &rfds);
							timeval tv{ 0, 200000 };
							if (select(0, &rfds, nullptr, nullptr, &tv) < 0)
							{
								spdlog::warn("[EastStar WS] Socket select failed (WSA error {}); reconnecting.", WSAGetLastError());
								linkBroken = true;
								break;
							}
						}
						else
							std::this_thread::sleep_for(200ms);
					}

					eastStarWsConnected = false;
					if (eastStarWsStop.load() && !linkBroken)
						EastStarSendWsFrame(curl, sock, "", CURLWS_CLOSE, "close", false);
				}
				else if (!eastStarWsStop.load())
				{
					long httpStatus = 0;
					curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &httpStatus);
					const auto failNow = std::chrono::steady_clock::now();
					if (lastFailLog == std::chrono::steady_clock::time_point{} ||
						perfRes != lastFailCode || httpStatus != lastFailStatus ||
						failNow - lastFailLog >= 60s)
					{
						spdlog::warn("[EastStar WS] Connect failed: {} (HTTP {}).", curl_easy_strerror(perfRes), httpStatus);
						lastFailLog = failNow;
						lastFailCode = perfRes;
						lastFailStatus = httpStatus;
					}
				}
			}
			else if (!eastStarWsStop.load())
			{
				const auto failNow = std::chrono::steady_clock::now();
				if (lastFailLog == std::chrono::steady_clock::time_point{} || failNow - lastFailLog >= 60s)
				{
					spdlog::warn("[EastStar WS] Missing or invalid server credentials; cannot connect.");
					lastFailLog = failNow;
				}
			}
			curl_easy_cleanup(curl);
		}
		else if (!eastStarWsStop.load())
		{
			const auto failNow = std::chrono::steady_clock::now();
			if (lastFailLog == std::chrono::steady_clock::time_point{} || failNow - lastFailLog >= 60s)
			{
				spdlog::warn("[EastStar WS] Failed to initialize curl handle.");
				lastFailLog = failNow;
			}
		}
		eastStarWsConnected = false;
		if (eastStarWsStop.load())
			break;

		const int waitSec = backoffSec[std::min(attempt, 4)];
		if (attempt < 4)
			++attempt;
		const auto sleepUntil = std::chrono::steady_clock::now() + std::chrono::seconds(waitSec) +
			std::chrono::milliseconds(EastStarRandomJitterMs(1000));
		while (!eastStarWsStop.load() && std::chrono::steady_clock::now() < sleepUntil)
			std::this_thread::sleep_for(200ms);
	}

	eastStarWsConnected = false;
	eastStarWsRunning = false;
}

void StartEastStarWebsocket(const std::string& base, const std::string& boot, const ServerPresence* presence)
{
	if (!EastStarGameServer() || !base.starts_with("https://") || !IsHex(boot, 32))
		return;
	const EastStarLiveState captured = EastStarCapturePresenceState(presence ? presence : (g_pServerPresence ? g_pServerPresence->GetActivePresence() : nullptr));
	{
		std::lock_guard<std::mutex> lock(eastStarWsMutex);
		if (eastStarWsRunning.load() && eastStarWsBase == base && eastStarWsBoot == boot)
		{
			if (captured.valid)
				eastStarWsDesiredState = captured;
			return;
		}
	}
	eastStarWsStop = true;
	if (eastStarWsThread.thread.joinable())
		eastStarWsThread.thread.join();
	{
		std::lock_guard<std::mutex> lock(eastStarWsMutex);
		eastStarWsBase = base;
		eastStarWsBoot = boot;
		eastStarWsDesiredState = captured;
	}
	eastStarWsStop = false;
	eastStarWsConnected = false;
	eastStarWsLastAckSec = 0;
	eastStarWsRunning = true;
	try
	{
		eastStarWsThread.thread = std::thread(EastStarWebsocketLoop);
	}
	catch (const std::system_error& error)
	{
		eastStarWsRunning = false;
		spdlog::warn("Could not start EastStar WebSocket worker: {}", error.what());
	}
}

void StopEastStarWebsocket()
{
	eastStarWsStop = true;
	if (eastStarWsThread.thread.joinable())
		eastStarWsThread.thread.join();
	eastStarWsConnected = false;
	eastStarWsRunning = false;
	eastStarWsLastAckSec = 0;
	eastStarWsFallbackLogged = false;
	{
		std::lock_guard<std::mutex> lock(eastStarWsMutex);
		eastStarWsBase.clear();
		eastStarWsBoot.clear();
		eastStarWsDesiredState = {};
	}
	{
		std::lock_guard<std::mutex> lock(eastStarKickMutex);
		eastStarPendingKicks.clear();
	}
}

void ServiceEastStarWebsocket(const std::string& base, const std::string& boot)
{
	if (!EastStarGameServer())
		return;
	const ServerPresence* presence = g_pServerPresence ? g_pServerPresence->GetActivePresence() : nullptr;
	const EastStarLiveState captured = EastStarCapturePresenceState(presence);
	if (captured.valid)
	{
		std::lock_guard<std::mutex> lock(eastStarWsMutex);
		eastStarWsDesiredState = captured;
	}
	if (!eastStarWsRunning.load() && *g_pMasterServerManager->m_sOwnServerId && IsHex(boot, 32))
		StartEastStarWebsocket(base, boot, presence);

	const int64_t lastAckSec = eastStarWsLastAckSec.load();
	const int64_t nowSec = EastStarSteadyNowSec();
	if (lastAckSec == 0 || nowSec - lastAckSec >= 75)
	{
		if (!eastStarWsFallbackLogged.exchange(true))
			spdlog::warn("[EastStar WS] Falling back to HTTP heartbeat.");
		ServiceEastStarHeartbeat(base, boot);
	}
	else
	{
		eastStarWsFallbackLogged = false;
	}

	std::deque<std::string> kicks;
	{
		std::lock_guard<std::mutex> lock(eastStarKickMutex);
		kicks.swap(eastStarPendingKicks);
	}
	if (!kicks.empty() && g_pGlobals && g_pClientArray && CBaseClient__Disconnect)
	{
		for (const auto& uid : kicks)
		{
			for (int index = 0; index < g_pGlobals->m_nMaxClients; ++index)
			{
				CBaseClient* player = &g_pClientArray[index];
				if (!player->m_bFakePlayer && player->m_Signon >= eSignonState::CONNECTED && uid == player->m_UID)
				{
					spdlog::info("[EastStar] Disconnecting banned player UID {}", uid);
					CBaseClient__Disconnect(player, 1, "Banned from EastStar");
				}
			}
		}
	}
}

void ServiceEastStarOutbox(const std::string& base, const std::string& currentBoot)
{
	if (eastStarOutboxTask.valid())
	{
		if (eastStarOutboxTask.wait_for(0ms) != std::future_status::ready)
			return;
		if (!eastStarOutboxTask.get())
		{
			eastStarOutboxPending = true;
			eastStarNextFlush = std::chrono::steady_clock::now() + 2s;
			eastStarOutboxSaving = false;
			return;
		}
		eastStarNextFlush = {};
		if (!eastStarOutboxPending)
			eastStarOutboxSaving = false;
	}
	if (!eastStarOutboxPending || std::chrono::steady_clock::now() < eastStarNextFlush)
		return;
	eastStarOutboxPending = false;
	eastStarOutboxSaving = true;
	eastStarOutboxTask = std::async(std::launch::async,
		[base, currentBoot] { return FlushEastStarOutbox(base, currentBoot); });
}

}

void InitialiseEastStarVersion();

namespace
{
struct EastStarVersionInfo
{
	bool valid = false;
	std::string version;
	std::string releasedAt;
	std::string shortCommit;
	std::string commit;
};

FnCommandCallback_t o_EngineVersionCommand = nullptr;

std::filesystem::path EastStarVersionMetadataPath()
{
	HMODULE module = nullptr;
	wchar_t modulePath[32768];
	if (GetModuleHandleExW(
			GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
			reinterpret_cast<LPCWSTR>(&InitialiseEastStarVersion), &module) &&
		module)
	{
		const DWORD length = GetModuleFileNameW(module, modulePath, static_cast<DWORD>(std::size(modulePath)));
		if (length && length < std::size(modulePath))
		{
			std::error_code error;
			const auto besideDll = std::filesystem::path(modulePath).parent_path() / L"eaststar-version.json";
			if (std::filesystem::is_regular_file(besideDll, error) && !error)
				return besideDll;
		}
	}
	std::error_code error;
	const auto prefixPath = std::filesystem::path(GetNorthstarPrefix()) / L"eaststar-version.json";
	if (std::filesystem::is_regular_file(prefixPath, error) && !error)
		return prefixPath;
	return {};
}

bool ReadEastStarVersionField(const rapidjson_document& doc, const char* key, size_t maxBytes, std::string& out)
{
	if (!doc.HasMember(key) || !doc[key].IsString())
		return false;
	const std::string_view value(doc[key].GetString(), doc[key].GetStringLength());
	if (value.empty() || value.size() > maxBytes)
		return false;
	if (std::any_of(value.begin(), value.end(), [](unsigned char byte) { return byte < 32 || byte == 127; }))
		return false;
	out.assign(value);
	return true;
}

EastStarVersionInfo LoadEastStarVersionInfo()
{
	EastStarVersionInfo info;
	const auto path = EastStarVersionMetadataPath();
	if (path.empty())
		return info;
	std::error_code error;
	const auto size = std::filesystem::file_size(path, error);
	if (error || size == 0 || size > 16384)
		return info;
	std::ifstream file(path, std::ios::binary);
	if (!file)
		return info;
	std::string raw((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
	if (raw.size() >= 3 && static_cast<unsigned char>(raw[0]) == 0xEF &&
		static_cast<unsigned char>(raw[1]) == 0xBB && static_cast<unsigned char>(raw[2]) == 0xBF)
		raw.erase(0, 3);
	rapidjson_document doc;
	doc.Parse(raw.data(), raw.size());
	if (doc.HasParseError() || !doc.IsObject())
		return info;
	if (!ReadEastStarVersionField(doc, "version", 64, info.version) ||
		!ReadEastStarVersionField(doc, "releasedAt", 64, info.releasedAt) ||
		!ReadEastStarVersionField(doc, "shortCommit", 32, info.shortCommit) ||
		!ReadEastStarVersionField(doc, "commit", 64, info.commit))
		return {};
	info.valid = true;
	return info;
}

void EastStarVersionCommand(const CCommand& args)
{
	if (!EastStarEnabled() || (g_pVanillaCompatibility && g_pVanillaCompatibility->GetVanillaCompatibility()))
	{
		if (o_EngineVersionCommand)
			o_EngineVersionCommand(args);
		return;
	}
	const EastStarVersionInfo info = LoadEastStarVersionInfo();
	if (info.valid)
	{
		if (IsDedicatedServer())
		{
			spdlog::info("\xE6\x82\xA8\xE7\x9B\xAE\xE5\x89\x8D\xE4\xBD\xBF\xE7\x94\xA8\xE7\x9A\x84\xE7\x89\x88\xE6\x9C\xAC\xE6\x98\xAF" " LTS {}", info.version);
			spdlog::info("\xE8\xAF\xA5\xE7\x89\x88\xE6\x9C\xAC\xE5\x8F\x91\xE5\xB8\x83\xE4\xBA\x8E" " {} (Commit : {})", info.releasedAt, info.shortCommit);
			spdlog::info("\xE5\xAE\x8C\xE6\x95\xB4" "CommitHash : {}", info.commit);
		}
		else
		{
			spdlog::info("You are using LTS {}", info.version);
			spdlog::info("Released at {} (Commit : {})", info.releasedAt, info.shortCommit);
			spdlog::info("Full CommitHash : {}", info.commit);
		}
		return;
	}
	if (IsDedicatedServer())
	{
		spdlog::info("\xE6\x82\xA8\xE7\x9B\xAE\xE5\x89\x8D\xE4\xBD\xBF\xE7\x94\xA8\xE7\x9A\x84\xE7\x89\x88\xE6\x9C\xAC\xE6\x98\xAF" " LTS dev");
		spdlog::info("\xE8\xAF\xA5\xE7\x89\x88\xE6\x9C\xAC\xE4\xB8\xBA\xE6\x9C\xAC\xE5\x9C\xB0\xE7\xBC\x96\xE8\xAF\x91\xE7\x89\x88\xE6\x9C\xAC\xEF\xBC\x88\xE6\x9C\xAA\xE5\x8C\x85\xE5\x90\xAB\xE7\x89\x88\xE6\x9C\xAC\xE5\x85\x83\xE6\x95\xB0\xE6\x8D\xAE\xE6\x96\x87\xE4\xBB\xB6\xEF\xBC\x89");
		spdlog::info("\xE5\xAE\x8C\xE6\x95\xB4" "CommitHash : unknown");
	}
	else
	{
		spdlog::info("You are using LTS dev");
		spdlog::info("Local build (eaststar-version.json metadata not found)");
		spdlog::info("Full CommitHash : unknown");
	}
}

void EnsureEastStarVersionCommand(bool registerIfMissing)
{
	if (!g_pCVar || CommandLine()->CheckParm("-vanilla"))
		return;
	if (ConCommand* existing = g_pCVar->FindCommand("version"))
	{
		if (existing->m_pCommandCallback != EastStarVersionCommand)
		{
			o_EngineVersionCommand = existing->m_pCommandCallback;
			existing->m_pCommandCallback = EastStarVersionCommand;
		}
		existing->m_nFlags &= ~(FCVAR_HIDDEN | FCVAR_DEVELOPMENTONLY);
		return;
	}
	if (registerIfMissing)
		RegisterConCommand("version", EastStarVersionCommand, "Print EastStar LTS version information.", FCVAR_NONE);
}

ON_DLL_LOAD_RELIESON("engine.dll", EastStarVersion, (ConCommand, ConVar, R2Engine), (CModule module))
{
	NOTE_UNUSED(module);
	EnsureEastStarVersionCommand(false);
}
}

void InitialiseEastStarVersion()
{
	EnsureEastStarVersionCommand(true);
}

std::string EastStarSigningKey()
{
	std::lock_guard<std::mutex> lock(eastStarRunMutex);
	return eastStarSigningKey;
}

static std::string EastStarBoot()
{
	std::lock_guard<std::mutex> lock(eastStarRunMutex);
	return eastStarBootId;
}

std::string EastStarDedicatedPassword(std::string_view legacy);

std::future<long> SyncEastStarDedicatedPassword(std::string password)
{
	if (!EastStarGameServer() || !*g_pMasterServerManager->m_sOwnServerId)
		return {};
	std::string boot = EastStarBoot();
	std::string base = Cvar_ns_masterserver_hostname->GetString();
	return std::async(std::launch::async, [base = std::move(base), boot = std::move(boot), password = std::move(password)] {
		rapidjson::StringBuffer body;
		rapidjson::Writer<rapidjson::StringBuffer> writer(body);
		writer.StartObject();
		writer.Key("password");
		writer.String(password.data(), static_cast<rapidjson::SizeType>(password.size()));
		writer.EndObject();
		const std::string json(body.GetString(), body.GetSize());
		return EastStarRequest(base + "/server/password", "POST", boot, {}, nullptr, 2500L, &json).status;
	});
}

#include "eaststar-anticheat.inl"
#include "eaststar-commendations.inl"
#include "eaststar-friends.inl"

ADD_SQFUNC("bool", NSEastStarSubmitPlayerReport, "string reporter, string target, string reasonHex, string warnedMatch", "", ScriptContext::SERVER)
{
	std::string reporter = g_pSquirrel[context]->getstring(sqvm, 1);
	std::string target = g_pSquirrel[context]->getstring(sqvm, 2);
	std::string_view encoded = g_pSquirrel[context]->getstring(sqvm, 3);
	std::string warnedMatch = g_pSquirrel[context]->getstring(sqvm, 4);
	std::string boot = EastStarBoot();
	static std::atomic<unsigned> pending = 0;
	bool queued = false;
	if (EastStarEnabled() && IsHex(boot, 32) && encoded.size() >= 10 && encoded.size() <= 400 &&
		encoded.size() % 2 == 0 && IsHex(encoded, encoded.size()) && reporter.size() <= 20 && target.size() <= 20)
	{
		if (pending.fetch_add(1) < 16)
		{
			std::string reason;
			for (size_t i = 0; i < encoded.size(); i += 2)
				reason.push_back(static_cast<char>(EastStarHex.find(encoded[i]) * 16 + EastStarHex.find(encoded[i + 1])));
			rapidjson::StringBuffer body;
			rapidjson::Writer<rapidjson::StringBuffer> writer(body);
			writer.StartObject();
			writer.Key("reporter");
			writer.String(reporter.c_str());
			writer.Key("target");
			writer.String(target.c_str());
			writer.Key("reason");
			writer.String(reason.data(), static_cast<rapidjson::SizeType>(reason.size()));
			writer.EndObject();
			try
			{
				std::thread([base = std::string(Cvar_ns_masterserver_hostname->GetString()), boot = std::move(boot),
					reporter = std::move(reporter), target = std::move(target), warnedMatch = std::move(warnedMatch),
					json = std::string(body.GetString(), body.GetSize())]
				{
					ScopeGuard done([] { pending.fetch_sub(1); });
					const auto response = EastStarRequest(base + "/server/reports", "POST", boot, {}, nullptr, 3500L, &json);
					std::string report;
					if (response.status == 201 && !warnedMatch.empty())
					{
						rapidjson::Document created;
						created.Parse(response.body.data(), response.body.size());
						if (created.IsObject() && created.HasMember("id") && created["id"].IsUint64())
							report = std::to_string(created["id"].GetUint64());
					}
					g_pSquirrel[ScriptContext::SERVER]->AsyncCall("EastStarReport_Result",
						reporter, target, warnedMatch, report, response.status == 201);
				}).detach();
				queued = true;
			}
			catch (const std::system_error&)
			{
				pending.fetch_sub(1);
			}
		}
		else
			pending.fetch_sub(1);
	}
	g_pSquirrel[context]->pushbool(sqvm, queued);
	return SQRESULT_NOTNULL;
}

namespace
{
std::vector<std::string> eastStarReportCandidates;
constexpr std::string_view fullwidthBang = "\xEF\xBC\x81";

void SubmitReportCommand(const CCommand& args, int playerArg)
{
	if (args.ArgC() <= playerArg + 1)
	{
		spdlog::info("Usage: !report <player> <reason>. Press Tab to complete a player name.");
		return;
	}
	std::string reason = args.Arg(playerArg + 1);
	for (int i = playerArg + 2; i < args.ArgC(); i++)
	{
		reason += ' ';
		reason += args.Arg(i);
	}
	if (reason.size() < 5 || reason.size() > 200)
	{
		spdlog::info("Enter a sentence explaining the report (5-200 UTF-8 bytes).");
		return;
	}
	if (g_pSquirrel[ScriptContext::CLIENT]->Call("EastStarReport_Send", args.Arg(playerArg), reason) == SQRESULT_ERROR)
		spdlog::info("Use !report in an active EastStar match with reporting enabled.");
}

void ReportCommand(const CCommand& args)
{
	SubmitReportCommand(args, 1);
}

void SwitchCommand(const CCommand&)
{
	if (g_pSquirrel[ScriptContext::CLIENT]->Call("EastStarSwitch_Send") == SQRESULT_ERROR)
		spdlog::info("Use !switch in an active EastStar match.");
}

void SkipCommand(const CCommand&)
{
	if (g_pSquirrel[ScriptContext::CLIENT]->Call("EastStarMapPool_VoteSkipSend") == SQRESULT_ERROR)
		spdlog::info("Use !skip in an active EastStar match.");
}

void SpacedBangCommand(const CCommand& args)
{
	if (args.ArgC() > 1 && !_stricmp(args.Arg(1), "report"))
		SubmitReportCommand(args, 2);
	else if (args.ArgC() > 1 && !_stricmp(args.Arg(1), "switch"))
		SwitchCommand(args);
	else if (args.ArgC() > 1 && !_stricmp(args.Arg(1), "skip"))
		SkipCommand(args);
}

int CompleteReportPlayer(const char* partial, char commands[COMMAND_COMPLETION_MAXITEMS][COMMAND_COMPLETION_ITEM_LENGTH])
{
	const std::string_view input = partial;
	const size_t prefixLength = input.starts_with(fullwidthBang) ? fullwidthBang.size() : (input.starts_with('!') ? 1 : 0);
	if (!prefixLength)
		return 0;
	const size_t commandStart = input.find_first_not_of(" \t", prefixLength);
	if (commandStart == std::string_view::npos || !input.substr(commandStart).starts_with("report "))
		return 0;
	const auto prefix = input.substr(0, commandStart + sizeof("report ") - 1);
	std::string_view name = input.substr(prefix.size());
	while (name.starts_with(' '))
		name.remove_prefix(1);
	if (name.starts_with('"'))
		name.remove_prefix(1);
	eastStarReportCandidates.clear();
	g_pSquirrel[ScriptContext::CLIENT]->Call("EastStarReport_FillCandidates");
	int count = 0;
	for (const auto& candidate : eastStarReportCandidates)
	{
		if (candidate.size() < name.size() || _strnicmp(candidate.c_str(), name.data(), name.size()))
			continue;
		const std::string suggestion = std::string(prefix) + '"' + candidate + "\" ";
		if (suggestion.size() < COMMAND_COMPLETION_ITEM_LENGTH)
			std::memcpy(commands[count++], suggestion.c_str(), suggestion.size() + 1);
		if (count == COMMAND_COMPLETION_MAXITEMS)
			break;
	}
	return count;
}
}

ADD_SQFUNC("void", NSEastStarReportCandidate, "string name", "", ScriptContext::CLIENT)
{
	const std::string_view name = g_pSquirrel[context]->getstring(sqvm, 1);
	if (!name.empty() && name.find_first_of("\";\\\r\n") == std::string_view::npos)
		eastStarReportCandidates.emplace_back(name);
	return SQRESULT_NULL;
}

void EastStarMapPoolSkipCommand(const CCommand&)
{
	if (!g_pSquirrel[ScriptContext::SERVER]
		|| g_pSquirrel[ScriptContext::SERVER]->Call("EastStarMapPool_SkipCommand") == SQRESULT_ERROR)
	{
		spdlog::warn("[EastStar] Server Squirrel VM is not ready yet.");
	}
}

void EastStarMapPoolApplyCommand(const CCommand&)
{
	if (g_pSquirrel[ScriptContext::SERVER])
		g_pSquirrel[ScriptContext::SERVER]->Call("EastStarMapPool_ApplyCommand");
}

ON_DLL_LOAD_RELIESON("engine.dll", EastStarServerMapPoolCommands, ConVar, (CModule module))
{
	RegisterConCommand("eaststar_skip", EastStarMapPoolSkipCommand,
		"Immediately skip to the next map in the EastStar map pool.", FCVAR_NONE);
	RegisterConCommand("eaststar_map_pool_apply", EastStarMapPoolApplyCommand,
		"Apply EastStar map pool and mode settings immediately.", FCVAR_NONE);
}

ON_DLL_LOAD_CLIENT_RELIESON("client.dll", EastStarReportCommand, ClientSquirrel, (CModule module))
{
	RegisterConCommand("!report", ReportCommand, "Report a player in the current EastStar match.",
		FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("\xEF\xBC\x81" "report", ReportCommand, "Report a player in the current EastStar match.",
		FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("!switch", SwitchCommand, "Switch teams in the current EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("!skip", SkipCommand, "Vote to skip the current map in the active EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("\xEF\xBC\x81" "skip", SkipCommand, "Vote to skip the current map in the active EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("\xEF\xBC\x81" "switch", SwitchCommand, "Switch teams in the current EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("!", SpacedBangCommand, "Run an EastStar chat command.", FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("\xEF\xBC\x81", SpacedBangCommand, "Run an EastStar chat command.", FCVAR_CLIENTDLL, CompleteReportPlayer);
}

namespace
{
std::future<EastStarResponse> eastStarMatchupRequest;
std::mutex eastStarMatchupCacheMutex;
std::string eastStarMatchupCacheJson;
}

ADD_SQFUNC("bool", NSEastStarRequestMatchupConfig, "", "", ScriptContext::SERVER)
{
	NOTE_UNUSED(sqvm);
	if (eastStarMatchupRequest.valid() && eastStarMatchupRequest.wait_for(0ms) == std::future_status::ready)
		eastStarMatchupRequest = {};
	const bool allowed = IsDedicatedServer() && EastStarEnabled() &&
		(!g_pVanillaCompatibility || !g_pVanillaCompatibility->GetVanillaCompatibility()) &&
		!eastStarMatchupRequest.valid();
	if (!allowed)
	{
		g_pSquirrel[context]->pushbool(sqvm, false);
		return SQRESULT_NOTNULL;
	}
	try
	{
		eastStarMatchupRequest = std::async(std::launch::async, [] {
			return EastStarRequest("https://ttdm-review.pages.dev/api/config/matchup", "GET", {}, {}, nullptr, 4000L);
		});
	}
	catch (const std::system_error&) {}
	g_pSquirrel[context]->pushbool(sqvm, eastStarMatchupRequest.valid());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarPollMatchupConfig, "", "", ScriptContext::SERVER)
{
	std::string result;
	if (!eastStarMatchupRequest.valid())
		result = "error";
	else if (eastStarMatchupRequest.wait_for(0ms) == std::future_status::ready)
	{
		result = "error";
		try
		{
			const auto response = eastStarMatchupRequest.get();
			if (response.status == 200 && !response.body.empty() && response.body.size() <= static_cast<size_t>(65536))
			{
				rapidjson_document doc;
				doc.Parse(response.body.data(), response.body.size());
				if (!doc.HasParseError() && doc.IsObject())
					result = "ok:" + response.body;
			}
		}
		catch (const std::exception&) {}
	}
	g_pSquirrel[context]->pushstring(sqvm, result.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarGetCachedMatchupConfig, "", "", ScriptContext::SERVER)
{
	std::string cached;
	{
		std::lock_guard<std::mutex> lock(eastStarMatchupCacheMutex);
		cached = eastStarMatchupCacheJson;
	}
	g_pSquirrel[context]->pushstring(sqvm, cached.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarSetCachedMatchupConfig, "string json, bool logUpdated", "", ScriptContext::SERVER)
{
	const char* rawJson = g_pSquirrel[context]->getstring(sqvm, 1);
	const std::string_view json(rawJson ? rawJson : "");
	const bool logUpdated = g_pSquirrel[context]->getbool(sqvm, 2);
	if (json.size() <= static_cast<size_t>(65536))
	{
		std::lock_guard<std::mutex> lock(eastStarMatchupCacheMutex);
		eastStarMatchupCacheJson.assign(json);
	}
	if (logUpdated && IsDedicatedServer())
		spdlog::info("\xE5\xB9\xB3\xE8\xA1\xA1\xE5\x8F\x82\xE6\x95\xB0\xE5\xB7\xB2\xE6\x9B\xB4\xE6\x96\xB0");
	return SQRESULT_NULL;
}

ADD_SQFUNC("string", NSEastStarTtdmMatchId, "", "", ScriptContext::SERVER)
{
	const std::string id = EastStarRandomId();
	g_pSquirrel[context]->pushstring(sqvm, id.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarUploadTtdmMatch, "string payload", "", ScriptContext::SERVER)
{
	const std::string boot = EastStarBoot();
	const std::string_view payload = g_pSquirrel[context]->getstring(sqvm, 1);
	static std::atomic<bool> uploading = false;
	if (!EastStarEnabled() || !IsHex(boot, 32) || payload.empty() || payload.size() > 2 * 1024 * 1024)
		return SQRESULT_NULL;
	if (uploading.exchange(true))
	{
		spdlog::warn("TTDM upload is already in progress.");
		return SQRESULT_NULL;
	}
	try
	{
		std::thread([boot, json = std::string(payload)]
		{
			ScopeGuard done([] { uploading.store(false); });
			const auto response = EastStarRequest("https://ttdm-review.pages.dev/api/eaststar/upload",
				"POST", boot, {}, nullptr, 12000L, &json);
			rapidjson::Document reply;
			reply.Parse(response.body.c_str());
			if (response.status == 200 && reply.IsObject() && reply.HasMember("match_id") && reply["match_id"].IsInt())
			{
				const int matchId = reply["match_id"].GetInt();
				if (matchId > 0)
					spdlog::info("TTDM match uploaded ({})", matchId);
				else
					spdlog::info("TTDM match did not pass the timeline or damage checks.");
			}
			else
				spdlog::warn("TTDM match upload failed (HTTP {}).", response.status);
		}).detach();
	}
	catch (const std::system_error&)
	{
		uploading.store(false);
	}
	return SQRESULT_NULL;
}
