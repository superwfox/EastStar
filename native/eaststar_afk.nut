global function EastStarAfk_Init

const float EASTSTAR_AFK_IDLE_SECONDS = 100.0
const float EASTSTAR_AFK_WARNING_SECONDS = 5.0
const int EASTSTAR_AFK_WARNING_COUNT = 4
const int EASTSTAR_AFK_MIN_PLAYERS = 4

struct EastStarAfkState
{
	float pitch
	float nextActionAt
	int warnings = 0
}

struct
{
	table<entity, EastStarAfkState> players
} file

void function EastStarAfk_Init()
{
	if ( !NSIsDedicated() )
		return
	AddCallback_OnClientDisconnected( EastStarAfk_Forget )
	thread EastStarAfk_Monitor()
}

void function EastStarAfk_Forget( entity player )
{
	if ( player in file.players )
		delete file.players[player]
}

bool function EastStarAfk_IsParticipant( entity player )
{
	return !player.IsBot() && !IsPrivateMatchSpectator( player )
}

void function EastStarAfk_Monitor()
{
	while ( true )
	{
		if ( !GamePlayingOrSuddenDeath() || !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_afk" ) )
		{
			file.players.clear()
			wait 0.5
			continue
		}

		array<entity> players = GetPlayerArray()
		int playerCount = 0
		foreach ( entity player in players )
		{
			if ( EastStarAfk_IsParticipant( player ) )
				playerCount++
		}
		if ( playerCount < EASTSTAR_AFK_MIN_PLAYERS )
		{
			file.players.clear()
			wait 0.5
			continue
		}

		float now = Time()
		foreach ( entity player in players )
		{
			if ( !IsAlive( player ) || !EastStarAfk_IsParticipant( player ) )
			{
				EastStarAfk_Forget( player )
				continue
			}
			if ( EastStarAfk_Check( player, now ) )
			{
				playerCount--
				if ( playerCount < EASTSTAR_AFK_MIN_PLAYERS )
				{
					file.players.clear()
					break
				}
			}
		}
		WaitFrame()
	}
}

bool function EastStarAfk_Check( entity player, float now )
{
	float pitch = player.EyeAngles().x
	if ( !( player in file.players ) || file.players[player].pitch != pitch )
	{
		EastStarAfkState active = { ... }
		active.pitch = pitch
		active.nextActionAt = now + EASTSTAR_AFK_IDLE_SECONDS
		file.players[player] <- active
		return false
	}

	EastStarAfkState state = file.players[player]
	if ( now < state.nextActionAt )
		return false

	if ( state.warnings == EASTSTAR_AFK_WARNING_COUNT )
	{
		EastStarAfk_Forget( player )
		NSDisconnectPlayer( player, "挂机检测：长时间未上下移动视角。" )
		return true
	}

	state.warnings++
	state.nextActionAt = now + EASTSTAR_AFK_WARNING_SECONDS
	file.players[player] = state
	int seconds = ( EASTSTAR_AFK_WARNING_COUNT - state.warnings + 1 ) * int( EASTSTAR_AFK_WARNING_SECONDS )
	Chat_ServerPrivateMessage( player, format( "挂机提醒 %d/%d：请上下移动视角，否则 %d 秒后将被移出服务器。",
		state.warnings, EASTSTAR_AFK_WARNING_COUNT, seconds ), false )
	return false
}
