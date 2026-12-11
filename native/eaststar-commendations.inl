#include "server/r2server.h"

namespace
{
const uint32_t* eastStarScoreboardSelection = nullptr;

std::string ReadCommendationError(const EastStarResponse& response)
{
	rapidjson_document body;
	body.Parse(response.body.data(), response.body.size());
	if (body.IsObject() && body.HasMember("error") && body["error"].IsObject())
	{
		const auto& error = body["error"];
		if (error.HasMember("enum") && error["enum"].IsString())
			return error["enum"].GetString();
	}
	return {};
}

struct EastStarInboxRequest
{
	std::future<EastStarResponse> response;
	std::string identity;
};

EastStarInboxRequest eastStarInboxFetch, eastStarInboxClaim;
std::string eastStarInboxIdentity;
int eastStarInboxConfirmedCredits = 0;

std::string EastStarInboxIdentity()
{
	if (!EastStarEnabled() || IsDedicatedServer() || !g_pMasterServerManager || !g_pLocalPlayerUserID ||
		!*g_pLocalPlayerUserID || !IsHex(g_pMasterServerManager->m_sOwnClientAuthToken, 32))
		return {};
	return fmt::format("{}/{}/{}", Cvar_ns_masterserver_hostname->GetString(), g_pLocalPlayerUserID,
		g_pMasterServerManager->m_sOwnClientAuthToken);
}

bool StartEastStarInboxRequest(EastStarInboxRequest& request, std::string mail = {}, const std::string& before = {})
{
	const auto identity = EastStarInboxIdentity();
	if (identity.empty() || request.response.valid() || (!mail.empty() && !IsHex(mail, 32)))
		return false;

	const bool claim = !mail.empty();
	const std::string url = fmt::format("{}/client/inbox{}?id={}{}", Cvar_ns_masterserver_hostname->GetString(),
		claim ? "/claim" : "", g_pLocalPlayerUserID, before.empty() ? "" : "&before=" + before);
	const std::string token = g_pMasterServerManager->m_sOwnClientAuthToken;
	try
	{
		request.response = std::async(std::launch::async, [url, token, claim, mail = std::move(mail)] {
			if (!claim)
				return EastStarRequest(url, "GET", {}, token, nullptr, 5000L);
			const std::string body = fmt::format("{{\"mail_id\":\"{}\"}}", mail);
			return EastStarRequest(url, "POST", {}, token, nullptr, 5000L, &body);
		});
		request.identity = identity;
		return true;
	}
	catch (const std::system_error&) { return false; }
}

std::string PollEastStarInboxRequest(EastStarInboxRequest& request, bool claim)
{
	if (!request.response.valid() || request.response.wait_for(0ms) != std::future_status::ready)
		return {};
	try
	{
		const auto response = request.response.get();
		const auto identity = EastStarInboxIdentity();
		if (identity.empty() || identity != request.identity)
			return "error";
		if (claim && response.status == 409)
		{
			const auto reason = ReadCommendationError(response);
			if (reason == "SAVE_PENDING") return "save_pending";
			if (reason == "ALREADY_CLAIMED") return "already_claimed";
			if (reason == "COMMENDATION_REVOKED") return "revoked";
		}
		if (response.status != 200)
			return "error";

		rapidjson_document body;
		body.Parse(response.body.data(), response.body.size());
		if (!body.IsObject() || !body.HasMember("commendation_credits") || !body["commendation_credits"].IsInt() ||
			body["commendation_credits"].GetInt() < 0 ||
			(claim && (!body.HasMember("credits") || !body["credits"].IsInt() || body["credits"].GetInt() != 200)) ||
			(!claim && (!body.HasMember("messages") || !body["messages"].IsArray() ||
				!body.HasMember("unclaimed_count") || !body["unclaimed_count"].IsInt())))
			return "error";

		if (eastStarInboxIdentity != identity)
		{
			eastStarInboxConfirmedCredits = 0;
			eastStarInboxIdentity = identity;
		}
		eastStarInboxConfirmedCredits = std::max(eastStarInboxConfirmedCredits, body["commendation_credits"].GetInt());
		return claim ? "ok:200" : response.body;
	}
	catch (const std::exception&) { return "error"; }
}

PlayerAuthenticationData* EastStarLocalInboxPlayer(HSQUIRRELVM sqvm)
{
	if (IsDedicatedServer() || !EastStarEnabled() || eastStarInboxIdentity.empty() || eastStarInboxIdentity != EastStarInboxIdentity() ||
		!g_pClientArray || !g_pServerAuthentication || !g_pGlobals || !g_pGlobals->m_pMapName ||
		strcmp(g_pGlobals->m_pMapName, "mp_lobby") != 0)
		return nullptr;

	const auto* player = g_pSquirrel[ScriptContext::SERVER]->getentity<CBasePlayer>(sqvm, 1);
	if (!player || player->m_nPlayerIndex <= 0)
		return nullptr;
	auto* client = &g_pClientArray[player->m_nPlayerIndex - 1];
	auto& records = g_pServerAuthentication->m_PlayerAuthenticationData;
	auto found = records.find(client);
	if (found == records.end() || strcmp(client->m_UID, g_pLocalPlayerUserID) != 0 ||
		client->m_bFakePlayer || client->m_Signon != eSignonState::FULL ||
		client->m_iPersistenceReady != ePersistenceReady::READY_REMOTE || found->second.usingLocalPdata ||
		!found->second.eastStarSession.empty())
		return nullptr;
	return &found->second;
}
}

namespace
{
bool QueueEastStarCommendation(std::string match, std::string from, std::string to, const std::string& id,
	bool revoke, const std::string& map = {}, const std::string& name = {})
{
	const std::string boot = EastStarBoot();
	if (!EastStarGameServer() || !IsHex(boot, 32) || !IsHex(match, 32) || !IsHex(id, 32) ||
		from == to || from.empty() || from.size() > 20 || to.empty() || to.size() > 20 ||
		(!revoke && (map.empty() || map.size() > 64 || name.empty() || name.size() > 63)))
		return false;

	rapidjson::StringBuffer body;
	rapidjson::Writer<rapidjson::StringBuffer> writer(body);
	writer.StartObject();
	writer.Key("id"); writer.String(id.c_str());
	writer.Key("match_id"); writer.String(match.c_str());
	writer.Key("from_uid"); writer.String(from.c_str());
	writer.Key("to_uid"); writer.String(to.c_str());
	if (!revoke)
	{
		writer.Key("map_name"); writer.String(map.c_str());
		writer.Key("from_name"); writer.String(name.c_str());
	}
	writer.EndObject();

	static std::atomic<unsigned> pending = 0;
	if (pending.fetch_add(1) >= 32)
	{
		pending.fetch_sub(1);
		return false;
	}
	try
	{
		std::thread([url = std::string(Cvar_ns_masterserver_hostname->GetString()) + "/server/commend",
			boot, match = std::move(match), from = std::move(from), to = std::move(to), revoke,
			json = std::string(body.GetString(), body.GetSize())] {
			ScopeGuard done([] { pending.fetch_sub(1); });
			const char* method = revoke ? "DELETE" : "POST";
			auto response = EastStarRequest(url, method, boot, {}, nullptr, 4500L, &json);
			if (response.status == 0 || response.status == 429 || response.status >= 500)
			{
				std::this_thread::sleep_for(350ms);
				response = EastStarRequest(url, method, boot, {}, nullptr, 4500L, &json);
			}
			const auto reason = response.status == 200 ? std::string() : ReadCommendationError(response);
			bool success = response.status == 200;
			if (revoke)
			{
				g_pSquirrel[ScriptContext::SERVER]->AsyncCall("EastStarCommend_RevokeResult", from, to, success, reason, match);
				return;
			}

			rapidjson_document receipt;
			receipt.Parse(response.body.data(), response.body.size());
			std::string mailId;
			if (receipt.IsObject())
			{
				if (reason == "ALREADY_COMMENDED")
					success = receipt.HasMember("same_target") && receipt["same_target"].IsBool() && receipt["same_target"].GetBool();
				if (success && receipt.HasMember("id") && receipt["id"].IsString() &&
					IsHex(receipt["id"].GetString(), 32) && receipt.HasMember("can_revoke") &&
					receipt["can_revoke"].IsBool() && receipt["can_revoke"].GetBool())
					mailId = receipt["id"].GetString();
			}
			g_pSquirrel[ScriptContext::SERVER]->AsyncCall("EastStarCommend_Result", from, to, success, reason, match, mailId);
		}).detach();
		return true;
	}
	catch (const std::system_error&)
	{
		pending.fetch_sub(1);
		return false;
	}
}
}

ADD_SQFUNC("bool", NSEastStarSubmitCommend, "string matchId, string mapName, string fromUid, string fromName, string toUid", "", ScriptContext::SERVER)
{
	auto* squirrel = g_pSquirrel[context];
	const bool queued = QueueEastStarCommendation(squirrel->getstring(sqvm, 1), squirrel->getstring(sqvm, 3),
		squirrel->getstring(sqvm, 5), EastStarRandomId(), false, squirrel->getstring(sqvm, 2), squirrel->getstring(sqvm, 4));
	squirrel->pushbool(sqvm, queued);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarRevokeCommend, "string matchId, string fromUid, string toUid, string mailId", "", ScriptContext::SERVER)
{
	auto* squirrel = g_pSquirrel[context];
	const bool queued = QueueEastStarCommendation(squirrel->getstring(sqvm, 1), squirrel->getstring(sqvm, 2),
		squirrel->getstring(sqvm, 3), squirrel->getstring(sqvm, 4), true);
	squirrel->pushbool(sqvm, queued);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarCanUseInbox, "", "", ScriptContext::UI)
{
	const bool active = !EastStarInboxIdentity().empty() && g_pServerState && *g_pServerState == server_state_t::ss_active &&
		g_pGlobals && g_pGlobals->m_pMapName && strcmp(g_pGlobals->m_pMapName, "mp_lobby") == 0;
	g_pSquirrel[context]->pushbool(sqvm, active);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarFetchInbox, "", "", ScriptContext::UI)
{
	g_pSquirrel[context]->pushbool(sqvm, eastStarInboxFetch.response.valid() || StartEastStarInboxRequest(eastStarInboxFetch));
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarFetchOlderInbox, "string before", "", ScriptContext::UI)
{
	const std::string cursor = g_pSquirrel[context]->getstring(sqvm, 1);
	g_pSquirrel[context]->pushbool(sqvm, IsHex(cursor, 32) && StartEastStarInboxRequest(eastStarInboxFetch, {}, cursor));
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarPollInbox, "", "", ScriptContext::UI)
{
	const auto value = PollEastStarInboxRequest(eastStarInboxFetch, false);
	g_pSquirrel[context]->pushstring(sqvm, value.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarClaimInboxMail, "string mailId", "", ScriptContext::UI)
{
	const std::string id = g_pSquirrel[context]->getstring(sqvm, 1);
	g_pSquirrel[context]->pushbool(sqvm, IsHex(id, 32) && StartEastStarInboxRequest(eastStarInboxClaim, id));
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarPollClaimInboxMail, "", "", ScriptContext::UI)
{
	const auto value = PollEastStarInboxRequest(eastStarInboxClaim, true);
	g_pSquirrel[context]->pushstring(sqvm, value.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("int", NSEastStarInboxBalanceDelta, "entity player", "", ScriptContext::SERVER)
{
	const auto* player = EastStarLocalInboxPlayer(sqvm);
	const int delta = player ? std::max(0, eastStarInboxConfirmedCredits - player->eastStarCommendationCredits) : 0;
	g_pSquirrel[context]->pushinteger(sqvm, delta);
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("void", NSEastStarInboxBalanceApplied, "entity player", "", ScriptContext::SERVER)
{
	if (auto* player = EastStarLocalInboxPlayer(sqvm))
	{
		player->eastStarCommendationCredits = std::max(player->eastStarCommendationCredits, eastStarInboxConfirmedCredits);
		g_pMasterServerManager->SyncEastStarLocalPersistence();
	}
	return SQRESULT_NULL;
}

ON_DLL_LOAD_CLIENT_RELIESON("client.dll", EastStarScoreboardSelection, ClientSquirrel, (CModule module))
{
	// The retail scoreboard commands read an entity handle here. Validate the instruction before resolving its operand.
	constexpr uintptr_t instructionRva = 0x383144;
	if (module.GetModuleSize() < instructionRva + 9)
	{
		spdlog::warn("[EastStar commend] Scoreboard selection pointer unavailable: client.dll+0x383144 is outside the image");
		return;
	}
	const auto* instruction = module.Offset(instructionRva).RCast<const uint8_t*>();
	if (instruction[0] == 0x8b && instruction[1] == 0x05 && instruction[6] == 0x83 &&
		instruction[7] == 0xf8 && instruction[8] == 0xff)
	{
		int32_t displacement;
		memcpy(&displacement, instruction + 2, sizeof(displacement));
		const uintptr_t address = module.GetModuleBase() + instructionRva + 6 + displacement;
		const auto data = module.GetSectionByName(".data");
		if (data.m_nSectionSize >= sizeof(uint32_t) && address >= data.m_pSectionBase &&
			address - data.m_pSectionBase <= data.m_nSectionSize - sizeof(uint32_t))
		{
			eastStarScoreboardSelection = reinterpret_cast<const uint32_t*>(address);
			spdlog::info("[EastStar commend] Scoreboard selection pointer resolved");
			return;
		}
	}
	spdlog::warn("[EastStar commend] Scoreboard selection pointer unavailable at client.dll+0x383144: "
		"{:02X} {:02X} {:02X} {:02X} {:02X} {:02X} {:02X} {:02X} {:02X}",
		instruction[0], instruction[1], instruction[2], instruction[3], instruction[4], instruction[5], instruction[6],
		instruction[7], instruction[8]);
}

ADD_SQFUNC("int", NSEastStarScoreboardSelectedIndex, "", "", ScriptContext::CLIENT)
{
	int selected = -1;
	if (EastStarEnabled() && eastStarScoreboardSelection && *eastStarScoreboardSelection != UINT32_MAX)
		selected = *eastStarScoreboardSelection & 0x3fff;
	g_pSquirrel[context]->pushinteger(sqvm, selected);
	return SQRESULT_NOTNULL;
}
