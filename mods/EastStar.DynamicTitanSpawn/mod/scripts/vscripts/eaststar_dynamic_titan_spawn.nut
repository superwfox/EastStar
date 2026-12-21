global function EastStarDynSpawn_Init

const int DYN_CANDIDATE_COUNT = 13
const float DYN_CANDIDATE_STEP = 120.0 // 12 Titan body lengths = 1440 units
const float DYN_MIN_WEIGHT_DIST = 100.0
const float DYN_TEMP_POINT_LIFETIME = 10.0
const float DYN_PLAYER_CLEARANCE_RADIUS = 140.0

struct DynSpawnReservation
{
	vector origin
	float expireTime
}

struct
{
	bool strategyChosen = false
	bool strategyLongSteps = false
	array<entity> oobTriggers
	bool oobTriggersLoaded = false
	array<DynSpawnReservation> reservations
} file

void function EastStarDynSpawn_Init()
{
	if ( NSIsDedicated() && GameRules_GetGameMode() == "ttdm" )
		EastStarTitan_SetFallbackSpawnPointCallback( EastStarDynSpawn_RecalculatePoint )
}

entity function EastStarDynSpawn_RecalculatePoint( entity player, entity basePoint )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_dynspawn_enabled" ) )
		return basePoint

	if ( !IsValid( player ) || !IsValid( basePoint ) || IsPrivateMatchSpectator( player ) )
		return basePoint

	// Skip initial start spawn at match opening
	if ( ShouldStartSpawn( player ) || Flag( "ForceStartSpawn" ) )
		return basePoint

	int playerTeam = player.GetTeam()
	array<entity> allAlive
	array<entity> teammates
	array<entity> enemies

	foreach ( entity p in GetPlayerArray() )
	{
		if ( !IsValid( p ) || !IsAlive( p ) )
			continue
		if ( p == player || IsPrivateMatchSpectator( p ) )
			continue
		allAlive.append( p )
		if ( p.GetTeam() == playerTeam )
			teammates.append( p )
		else
			enemies.append( p )
	}

	// Fallback: no alive teammates or no alive enemies
	if ( teammates.len() == 0 || enemies.len() == 0 )
		return basePoint

	// Choose one strategy per match without consuming random numbers while disabled.
	if ( !file.strategyChosen )
	{
		file.strategyLongSteps = RandomInt( 2 ) == 1
		file.strategyChosen = true
	}
	entity targetTeammate = EastStarDynSpawn_SelectSupportTarget( teammates, allAlive, playerTeam )
	if ( !IsValid( targetTeammate ) )
		return basePoint

	vector P = targetTeammate.GetOrigin()

	// Distance-weighted enemy centroid within search radius
	float searchRadius = max( 1.0, GetConVarFloat( "ns_dynspawn_enemy_search_radius" ) )
	string weightMode = GetConVarString( "ns_dynspawn_weight_mode" ).tolower()

	vector weightedSum = < 0.0, 0.0, 0.0 >
	float totalWeight = 0.0

	foreach ( entity enemy in enemies )
	{
		vector ePos = enemy.GetOrigin()
		float dist = Distance( P, ePos )
		if ( dist > searchRadius )
			continue

		float w = EastStarDynSpawn_ComputeEnemyWeight( dist, searchRadius, weightMode )
		if ( w <= 0.0 )
			continue

		weightedSum += ePos * w
		totalWeight += w
	}

	// Fallback: no enemy inside search radius
	if ( totalWeight <= 0.0 )
		return basePoint

	vector C = weightedSum / totalWeight
	vector diffHoriz = < P.x - C.x, P.y - C.y, 0.0 >

	// Fallback: invalid direction vector
	if ( Length( diffHoriz ) < 0.001 )
		return basePoint

	vector dirV = Normalize( diffHoriz )

	EastStarDynSpawn_PruneReservations()
	EastStarDynSpawn_EnsureOobTriggers()

	float enemySafeDist = max( 0.0, GetConVarFloat( "ns_dynspawn_enemy_safe_dist" ) )
	float minClearance = max( 128.0, GetConVarFloat( "ns_dynspawn_min_clearance" ) )
	float reserveRadius = max( 0.0, GetConVarFloat( "ns_dynspawn_reserve_radius" ) )
	float reserveDuration = max( 0.5, GetConVarFloat( "ns_dynspawn_reserve_duration" ) )

	// 13 candidate positions: 1440 down to 0, step 120 (far to near)
	for ( int step = DYN_CANDIDATE_COUNT - 1; step >= 0; step-- )
	{
		float d = float( step ) * DYN_CANDIDATE_STEP
		vector candXY = P + dirV * d
		vector ornull validGround = EastStarDynSpawn_ValidateCandidate( candXY, enemies, allAlive, enemySafeDist, minClearance, reserveRadius )
		if ( validGround != null )
		{
			vector spawnOrigin = expect vector( validGround )

			vector faceDir = < C.x - spawnOrigin.x, C.y - spawnOrigin.y, 0.0 >
			vector spawnAngles = ( Length( faceDir ) > 0.001 ) ? VectorToAngles( faceDir ) : basePoint.GetAngles()
			spawnAngles = < 0.0, spawnAngles.y, 0.0 >

			entity tempPoint = CreateEntity( "info_target" )
			if ( !IsValid( tempPoint ) )
				return basePoint
			tempPoint.SetOrigin( spawnOrigin )
			tempPoint.SetAngles( spawnAngles )
			DispatchSpawn( tempPoint )

			DynSpawnReservation res
			res.origin = spawnOrigin
			res.expireTime = Time() + reserveDuration
			file.reservations.append( res )

			thread EastStarDynSpawn_DestroyTempPointLater( tempPoint, DYN_TEMP_POINT_LIFETIME )

			return tempPoint
		}
	}

	// Fallback: all 13 candidates invalid
	return basePoint
}

entity function EastStarDynSpawn_SelectSupportTarget( array<entity> teammates, array<entity> allAlive, int playerTeam )
{
	int bestSteps = file.strategyLongSteps ? -1 : 999999
	float bestHpPct = 2.0
	array<entity> bestCandidates

	foreach ( entity tm in teammates )
	{
		int steps = EastStarDynSpawn_ComputeStepsToEnemy( tm, allAlive, playerTeam )
		if ( steps <= 0 )
			continue

		float maxHp = float( maxint( 1, tm.GetMaxHealth() ) )
		float hpPct = float( tm.GetHealth() ) / maxHp

		bool isBetterStep = file.strategyLongSteps ? ( steps > bestSteps ) : ( steps < bestSteps )
		bool isEqualStep = ( steps == bestSteps )

		if ( bestCandidates.len() == 0 || isBetterStep )
		{
			bestSteps = steps
			bestHpPct = hpPct
			bestCandidates.clear()
			bestCandidates.append( tm )
		}
		else if ( isEqualStep )
		{
			if ( hpPct < bestHpPct - 0.0001 )
			{
				bestHpPct = hpPct
				bestCandidates.clear()
				bestCandidates.append( tm )
			}
			else if ( hpPct <= bestHpPct + 0.0001 )
			{
				bestCandidates.append( tm )
			}
		}
	}

	if ( bestCandidates.len() == 0 )
		return null

	return bestCandidates[ RandomInt( bestCandidates.len() ) ]
}

int function EastStarDynSpawn_ComputeStepsToEnemy( entity startPlayer, array<entity> allAlive, int playerTeam )
{
	table<entity, bool> visited
	visited[startPlayer] <- true

	entity current = startPlayer
	int steps = 0

	while ( true )
	{
		vector curPos = current.GetOrigin()
		entity nearest = null
		float nearestDist = 99999999.0

		foreach ( entity cand in allAlive )
		{
			if ( cand in visited )
				continue
			float d = Distance( curPos, cand.GetOrigin() )
			if ( d < nearestDist )
			{
				nearestDist = d
				nearest = cand
			}
		}

		if ( nearest == null )
			return -1

		steps++
		visited[nearest] <- true

		if ( nearest.GetTeam() != playerTeam )
			return steps

		current = nearest
	}

	return -1
}

float function EastStarDynSpawn_ComputeEnemyWeight( float dist, float searchRadius, string weightMode )
{
	float clampedDist = max( dist, DYN_MIN_WEIGHT_DIST )
	if ( weightMode == "inv_sq" )
		return 1.0 / ( clampedDist * clampedDist )
	if ( weightMode == "linear" )
		return max( 0.0, 1.0 - ( dist / searchRadius ) )
	// Default "inv": 1 / max(dist, 100)
	return 1.0 / clampedDist
}

vector ornull function EastStarDynSpawn_ValidateCandidate(
	vector candXY,
	array<entity> enemies,
	array<entity> allAlive,
	float enemySafeDist,
	float minClearance,
	float reserveRadius
)
{
	// 1. Ground support check
	vector traceStart = candXY + < 0.0, 0.0, 256.0 >
	vector traceEnd = candXY - < 0.0, 0.0, 1024.0 >
	TraceResults groundTrace = TraceLine( traceStart, traceEnd, [], TRACE_MASK_NPCWORLDSTATIC, TRACE_COLLISION_GROUP_NONE )
	if ( groundTrace.startSolid || groundTrace.fraction >= 1.0 )
		return null
	if ( groundTrace.surfaceNormal.z < 0.7 )
		return null

	vector groundPos = OriginToGround( groundTrace.endPos + < 0.0, 0.0, 32.0 > )

	// 2. Map bounds check
	if ( EastStarDynSpawn_IsOutOfBounds( groundPos ) || EastStarDynSpawn_IsOutOfBounds( groundPos + < 0.0, 0.0, 120.0 > ) )
		return null

	// 3. Enemy safe distance check
	foreach ( entity enemy in enemies )
	{
		if ( Distance( groundPos, enemy.GetOrigin() ) < enemySafeDist )
			return null
	}

	// 4. Concurrent respawn reservation & alive player occupancy check
	foreach ( DynSpawnReservation res in file.reservations )
	{
		if ( Distance( groundPos, res.origin ) < reserveRadius )
			return null
	}
	foreach ( entity p in allAlive )
	{
		if ( Distance( groundPos, p.GetOrigin() ) < DYN_PLAYER_CLEARANCE_RADIUS )
			return null
	}

	// 5. Titan vertical drop clearance check
	if ( GetVerticalClearance( groundPos + < 0.0, 0.0, 16.0 > ) < minClearance )
		return null

	// 6. Titan hull collision check at landing zone & drop column
	vector mins = GetBoundsMin( HULL_TITAN )
	vector maxs = GetBoundsMax( HULL_TITAN )
	vector hullBase = groundPos + < 0.0, 0.0, 16.0 >
	TraceResults standTrace = TraceHull( hullBase, hullBase, mins, maxs, [], TRACE_MASK_TITANSOLID, TRACE_COLLISION_GROUP_NONE )
	if ( standTrace.startSolid || standTrace.fraction < 1.0 )
		return null

	TraceResults dropTrace = TraceHull( hullBase + < 0.0, 0.0, 240.0 >, hullBase, mins, maxs, [], TRACE_MASK_TITANSOLID, TRACE_COLLISION_GROUP_NONE )
	if ( dropTrace.startSolid || dropTrace.fraction < 1.0 )
		return null

	return groundPos
}

void function EastStarDynSpawn_EnsureOobTriggers()
{
	if ( file.oobTriggersLoaded )
		return
	file.oobTriggersLoaded = true
	file.oobTriggers = GetEntArrayByClass_Expensive( "trigger_out_of_bounds" )
}

bool function EastStarDynSpawn_IsOutOfBounds( vector point )
{
	foreach ( entity trig in file.oobTriggers )
	{
		if ( IsValid( trig ) && trig.ContainsPoint( point ) )
			return true
	}
	return false
}

void function EastStarDynSpawn_PruneReservations()
{
	float now = Time()
	for ( int i = file.reservations.len() - 1; i >= 0; i-- )
	{
		if ( now >= file.reservations[i].expireTime )
			file.reservations.remove( i )
	}
}

void function EastStarDynSpawn_DestroyTempPointLater( entity ent, float delay )
{
	wait delay
	if ( IsValid( ent ) )
		ent.Destroy()
}
