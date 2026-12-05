untyped
global function EastStarWarmup_Init

struct
{
	entity waiting
} file

void function EastStarWarmup_Init()
{
	if ( !NSIsDedicated() )
		return

	EastStarWarmup_SetSpectatorCallback( EastStarWarmup_IsReserve )
	AddCallback_OnClientConnected( EastStarWarmup_Connect )
	AddCallback_GameStateEnter( eGameState.Playing, EastStarWarmup_StartMatch )
}

bool function EastStarWarmup_IsReserve( entity player )
{
	return player == file.waiting
}

bool function EastStarWarmup_Enabled()
{
	string mode = GameRules_GetGameMode()
	return GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_warmup_bench" )
		&& GetCurrentPlaylistVarInt( "max_teams", 2 ) == 2 && !IsFFAGame() && mode != FD && !IsFDMode( mode )
}

int function EastStarWarmup_Count( int team )
{
	int count = 0
	foreach ( entity player in GetPlayerArrayOfTeam( team ) )
	{
		if ( !player.IsBot() && !IsPrivateMatchSpectator( player ) )
			count++
	}
	return count
}

void function EastStarWarmup_Connect( entity player )
{
	int state = GetGameState()
	if ( !EastStarWarmup_Enabled() || state > eGameState.Prematch || IsValid( file.waiting )
		|| player.IsBot() || IsPrivateMatchSpectator( player ) || IsAlive( player ) )
		return

	int team = player.GetTeam()
	if ( team != TEAM_IMC && team != TEAM_MILITIA )
		return

	int otherCount = EastStarWarmup_Count( GetOtherTeam( team ) )
	if ( otherCount == 0 || EastStarWarmup_Count( team ) != otherCount + 1 )
		return

	file.waiting = player
	ScreenFadeFromBlack( player, 0.25 )
	Chat_ServerPrivateMessage( player, "暖服候補：你剛加入人數較多的一方，先觀戰。兩隊可配平或正式開局時自動入場。", false )
	thread EastStarWarmup_WaitForSlot( player )
}

void function EastStarWarmup_WaitForSlot( entity player )
{
	player.EndSignal( "OnDestroy" )
	while ( file.waiting == player )
	{
		// Let the engine finish processing pending joins and disconnects first.
		wait 0.25
		if ( file.waiting != player )
			return

		int imc = EastStarWarmup_Count( TEAM_IMC )
		int militia = EastStarWarmup_Count( TEAM_MILITIA )
		if ( !EastStarWarmup_Enabled() || GetGameState() >= eGameState.Playing || abs( imc - militia ) == 1 || imc + militia == 0 )
			EastStarWarmup_Release( imc, militia )
	}
}

void function EastStarWarmup_StartMatch()
{
	if ( IsValid( file.waiting ) )
		EastStarWarmup_Release( EastStarWarmup_Count( TEAM_IMC ), EastStarWarmup_Count( TEAM_MILITIA ) )
}

void function EastStarWarmup_Release( int imc, int militia )
{
	entity player = file.waiting
	file.waiting = null
	if ( !IsValid( player ) )
		return

	if ( imc != militia )
		SetTeam( player, imc < militia ? TEAM_IMC : TEAM_MILITIA )
	player.Signal( "PlayerRespawnStarted" ) // Stop the spectator thread even before a spawn is available.
	Chat_ServerPrivateMessage( player, "暖服候補結束，已安排入場。", false )
	if ( GetGameState() >= eGameState.Prematch )
		thread EastStarWarmup_EnterAtMatchStart( player )
}

void function EastStarWarmup_EnterAtMatchStart( entity player )
{
	player.EndSignal( "OnDestroy" )
	while ( GetGameState() < eGameState.Playing )
		WaitFrame()

	if ( !GamePlaying() || IsAlive( player ) || player.isSpawning || IsPrivateMatchSpectator( player ) )
		return

	ScreenFadeFromBlack( player, 0.25 )
	if ( Riff_SpawnAsTitan() == eSpawnAsTitan.Always )
		RespawnAsTitan( player )
	else
		RespawnAsPilot( player )
}
