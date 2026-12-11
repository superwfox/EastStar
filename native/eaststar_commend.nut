#if SERVER
global function EastStarCommendServer_Init
global function EastStarCommend_Result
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
} file
#endif

#if CLIENT
struct
{
	int observedState = -1
	float graceEndsAt = -1.0
	bool available = false
	bool watching = false
	bool keysRegistered = false
	bool liked = false
	entity likedTarget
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

void function EastStarCommend_NotifyMarked( entity player, string targetUid )
{
	foreach ( entity target in GetPlayerArray() )
	{
		if ( IsValid( target ) && target.GetUID() == targetUid )
		{
			ServerToClientStringCommand( player, format( "EastStarCommendMarked %d", target.GetEncodedEHandle() ) )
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
		EastStarCommend_Submit( player, args[0], false )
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

void function EastStarCommend_Result( string fromUid, string toUid, bool ok, string reason, string matchId )
{
	if ( matchId != file.match || !(fromUid in file.pending) || file.pending[ fromUid ] != toUid )
		return
	delete file.pending[ fromUid ]

	if ( ok || reason == "ALREADY_COMMENDED" )
		file.sent[ fromUid ] <- ok ? toUid : ""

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
const string EASTSTAR_COMMEND_HINT = "[滚轮 / ↑↓] 选择铁驭  ·  [F] 点赞（本局 1 次）"

void function EastStarCommendClient_Init()
{
	AddServerToClientStringCommandCallback( "EastStarCommendAvailable", EastStarCommend_Available )
	AddServerToClientStringCommandCallback( "EastStarCommendMarked", EastStarCommend_Marked )
	AddScoreboardShowCallback( EastStarCommend_ScoreboardOpened )
	for ( int state = 0; state < eGameState._count_; state++ )
		AddCallback_GameStateEnter( state, EastStarCommend_ClientPhaseChanged )
}

void function EastStarCommend_ClientPhaseChanged()
{
	EastStarCommend_TrackPhase()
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
	if ( !file.available )
		return

	file.liked = true
	if ( args.len() == 1 )
	{
		int handle
		try
		{
			handle = args[0].tointeger()
		}
		catch ( ignored )
		{
			return
		}
		if ( handle != 0 && handle != -1 )
			file.likedTarget = GetEntityFromEncodedEHandle( handle )
	}
}

void function EastStarCommend_ScoreboardOpened()
{
	if ( file.watching || !file.available || !clGlobal.showingScoreboard || !EastStarCommend_WindowOpen() )
		return
	file.watching = true
	thread EastStarCommend_WatchScoreboard()
}

bool function EastStarCommend_Focused()
{
	return EastStarCommend_WindowOpen() && clGlobal.showingScoreboard &&
		NSEastStarScoreboardSelectedIndex() > 0 && GetConVarBool( "ns_eaststar_enabled" )
}

void function EastStarCommend_WatchScoreboard()
{
	EndSignal( clGlobal.signalDummy, "OnHideScoreboard" )
	OnThreadEnd( function() : ()
	{
		EastStarCommend_UnregisterKeys()
		file.watching = false
	} )

	// The stock show callback runs before the scoreboard sets its default footer.
	WaitFrame()
	entity localPlayer = GetLocalClientPlayer()
	if ( !IsValid( localPlayer ) || !clGlobal.showingScoreboard || !EastStarCommend_WindowOpen() )
		return

	SetScoreboardUpdateCallback( EastStarCommend_UpdateRow )
	ScoreboardFocus( localPlayer )
	WaitFrame()
	if ( NSEastStarScoreboardSelectedIndex() == localPlayer.GetEntIndex() && GetPlayerArray().len() > 1 )
		ScoreboardSelectNextPlayer( localPlayer )

	while ( EastStarCommend_WindowOpen() && clGlobal.showingScoreboard )
	{
		if ( EastStarCommend_Focused() )
		{
			if ( !file.keysRegistered )
				EastStarCommend_RegisterKeys()
			RuiSetString( GetScoreBoardFooterRui(), "footerText", EASTSTAR_COMMEND_HINT )
		}
		else
			EastStarCommend_UnregisterKeys()
		WaitFrame()
	}

	if ( clGlobal.showingScoreboard && IsValid( localPlayer ) )
	{
		ScoreboardLoseFocus( localPlayer )
		var footer = GetScoreBoardFooterRui()
		RuiSetGameTime( footer, "startFadeTime", Time() )
		RuiSetString( footer, "footerText", Localize( "#RIGHT_SCOREBOARD_FOCUS" ) )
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
	if ( !IsValid( localPlayer ) || !EastStarCommend_Focused() || file.liked )
		return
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
	if ( EastStarCommend_WindowOpen() && IsValid( file.likedTarget ) && player == file.likedTarget )
	{
		string name = player.GetPlayerNameWithClanTag()
		if ( player.HasBadReputation() )
			name = "* " + name
		RuiSetString( rui, "playerName", name + "  已赞" )
	}
}
#endif
