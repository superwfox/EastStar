global function EastStarAim_Init
global function EastStarAim_ReportMatch
global function EastStarAim_ReportAccepted
global function EastStarAim_BanResult

const float EASTSTAR_AIM_EVENT_GAP = 1.5
const float EASTSTAR_AIM_MAX_SAMPLE_GAP = 0.05

struct EastStarAimEvidence
{
	array<table> samples
	string warnedAt
	float lastEvent = -10.0
}

struct EastStarAimPlayer
{
	table<string, EastStarAimEvidence> evidence
	string firstWarning
	string name
	float sampleAt = -10.0
	vector direction
	vector position
	float snapTime = -10.0
	vector snapDirection
	float snapDegrees
	float lastSnapHit = -10.0
	entity lastSnapTarget
	bool trackingHead
	entity trackedTarget
	float lastHit = -10.0
	float trackingSeconds
	float trackingTravel
	vector trackingDirection
	vector trackingVelocity
	bool trackingTurned
	string pending
	int attempts
	bool sending
	bool resolved
	float retryAt
}

struct
{
	table<string, EastStarAimPlayer> players
	string match
	float startedAt
} file

void function EastStarAim_Init()
{
	if ( !NSIsDedicated() )
		return
	AddCallback_GameStateEnter( eGameState.Playing, EastStarAim_Begin )
	AddPostDamageCallback( "player", EastStarAim_OnDamage )
	thread EastStarAim_Sample()
}

bool function EastStarAim_Enabled()
{
	return GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_anticheat" )
}

void function EastStarAim_Begin()
{
	file.players.clear()
	file.match = EastStarAim_Enabled() ? NSEastStarAimMatch() : ""
	file.startedAt = Time()
}

bool function EastStarAim_Pilot( entity player )
{
	return IsValid( player ) && player.IsPlayer() &&
		!player.IsBot() && !player.IsTitan() && !player.IsPhaseShifted() && player.GetLatency() <= 0.12
}

bool function EastStarAim_Enemy( entity attacker, entity victim )
{
	return attacker != victim && (IsFFAGame() || attacker.GetTeam() != victim.GetTeam())
}

// World-space unit vectors avoid false snaps when yaw wraps from +180 to -180.
float function EastStarAim_Angle( vector a, vector b )
{
	return acos( clamp( DotProduct( a, b ), -1.0, 1.0 ) ) * 180.0 / PI
}

void function EastStarAim_ResetTracking( EastStarAimPlayer state )
{
	state.trackingSeconds = 0.0
	state.trackingTravel = 0.0
	state.trackingTurned = false
}

void function EastStarAim_Track( entity attacker, EastStarAimPlayer state, vector view, float step )
{
	entity target = state.trackedTarget
	if ( !EastStarAim_Pilot( target ) || !IsAlive( target ) || !EastStarAim_Enemy( attacker, target ) || Time() - state.lastHit > 2.5 )
	{
		state.trackedTarget = null
		EastStarAim_ResetTracking( state )
		return
	}
	vector eye = attacker.EyePosition()
	vector point = state.trackingHead ? target.EyePosition() : target.GetWorldSpaceCenter()
	vector aim = Normalize( point - eye )
	vector velocity = target.GetVelocity()
	float speed = Length( velocity )
	if ( step <= 0.0 || step > EASTSTAR_AIM_MAX_SAMPLE_GAP || DistanceSqr( eye, point ) < 140000.0 ||
		speed < 180.0 || speed > 1100.0 || EastStarAim_Angle( view, aim ) > 0.65 )
	{
		EastStarAim_ResetTracking( state )
		return
	}
	TraceResults trace = TraceLine( eye, point, attacker, TRACE_MASK_SHOT, TRACE_COLLISION_GROUP_NONE )
	if ( trace.hitEnt != target && trace.fraction < 0.98 )
	{
		EastStarAim_ResetTracking( state )
		return
	}
	if ( state.trackingSeconds > 0.0 )
	{
		state.trackingTravel += EastStarAim_Angle( aim, state.trackingDirection )
		state.trackingTurned = state.trackingTurned || DotProduct( Normalize( velocity ), state.trackingVelocity ) < 0.87
	}
	else
		state.trackingVelocity = Normalize( velocity )
	state.trackingDirection = aim
	state.trackingSeconds = min( state.trackingSeconds + step, 10.0 )
}

void function EastStarAim_Sample()
{
	while ( true )
	{
		bool playing = EastStarAim_Enabled() && GetGameState() == eGameState.Playing
		if ( playing && file.match == "" )
			EastStarAim_Begin()

		if ( playing )
		{
			float now = Time()
			foreach ( entity player in GetPlayerArray() )
			{
				string uid = player.GetUID()
				if ( !EastStarAim_Pilot( player ) || !IsAlive( player ) )
				{
					if ( uid in file.players )
					{
						EastStarAimPlayer state = file.players[uid]
						state.sampleAt = -10.0
						state.snapTime = -10.0
						state.lastSnapHit = -10.0
						state.trackedTarget = null
						EastStarAim_ResetTracking( state )
					}
					continue
				}
				if ( !(uid in file.players) )
				{
					EastStarAimPlayer fresh = { ... }
					fresh.name = player.GetPlayerName()
					file.players[uid] <- fresh
				}
				EastStarAimPlayer state = file.players[uid]
				vector direction = player.GetViewVector()
				vector position = player.EyePosition()
				float step = now - state.sampleAt
				if ( step > 0.0 && step <= EASTSTAR_AIM_MAX_SAMPLE_GAP && DistanceSqr( position, state.position ) < 4096.0 )
				{
					float angle = EastStarAim_Angle( direction, state.direction )
					if ( angle >= 52.0 )
					{
						state.snapTime = now
						state.snapDirection = direction
						state.snapDegrees = angle
					}
					EastStarAim_Track( player, state, direction, step )
				}
				else
				{
					state.snapTime = -10.0
					state.lastSnapHit = -10.0
					EastStarAim_ResetTracking( state )
				}
				state.direction = direction
				state.position = position
				state.sampleAt = now
			}
		}
		if ( EastStarAim_Enabled() )
		{
			foreach ( string uid, EastStarAimPlayer state in file.players )
			{
				if ( state.pending != "" && !state.sending && state.attempts < 3 && Time() >= state.retryAt )
					EastStarAim_Send( uid, state )
			}
		}
		else if ( file.match != "" )
		{
			file.match = ""
			file.players.clear()
		}
		if ( playing )
			WaitFrame()
		else
			wait 0.25
	}
}

bool function EastStarAim_Hitscan( string weapon )
{
	return weapon == "mp_weapon_car" || weapon == "mp_weapon_r97" || weapon == "mp_weapon_alternator" ||
		weapon == "mp_weapon_vinson" || weapon == "mp_weapon_hemlok" || weapon == "mp_weapon_g2" ||
		weapon == "mp_weapon_rspn101" || weapon == "mp_weapon_rspn101_og"
}

void function EastStarAim_OnDamage( entity victim, var damageInfo )
{
	if ( file.match == "" || !EastStarAim_Enabled() || GetGameState() != eGameState.Playing ||
		!EastStarAim_Pilot( victim ) || DamageInfo_GetDamage( damageInfo ) <= 0.0 )
		return
	entity attacker = DamageInfo_GetAttacker( damageInfo )
	if ( !EastStarAim_Pilot( attacker ) || !IsAlive( attacker ) || !EastStarAim_Enemy( attacker, victim ) )
		return
	int flags = DamageInfo_GetCustomDamageType( damageInfo )
	entity weapon = DamageInfo_GetWeapon( damageInfo )
	entity inflictor = DamageInfo_GetInflictor( damageInfo )
	if ( !IsValid( weapon ) || (inflictor != attacker && inflictor != weapon) ||
		(flags & (DF_BULLET | damageTypes.bullet)) == 0 || (flags & (DF_SHOTGUN | DF_EXPLOSION | DF_VORTEX_REFIRE)) != 0 )
		return
	string weaponName = weapon.GetWeaponClassName()
	string uid = attacker.GetUID()
	if ( !EastStarAim_Hitscan( weaponName ) || !(uid in file.players) )
		return
	EastStarAimPlayer state = file.players[uid]
	float now = Time()
	vector eye = attacker.EyePosition()
	vector impact = DamageInfo_GetDamagePosition( damageInfo )
	vector displacement = impact - eye
	if ( state.resolved || now - state.sampleAt > EASTSTAR_AIM_MAX_SAMPLE_GAP ||
		DistanceSqr( eye, state.position ) > 4096.0 || LengthSqr( displacement ) < 140000.0 ||
		DistanceSqr( impact, victim.GetWorldSpaceCenter() ) > 4096.0 )
		return

	vector view = attacker.GetViewVector()
	vector hitDirection = Normalize( displacement )
	float error = EastStarAim_Angle( view, hitDirection )
	vector force = DamageInfo_GetDamageForce( damageInfo )
	if ( error > 21.0 && EastStarAim_Angle( state.direction, hitDirection ) > 20.0 &&
		LengthSqr( force ) > 1.0 && EastStarAim_Angle( Normalize( force ), hitDirection ) < 8.0 )
	{
		EastStarAim_Record( uid, state, "silent", victim.GetUID(), weaponName, error, 0.0, 0.0 )
		return
	}

	float snap = state.snapDegrees
	bool snapped = now - state.snapTime <= 0.06 && EastStarAim_Angle( view, state.snapDirection ) <= 1.5
	float directTurn = EastStarAim_Angle( state.direction, view )
	if ( directTurn >= 52.0 )
	{
		snap = directTurn
		snapped = true
	}
	if ( snapped && error <= 0.85 && state.lastSnapTarget != victim )
	{
		if ( now - state.lastSnapHit <= 4.0 )
		{
			EastStarAim_Record( uid, state, "snap", victim.GetUID(), weaponName, error, snap, 0.0 )
			state.lastSnapHit = -10.0
			state.lastSnapTarget = null
		}
		else
		{
			state.lastSnapHit = now
			state.lastSnapTarget = victim
		}
		state.snapTime = -10.0
	}
	if ( state.trackedTarget != victim )
	{
		EastStarAim_ResetTracking( state )
		state.trackedTarget = victim
		state.trackingHead = DistanceSqr( impact, victim.EyePosition() ) < DistanceSqr( impact, victim.GetWorldSpaceCenter() )
	}
	else if ( state.trackingSeconds >= 1.25 && state.trackingTravel >= 10.0 && state.trackingTurned && error < 1.0 )
	{
		EastStarAim_Record( uid, state, "tracking", victim.GetUID(), weaponName, error, state.trackingTravel, state.trackingSeconds )
		EastStarAim_ResetTracking( state )
	}
	state.lastHit = now
}

string function EastStarAim_Label( string kind, bool traditional = false )
{
	if ( kind == "silent" )
		return traditional ? "魔法子彈" : "魔法子弹"
	if ( kind == "snap" )
		return "暴力自瞄"
	return traditional ? "持續鎖定" : "持续锁定"
}

void function EastStarAim_Record( string uid, EastStarAimPlayer state, string kind, string victim, string weapon,
	float error, float turn, float tracked )
{
	if ( state.pending != "" )
		return
	if ( !(kind in state.evidence) )
	{
		EastStarAimEvidence fresh = { ... }
		state.evidence[kind] <- fresh
	}
	EastStarAimEvidence evidence = state.evidence[kind]
	float now = Time()
	if ( now - evidence.lastEvent < EASTSTAR_AIM_EVENT_GAP )
		return
	evidence.lastEvent = now
	if ( evidence.samples.len() == 5 )
	{
		EastStarAim_Queue( uid, state, kind, "" )
		return
	}
	evidence.samples.append( { victim = victim, weapon = weapon, at = int( (now - file.startedAt) * 1000.0 ),
		error = error, turn = min( turn, 180.0 ), tracked = tracked } )
	if ( evidence.samples.len() == 1 )
	{
		evidence.warnedAt = NSEastStarAimClock()
		if ( state.firstWarning == "" )
			state.firstWarning = kind
		Chat_ServerBroadcast( "玩家 " + state.name + " 可能使用了 " + EastStarAim_Label( kind ) + " 在作弊。" )
	}
	if ( evidence.samples.len() == 5 )
		EastStarAim_Queue( uid, state, kind, "" )
}

string function EastStarAim_ReportMatch( string uid )
{
	if ( file.match != "" && EastStarAim_Enabled() && (uid in file.players) && file.players[uid].firstWarning != "" )
		return file.match
	return ""
}

void function EastStarAim_ReportAccepted( string uid, string match, string report )
{
	if ( report != "" && match != "" && match == EastStarAim_ReportMatch( uid ) )
	{
		EastStarAimPlayer state = file.players[uid]
		EastStarAim_Queue( uid, state, state.firstWarning, report )
	}
}

void function EastStarAim_Queue( string uid, EastStarAimPlayer state, string kind, string report )
{
	if ( state.pending != "" || state.resolved || Time() < state.retryAt )
		return
	EastStarAimEvidence evidence = state.evidence[kind]
	state.pending = EncodeJSON( { target = uid, match = file.match, kind = kind, report = report,
		warnedAt = evidence.warnedAt, evidence = evidence.samples } )
	state.attempts = 0
	EastStarAim_Send( uid, state )
}

void function EastStarAim_Send( string uid, EastStarAimPlayer state )
{
	state.sending = NSEastStarAimBan( uid, file.match, state.pending )
	state.attempts++
	state.retryAt = Time() + 2.0
	if ( !state.sending && state.attempts >= 3 )
		state.pending = ""
}

void function EastStarAim_BanResult( string uid, string match, string kind, int outcome )
{
	if ( outcome == 1 )
	{
		string name = ""
		foreach ( entity player in GetPlayerArray() )
			if ( player.GetUID() == uid )
				name = player.GetPlayerName()
		if ( NSEastStarAimKick( uid ) && name != "" )
			foreach ( entity player in GetPlayerArray() )
				NSSendAnnouncementMessageToPlayer( player, name + " 已被封禁", "偵測到該玩家使用 " + EastStarAim_Label( kind, true ) + "。",
					<1, 0.8, 0.3>, 100, ANNOUNCEMENT_STYLE_BIG )
	}
	if ( file.match != match || !(uid in file.players) )
		return
	EastStarAimPlayer state = file.players[uid]
	state.sending = false
	if ( outcome != 0 || state.attempts >= 3 )
	{
		state.pending = ""
		state.resolved = outcome == 1
		state.retryAt = Time() + 2.0
		if ( outcome < 0 )
			state.retryAt = Time() + 30.0
	}
}
