// Included by masterserver.cpp to share the existing curl and engine interfaces.
#include "config/profile.h"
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
	const std::string& playerToken = {}, const std::string* pdata = nullptr, long timeoutMs = 2500L)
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
