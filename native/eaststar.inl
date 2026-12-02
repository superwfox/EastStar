// Included by masterserver.cpp to share the existing curl and engine interfaces.
#include "config/profile.h"
#include "core/vanilla.h"
#include <algorithm>
#include <atomic>
#include <bcrypt.h>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>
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
	std::string body;
};

EastStarResponse EastStarRequest(const std::string& url, const char* method, const std::string& boot = {},
	const std::string& playerToken = {}, const std::string* pdata = nullptr, long timeoutMs = 2500L, const std::string* json = nullptr)
{
	EastStarResponse response;
	if (!url.starts_with("https://"))
		return response;
	CURL* curl = curl_easy_init();
	if (!curl)
		return response;
	EastStarHeaders headers;
	curl_mime* mime = nullptr;
	ScopeGuard cleanup([&]
	{
		curl_easy_cleanup(curl);
		if (mime) curl_mime_free(mime);
	});
	if (!boot.empty() && !headers.Server(curl, boot))
		return response;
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
			return {};
		curl_mime_name(part, "pdata");
		curl_mime_filename(part, "file.pdata");
		curl_mime_type(part, "application/octet-stream");
		curl_mime_data(part, pdata->data(), pdata->size());
		curl_easy_setopt(curl, CURLOPT_MIMEPOST, mime);
	}
	if (curl_easy_perform(curl) == CURLE_OK)
		curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &response.status);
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
	const auto deadline = std::chrono::steady_clock::now() + 8s;
	for (int attempt = 0; std::chrono::steady_clock::now() < deadline; ++attempt)
	{
		if (attempt < 3 && !SendEastStarPreparation(info, notice["signature"].GetString(), notice["payload"].GetString()))
		{
			failure = "Could not send an EastStar join request to the game server.";
			return false;
		}
		std::this_thread::sleep_for(500ms);
		const auto response = EastStarRequest(url, "POST", {}, playerToken);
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

std::mutex eastStarLocalSaveMutex;
std::mutex eastStarLocalSaveFlagMutex;
int eastStarLocalSaveInFlight = 0;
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

std::string ServiceEastStarDedicatedUdpCheck()
{
	static std::future<EastStarResponse> request;
	static std::chrono::steady_clock::time_point nextCheck, deadline;
	static std::string probeBoot;
	static bool queued = false, finished = false;
	if (finished || !EastStarGameServer() || !g_pMasterServerManager || !*g_pMasterServerManager->m_sOwnServerId)
		return {};
	if (request.valid() && request.wait_for(0ms) != std::future_status::ready)
		return {};

	const auto now = std::chrono::steady_clock::now();
	const auto boot = EastStarBoot();
	const bool newBoot = probeBoot != boot;
	try
	{
		const auto response = request.valid() ? request.get() : EastStarResponse{};
		if (newBoot)
		{
			probeBoot = boot;
			queued = false;
			nextCheck = now;
			deadline = now + 65s;
		}
		else if (response.status == 200)
		{
			rapidjson_document body;
			body.Parse(response.body.c_str());
			if (body.IsObject() && body.HasMember("state") && body["state"].IsString())
			{
				const std::string_view state = body["state"].GetString();
				if (state == "reachable" || state == "no_response" || state == "unavailable")
				{
					finished = true;
					return std::string(state);
				}
				queued = state == "pending";
			}
		}
		if (now < deadline)
		{
			if (now >= nextCheck)
			{
				const auto url = std::string(Cvar_ns_masterserver_hostname->GetString()) + "/server/status-probe/startup";
				request = std::async(std::launch::async, [url, boot, queued = queued] {
					return EastStarRequest(url, queued ? "GET" : "POST", boot);
				});
				nextCheck = now + 4s;
			}
			return newBoot ? "checking" : "";
		}
	}
	catch (const std::exception&) {}
	finished = true;
	return "unavailable";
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

void SpacedBangCommand(const CCommand& args)
{
	if (args.ArgC() > 1 && !_stricmp(args.Arg(1), "report"))
		SubmitReportCommand(args, 2);
	else if (args.ArgC() > 1 && !_stricmp(args.Arg(1), "switch"))
		SwitchCommand(args);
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

ON_DLL_LOAD_CLIENT_RELIESON("client.dll", EastStarReportCommand, ClientSquirrel, (CModule module))
{
	RegisterConCommand("!report", ReportCommand, "Report a player in the current EastStar match.",
		FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("\xEF\xBC\x81" "report", ReportCommand, "Report a player in the current EastStar match.",
		FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("!switch", SwitchCommand, "Switch teams in the current EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("\xEF\xBC\x81" "switch", SwitchCommand, "Switch teams in the current EastStar match.", FCVAR_CLIENTDLL);
	RegisterConCommand("!", SpacedBangCommand, "Run an EastStar chat command.", FCVAR_CLIENTDLL, CompleteReportPlayer);
	RegisterConCommand("\xEF\xBC\x81", SpacedBangCommand, "Run an EastStar chat command.", FCVAR_CLIENTDLL, CompleteReportPlayer);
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
