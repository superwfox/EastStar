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
	bool reminded = false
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
	bool watching = false
	bool keysRegistered = false
	array<int> meleeKeys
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
	// Evacuation may lead straight into postmatch. Show the reminder only once.
	if ( !file.reminded && ( GetGameState() == eGameState.Epilogue || GetGameState() == eGameState.Postmatch ) )
	{
		file.reminded = true
		Chat_ServerBroadcast( "记分板点赞或聊天发 !like 玩家名，对方可领 200 点。" )
	}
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
		EastStarCommend_Message( player, "仅限赛前、撤离或结算时点赞。" )
		return
	}

	string from = player.GetUID()
	if ( from in file.sent || from in file.pending )
	{
		EastStarCommend_Message( player, from in file.sent ? "本局已点赞。" : "正在点赞。" )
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
		EastStarCommend_Message( player, "未找到玩家或有重名。" )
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
		EastStarCommend_Message( player, "点赞失败，请重试。" )
}

void function EastStarCommend_Revoke( entity player )
{
	if ( !EastStarCommend_WindowOpen() )
	{
		EastStarCommend_Message( player, "点赞时段已结束。" )
		return
	}
	string from = player.GetUID()
	if ( from in file.pending )
	{
		EastStarCommend_Message( player, "正在处理，请稍等。" )
		return
	}
	if ( !(from in file.mailIds) || !(from in file.sent) )
	{
		EastStarCommend_Message( player, "没有可撤回的赞。" )
		return
	}

	string to = file.sent[ from ]
	if ( NSEastStarRevokeCommend( file.match, from, to, file.mailIds[ from ] ) )
		file.pending[ from ] <- to
	else
		EastStarCommend_Message( player, "撤回失败，请重试。" )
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
			EastStarCommend_Message( player, "已撤回点赞。" )
			ServerToClientStringCommand( player, "EastStarCommendRevoked" )
		}
		else if ( reason == "ALREADY_CLAIMED" )
		{
			EastStarCommend_Message( player, "奖励已领，无法撤回。" )
			EastStarCommend_NotifyMarked( player, toUid )
		}
		else
			EastStarCommend_Message( player, "撤回失败，请重试。" )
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
			EastStarCommend_Message( player, "已点赞。" )
			EastStarCommend_NotifyMarked( player, toUid )
		}
		else if ( reason == "ALREADY_COMMENDED" )
		{
			EastStarCommend_Message( player, "本局已点赞。" )
			EastStarCommend_NotifyMarked( player, "" )
		}
		else
			EastStarCommend_Message( player, "点赞失败，请重试。" )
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
	if ( file.watching || !clGlobal.showingScoreboard || !GetConVarBool( "ns_eaststar_enabled" ) )
		return
	file.watching = true
	thread EastStarCommend_WatchScoreboard()
}

bool function EastStarCommend_Focused()
{
	return clGlobal.showingScoreboard &&
		NSEastStarScoreboardSelectedIndex() > 0 && GetConVarBool( "ns_eaststar_enabled" )
}

void function EastStarCommend_SetFooter( bool revoke, bool controller )
{
	// Keep the four actions inside the stock footer without resizing the Ping anchor.
	string text = Localize( "#LEFT_SCOREBOARD_EXIT" ) + " " + Localize( "#X_BUTTON_MUTE" )
	if ( Origin_IsOverlayAvailable() )
		text += " " + Localize( "#Y_BUTTON_VIEW_PROFILE" )

	// Keyboard RUI tokens name actions, not physical keys. Never resolve an unbound action.
	string prompt = file.meleeKeys.len() > 0 ? "%melee%" : "[F]"
	if ( controller )
		prompt = "%[RIGHT|melee]%"
	string action = revoke ? "^FF5A5A00" + prompt + " 取消讚^FFFFFFFF" : prompt + " 點讚"
	RuiSetString( GetScoreBoardFooterRui(), "footerText", text + " " + action )
}

void function EastStarCommend_WatchScoreboard()
{
	EndSignal( clGlobal.signalDummy, "OnHideScoreboard" )
	OnThreadEnd( function() : ()
	{
		EastStarCommend_UnregisterKeys()
		file.watching = false
	} )

	// ShowScoreboardMP initializes the stock footer after the show callback.
	WaitFrame()
	bool autoFocusHandled = false
	bool lastRevoke = false
	bool lastController = false
	while ( clGlobal.showingScoreboard && GetConVarBool( "ns_eaststar_enabled" ) )
	{
		entity localPlayer = GetLocalClientPlayer()
		if ( !IsValid( localPlayer ) )
		{
			EastStarCommend_UnregisterKeys()
			WaitFrame()
			continue
		}

		bool windowOpen = EastStarCommend_WindowOpen()
		if ( !windowOpen )
			autoFocusHandled = false
		else if ( !file.available && !file.requestedAvailability )
		{
			// A notification during connection can precede client VM initialization.
			file.requestedAvailability = true
			localPlayer.ClientCommand( "eaststar_commend_ready" )
		}
		if ( windowOpen && !autoFocusHandled )
		{
			if ( EastStarCommend_Focused() )
				autoFocusHandled = true
			else if ( file.available )
			{
				autoFocusHandled = true
				ScoreboardFocus( localPlayer )
				WaitFrame()
				if ( IsValid( localPlayer ) && EastStarCommend_Focused() &&
					NSEastStarScoreboardSelectedIndex() == localPlayer.GetEntIndex() && GetPlayerArray().len() > 1 )
					ScoreboardSelectNextPlayer( localPlayer )
			}
		}

		// Manual focus always shows the action, even when the server window is closed.
		if ( IsValid( localPlayer ) && EastStarCommend_Focused() )
		{
			bool revoke = EastStarCommend_SelectedCanRevoke()
			bool controller = IsControllerModeActive()
			bool newFocus = !file.keysRegistered
			if ( newFocus )
				EastStarCommend_RegisterKeys()
			if ( newFocus || revoke != lastRevoke || controller != lastController )
			{
				EastStarCommend_SetFooter( revoke, controller )
				lastRevoke = revoke
				lastController = controller
			}
		}
		else
			EastStarCommend_UnregisterKeys()
		WaitFrame()
	}
}

void function EastStarCommend_RegisterKeys()
{
	// Snapshot keyboard/mouse slots on focus. Gamepad melee must not trigger a commend.
	for ( int code = KEY_0; code <= MOUSE_WHEEL_DOWN; code++ )
	{
		string bind = GetKeyBinding( code ).tolower()
		if ( bind == "+melee" || bind == "melee" )
			file.meleeKeys.append( code )
	}
	foreach ( int button in file.meleeKeys )
		RegisterButtonPressedCallback( button, EastStarCommend_Press )
	if ( file.meleeKeys.len() == 0 )
		RegisterButtonPressedCallback( KEY_F, EastStarCommend_Press )
	if ( !file.meleeKeys.contains( MOUSE_WHEEL_UP ) )
		RegisterButtonPressedCallback( MOUSE_WHEEL_UP, EastStarCommend_Previous )
	if ( !file.meleeKeys.contains( MOUSE_WHEEL_DOWN ) )
		RegisterButtonPressedCallback( MOUSE_WHEEL_DOWN, EastStarCommend_Next )
	if ( !file.meleeKeys.contains( KEY_UP ) )
		RegisterButtonPressedCallback( KEY_UP, EastStarCommend_Previous )
	if ( !file.meleeKeys.contains( KEY_DOWN ) )
		RegisterButtonPressedCallback( KEY_DOWN, EastStarCommend_Next )
	// RIGHT normally runs ScoreboardFocus, which would select the local player again.
	DeregisterConCommandTriggeredCallback( "scoreboard_focus", ScoreboardFocus )
	RegisterButtonPressedCallback( BUTTON_DPAD_RIGHT, EastStarCommend_Press )
	file.keysRegistered = true
}

void function EastStarCommend_UnregisterKeys()
{
	if ( !file.keysRegistered )
		return
	foreach ( int button in file.meleeKeys )
		DeregisterButtonPressedCallback( button, EastStarCommend_Press )
	if ( file.meleeKeys.len() == 0 )
		DeregisterButtonPressedCallback( KEY_F, EastStarCommend_Press )
	if ( !file.meleeKeys.contains( MOUSE_WHEEL_UP ) )
		DeregisterButtonPressedCallback( MOUSE_WHEEL_UP, EastStarCommend_Previous )
	if ( !file.meleeKeys.contains( MOUSE_WHEEL_DOWN ) )
		DeregisterButtonPressedCallback( MOUSE_WHEEL_DOWN, EastStarCommend_Next )
	if ( !file.meleeKeys.contains( KEY_UP ) )
		DeregisterButtonPressedCallback( KEY_UP, EastStarCommend_Previous )
	if ( !file.meleeKeys.contains( KEY_DOWN ) )
		DeregisterButtonPressedCallback( KEY_DOWN, EastStarCommend_Next )
	file.meleeKeys.clear()
	DeregisterButtonPressedCallback( BUTTON_DPAD_RIGHT, EastStarCommend_Press )
	RegisterConCommandTriggeredCallback( "scoreboard_focus", ScoreboardFocus )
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
	if ( !EastStarCommend_WindowOpen() )
	{
		NSChatWriteLine( 1, "仅限赛前、撤离或结算时点赞。" )
		return
	}
	int selected = NSEastStarScoreboardSelectedIndex()
	if ( selected == localPlayer.GetEntIndex() )
	{
		NSChatWriteLine( 1, "不能给自己点赞。" )
		return
	}
	if ( !file.available )
	{
		NSChatWriteLine( 1, "点赞暂不可用。" )
		return
	}
	if ( file.liked )
	{
		if ( EastStarCommend_SelectedCanRevoke() )
			localPlayer.ClientCommand( "eaststar_commend revoke" )
		else
			NSChatWriteLine( 1, file.canRevoke ? "选中 [+] 玩家可撤回。" : "本局已点赞，无法撤回。" )
		return
	}
	foreach ( entity target in GetPlayerArray() )
	{
		if ( IsValid( target ) && target != localPlayer && target.GetEntIndex() == selected )
		{
			localPlayer.ClientCommand( format( "eaststar_commend slot_%d", target.GetEntIndex() ) )
			return
		}
	}
	NSChatWriteLine( 1, "请重新选择玩家。" )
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
