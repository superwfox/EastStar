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
const float EASTSTAR_SWITCH_TTDM_WARMUP = 180.0
const float EASTSTAR_SWITCH_TTDM_COOLDOWN = 180.0
const int EASTSTAR_SWITCH_TTDM_MIN_DAMAGE = 2000
const float EASTSTAR_SWITCH_TTDM_TIE = 0.1

struct EastStarSwitchRank
{
	entity player
	string uid
	float relative
}

struct
{
	table<entity, float> nextSwitchTime
	table<string, bool> ttdmSwapped
	float ttdmStartedAt = -1.0
	float ttdmNextSwitchTime = 0.0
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
	bool isTtdm = GameRules_GetGameMode() == "ttdm"
	if ( isTtdm )
	{
		file.ttdmStartedAt = Time()
		file.ttdmNextSwitchTime = 0.0
		file.ttdmSwapped.clear()
	}
	if ( GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_team_switch" ) &&
		GetConVarBool( "ns_allow_team_change" ) && EastStarSwitch_ModeAllowed() )
		Chat_ServerBroadcast( isTtdm ? "!switch 换边，满房时按分差和相对强度调队。"
			: "!switch 换边，满房时与对面一人互换。" )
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
		Chat_ServerPrivateMessage( player, format( "换边冷却中，还剩 %d 秒。", int( ceil( file.nextSwitchTime[player] - Time() ) ) ), false )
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
	if ( GameRules_GetGameMode() == "ttdm" )
	{
		EastStarSwitch_RebalanceTtdm( player, capacity )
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

int function EastStarSwitch_CompareRank( EastStarSwitchRank left, EastStarSwitchRank right )
{
	if ( left.relative > right.relative )
		return -1
	if ( left.relative < right.relative )
		return 1
	return SortStringAlphabetize( left.uid, right.uid )
}

array<EastStarSwitchRank> function EastStarSwitch_RankTeam( int team, table<string, float> strengthByUid )
{
	array<EastStarSwitchRank> ranking
	foreach ( entity player in GetPlayerArrayOfTeam( team ) )
	{
		if ( player.IsBot() || IsPrivateMatchSpectator( player ) )
			continue

		// TTDM records damage in the assault-score column of the scoreboard.
		int damage = player.GetPlayerGameStat( PGS_ASSAULT_SCORE )
		string uid = player.GetUID()
		if ( damage < EASTSTAR_SWITCH_TTDM_MIN_DAMAGE || uid == "" || uid == "0" )
			continue
		EastStarSwitchRank rank = { ... }
		rank.player = player
		rank.uid = uid
		rank.relative = ( uid in strengthByUid ) ? strengthByUid[uid] : 0.0
		ranking.append( rank )
	}
	ranking.sort( EastStarSwitch_CompareRank )
	return ranking
}

array<int> function EastStarSwitch_TtdmReferenceRanks( int gap )
{
	// Zero-based ranks in the 5v5 reference roster.
	if ( gap <= 5 )
		return [ 4 ]
	if ( gap == 6 )
		return [ 3 ]
	if ( gap <= 8 )
		return [ 2 ]
	if ( gap <= 10 )
		return [ 1 ]
	if ( gap <= 13 )
		return [ 0, 2 ]
	return [ 0, 1 ]
}

bool function EastStarSwitch_TtdmPairAvailable( EastStarSwitchRank imc, EastStarSwitchRank militia )
{
	return !( imc.uid in file.ttdmSwapped ) && !( militia.uid in file.ttdmSwapped )
}

void function EastStarSwitch_AddTtdmPair( array<int> selected, int rank, int pairedRanks,
	array<EastStarSwitchRank> imc, array<EastStarSwitchRank> militia )
{
	if ( rank < 0 || rank >= pairedRanks || selected.contains( rank ) ||
		!EastStarSwitch_TtdmPairAvailable( imc[rank], militia[rank] ) )
		return

	int higher = rank - 1
	if ( higher >= 0 && !selected.contains( higher ) &&
		EastStarSwitch_TtdmPairAvailable( imc[higher], militia[higher] ) &&
		imc[higher].relative - imc[rank].relative < EASTSTAR_SWITCH_TTDM_TIE &&
		militia[higher].relative - militia[rank].relative < EASTSTAR_SWITCH_TTDM_TIE )
		rank = higher
	selected.append( rank )
}

array<int> function EastStarSwitch_SelectTtdmPairs( int gap, int capacity,
	array<EastStarSwitchRank> imc, array<EastStarSwitchRank> militia )
{
	array<int> selected
	int pairedRanks = minint( imc.len(), militia.len() )
	if ( pairedRanks == 0 )
		return selected

	array<int> referenceRanks = EastStarSwitch_TtdmReferenceRanks( gap )
	int pairCount = minint( pairedRanks, maxint( 1, ( capacity * referenceRanks.len() + 5 ) / 10 ) )
	array<int> anchors
	foreach ( int rank in referenceRanks )
		anchors.append( ( rank * ( pairedRanks - 1 ) + 2 ) / 4 )

	// Fill extra slots with the nearest unused matching ranks, preferring the higher rank at equal distance.
	for ( int distance = 0; distance < pairedRanks && selected.len() < pairCount; distance++ )
	{
		foreach ( int anchor in anchors )
		{
			EastStarSwitch_AddTtdmPair( selected, anchor - distance, pairedRanks, imc, militia )
			if ( selected.len() == pairCount )
				break
			if ( distance > 0 )
				EastStarSwitch_AddTtdmPair( selected, anchor + distance, pairedRanks, imc, militia )
			if ( selected.len() == pairCount )
				break
		}
	}
	return selected
}

void function EastStarSwitch_RebalanceTtdm( entity requester, int capacity )
{
	float now = Time()
	if ( file.ttdmStartedAt < 0.0 || now < file.ttdmStartedAt + EASTSTAR_SWITCH_TTDM_WARMUP )
	{
		Chat_ServerPrivateMessage( requester, "满房调队需开局满 3 分钟。", false )
		return
	}
	if ( now < file.ttdmNextSwitchTime )
	{
		int seconds = int( ceil( file.ttdmNextSwitchTime - now ) )
		Chat_ServerPrivateMessage( requester, format( "调队冷却中，还剩 %d 秒。", seconds ), false )
		return
	}
	int imcScore = GameRules_GetTeamScore( TEAM_IMC )
	int militiaScore = GameRules_GetTeamScore( TEAM_MILITIA )
	int gap = maxint( imcScore, militiaScore ) - minint( imcScore, militiaScore )
	if ( gap < 4 )
	{
		Chat_ServerPrivateMessage( requester, format( "当前分差 %d，至少差 4 分才能调队。", gap ), false )
		return
	}

	table<string, float> strengthByUid
	foreach ( EastStarMetricsStrength entry in EastStarMetrics_ComputeStrengths() )
		strengthByUid[entry.uid] <- entry.strength
	array<EastStarSwitchRank> imc = EastStarSwitch_RankTeam( TEAM_IMC, strengthByUid )
	array<EastStarSwitchRank> militia = EastStarSwitch_RankTeam( TEAM_MILITIA, strengthByUid )
	array<int> selected = EastStarSwitch_SelectTtdmPairs( minint( gap, 15 ), capacity, imc, militia )
	if ( selected.len() == 0 )
	{
		Chat_ServerPrivateMessage( requester, imc.len() == 0 || militia.len() == 0
			? "两队都需要有伤害满 2000 的玩家。" : "没有可交换的同名次玩家，每人每局只调一次。", false )
		return
	}

	file.ttdmNextSwitchTime = now + EASTSTAR_SWITCH_TTDM_COOLDOWN
	foreach ( int rank in selected )
	{
		EastStarSwitchRank left = imc[rank]
		EastStarSwitchRank right = militia[rank]
		file.ttdmSwapped[left.uid] <- true
		file.ttdmSwapped[right.uid] <- true
		file.nextSwitchTime[left.player] <- now + 5.0
		file.nextSwitchTime[right.player] <- now + 5.0
		SetTeam( left.player, TEAM_MILITIA )
		SetTeam( right.player, TEAM_IMC )
		Chat_ServerPrivateMessage( left.player, "你已与对面的 " + right.player.GetPlayerName() + " 交换队伍。", false )
		Chat_ServerPrivateMessage( right.player, "你已与对面的 " + left.player.GetPlayerName() + " 交换队伍。", false )
	}
	Chat_ServerBroadcast( format( "双方比分相差 %d 分，已按相对强度交换 %d 对玩家。", gap, selected.len() ) )
}
#endif
