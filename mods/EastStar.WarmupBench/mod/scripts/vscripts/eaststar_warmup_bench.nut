global function EastStarWarmup_Init

struct
{
	entity limited = null
	bool announced = false
	bool loopRunning = false
	float lastSyncTime = -1.0
	table<entity, float> joinOrder
} file

void function EastStarWarmup_Init()
{
	if ( !NSIsDedicated() || GameRules_GetGameMode() != "ttdm" )
		return

	AddCallback_GameStateEnter( eGameState.Playing, EastStarWarmup_StartMatch )
	AddCallback_GameStateEnter( eGameState.WinnerDetermined, EastStarWarmup_EndMatch )
	AddCallback_OnClientConnected( EastStarWarmup_Connect )
	AddCallback_OnClientDisconnected( EastStarWarmup_Disconnect )
	AddDamageFinalCallback( "player", EastStarWarmup_FinalDamage )
}

// Pilots and piloted Titans both use the player damage path. Apply the
// limit after weapon and ADS multipliers, before health/shield processing.
void function EastStarWarmup_FinalDamage( entity victim, var damageInfo )
{
	if ( !EastStarWarmup_Enabled() || DamageInfo_GetDamage( damageInfo ) <= 0 || DamageInfo_GetForceKill( damageInfo ) )
		return

	entity attacker = DamageInfo_GetAttacker( damageInfo )
	if ( !IsValid( attacker ) || !attacker.IsPlayer() || attacker == victim || attacker.IsBot() || victim.IsBot() )
		return

	// A team assignment can land between monitor ticks. Refresh at most
	// once per simulation frame even for multi-pellet hits.
	if ( file.lastSyncTime != Time() )
		EastStarWarmup_Sync()

	if ( file.limited == attacker || file.limited == victim )
		DamageInfo_SetDamage( damageInfo, 1 )
}

bool function EastStarWarmup_Enabled()
{
	return GamePlaying() && GameRules_GetGameMode() == "ttdm"
		&& GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_warmup_bench" )
		&& GetCurrentPlaylistVarInt( "max_teams", 2 ) == 2 && !IsFFAGame()
}

void function EastStarWarmup_StartMatch()
{
	float now = Time()
	foreach ( entity player in GetPlayerArray() )
	{
		if ( IsValid( player ) && !( player in file.joinOrder ) )
			file.joinOrder[player] <- now
	}

	EastStarWarmup_Sync()

	if ( !file.loopRunning )
	{
		file.loopRunning = true
		thread EastStarWarmup_MonitorLoop()
	}
}

void function EastStarWarmup_EndMatch()
{
	EastStarWarmup_Clear( false )
}

void function EastStarWarmup_MonitorLoop()
{
	while ( GamePlaying() )
	{
		wait 0.5
		EastStarWarmup_Sync()
	}
	file.loopRunning = false
	EastStarWarmup_Clear( false )
}

array<entity> function EastStarWarmup_GetActiveTeamPlayers( int team, entity exclude )
{
	array<entity> list
	foreach ( entity player in GetPlayerArrayOfTeam( team ) )
	{
		if ( !IsValid( player ) || player == exclude || player.IsBot() || IsPrivateMatchSpectator( player ) )
			continue
		list.append( player )
	}
	return list
}

void function EastStarWarmup_Clear( bool notify )
{
	entity player = file.limited
	file.limited = null
	file.announced = false
	if ( notify && IsValid( player ) )
		Chat_ServerPrivateMessage( player, "【暖服】限制已解除，你造成和受到的伤害已恢复正常。", true )
}

void function EastStarWarmup_NotifyLimited( entity player )
{
	if ( !IsValid( player ) || file.limited != player || file.announced )
		return
	if ( !IsAlive( player ) || player.isSpawning )
		return

	file.announced = true
	Chat_ServerPrivateMessage( player, "【暖服】当前人数为单数，你造成和受到的伤害暂时固定为每次 1 点，人数配平后自动恢复。", true )
}

void function EastStarWarmup_Connect( entity player )
{
	if ( !IsValid( player ) || player.IsBot() )
		return

	file.joinOrder[player] <- Time()

	if ( !EastStarWarmup_Enabled() || IsPrivateMatchSpectator( player ) )
		return

	int team = player.GetTeam()
	if ( team == TEAM_IMC || team == TEAM_MILITIA )
	{
		int own = EastStarWarmup_GetActiveTeamPlayers( team, player ).len()
		int other = EastStarWarmup_GetActiveTeamPlayers( GetOtherTeam( team ), player ).len()
		if ( own > other )
			SetTeam( player, GetOtherTeam( team ) )
	}

	EastStarWarmup_Sync()
	thread EastStarWarmup_DeferredSync()
}

void function EastStarWarmup_DeferredSync()
{
	wait 0.25
	EastStarWarmup_Sync()
}

void function EastStarWarmup_Disconnect( entity player )
{
	if ( player in file.joinOrder )
		delete file.joinOrder[player]

	if ( player == file.limited )
		EastStarWarmup_Clear( false )

	if ( GamePlaying() )
		thread EastStarWarmup_DeferredSync()
}

void function EastStarWarmup_Sync()
{
	file.lastSyncTime = Time()
	if ( !EastStarWarmup_Enabled() )
	{
		if ( file.limited != null )
			EastStarWarmup_Clear( false )
		return
	}

	array<entity> imcPlayers = EastStarWarmup_GetActiveTeamPlayers( TEAM_IMC, null )
	array<entity> mltPlayers = EastStarWarmup_GetActiveTeamPlayers( TEAM_MILITIA, null )
	int imcCount = imcPlayers.len()
	int mltCount = mltPlayers.len()
	int total = imcCount + mltCount

	// Only limit when total active players is odd (>= 3) and teams are uneven.
	if ( total < 3 || ( total % 2 ) == 0 || imcCount == mltCount )
	{
		if ( file.limited != null )
			EastStarWarmup_Clear( true )
		return
	}

	array<entity> largerTeam = ( imcCount > mltCount ) ? imcPlayers : mltPlayers

	// Keep existing limited player if still valid and on the larger team.
	if ( IsValid( file.limited ) && largerTeam.contains( file.limited ) )
	{
		EastStarWarmup_NotifyLimited( file.limited )
		return
	}

	if ( file.limited != null )
		EastStarWarmup_Clear( true )

	// Select the most recently joined player on the larger team.
	entity target = largerTeam[0]
	float latestJoin = ( target in file.joinOrder ) ? file.joinOrder[target] : -1.0
	for ( int i = 1; i < largerTeam.len(); i++ )
	{
		entity cand = largerTeam[i]
		float joinTime = ( cand in file.joinOrder ) ? file.joinOrder[cand] : -1.0
		if ( joinTime >= latestJoin )
		{
			latestJoin = joinTime
			target = cand
		}
	}

	file.limited = target
	file.announced = false
	EastStarWarmup_NotifyLimited( target )
}
