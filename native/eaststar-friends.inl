namespace
{
EastStarInboxRequest friendStatus;
std::string FriendIdentity()
{
	auto* m = g_pMasterServerManager;
	if (!m || !g_pLocalPlayerUserID || !*g_pLocalPlayerUserID || m->m_bOriginAuthWithMasterServerInProgress ||
		!m->m_bOriginAuthWithMasterServerSuccessful || !IsHex(m->m_sOwnClientAuthToken, 32)) return {};
	return fmt::format("{}/{}/{}", Cvar_ns_masterserver_hostname->GetString(), g_pLocalPlayerUserID, m->m_sOwnClientAuthToken);
}
bool FetchFriends(std::string_view csv)
{
	auto identity = FriendIdentity();
	if (identity.empty() || csv.empty() || csv.size() > 4200 || friendStatus.response.valid()) return false;
	std::vector<std::string_view> ids;
	std::string body = "{\"uids\":[";
	while (!csv.empty())
	{
		auto end = csv.find(',');
		auto id = csv.substr(0, end);
		if (id.empty() || id.size() > 20 || id.front() == '0' || id.find_first_not_of("0123456789") != id.npos) return false;
		if (std::find(ids.begin(), ids.end(), id) == ids.end())
		{
			if (ids.size() == 200) return false;
			if (!ids.empty()) body += ',';
			ids.push_back(id);
			body += fmt::format("\"{}\"", id);
		}
		if (end == csv.npos) break;
		csv.remove_prefix(end + 1);
	}
	body += "]}";
	const auto url = fmt::format("{}/client/friends_status?id={}", Cvar_ns_masterserver_hostname->GetString(), g_pLocalPlayerUserID);
	std::string token = g_pMasterServerManager->m_sOwnClientAuthToken;
	try
	{
		friendStatus.identity = identity;
		friendStatus.response = std::async(std::launch::async, [url, token, body] {
			return EastStarRequest(url, "POST", {}, token, nullptr, 4500L, &body);
		});
		return true;
	}
	catch (const std::system_error&) { return false; }
}
}
ADD_SQFUNC("bool", NSEastStarFetchFriendStatuses, "string uidsCsv", "", ScriptContext::UI)
{
	g_pSquirrel[context]->pushbool(sqvm, FetchFriends(g_pSquirrel[context]->getstring(sqvm, 1)));
	return SQRESULT_NOTNULL;
}
ADD_SQFUNC("string", NSEastStarPollFriendStatuses, "", "", ScriptContext::UI)
{
	std::string result;
	if (friendStatus.response.valid() && friendStatus.response.wait_for(0ms) == std::future_status::ready)
	{
		result = "error";
		try
		{
			auto response = friendStatus.response.get();
			if (friendStatus.identity == FriendIdentity())
			{
				if (response.status == 200) result = response.body;
				if (response.status == 401) g_pMasterServerManager->m_bOriginAuthWithMasterServerSuccessful = false;
			}
		}
		catch (const std::exception&) {}
	}
	g_pSquirrel[context]->pushstring(sqvm, result.c_str());
	return SQRESULT_NOTNULL;
}
