global function EastStarMetrics_Init
global function EastStarMetrics_IsActive
global function EastStarMetrics_ComputeStrengths
global function EastStarMetrics_ComputeBalanceScores
global function EastStarMetrics_GetBreakdown
global function EastStarMetrics_GetEffectiveDeaths
global struct EastStarMetricsStrength
global struct EastStarMetricsBalanceScore

const int EASTSTAR_TITAN_TYPE_COUNT = 9

global struct EastStarMetricsStrength
{
	entity player = null
	string uid = ""
	int team = TEAM_UNASSIGNED
	int deaths = 0
	float weightedDamage = 0.0
	float effectiveDeaths = 1.0
	float strength = 0.0
}

global struct EastStarMetricsBalanceScore
{
	entity player = null
	string uid = ""
	int team = TEAM_UNASSIGNED
	float weightedDamage = 0.0
	float receivedDamage = 0.0
	float activeSeconds = 0.0
	float balanceScore = 0.0
}

struct EastStarMetricsSnapshot
{
	array<EastStarMetricsStrength> strengths
	array<EastStarMetricsBalanceScore> balanceScores
}

struct EastStarDamageBucket
{
	int atkIdx = 0
	int vicIdx = 0
	int inDanger = 0
	float rawDamage = 0.0
}

struct EastStarPlayerMetrics
{
	string uid = ""
	int lastTeam = TEAM_UNASSIGNED
	int lastDeaths = 0
	float dangerUntil = -1.0
	float weightedDamage = 0.0
	float receivedDamage = 0.0
	float joinedAt = -1.0
	float disconnectedEffDeaths = -1.0
	table<string, EastStarDamageBucket> breakdown
}

struct
{
	bool recording = false
	bool fetchingConfig = false
	bool hasFinalSnapshot = false
	int configVersion = 1
	float dangerWindowSec = 5.0
	float dangerMultiplier = 1.15
	string configSig = ""
	array< array<float> > mult
	table<string, EastStarPlayerMetrics> players
	array<EastStarMetricsStrength> finalStrengths
	array<EastStarMetricsBalanceScore> finalBalanceScores
	table<string, float> finalEffDeaths
	table<string, array> finalBreakdowns
} file

void function EastStarMetrics_Init()
{
	EastStarMetrics_LoadDefaults()
	if ( !NSIsDedicated() )
		return

	string cached = NSEastStarGetCachedMatchupConfig()
	if ( cached != "" )
		EastStarMetrics_ApplyConfigJson( cached, false )

	EastStarBalance_SetDamageCallback( EastStarMetrics_RecordDamage )
	AddCallback_GameStateEnter( eGameState.Prematch, EastStarMetrics_OnPrematch )
	AddCallback_GameStateEnter( eGameState.Playing, EastStarMetrics_OnPlaying )
	AddCallback_GameStateEnter( eGameState.WinnerDetermined, EastStarMetrics_OnWinner )
	AddCallback_OnClientDisconnected( EastStarMetrics_OnDisconnect )

	if ( EastStarMetrics_IsActive() )
		thread EastStarMetrics_FetchConfigThread()
}

bool function EastStarMetrics_IsActive()
{
	return NSIsDedicated() && GetConVarBool( "ns_eaststar_enabled" ) && GameRules_GetGameMode() == "ttdm"
}

bool function EastStarMetrics_IsCompetitor( entity player )
{
	if ( !IsValid( player ) || player.IsBot() || IsPrivateMatchSpectator( player ) )
		return false
	int team = player.GetTeam()
	return team == TEAM_IMC || team == TEAM_MILITIA
}

int function EastStarMetrics_NameToIdx( string name )
{
	switch ( strip( name ).tolower() )
	{
		case "legion": return 1
		case "ronin": return 2
		case "northstar": return 3
		case "scorch": return 4
		case "tone": return 5
		case "monarch":
		case "vanguard": return 6
		case "ion": return 7
	}
	return -1
}

int function EastStarMetrics_TitanIdx( entity player )
{
	if ( !IsValid( player ) || !player.IsTitan() )
		return 0
	entity soul = player.GetTitanSoul()
	if ( !IsValid( soul ) )
		return 8
	string settings = PlayerSettingsIndexToName( soul.GetPlayerSettingsNum() )
	var name = Dev_GetPlayerSettingByKeyField_Global( settings, "titanCharacterName" )
	if ( typeof name != "string" )
		return 8
	int idx = EastStarMetrics_NameToIdx( expect string( name ) )
	return idx > 0 ? idx : 8
}

array< array<float> > function EastStarMetrics_BuildMatrix( float advantage, float disadvantage, array< array<int> > edges )
{
	array< array<float> > matrix
	for ( int i = 0; i < EASTSTAR_TITAN_TYPE_COUNT; i++ )
	{
		array<float> row
		for ( int j = 0; j < EASTSTAR_TITAN_TYPE_COUNT; j++ )
			row.append( 1.0 )
		matrix.append( row )
	}
	foreach ( array<int> edge in edges )
	{
		int adv = edge[0]
		int disadv = edge[1]
		if ( adv >= 1 && adv <= 7 && disadv >= 1 && disadv <= 7 && adv != disadv )
		{
			matrix[adv][disadv] = advantage
			matrix[disadv][adv] = disadvantage
		}
	}
	return matrix
}

string function EastStarMetrics_ConfigSig( int version, float advantage, float disadvantage,
	float dangerWindowSec, float dangerMultiplier, array< array<int> > edges )
{
	array<string> edgeKeys
	foreach ( array<int> edge in edges )
		edgeKeys.append( format( "%d>%d", edge[0], edge[1] ) )
	edgeKeys.sort( SortStringAlphabetize )
	string joined = ""
	foreach ( string key in edgeKeys )
		joined += ( joined == "" ? "" : "," ) + key
	return format( "v%d|%.6f|%.6f|%.6f|%.6f|%s", version, advantage, disadvantage, dangerWindowSec, dangerMultiplier, joined )
}

void function EastStarMetrics_LoadDefaults()
{
	array< array<int> > edges = [
		[ 1, 6 ], // legion > monarch
		[ 1, 3 ], // legion > northstar
		[ 2, 1 ], // ronin > legion
		[ 7, 1 ], // ion > legion
		[ 5, 1 ], // tone > legion
		[ 2, 5 ], // ronin > tone
		[ 6, 2 ], // monarch > ronin
		[ 2, 4 ], // ronin > scorch
		[ 3, 2 ], // northstar > ronin
		[ 5, 7 ], // tone > ion
		[ 7, 4 ], // ion > scorch
		[ 3, 4 ], // northstar > scorch
		[ 6, 5 ], // monarch > tone
		[ 6, 4 ]  // monarch > scorch
	]
	file.configVersion = 1
	file.dangerWindowSec = 5.0
	file.dangerMultiplier = 1.15
	file.mult = EastStarMetrics_BuildMatrix( 0.9, 1.1, edges )
	file.configSig = EastStarMetrics_ConfigSig( 1, 0.9, 1.1, 5.0, 1.15, edges )
}

bool function EastStarMetrics_IsNum( var value )
{
	string kind = typeof value
	return kind == "int" || kind == "float"
}

float function EastStarMetrics_AsFloat( var value )
{
	if ( typeof value == "int" )
		return float( expect int( value ) )
	return expect float( value )
}

int function EastStarMetrics_AsInt( var value )
{
	if ( typeof value == "int" )
		return expect int( value )
	return int( expect float( value ) )
}

bool function EastStarMetrics_ApplyConfigJson( string jsonStr, bool announce )
{
	table data = DecodeJSON( jsonStr, false )
	if ( !( "version" in data ) || !( "advantage" in data ) || !( "disadvantage" in data ) ||
		!( "dangerWindowSec" in data ) || !( "dangerMultiplier" in data ) || !( "matchups" in data ) )
		return false
	if ( !EastStarMetrics_IsNum( data["version"] ) || !EastStarMetrics_IsNum( data["advantage"] ) ||
		!EastStarMetrics_IsNum( data["disadvantage"] ) || !EastStarMetrics_IsNum( data["dangerWindowSec"] ) ||
		!EastStarMetrics_IsNum( data["dangerMultiplier"] ) || typeof data["matchups"] != "array" )
		return false

	int version = EastStarMetrics_AsInt( data["version"] )
	float advantage = EastStarMetrics_AsFloat( data["advantage"] )
	float disadvantage = EastStarMetrics_AsFloat( data["disadvantage"] )
	float dangerWindowSec = EastStarMetrics_AsFloat( data["dangerWindowSec"] )
	float dangerMultiplier = EastStarMetrics_AsFloat( data["dangerMultiplier"] )
	if ( version < 1 || advantage <= 0.0 || advantage > 10.0 || disadvantage <= 0.0 || disadvantage > 10.0 ||
		dangerWindowSec < 0.0 || dangerWindowSec > 60.0 || dangerMultiplier <= 0.0 || dangerMultiplier > 10.0 )
		return false

	array< array<int> > edges
	foreach ( var rawEdge in expect array( data["matchups"] ) )
	{
		if ( typeof rawEdge != "array" )
			return false
		array edge = expect array( rawEdge )
		if ( edge.len() != 2 || typeof edge[0] != "string" || typeof edge[1] != "string" )
			return false
		int advIdx = EastStarMetrics_NameToIdx( expect string( edge[0] ) )
		int disadvIdx = EastStarMetrics_NameToIdx( expect string( edge[1] ) )
		if ( advIdx < 1 || disadvIdx < 1 || advIdx == disadvIdx )
			return false
		edges.append( [ advIdx, disadvIdx ] )
	}

	string nextSig = EastStarMetrics_ConfigSig( version, advantage, disadvantage, dangerWindowSec, dangerMultiplier, edges )
	if ( nextSig != file.configSig )
	{
		file.configVersion = version
		file.dangerWindowSec = dangerWindowSec
		file.dangerMultiplier = dangerMultiplier
		file.mult = EastStarMetrics_BuildMatrix( advantage, disadvantage, edges )
		file.configSig = nextSig
		NSEastStarSetCachedMatchupConfig( jsonStr, announce )
	}
	return true
}

void function EastStarMetrics_FetchConfigThread()
{
	if ( file.fetchingConfig )
		return
	file.fetchingConfig = true
	if ( NSEastStarRequestMatchupConfig() )
	{
		for ( int i = 0; i < 60; i++ )
		{
			string res = NSEastStarPollMatchupConfig()
			if ( res != "" )
			{
				if ( res.find( "ok:" ) == 0 )
					EastStarMetrics_ApplyConfigJson( res.slice( 3 ), true )
				break
			}
			wait 0.1
		}
	}
	file.fetchingConfig = false
}

EastStarPlayerMetrics function EastStarMetrics_EnsurePlayer( entity player )
{
	string uid = player.GetUID()
	if ( !( uid in file.players ) )
	{
		EastStarPlayerMetrics fresh = { ... }
		fresh.uid = uid
		file.players[uid] <- fresh
	}
	EastStarPlayerMetrics m = file.players[uid]
	m.lastTeam = player.GetTeam()
	m.lastDeaths = player.GetPlayerGameStat( PGS_DEATHS )
	m.disconnectedEffDeaths = -1.0
	int state = GetGameState()
	if ( ( state == eGameState.Playing || state == eGameState.SuddenDeath ) && m.joinedAt < 0.0 )
		m.joinedAt = Time()
	return m
}

void function EastStarMetrics_OnPrematch()
{
	file.players.clear()
	file.finalStrengths = []
	file.finalBalanceScores = []
	file.finalEffDeaths.clear()
	file.finalBreakdowns.clear()
	file.hasFinalSnapshot = false
	file.recording = EastStarMetrics_IsActive()
	if ( !file.recording )
		return

	foreach ( entity player in GetPlayerArray() )
	{
		if ( !EastStarMetrics_IsCompetitor( player ) )
			continue
		string uid = player.GetUID()
		if ( uid == "" || uid == "0" )
			continue
		EastStarMetrics_EnsurePlayer( player )
	}
	thread EastStarMetrics_FetchConfigThread()
}

void function EastStarMetrics_OnPlaying()
{
	if ( file.hasFinalSnapshot )
		return
	if ( !file.recording )
		file.recording = EastStarMetrics_IsActive()
	if ( !file.recording )
		return

	foreach ( entity player in GetPlayerArray() )
	{
		if ( !EastStarMetrics_IsCompetitor( player ) )
			continue
		string uid = player.GetUID()
		if ( uid == "" || uid == "0" )
			continue
		EastStarMetrics_EnsurePlayer( player )
	}
}

float function EastStarMetrics_CalcEffectiveDeaths( entity player, int deaths )
{
	float remainingRatio = 0.0
	if ( IsValid( player ) && IsAlive( player ) && player.IsTitan() )
	{
		entity soul = player.GetTitanSoul()
		bool doomed = IsValid( soul ) && GetDoomedState( player )
		int maxHealth = player.GetMaxHealth()
		if ( !doomed && maxHealth > 0 )
		{
			float ratio = float( player.GetHealth() ) / float( maxHealth )
			if ( ratio > 0.0 )
				remainingRatio = min( 1.0, ratio )
		}
	}
	return max( float( deaths ) + ( 1.0 - remainingRatio ), 1.0 )
}

void function EastStarMetrics_OnDisconnect( entity player )
{
	if ( !file.recording || file.hasFinalSnapshot || !IsValid( player ) )
		return
	string uid = player.GetUID()
	if ( uid == "" || uid == "0" || !( uid in file.players ) )
		return
	if ( GetGameState() == eGameState.Prematch )
	{
		delete file.players[uid]
		return
	}
	EastStarPlayerMetrics m = file.players[uid]
	m.lastTeam = player.GetTeam()
	m.lastDeaths = player.GetPlayerGameStat( PGS_DEATHS )
	m.disconnectedEffDeaths = EastStarMetrics_CalcEffectiveDeaths( player, m.lastDeaths )
}

void function EastStarMetrics_RecordDamage( entity attacker, entity victim, float damage )
{
	if ( !file.recording || file.hasFinalSnapshot || damage <= 0.0 || !IsValid( attacker ) || !IsValid( victim ) ||
		attacker == victim || attacker.GetTeam() == victim.GetTeam() )
		return
	int state = GetGameState()
	if ( ( state != eGameState.Playing && state != eGameState.SuddenDeath ) ||
		!EastStarMetrics_IsCompetitor( attacker ) || !EastStarMetrics_IsCompetitor( victim ) )
		return

	string attackerUid = attacker.GetUID()
	string victimUid = victim.GetUID()
	if ( attackerUid == "" || victimUid == "" || attackerUid == "0" || victimUid == "0" || attackerUid == victimUid )
		return

	float now = Time()
	int atkIdx = EastStarMetrics_TitanIdx( attacker )
	int vicIdx = EastStarMetrics_TitanIdx( victim )

	EastStarPlayerMetrics atkMetrics = EastStarMetrics_EnsurePlayer( attacker )
	int inDanger = ( now < atkMetrics.dangerUntil ) ? 1 : 0
	float mult = file.mult[atkIdx][vicIdx]
	float dangerMult = inDanger == 1 ? file.dangerMultiplier : 1.0
	atkMetrics.weightedDamage += damage * mult * dangerMult

	string bucketKey = format( "%d:%d:%d", atkIdx, vicIdx, inDanger )
	if ( !( bucketKey in atkMetrics.breakdown ) )
	{
		EastStarDamageBucket bucket = { ... }
		bucket.atkIdx = atkIdx
		bucket.vicIdx = vicIdx
		bucket.inDanger = inDanger
		atkMetrics.breakdown[bucketKey] <- bucket
	}
	atkMetrics.breakdown[bucketKey].rawDamage += damage

	EastStarPlayerMetrics vicMetrics = EastStarMetrics_EnsurePlayer( victim )
	vicMetrics.receivedDamage += damage
	vicMetrics.dangerUntil = now + file.dangerWindowSec
}

array function EastStarMetrics_FormatBreakdown( EastStarPlayerMetrics m )
{
	array<string> keys
	foreach ( string k, EastStarDamageBucket b in m.breakdown )
		keys.append( k )
	keys.sort( SortStringAlphabetize )

	array result
	foreach ( string k in keys )
	{
		EastStarDamageBucket b = m.breakdown[k]
		int rounded = int( floor( b.rawDamage + 0.5 ) )
		if ( rounded > 0 )
			result.append( [ b.atkIdx, b.vicIdx, b.inDanger, rounded ] )
	}
	return result
}

EastStarMetricsSnapshot function EastStarMetrics_BuildSnapshot( bool freeze )
{
	EastStarMetricsSnapshot snapshot
	if ( !EastStarMetrics_IsActive() )
		return snapshot

	float snapshotTime = Time()
	table<string, entity> connected
	foreach ( entity player in GetPlayerArray() )
	{
		if ( !EastStarMetrics_IsCompetitor( player ) )
			continue
		string uid = player.GetUID()
		if ( uid == "" || uid == "0" || uid in connected )
			continue
		connected[uid] <- player
	}

	table<string, bool> seen
	array<string> uids
	foreach ( string uid, EastStarPlayerMetrics m in file.players )
	{
		seen[uid] <- true
		uids.append( uid )
	}
	foreach ( string uid, entity player in connected )
	{
		if ( !( uid in seen ) )
		{
			seen[uid] <- true
			uids.append( uid )
		}
	}

	float imcWeighted = 0.0
	float imcEffDeaths = 0.0
	float mltWeighted = 0.0
	float mltEffDeaths = 0.0

	array<EastStarMetricsStrength> candidates
	foreach ( string uid in uids )
	{
		entity player = ( uid in connected ) ? connected[uid] : null
		int team = TEAM_UNASSIGNED
		int deaths = 0
		float effDeaths = 1.0
		if ( IsValid( player ) )
		{
			team = player.GetTeam()
			deaths = player.GetPlayerGameStat( PGS_DEATHS )
			effDeaths = EastStarMetrics_CalcEffectiveDeaths( player, deaths )
		}
		else if ( uid in file.players )
		{
			EastStarPlayerMetrics m = file.players[uid]
			team = m.lastTeam
			deaths = m.lastDeaths
			effDeaths = m.disconnectedEffDeaths >= 1.0 ? m.disconnectedEffDeaths : max( float( deaths ) + 1.0, 1.0 )
		}
		if ( team != TEAM_IMC && team != TEAM_MILITIA )
			continue

		float weightedDamage = ( uid in file.players ) ? file.players[uid].weightedDamage : 0.0
		bool zeroParticipant = ( weightedDamage == 0.0 && deaths == 0 )
		if ( !zeroParticipant )
		{
			if ( team == TEAM_IMC )
			{
				imcWeighted += weightedDamage
				imcEffDeaths += effDeaths
			}
			else
			{
				mltWeighted += weightedDamage
				mltEffDeaths += effDeaths
			}
		}

		EastStarMetricsStrength item = { ... }
		item.player = player
		item.uid = uid
		item.team = team
		item.deaths = deaths
		item.weightedDamage = weightedDamage
		item.effectiveDeaths = effDeaths
		candidates.append( item )
	}

	float imcBaseline = imcEffDeaths > 0.0 ? ( imcWeighted / imcEffDeaths ) : 0.0
	float mltBaseline = mltEffDeaths > 0.0 ? ( mltWeighted / mltEffDeaths ) : 0.0

	foreach ( EastStarMetricsStrength item in candidates )
	{
		bool zeroParticipant = ( item.weightedDamage == 0.0 && item.deaths == 0 )
		float baseline = ( item.team == TEAM_IMC ) ? imcBaseline : mltBaseline
		if ( !zeroParticipant && baseline > 0.0 )
			item.strength = ( item.weightedDamage / item.effectiveDeaths ) / baseline
		else
			item.strength = 0.0
		snapshot.strengths.append( item )

		float receivedDamage = ( item.uid in file.players ) ? file.players[item.uid].receivedDamage : 0.0
		float joinedAt = ( item.uid in file.players ) ? file.players[item.uid].joinedAt : -1.0
		float activeSeconds = ( joinedAt >= 0.0 ) ? max( snapshotTime - joinedAt, 0.0 ) : 0.0
		float balanceScore = 0.0
		if ( item.weightedDamage > 0.0 || receivedDamage > 0.0 )
			balanceScore = ( item.weightedDamage - receivedDamage ) / max( activeSeconds / 60.0, 2.0 )

		EastStarMetricsBalanceScore bal = { ... }
		bal.player = item.player
		bal.uid = item.uid
		bal.team = item.team
		bal.weightedDamage = item.weightedDamage
		bal.receivedDamage = receivedDamage
		bal.activeSeconds = activeSeconds
		bal.balanceScore = balanceScore
		snapshot.balanceScores.append( bal )

		if ( freeze )
		{
			file.finalEffDeaths[item.uid] <- item.effectiveDeaths
			file.finalBreakdowns[item.uid] <- ( item.uid in file.players ) ? EastStarMetrics_FormatBreakdown( file.players[item.uid] ) : []
		}
	}

	if ( freeze )
	{
		file.finalStrengths = snapshot.strengths
		file.finalBalanceScores = snapshot.balanceScores
		file.hasFinalSnapshot = true
		file.recording = false
	}
	return snapshot
}

void function EastStarMetrics_EnsureFinalSnapshot()
{
	if ( !file.hasFinalSnapshot && EastStarMetrics_IsActive() )
		EastStarMetrics_BuildSnapshot( true )
}

void function EastStarMetrics_OnWinner()
{
	EastStarMetrics_EnsureFinalSnapshot()
}

array<EastStarMetricsStrength> function EastStarMetrics_ComputeStrengths()
{
	if ( !EastStarMetrics_IsActive() )
		return []
	if ( file.hasFinalSnapshot )
		return file.finalStrengths
	if ( GetGameState() >= eGameState.WinnerDetermined )
	{
		EastStarMetrics_EnsureFinalSnapshot()
		return file.finalStrengths
	}
	return EastStarMetrics_BuildSnapshot( false ).strengths
}

array<EastStarMetricsBalanceScore> function EastStarMetrics_ComputeBalanceScores()
{
	if ( !EastStarMetrics_IsActive() )
		return []
	if ( file.hasFinalSnapshot )
		return file.finalBalanceScores
	if ( GetGameState() >= eGameState.WinnerDetermined )
	{
		EastStarMetrics_EnsureFinalSnapshot()
		return file.finalBalanceScores
	}
	return EastStarMetrics_BuildSnapshot( false ).balanceScores
}

array function EastStarMetrics_GetBreakdown( string uid )
{
	if ( !EastStarMetrics_IsActive() || uid == "" || uid == "0" )
		return []
	if ( GetGameState() >= eGameState.WinnerDetermined )
		EastStarMetrics_EnsureFinalSnapshot()
	if ( file.hasFinalSnapshot )
		return ( uid in file.finalBreakdowns ) ? file.finalBreakdowns[uid] : []
	if ( uid in file.players )
		return EastStarMetrics_FormatBreakdown( file.players[uid] )
	return []
}

float function EastStarMetrics_GetEffectiveDeaths( string uid )
{
	if ( !EastStarMetrics_IsActive() || uid == "" || uid == "0" )
		return 1.0
	if ( GetGameState() >= eGameState.WinnerDetermined )
		EastStarMetrics_EnsureFinalSnapshot()
	if ( file.hasFinalSnapshot && ( uid in file.finalEffDeaths ) )
		return file.finalEffDeaths[uid]
	foreach ( EastStarMetricsStrength item in EastStarMetrics_ComputeStrengths() )
	{
		if ( item.uid == uid )
			return item.effectiveDeaths
	}
	return 1.0
}
