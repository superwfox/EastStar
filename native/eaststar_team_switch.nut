#if CLIENT
global function EastStarSwitch_Send
#endif

#if SERVER
global function EastStarSwitch_Init
#endif

#if CLIENT
void function EastStarSwitch_Send()
{
	entity player = GetLocalClientPlayer()
	if ( IsValid( player ) && GetConVarBool( "ns_eaststar_enabled" ) )
		player.ClientCommand( "changeteam" )
}
#endif

#if SERVER
struct
{
	table<entity, float> nextSwitchTime
} file

void function EastStarSwitch_Init()
{
	if ( !NSIsDedicated() )
		return
	EastStarSwitch_SetRequestCallback( EastStarSwitch_Request )
	AddCallback_OnReceivedSayTextMessage( EastStarSwitch_Chat )
	AddCallback_OnClientDisconnected( EastStarSwitch_Disconnect )
	AddCallback_GameStateEnter( eGameState.Playing, EastStarSwitch_Remind )
}

bool function EastStarSwitch_ModeAllowed()
{
	string mode = GameRules_GetGameMode()
	return GetCurrentPlaylistVarInt( "max_teams", 2 ) == 2 && !IsFFAGame() && mode != FD && !IsFDMode( mode )
}

void function EastStarSwitch_Remind()
{
	if ( GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_team_switch" ) &&
		GetConVarBool( "ns_allow_team_change" ) && EastStarSwitch_ModeAllowed() )
		Chat_ServerBroadcast( "自由换边：在聊天或控制台输入 !switch 或 ！switch。满房时按当局 K/D 交换。" )
}

ClServer_MessageStruct function EastStarSwitch_Chat( ClServer_MessageStruct message )
{
	if ( message.shouldBlock || !GetConVarBool( "ns_eaststar_enabled" ) )
		return message
	string text = strip( message.message )
	int prefixLength = text.find( "!" ) == 0 ? 1 : ( text.find( "！" ) == 0 ? "！".len() : 0 )
	if ( prefixLength > 0 && strip( text.slice( prefixLength ) ).tolower() == "switch" )
	{
		message.shouldBlock = true
		ClientCommandCallbackChangeTeam( message.player, [] )
	}
	return message
}

void function EastStarSwitch_Disconnect( entity player )
{
	if ( player in file.nextSwitchTime )
		delete file.nextSwitchTime[player]
}

float function EastStarSwitch_Kd( entity player )
{
	return float( player.GetPlayerGameStat( PGS_KILLS ) ) / maxint( 1, player.GetPlayerGameStat( PGS_DEATHS ) )
}

bool function EastStarSwitch_Request( entity player, bool modeAllowsSwitch )
{
	if ( !GetConVarBool( "ns_eaststar_team_switch" ) || !GetConVarBool( "ns_allow_team_change" ) )
	{
		Chat_ServerPrivateMessage( player, "本服未开启自由换边。", false )
		return true
	}
	int team = player.GetTeam()
	if ( !modeAllowsSwitch || !EastStarSwitch_ModeAllowed() || IsPrivateMatchSpectator( player ) ||
		( team != TEAM_IMC && team != TEAM_MILITIA ) )
	{
		Chat_ServerPrivateMessage( player, "当前模式或观战状态无法换边。", false )
		return true
	}
	if ( !GamePlaying() )
	{
		Chat_ServerPrivateMessage( player, "对局进行中才可换边。", false )
		return true
	}
	if ( player in file.nextSwitchTime && Time() < file.nextSwitchTime[player] )
	{
		Chat_ServerPrivateMessage( player, "换边间隔为 5 秒，请稍后再试。", false )
		return true
	}

	int destination = GetOtherTeam( team )
	int capacity = GetCurrentPlaylistVarInt( "max_players", 6 )
	if ( GetPlayerArray().len() < capacity )
	{
		SetTeam( player, destination )
		file.nextSwitchTime[player] <- Time() + 5.0
		Chat_ServerPrivateMessage( player, "已切换到对面队伍。", false )
		return true
	}

	entity partner = null
	float lowestKd = 0.0
	foreach ( entity other in GetPlayerArrayOfTeam( destination ) )
	{
		if ( other.IsBot() || IsPrivateMatchSpectator( other ) )
			continue
		float kd = EastStarSwitch_Kd( other )
		if ( !IsValid( partner ) || kd < lowestKd )
		{
			partner = other
			lowestKd = kd
		}
	}
	if ( !IsValid( partner ) )
	{
		Chat_ServerPrivateMessage( player, "房间已满，对面暂无可交换的玩家。", false )
		return true
	}
	float requesterKd = EastStarSwitch_Kd( player )
	if ( requesterKd < lowestKd )
	{
		Chat_ServerPrivateMessage( player, format( "无法换边：你的当局 K/D %.2f 低于对面最低 K/D %.2f。", requesterKd, lowestKd ), false )
		return true
	}

	SetTeam( partner, team )
	SetTeam( player, destination )
	file.nextSwitchTime[partner] <- Time() + 5.0
	file.nextSwitchTime[player] <- Time() + 5.0
	Chat_ServerPrivateMessage( player, "已与你对面的 " + partner.GetPlayerName() + " 交换队伍。", false )
	Chat_ServerPrivateMessage( partner, "房间已满，你已与 " + player.GetPlayerName() + " 交换队伍。", false )
	return true
}
#endif
