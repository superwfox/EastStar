#if SERVER
global function EastStarCommendServer_Init
global function EastStarCommend_Result
global function EastStarCommend_RevokeResult
#endif

#if CLIENT
global function EastStarCommendClient_Init
#endif

const float EASTSTAR_COMMEND_GRACE_SECONDS = 3.0

#if SERVER
struct
{
	int observedState = -1
	float graceEndsAt = -1.0
	string match
	table<string, string> pending
	table<string, string> sent
	table<string, string> mailIds
} file
#endif

#if CLIENT
struct
{
	int observedState = -1
	float graceEndsAt = -1.0
	bool available = false
	bool requestedAvailability = false
	bool hintLookupFailed = false
	bool watching = false
	bool keysRegistered = false
	bool liked = false
	bool canRevoke = false
	int likedTargetHandle = -1
} file
#endif

bool function EastStarCommend_IsOpenPhase( int state )
{
	return state == eGameState.Prematch || state == eGameState.Postmatch || state == eGameState.Epilogue
}

void function EastStarCommend_TrackPhase()
{
	int state = GetGameState()
	if ( state == file.observedState )
		return

	if ( EastStarCommend_IsOpenPhase( state ) )
		file.graceEndsAt = -1.0
	else if ( EastStarCommend_IsOpenPhase( file.observedState ) )
		file.graceEndsAt = Time() + EASTSTAR_COMMEND_GRACE_SECONDS

	file.observedState = state
}

bool function EastStarCommend_WindowOpen()
{
	return EastStarCommend_IsOpenPhase( GetGameState() ) || Time() < file.graceEndsAt
}

#if SERVER

void function EastStarCommendServer_Init()
{
	if ( !NSIsDedicated() || !GetConVarBool( "ns_eaststar_enabled" ) )
		return

	file.match = NSEastStarTtdmMatchId()
	EastStarCommend_TrackPhase()
	AddCallback_OnClientConnected( EastStarCommend_Connect )
	for ( int state = 0; state < eGameState._count_; state++ )
		AddCallback_GameStateEnter( state, EastStarCommend_ServerPhaseChanged )
	AddClientCommandCallback( "eaststar_commend", EastStarCommend_Command )
	AddClientCommandCallback( "eaststar_commend_ready", EastStarCommend_Ready )
	AddCallback_OnReceivedSayTextMessage( EastStarCommend_Chat )
	foreach ( entity player in GetPlayerArray() )
		EastStarCommend_Connect( player )
}

void function EastStarCommend_Connect( entity player )
{
	if ( EastStarCommend_WindowOpen() )
		EastStarCommend_NotifyAvailable( player )
}

void function EastStarCommend_ServerPhaseChanged()
{
	EastStarCommend_TrackPhase()
	if ( EastStarCommend_IsOpenPhase( GetGameState() ) )
	{
		foreach ( entity player in GetPlayerArray() )
			EastStarCommend_NotifyAvailable( player )
	}
}

void function EastStarCommend_NotifyAvailable( entity player )
{
	if ( IsValid( player ) && !player.IsBot() )
	{
		ServerToClientStringCommand( player, "EastStarCommendAvailable slot" )
		string uid = player.GetUID()
		if ( uid in file.sent )
			EastStarCommend_NotifyMarked( player, file.sent[ uid ] )
	}
}

bool function EastStarCommend_Ready( entity player, array<string> args )
{
	if ( args.len() == 0 && EastStarCommend_WindowOpen() )
		EastStarCommend_NotifyAvailable( player )
	return true
}

void function EastStarCommend_NotifyMarked( entity player, string targetUid )
{
	foreach ( entity target in GetPlayerArray() )
	{
		if ( IsValid( target ) && target.GetUID() == targetUid )
		{
			ServerToClientStringCommand( player, format( "EastStarCommendMarked %d", target.GetEncodedEHandle() ) )
			if ( player.GetUID() in file.mailIds )
				ServerToClientStringCommand( player, "EastStarCommendCanRevoke" )
			return
		}
	}
	ServerToClientStringCommand( player, "EastStarCommendMarked" )
}

void function EastStarCommend_Message( entity player, string message )
{
	Chat_ServerPrivateMessage( player, message, false )
}

bool function EastStarCommend_Command( entity player, array<string> args )
{
	if ( IsValid( player ) && args.len() == 1 )
	{
		if ( args[0] == "revoke" )
			EastStarCommend_Revoke( player )
		else
			EastStarCommend_Submit( player, args[0], false )
	}
	return true
}

ClServer_MessageStruct function EastStarCommend_Chat( ClServer_MessageStruct message )
{
	string raw = strip( message.message )
	if ( raw.find( "！" ) == 0 )
		raw = strip( raw.slice( "！".len() ) )
	else if ( raw.find( "!" ) == 0 )
		raw = strip( raw.slice( 1 ) )
	else
		return message

	string command = raw.tolower()
	if ( command != "like" && command.find( "like " ) != 0 )
		return message

	message.shouldBlock = true
	if ( !IsValid( message.player ) )
		return message

	if ( raw.len() > 4 )
		EastStarCommend_Submit( message.player, strip( raw.slice( 5 ) ), true )
	else
		EastStarCommend_Message( message.player, "用法：!like 玩家名" )
	return message
}

void function EastStarCommend_Submit( entity player, string targetValue, bool byName )
{
	if ( !EastStarCommend_WindowOpen() )
	{
		EastStarCommend_Message( player, "点赞在赛前预备、撤离和赛后结算开放。" )
		return
	}

	string from = player.GetUID()
	if ( from in file.sent || from in file.pending )
	{
		EastStarCommend_Message( player, from in file.sent ? "本局的点赞机会已使用。" : "点赞正在提交。" )
		return
	}

	targetValue = targetValue.tolower()
	bool bySlot = !byName && targetValue.find( "slot_" ) == 0
	array<entity> matches
	foreach ( entity candidate in GetPlayerArray() )
	{
		if ( !IsValid( candidate ) || candidate.IsBot() )
			continue
		string value
		if ( byName )
			value = candidate.GetPlayerName().tolower()
		else if ( bySlot )
			value = format( "slot_%d", candidate.GetEntIndex() )
		else
			value = candidate.GetUID()
		if ( value == targetValue )
			matches.append( candidate )
	}
	if ( matches.len() != 1 )
	{
		EastStarCommend_Message( player, "未找到唯一匹配的在场玩家。" )
		return
	}

	entity target = matches[0]
	string to = target.GetUID()
	if ( from == to )
	{
		EastStarCommend_Message( player, "不能给自己点赞。" )
		return
	}

	if ( NSEastStarSubmitCommend( file.match, GetMapName(), from, player.GetPlayerName(), to ) )
		file.pending[ from ] <- to
	else
		EastStarCommend_Message( player, "点赞暂未提交，请稍后再试。" )
}

void function EastStarCommend_Revoke( entity player )
{
	if ( !EastStarCommend_WindowOpen() )
	{
		EastStarCommend_Message( player, "點讚時段已結束。" )
		return
	}
	string from = player.GetUID()
	if ( from in file.pending )
	{
		EastStarCommend_Message( player, "點讚操作正在處理。" )
		return
	}
	if ( !(from in file.mailIds) || !(from in file.sent) )
	{
		EastStarCommend_Message( player, "目前沒有可以撤回的點讚。" )
		return
	}

	string to = file.sent[ from ]
	if ( NSEastStarRevokeCommend( file.match, from, to, file.mailIds[ from ] ) )
		file.pending[ from ] <- to
	else
		EastStarCommend_Message( player, "暫時無法撤回，請稍後再試。" )
}

void function EastStarCommend_RevokeResult( string fromUid, string toUid, bool ok, string reason, string matchId )
{
	if ( matchId != file.match || !(fromUid in file.pending) || file.pending[ fromUid ] != toUid )
		return
	delete file.pending[ fromUid ]

	if ( (ok || reason == "ALREADY_CLAIMED") && (fromUid in file.mailIds) )
		delete file.mailIds[ fromUid ]
	if ( ok && (fromUid in file.sent) )
		delete file.sent[ fromUid ]

	foreach ( entity player in GetPlayerArray() )
	{
		if ( !IsValid( player ) || player.GetUID() != fromUid )
			continue
		if ( ok )
		{
			EastStarCommend_Message( player, "已取消點讚。" )
			ServerToClientStringCommand( player, "EastStarCommendRevoked" )
		}
		else if ( reason == "ALREADY_CLAIMED" )
		{
			EastStarCommend_Message( player, "對方已領取嘉獎，點讚無法撤回。" )
			EastStarCommend_NotifyMarked( player, toUid )
		}
		else
			EastStarCommend_Message( player, "暫時無法撤回，請稍後再試。" )
		break
	}
}

void function EastStarCommend_Result( string fromUid, string toUid, bool ok, string reason, string matchId, string mailId )
{
	if ( matchId != file.match || !(fromUid in file.pending) || file.pending[ fromUid ] != toUid )
		return
	delete file.pending[ fromUid ]

	if ( ok || reason == "ALREADY_COMMENDED" )
		file.sent[ fromUid ] <- ok ? toUid : ""
	if ( ok && mailId != "" )
		file.mailIds[ fromUid ] <- mailId

	foreach ( entity player in GetPlayerArray() )
	{
		if ( !IsValid( player ) || player.GetUID() != fromUid )
			continue
		if ( ok )
		{
			EastStarCommend_Message( player, "点赞已送出。" )
			EastStarCommend_NotifyMarked( player, toUid )
		}
		else if ( reason == "ALREADY_COMMENDED" )
		{
			EastStarCommend_Message( player, "本局的点赞机会已使用。" )
			EastStarCommend_NotifyMarked( player, "" )
		}
		else
			EastStarCommend_Message( player, "点赞未能提交，请稍后再试。" )
		break
	}
}
#endif

#if CLIENT
void function EastStarCommendClient_Init()
{
	AddServerToClientStringCommandCallback( "EastStarCommendAvailable", EastStarCommend_Available )
	AddServerToClientStringCommandCallback( "EastStarCommendMarked", EastStarCommend_Marked )
	AddServerToClientStringCommandCallback( "EastStarCommendCanRevoke", EastStarCommend_CanRevoke )
	AddServerToClientStringCommandCallback( "EastStarCommendRevoked", EastStarCommend_Revoked )
	AddScoreboardShowCallback( EastStarCommend_ScoreboardOpened )
	for ( int state = 0; state < eGameState._count_; state++ )
		AddCallback_GameStateEnter( state, EastStarCommend_ClientPhaseChanged )
}

void function EastStarCommend_ClientPhaseChanged()
{
	EastStarCommend_TrackPhase()
	if ( EastStarCommend_IsOpenPhase( GetGameState() ) )
		file.requestedAvailability = false
	EastStarCommend_ScoreboardOpened()
}

void function EastStarCommend_Available( array<string> args )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || args.len() != 1 || args[0] != "slot" )
		return
	file.available = true
	EastStarCommend_TrackPhase()
	EastStarCommend_ScoreboardOpened()
}

void function EastStarCommend_Marked( array<string> args )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || args.len() > 1 )
		return

	file.available = true
	file.liked = true
	file.canRevoke = false
	file.likedTargetHandle = -1
	if ( args.len() == 1 )
	{
		try
		{
			file.likedTargetHandle = args[0].tointeger()
		}
		catch ( ignored )
		{
			return
		}
		SetScoreboardUpdateCallback( EastStarCommend_UpdateRow )
	}
}

void function EastStarCommend_CanRevoke( array<string> args )
{
	if ( file.available && file.liked )
		file.canRevoke = true
}

void function EastStarCommend_Revoked( array<string> args )
{
	if ( !file.available )
		return
	file.liked = false
	file.canRevoke = false
	file.likedTargetHandle = -1
}

bool function EastStarCommend_SelectedCanRevoke()
{
	if ( !file.canRevoke || file.likedTargetHandle == -1 || file.likedTargetHandle == 0 )
		return false
	entity target = GetEntityFromEncodedEHandle( file.likedTargetHandle )
	return IsValid( target ) && NSEastStarScoreboardSelectedIndex() == target.GetEntIndex()
}

void function EastStarCommend_ScoreboardOpened()
{
	if ( file.watching || !clGlobal.showingScoreboard || !EastStarCommend_WindowOpen() || !GetConVarBool( "ns_eaststar_enabled" ) )
		return
	file.watching = true
	thread EastStarCommend_WatchScoreboard()
}

bool function EastStarCommend_Focused()
{
	return file.available && EastStarCommend_WindowOpen() && clGlobal.showingScoreboard &&
		NSEastStarScoreboardSelectedIndex() > 0 && GetConVarBool( "ns_eaststar_enabled" )
}

void function EastStarCommend_WatchScoreboard()
{
	// The stock show callback runs before the scoreboard is displayed.
	WaitFrame()
	entity localPlayer = GetLocalClientPlayer()
	if ( !IsValid( localPlayer ) || !clGlobal.showingScoreboard || !EastStarCommend_WindowOpen() )
	{
		file.watching = false
		return
	}
	EndSignal( clGlobal.signalDummy, "OnHideScoreboard" )

	var hint = null
	try
	{
		var scoreboard = HudElement( "Scoreboard" )
		hint = HudElement( "EastStarScoreboardCommendHint", scoreboard )
	}
	catch ( error )
	{
		if ( !file.hintLookupFailed )
		{
			file.hintLookupFailed = true
			printt( "[EastStar commend] Scoreboard hint lookup failed:", error )
		}
	}
	if ( hint == null && !file.hintLookupFailed )
	{
		file.hintLookupFailed = true
		printt( "[EastStar commend] Scoreboard hint is unavailable: EastStarScoreboardCommendHint" )
	}
	OnThreadEnd( function() : ( hint )
	{
		EastStarCommend_UnregisterKeys()
		if ( hint != null )
			Hud_SetVisible( hint, false )
		file.watching = false
	} )

	while ( !file.available )
	{
		if ( !EastStarCommend_WindowOpen() || !IsValid( localPlayer ) )
			return
		// A server notification sent during connection can precede client VM initialization.
		if ( !file.requestedAvailability )
		{
			file.requestedAvailability = true
			localPlayer.ClientCommand( "eaststar_commend_ready" )
		}
		WaitFrame()
	}
	if ( !IsValid( localPlayer ) || !clGlobal.showingScoreboard || !EastStarCommend_WindowOpen() )
		return

	ScoreboardFocus( localPlayer )
	WaitFrame()
	if ( NSEastStarScoreboardSelectedIndex() == localPlayer.GetEntIndex() && GetPlayerArray().len() > 1 )
		ScoreboardSelectNextPlayer( localPlayer )

	string shownText = ""
	while ( EastStarCommend_WindowOpen() && clGlobal.showingScoreboard )
	{
		bool focused = IsValid( localPlayer ) && EastStarCommend_Focused()
		if ( focused )
		{
			if ( !file.keysRegistered )
				EastStarCommend_RegisterKeys()
		}
		else
			EastStarCommend_UnregisterKeys()

		string text = ""
		if ( focused && NSEastStarScoreboardSelectedIndex() != localPlayer.GetEntIndex() )
		{
			if ( EastStarCommend_SelectedCanRevoke() )
				text = "[F] 取消讚"
			else
				text = file.liked ? "已讚" : "[F] 點讚"
		}
		if ( hint != null && text != shownText )
		{
			shownText = text
			if ( text != "" )
			{
				Hud_SetText( hint, text )
				if ( text == "[F] 取消讚" )
					Hud_SetColor( hint, 255, 90, 90, 255 )
				else if ( text == "已讚" )
					Hud_SetColor( hint, 178, 200, 184, 255 )
				else
					Hud_SetColor( hint, 255, 255, 255, 255 )
			}
			Hud_SetVisible( hint, text != "" )
		}
		WaitFrame()
	}
}

void function EastStarCommend_RegisterKeys()
{
	RegisterButtonPressedCallback( MOUSE_WHEEL_UP, EastStarCommend_Previous )
	RegisterButtonPressedCallback( MOUSE_WHEEL_DOWN, EastStarCommend_Next )
	RegisterButtonPressedCallback( KEY_UP, EastStarCommend_Previous )
	RegisterButtonPressedCallback( KEY_DOWN, EastStarCommend_Next )
	RegisterButtonPressedCallback( KEY_F, EastStarCommend_Press )
	file.keysRegistered = true
}

void function EastStarCommend_UnregisterKeys()
{
	if ( !file.keysRegistered )
		return
	DeregisterButtonPressedCallback( MOUSE_WHEEL_UP, EastStarCommend_Previous )
	DeregisterButtonPressedCallback( MOUSE_WHEEL_DOWN, EastStarCommend_Next )
	DeregisterButtonPressedCallback( KEY_UP, EastStarCommend_Previous )
	DeregisterButtonPressedCallback( KEY_DOWN, EastStarCommend_Next )
	DeregisterButtonPressedCallback( KEY_F, EastStarCommend_Press )
	file.keysRegistered = false
}

void function EastStarCommend_Previous( entity localPlayer )
{
	if ( IsValid( localPlayer ) && EastStarCommend_Focused() )
		ScoreboardSelectPrevPlayer( localPlayer )
}

void function EastStarCommend_Next( entity localPlayer )
{
	if ( IsValid( localPlayer ) && EastStarCommend_Focused() )
		ScoreboardSelectNextPlayer( localPlayer )
}

void function EastStarCommend_Press( entity localPlayer )
{
	if ( !IsValid( localPlayer ) || !EastStarCommend_Focused() )
		return
	if ( file.liked )
	{
		if ( EastStarCommend_SelectedCanRevoke() )
			localPlayer.ClientCommand( "eaststar_commend revoke" )
		return
	}
	int selected = NSEastStarScoreboardSelectedIndex()
	foreach ( entity target in GetPlayerArray() )
	{
		if ( IsValid( target ) && target != localPlayer && target.GetEntIndex() == selected )
		{
			localPlayer.ClientCommand( format( "eaststar_commend slot_%d", target.GetEntIndex() ) )
			return
		}
	}
}

void function EastStarCommend_UpdateRow( entity player, var rui )
{
	if ( !file.liked || file.likedTargetHandle == -1 || file.likedTargetHandle == 0 )
		return
	entity target = GetEntityFromEncodedEHandle( file.likedTargetHandle )
	if ( !IsValid( target ) || player != target )
		return
	string name = player.GetPlayerNameWithClanTag()
	if ( player.HasBadReputation() )
		name = "* " + name
	RuiSetString( rui, "playerName", "[+] " + name )
}
#endif
