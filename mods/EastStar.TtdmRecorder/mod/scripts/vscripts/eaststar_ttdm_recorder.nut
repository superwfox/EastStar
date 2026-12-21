global function EastStarTtdm_Init

struct EastStarTtdmTrack
{
	string name = ""
	string team = ""
	int kills = 0
	int deaths = 0
	int score = 0
	int samples = 0
	string timeline = ""
}

struct
{
	table<string, EastStarTtdmTrack> tracks
	string matchId = ""
	float startedAt = 0.0
	bool att = false
} file

void function EastStarTtdm_Init()
{
	AddCallback_GameStateEnter( eGameState.Playing, EastStarTtdm_Begin )
	AddCallback_GameStateEnter( eGameState.WinnerDetermined, EastStarTtdm_Finish )
}

void function EastStarTtdm_Begin()
{
	string mode = GameRules_GetGameMode()
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_ttdm_upload" ) ||
		( mode != "ttdm" && mode != "aitdm" && mode != "attdm" ) )
		return
	file.tracks.clear()
	file.startedAt = Time()
	file.att = mode != "ttdm"
	file.matchId = NSEastStarTtdmMatchId()
	thread EastStarTtdm_Sample( file.matchId )
}

string function EastStarTtdm_Byte( int value )
{
	return format( "%02x", minint( maxint( value, 0 ), 255 ) )
}

string function EastStarTtdm_Word( int value )
{
	value = minint( maxint( value, 0 ), 65535 )
	return format( "%02x%02x", value & 255, value >> 8 )
}

int function EastStarTtdm_Titan( entity player )
{
	entity titan = player.IsTitan() ? player : player.GetPetTitan()
	if ( !IsValid( titan ) )
		return 0
	entity soul = titan.GetTitanSoul()
	if ( !IsValid( soul ) )
		return 8
	string settings = PlayerSettingsIndexToName( soul.GetPlayerSettingsNum() )
	var name = Dev_GetPlayerSettingByKeyField_Global( settings, "titanCharacterName" )
	if ( typeof name != "string" )
		return 8
	switch ( expect string( name ) )
	{
		case "legion": return 1
		case "ronin": return 2
		case "northstar": return 3
		case "scorch": return 4
		case "tone": return 5
		case "vanguard": return 6
		case "ion": return 7
	}
	return 8
}

void function EastStarTtdm_Sample( string matchId )
{
	while ( matchId != "" && file.matchId == matchId && GetGameState() == eGameState.Playing )
	{
		if ( !GetConVarBool( "ns_eaststar_ttdm_upload" ) )
		{
			file.matchId = ""
			return
		}
		foreach ( entity player in GetPlayerArray() )
			EastStarTtdm_Record( player, true )
		wait 0.5
	}
}

void function EastStarTtdm_Record( entity player, bool sample )
{
	int team = player.GetTeam()
	if ( team != TEAM_IMC && team != TEAM_MILITIA )
		return
	string uid = player.GetUID()
	if ( uid == "" || uid == "0" )
		return
	if ( !( uid in file.tracks ) )
	{
		if ( file.tracks.len() >= 64 )
			return
		EastStarTtdmTrack fresh = { ... }
		fresh.name = player.GetPlayerName()
		file.tracks[uid] <- fresh
	}
	EastStarTtdmTrack track = file.tracks[uid]
	int kills = player.GetPlayerGameStat( PGS_KILLS )
	int deaths = player.GetPlayerGameStat( PGS_DEATHS )
	int score = player.GetPlayerGameStat( PGS_ASSAULT_SCORE )
	if ( sample && track.samples <= ( file.att ? 1800 : 1200 ) )
	{
		track.samples++
		if ( track.samples <= ( file.att ? 1800 : 1200 ) )
		{
			bool doomed = player.IsTitan() && IsValid( player.GetTitanSoul() ) && GetDoomedState( player )
			track.timeline += EastStarTtdm_Word( track.samples ) + EastStarTtdm_Word( player.GetHealth() ) +
				EastStarTtdm_Byte( EastStarTtdm_Titan( player ) ) + EastStarTtdm_Byte( doomed ? 1 : 0 )
			if ( file.att )
			{
				int opponent = team == TEAM_IMC ? TEAM_MILITIA : TEAM_IMC
				track.timeline += EastStarTtdm_Byte( kills - track.kills ) + EastStarTtdm_Byte( deaths - track.deaths ) +
					EastStarTtdm_Word( score - track.score ) + EastStarTtdm_Word( GameRules_GetTeamScore( team ) ) +
					EastStarTtdm_Word( GameRules_GetTeamScore( opponent ) )
			}
			else
				track.timeline += EastStarTtdm_Word( score - track.score ) + EastStarTtdm_Byte( kills - track.kills )
		}
	}
	track.team = team == TEAM_IMC ? "imc" : "mlt"
	track.kills = kills
	track.deaths = deaths
	track.score = score
	file.tracks[uid] = track
}

void function EastStarTtdm_Finish()
{
	if ( file.matchId == "" || !GetConVarBool( "ns_eaststar_ttdm_upload" ) )
		return
	foreach ( entity player in GetPlayerArray() )
		EastStarTtdm_Record( player, false )

#if HAS_EASTSTAR_TTDM_METRICS
	table<string, float> effDeathsByUid
	bool attachMetrics = !file.att && EastStarMetrics_IsActive()
	if ( attachMetrics )
	{
		foreach ( EastStarMetricsStrength entry in EastStarMetrics_ComputeStrengths() )
			effDeathsByUid[entry.uid] <- entry.effectiveDeaths
	}
#endif

	table<string, bool> seenNames
	array<table> players
	array<table> timelines
	foreach ( string uid, EastStarTtdmTrack track in file.tracks )
	{
		if ( track.name == "" )
			continue
		string lowerName = track.name.tolower()
		if ( lowerName in seenNames )
			continue
		seenNames[lowerName] <- true

		table playerRow = {
			name = track.name,
			team = track.team,
			kills = minint( maxint( track.kills, 0 ), 1000000 ),
			deaths = minint( maxint( track.deaths, 0 ), 1000000 ),
			damage = minint( maxint( track.score, 0 ), 1000000 )
		}
#if HAS_EASTSTAR_TTDM_METRICS
		if ( attachMetrics )
		{
			float eff = ( uid in effDeathsByUid ) ? effDeathsByUid[uid] : max( float( track.deaths ) + 1.0, 1.0 )
			eff = max( eff, 1.0 )
			playerRow.effective_deaths <- floor( eff * 10000.0 + 0.5 ) / 10000.0
			playerRow.damage_breakdown <- EastStarMetrics_GetBreakdown( uid )
		}
#endif
		players.append( playerRow )
		if ( track.samples >= ( file.att ? 1440 : 900 ) && track.samples <= ( file.att ? 1800 : 1200 ) )
			timelines.append( { player = track.name, timeline_hex = track.timeline } )
	}

	if ( timelines.len() > 0 )
	{
		NSEastStarUploadTtdmMatch( EncodeJSON( {
			source_match_id = file.matchId,
			mode = file.att ? "attdm" : "ttdm",
			map = GetMapName().tolower(),
			duration_seconds = minint( maxint( int( Time() - file.startedAt ), 0 ), 1000000 ),
			final_score = [
				minint( maxint( GameRules_GetTeamScore( TEAM_IMC ), 0 ), 1000000 ),
				minint( maxint( GameRules_GetTeamScore( TEAM_MILITIA ), 0 ), 1000000 )
			],
			players = players,
			timelines = timelines
		} ) )
	}
	file.matchId = ""
}
