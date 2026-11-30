ADD_SQFUNC("string", NSEastStarAimMatch, "", "", ScriptContext::SERVER)
{
	const auto id = EastStarRandomId();
	g_pSquirrel[context]->pushstring(sqvm, id.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("string", NSEastStarAimClock, "", "", ScriptContext::SERVER)
{
	const auto timestamp = std::to_string(std::time(nullptr));
	g_pSquirrel[context]->pushstring(sqvm, timestamp.c_str());
	return SQRESULT_NOTNULL;
}

ADD_SQFUNC("bool", NSEastStarAimBan, "string uid, string match, string payload", "", ScriptContext::SERVER)
{
	std::string uid = g_pSquirrel[context]->getstring(sqvm, 1);
	std::string match = g_pSquirrel[context]->getstring(sqvm, 2);
	std::string payload = g_pSquirrel[context]->getstring(sqvm, 3);
	std::string boot = EastStarBoot();
	static std::atomic<unsigned> pending = 0;
	bool queued = false;
	if (EastStarGameServer() && IsHex(boot, 32) && IsHex(match, 32) && !uid.empty() && uid.size() <= 20 &&
		uid.find_first_not_of("0123456789") == std::string::npos && !payload.empty() && payload.size() <= 4096)
	{
		if (pending.fetch_add(1) < 8)
		{
			try
			{
				std::thread([base = std::string(Cvar_ns_masterserver_hostname->GetString()), boot = std::move(boot),
					uid = std::move(uid), match = std::move(match), payload = std::move(payload)]
				{
					ScopeGuard done([] { pending.fetch_sub(1); });
					const auto response = EastStarRequest(base + "/server/anticheat/ban", "POST", boot, {}, nullptr, 3500L, &payload);
					std::string kind;
					int outcome = -1;
					if (response.status == 200)
					{
						rapidjson::Document json;
						json.Parse(response.body.data(), response.body.size());
						if (json.IsObject() && json.HasMember("kind") && json["kind"].IsString())
							kind = json["kind"].GetString();
						if (kind == "silent" || kind == "snap" || kind == "tracking")
							outcome = 1;
					}
					else if (!response.status || response.status == 429 || response.status >= 500)
					{
						outcome = 0;
					}
					if (outcome <= 0)
						spdlog::warn("[EastStar anti-cheat] Ban request did not confirm (HTTP {})", response.status);
					g_pSquirrel[ScriptContext::SERVER]->AsyncCall("EastStarAim_BanResult", uid, match, kind, outcome);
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

ADD_SQFUNC("bool", NSEastStarAimKick, "string uid", "", ScriptContext::SERVER)
{
	const std::string_view uid = g_pSquirrel[context]->getstring(sqvm, 1);
	bool kicked = false;
	if (EastStarGameServer() && g_pGlobals && g_pClientArray && CBaseClient__Disconnect && !uid.empty())
	{
		for (int index = 0; index < g_pGlobals->m_nMaxClients; ++index)
		{
			CBaseClient* player = &g_pClientArray[index];
			if (!player->m_bFakePlayer && player->m_Signon >= eSignonState::CONNECTED && uid == player->m_UID)
			{
				CBaseClient__Disconnect(player, 1, "Banned from EastStar by server anti-cheat");
				kicked = true;
			}
		}
	}
	g_pSquirrel[context]->pushbool(sqvm, kicked);
	return SQRESULT_NOTNULL;
}
