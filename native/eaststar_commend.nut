#if SERVER
global function EastStarCommendServer_Init
global function EastStarCommend_Result
#endif

#if CLIENT
global function EastStarCommendClient_Init
#endif

#if SERVER
struct
{
	string match
	table<string, float> joinedAt
	table<string, string> pending
	table<string, string> sent
} file

void function EastStarCommendServer_Init()
{
	if ( !NSIsDedicated() || !GetConVarBool( "ns_eaststar_enabled" ) )
		return

	file.match = NSEastStarTtdmMatchId()
	AddCallback_OnClientConnected( EastStarCommend_Connect )
	AddCallback_OnClientDisconnected( EastStarCommend_Disconnect )
	AddCallback_GameStateEnter( eGameState.Postmatch, EastStarCommend_Postmatch )
	AddClientCommandCallback( "eaststar_commend", EastStarCommend_Command )
	AddCallback_OnReceivedSayTextMessage( EastStarCommend_Chat )
	foreach ( entity player in GetPlayerArray() )
		EastStarCommend_Connect( player )
}

void function EastStarCommend_Connect( entity player )
{
	if ( !IsValid( player ) || player.IsBot() )
		return

	file.joinedAt[ player.GetUID() ] <- Time()
	if ( GetGameState() == eGameState.Postmatch )
		EastStarCommend_NotifyAvailable( player )
}

void function EastStarCommend_Disconnect( entity player )
{
	if ( IsValid( player ) && player.GetUID() in file.joinedAt )
		delete file.joinedAt[ player.GetUID() ]
}

void function EastStarCommend_Postmatch()
{
	foreach ( entity player in GetPlayerArray() )
		EastStarCommend_NotifyAvailable( player )
}

void function EastStarCommend_NotifyAvailable( entity player )
{
	if ( IsValid( player ) && !player.IsBot() )
	{
		ServerToClientStringCommand( player, "EastStarCommendAvailable" )
		string uid = player.GetUID()
		if ( uid in file.sent && file.sent[ uid ] != "" )
			ServerToClientStringCommand( player, "EastStarCommendMarked " + file.sent[ uid ] )
	}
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
	if ( GetGameState() != eGameState.Postmatch )
	{
		EastStarCommend_Message( player, "仅可在赛后结算时点赞。" )
		return
	}

	string from = player.GetUID()
	if ( from in file.sent || from in file.pending )
	{
		EastStarCommend_Message( player, from in file.sent ? "本局的点赞机会已使用。" : "点赞正在提交。" )
		return
	}

	array<entity> matches
	foreach ( entity candidate in GetPlayerArray() )
	{
		if ( !IsValid( candidate ) || candidate.IsBot() )
			continue
		string value = byName ? candidate.GetPlayerName().tolower() : candidate.GetUID()
		if ( value == targetValue.tolower() )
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

	int minimum = maxint( 0, GetConVarInt( "ns_eaststar_commend_min_seconds" ) )
	float at = Time()
	if ( !(from in file.joinedAt) || !(to in file.joinedAt) ||
		at - file.joinedAt[ from ] < float( minimum ) || at - file.joinedAt[ to ] < float( minimum ) )
	{
		EastStarCommend_Message( player, format( "双方本局均需在线满 %d 秒才能点赞。", minimum ) )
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
			ServerToClientStringCommand( player, "EastStarCommendMarked " + toUid )
		}
		else if ( reason == "ALREADY_COMMENDED" )
			EastStarCommend_Message( player, "本局的点赞机会已使用。" )
		else
			EastStarCommend_Message( player, "点赞未能提交，请稍后再试。" )
		break
	}
}
#endif

#if CLIENT
const string EASTSTAR_COMMEND_HINT = "[滚轮 / ↑↓] 选择铁驭  ·  [F] 点赞（本局 1 次）"

struct
{
	bool available = false
	bool watching = false
	bool keysRegistered = false
	string likedUid = ""
} file

void function EastStarCommendClient_Init()
{
	AddServerToClientStringCommandCallback( "EastStarCommendAvailable", EastStarCommend_Available )
	AddServerToClientStringCommandCallback( "EastStarCommendMarked", EastStarCommend_Marked )
	AddScoreboardShowCallback( EastStarCommend_ScoreboardOpened )
}

void function EastStarCommend_Available( array<string> args )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) )
		return
	file.available = true
	EastStarCommend_ScoreboardOpened()
}

void function EastStarCommend_Marked( array<string> args )
{
	if ( file.available && args.len() == 1 && args[0].len() <= 20 )
		file.likedUid = args[0]
}

void function EastStarCommend_ScoreboardOpened()
{
	if ( file.watching || !file.available )
		return
	file.watching = true
	thread EastStarCommend_WatchScoreboard()
}

bool function EastStarCommend_Focused()
{
	return GetGameState() == eGameState.Postmatch && clGlobal.showingScoreboard &&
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
	while ( IsValid( localPlayer ) && clGlobal.showingScoreboard && GetGameState() != eGameState.Postmatch )
		WaitFrame()
	if ( !IsValid( localPlayer ) || !clGlobal.showingScoreboard || GetGameState() != eGameState.Postmatch )
		return

	SetScoreboardUpdateCallback( EastStarCommend_UpdateRow )
	ScoreboardFocus( localPlayer )
	WaitFrame()
	if ( NSEastStarScoreboardSelectedIndex() == localPlayer.GetEntIndex() && GetPlayerArray().len() > 1 )
		ScoreboardSelectNextPlayer( localPlayer )

	while ( GetGameState() == eGameState.Postmatch && clGlobal.showingScoreboard )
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
	if ( !IsValid( localPlayer ) || !EastStarCommend_Focused() || file.likedUid != "" )
		return
	int selected = NSEastStarScoreboardSelectedIndex()
	foreach ( entity target in GetPlayerArray() )
	{
		if ( IsValid( target ) && target != localPlayer && target.GetEntIndex() == selected )
		{
			localPlayer.ClientCommand( "eaststar_commend " + target.GetUID() )
			return
		}
	}
}

void function EastStarCommend_UpdateRow( entity player, var rui )
{
	if ( GetGameState() == eGameState.Postmatch && file.likedUid != "" && player.GetUID() == file.likedUid )
	{
		string name = player.GetPlayerNameWithClanTag()
		if ( player.HasBadReputation() )
			name = "* " + name
		RuiSetString( rui, "playerName", name + "  已赞" )
	}
}
#endif
