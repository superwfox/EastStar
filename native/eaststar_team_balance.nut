global function EastStarBalance_Init

struct EastStarBalanceStats
{
	float weightedOutput = 0.0
	float receivedDamage = 0.0
	float dangerUntil = -1.0
}

struct EastStarBalanceRank
{
	string uid
	float score
}

struct
{
	table<string, EastStarBalanceStats> stats
	bool recording = false
	bool started = false
	float damageThreshold = 0.0
	float receivedPenalty = 1.0
} file

void function EastStarBalance_Init()
{
	if ( !NSIsDedicated() )
		return
	EastStarBalance_SetDamageCallback( EastStarBalance_RecordDamage )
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

	file.damageThreshold = max( 0.0, GetConVarFloat( "ns_eaststar_balance_danger_min_damage" ) )
	file.receivedPenalty = max( 0.0, GetConVarFloat( "ns_eaststar_balance_received_penalty" ) )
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
		EastStarBalanceStats stats = { ... }
		file.stats[uid] <- stats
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

float function EastStarBalance_TitanWeight( entity player )
{
	if ( !player.IsTitan() )
		return 1.0
	entity soul = player.GetTitanSoul()
	if ( !IsValid( soul ) )
		return 1.0
	string settings = PlayerSettingsIndexToName( soul.GetPlayerSettingsNum() )
	var name = Dev_GetPlayerSettingByKeyField_Global( settings, "titanCharacterName" )
	if ( typeof name != "string" )
		return 1.0
	switch ( expect string( name ) )
	{
		case "ronin": return 0.84
		case "legion": return 0.92
		case "vanguard": return 0.93
		case "scorch": return 1.06
		case "ion": return 1.09
		case "northstar": return 1.12
		case "tone": return 1.15
	}
	return 1.0
}

void function EastStarBalance_RecordDamage( entity attacker, entity victim, float damage )
{
	if ( !file.recording || damage <= 0.0 || attacker == victim || attacker.GetTeam() == victim.GetTeam() )
		return
	int state = GetGameState()
	if ( ( state != eGameState.Playing && state != eGameState.SuddenDeath ) ||
		!EastStarBalance_IsCompetitor( attacker ) || !EastStarBalance_IsCompetitor( victim ) )
		return
	string attackerUid = attacker.GetUID()
	string victimUid = victim.GetUID()
	if ( attackerUid == "" || victimUid == "" || attackerUid == "0" || victimUid == "0" || attackerUid == victimUid )
		return
	if ( !( attackerUid in file.stats ) )
	{
		EastStarBalanceStats stats = { ... }
		file.stats[attackerUid] <- stats
	}
	if ( !( victimUid in file.stats ) )
	{
		EastStarBalanceStats stats = { ... }
		file.stats[victimUid] <- stats
	}

	float now = Time()
	EastStarBalanceStats output = file.stats[attackerUid]
	output.weightedOutput += damage * EastStarBalance_TitanWeight( attacker ) * ( now < output.dangerUntil ? 1.15 : 1.0 )
	file.stats[attackerUid] = output
	EastStarBalanceStats received = file.stats[victimUid]
	received.receivedDamage += damage
	if ( damage >= file.damageThreshold )
		received.dangerUntil = now + 5.0
	file.stats[victimUid] = received
}

int function EastStarBalance_Compare( EastStarBalanceRank a, EastStarBalanceRank b )
{
	if ( a.score > b.score )
		return -1
	if ( a.score < b.score )
		return 1
	return SortStringAlphabetize( a.uid, b.uid )
}

void function EastStarBalance_Finish()
{
	if ( !file.recording )
		return
	file.recording = false
	if ( !EastStarBalance_Enabled() || file.stats.len() < 2 )
		return

	array<EastStarBalanceRank> ranking
	foreach ( string uid, EastStarBalanceStats stats in file.stats )
	{
		EastStarBalanceRank rank = { ... }
		rank.uid = uid
		rank.score = stats.weightedOutput - file.receivedPenalty * stats.receivedDamage
		ranking.append( rank )
	}
	ranking.sort( EastStarBalance_Compare )
	string serialized = ""
	foreach ( EastStarBalanceRank rank in ranking )
		serialized += rank.uid + " "
	NSEastStarSwapBalanceRanks( serialized )
}
