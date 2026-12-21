global function EastStarBalance_Init

#if HAS_EASTSTAR_TTDM_METRICS
struct EastStarBalanceRank
{
	string uid
	float score
	float weightedDamage
}

struct
{
	bool recording = false
	bool started = false
} file

void function EastStarBalance_Init()
{
	if ( !NSIsDedicated() )
		return
	AddCallback_GameStateEnter( eGameState.Prematch, EastStarBalance_Start )
	AddCallback_GameStateEnter( eGameState.WinnerDetermined, EastStarBalance_Finish )
}

bool function EastStarBalance_Enabled()
{
	return GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_team_balance" )
		&& GameRules_GetGameMode() == "ttdm"
}

bool function EastStarBalance_IsCompetitor( entity player )
{
	if ( player.IsBot() || IsPrivateMatchSpectator( player ) )
		return false
	int team = player.GetTeam()
	return team == TEAM_IMC || team == TEAM_MILITIA
}

void function EastStarBalance_Start()
{
	if ( file.started )
		return
	file.started = true
	string previous = NSEastStarSwapBalanceRanks( "" )
	file.recording = EastStarBalance_Enabled()
	if ( !file.recording )
		return

	table<string, entity> available
	array<string> roster
	foreach ( entity player in GetPlayerArray() )
	{
		if ( !EastStarBalance_IsCompetitor( player ) )
			continue
		string uid = player.GetUID()
		if ( uid == "" || uid == "0" || uid in available )
			continue
		available[uid] <- player
		roster.append( uid )
	}
	if ( previous == "" || roster.len() < 2 )
		return

	array<string> ranked
	foreach ( string uid in split( previous, " " ) )
	{
		if ( uid in available )
			ranked.append( uid )
	}
	if ( ranked.len() == 0 )
		return
	foreach ( string uid in roster )
	{
		if ( !ranked.contains( uid ) )
			ranked.append( uid )
	}
	for ( int i = 0; i < ranked.len(); i++ )
	{
		entity player = available[ranked[i]]
		int leg = i % 4
		int team = ( leg == 0 || leg == 3 ) ? TEAM_IMC : TEAM_MILITIA
		if ( player.GetTeam() != team )
			SetTeam( player, team )
	}
}

int function EastStarBalance_Compare( EastStarBalanceRank a, EastStarBalanceRank b )
{
	if ( a.score > b.score )
		return -1
	if ( a.score < b.score )
		return 1
	if ( a.weightedDamage > b.weightedDamage )
		return -1
	if ( a.weightedDamage < b.weightedDamage )
		return 1
	return SortStringAlphabetize( a.uid, b.uid )
}

void function EastStarBalance_Finish()
{
	if ( !file.recording )
		return
	file.recording = false
	if ( !EastStarBalance_Enabled() )
		return

	array<EastStarBalanceRank> ranking
	foreach ( EastStarMetricsBalanceScore entry in EastStarMetrics_ComputeBalanceScores() )
	{
		if ( !IsValid( entry.player ) || !EastStarBalance_IsCompetitor( entry.player ) )
			continue
		EastStarBalanceRank rank = { ... }
		rank.uid = entry.uid
		rank.score = entry.balanceScore
		rank.weightedDamage = entry.weightedDamage
		ranking.append( rank )
	}
	if ( ranking.len() < 2 )
		return

	ranking.sort( EastStarBalance_Compare )
	string serialized = ""
	foreach ( EastStarBalanceRank rank in ranking )
		serialized += rank.uid + " "
	NSEastStarSwapBalanceRanks( serialized )
}
#else
void function EastStarBalance_Init()
{
	if ( NSIsDedicated() )
		printt( "EastStar.TeamBalance requires EastStar.TtdmMetrics." )
}
#endif
