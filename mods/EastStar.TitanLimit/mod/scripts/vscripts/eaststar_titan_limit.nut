global function EastStarTitanLimit_Init

const int EASTSTAR_TITAN_TEAM_LIMIT = 2
const float EASTSTAR_TITAN_LANDING_SECONDS = 15.0
const float EASTSTAR_TITAN_LANDING_RADIUS_SQ = 202500.0
const int EASTSTAR_TITAN_ION_INDEX = 0 // First row in default_titan_loadouts.csv.

struct EastStarTitanSelection
{
	TitanLoadoutDef& selected
	string liveClass = ""
	int team
	float landingUntil = 0.0
	vector landing
	bool protectionActive = false
	bool pending = false
	bool replacing = false
	bool swappedAtLanding = false
}

struct
{
	table<entity, EastStarTitanSelection> players
} file

void function EastStarTitanLimit_Init()
{
	if ( !NSIsDedicated() || GameRules_GetGameMode() != "ttdm" )
		return

	EastStarTitan_SetSelectionCallback( EastStarTitanLimit_Select )
	EastStarTitan_SetSpawnCallback( EastStarTitanLimit_SpawnLoadout )
	EastStarTitan_SetDamageCallback( EastStarTitanLimit_OnDamage )
	EastStarTitan_SetSpawnProtectionCallback( EastStarTitanLimit_IsProtected )
	AddCallback_OnClientConnected( EastStarTitanLimit_Connect )
	AddCallback_OnClientDisconnected( EastStarTitanLimit_Disconnect )
	AddCallback_OnPilotBecomesTitan( EastStarTitanLimit_Landed )
}

bool function EastStarTitanLimit_Enabled()
{
	return GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_titan_limit" )
}

bool function EastStarTitanLimit_SpawnProtectionEnabled()
{
	return GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_spawn_protection" )
}

void function EastStarTitanLimit_EndProtection( entity player, EastStarTitanSelection selection, string reason, bool isCombat )
{
	bool wasActive = selection.protectionActive
	selection.landingUntil = 0.0
	selection.protectionActive = false
	if ( !wasActive || !IsValid( player ) || !IsAlive( player ) || !player.IsTitan() || !EastStarTitanLimit_SpawnProtectionEnabled() )
		return

	int r = 255
	int g = isCombat ? 210 : 255
	int b = isCombat ? 60 : 255
	SendHudMessage( player, "落地无敌保护已取消（" + reason + "）", -1, 0.62, r, g, b, 255, 0.1, 1.5, 0.4 )
}

string function EastStarTitanLimit_RestrictedName( string titanClass )
{
	if ( titanClass == "ronin" )
		return "浪人"
	if ( titanClass == "northstar" )
		return "北极星"
	return ""
}

bool function EastStarTitanLimit_HasSlot( entity player, string titanClass )
{
	if ( EastStarTitanLimit_RestrictedName( titanClass ) == "" )
		return true

	int count = 0
	int team = player.GetTeam()
	foreach ( entity teammate, EastStarTitanSelection selection in file.players )
	{
		if ( teammate == player || !IsValid( teammate ) || teammate.GetTeam() != team || IsPrivateMatchSpectator( teammate ) )
			continue

		// Count the current Titan and the next spawn reservation without double-counting the same player.
		bool reserved = selection.team == team && selection.selected.titanClass == titanClass
		bool active = IsAlive( teammate ) && teammate.IsTitan() && selection.liveClass == titanClass
		if ( ( reserved || active ) && ++count >= EASTSTAR_TITAN_TEAM_LIMIT )
			return false
	}
	return true
}

void function EastStarTitanLimit_Connect( entity player )
{
	if ( player.IsBot() )
		return

	EastStarTitanSelection selection
	int index = GetPersistentSpawnLoadoutIndex( player, "titan" )
	selection.selected = IsValidTitanLoadoutIndex( index )
		? GetTitanLoadoutFromPersistentData( player, index )
		: GetDefaultTitanLoadout( EASTSTAR_TITAN_ION_INDEX )
	file.players[ player ] <- selection

	EastStarTitanLimit_SpawnLoadout( player, selection.selected )
	AddButtonPressedPlayerInputCallback( player, IN_DUCK, EastStarTitanLimit_Confirm )
	AddButtonPressedPlayerInputCallback( player, IN_DUCKTOGGLE, EastStarTitanLimit_Confirm )
}

void function EastStarTitanLimit_Disconnect( entity player )
{
	if ( player in file.players )
		delete file.players[ player ]
}

TitanLoadoutDef function EastStarTitanLimit_SpawnLoadout( entity player, TitanLoadoutDef preferred )
{
	if ( !( player in file.players ) || IsPrivateMatchSpectator( player ) )
		return preferred

	EastStarTitanSelection selection = file.players[ player ]
	int team = player.GetTeam()
	if ( EastStarTitanLimit_Enabled() && !EastStarTitanLimit_HasSlot( player, preferred.titanClass ) )
	{
		TitanLoadoutDef fallback = selection.selected
		if ( !EastStarTitanLimit_HasSlot( player, fallback.titanClass ) )
			fallback = GetDefaultTitanLoadout( EASTSTAR_TITAN_ION_INDEX )
		if ( selection.team != team || selection.selected.titanClass != fallback.titanClass )
			Chat_ServerPrivateMessage( player, "本队" + EastStarTitanLimit_RestrictedName( preferred.titanClass ) + "已满，本次使用备用泰坦。", false )
		preferred = fallback
	}
	selection.team = team
	selection.selected = preferred
	return preferred
}

bool function EastStarTitanLimit_Select( entity player, int index )
{
	if ( !( player in file.players ) || IsPrivateMatchSpectator( player ) )
		return true

	TitanLoadoutDef loadout = GetTitanLoadoutFromPersistentData( player, index )
	if ( EastStarTitanLimit_Enabled() && !EastStarTitanLimit_HasSlot( player, loadout.titanClass ) )
	{
		Chat_ServerPrivateMessage( player, "本队" + EastStarTitanLimit_RestrictedName( loadout.titanClass ) + "已满（每队 2 名），请换机体。", false )
		return false
	}

	EastStarTitanSelection selection = file.players[ player ]
	selection.selected = loadout
	selection.team = player.GetTeam()
	selection.pending = EastStarTitanLimit_Enabled() && IsAlive( player ) && player.IsTitan() && loadout.titanClass != selection.liveClass
	if ( selection.pending )
	{
		bool canSwap = !selection.swappedAtLanding && EastStarTitanLimit_InLandingWindow( player, selection )
		string hint = canSwap ? "按下蹲立即换机，落地后 15 秒内有效。" : "本次无法立即换机，下次重生生效。"
		Chat_ServerPrivateMessage( player, hint, false )
	}
	return true
}

bool function EastStarTitanLimit_InLandingWindow( entity player, EastStarTitanSelection selection )
{
	return IsAlive( player ) && player.IsTitan() && Time() < selection.landingUntil
		&& DistanceSqr( player.GetOrigin(), selection.landing ) <= EASTSTAR_TITAN_LANDING_RADIUS_SQ
}

bool function EastStarTitanLimit_IsProtected( entity player )
{
	if ( !( player in file.players ) || !EastStarTitanLimit_SpawnProtectionEnabled() )
		return false

	return EastStarTitanLimit_InLandingWindow( player, file.players[ player ] )
}

void function EastStarTitanLimit_Landed( entity player, entity titan )
{
	if ( !( player in file.players ) )
		return

	EastStarTitanSelection selection = file.players[ player ]
	selection.liveClass = GetTitanCharacterNameFromSetFile( player.GetPlayerSettings() )
	if ( selection.replacing )
		return

	selection.landing = player.GetOrigin()
	selection.landingUntil = Time() + EASTSTAR_TITAN_LANDING_SECONDS
	selection.pending = false
	selection.swappedAtLanding = false
	selection.protectionActive = EastStarTitanLimit_SpawnProtectionEnabled()
	thread EastStarTitanLimit_WatchLanding( player, selection )
}

void function EastStarTitanLimit_WatchLanding( entity player, EastStarTitanSelection selection )
{
	player.EndSignal( "OnDestroy" )
	float deadline = selection.landingUntil
	while ( selection.landingUntil == deadline && EastStarTitanLimit_InLandingWindow( player, selection ) )
		WaitFrame()
	if ( selection.landingUntil == deadline )
	{
		string reason = Time() >= deadline ? "已超时" : "离开落点"
		EastStarTitanLimit_EndProtection( player, selection, reason, false )
	}
}

void function EastStarTitanLimit_OnDamage( entity attacker, entity victim )
{
	if ( IsValid( attacker ) && attacker in file.players )
		EastStarTitanLimit_EndProtection( attacker, file.players[ attacker ], "已交火", true )
	if ( victim in file.players )
		EastStarTitanLimit_EndProtection( victim, file.players[ victim ], "已交火", true )
}

void function EastStarTitanLimit_Confirm( entity player )
{
	if ( !EastStarTitanLimit_Enabled() || !( player in file.players ) || IsPrivateMatchSpectator( player ) )
		return

	EastStarTitanSelection selection = file.players[ player ]
	if ( !selection.pending )
		return

	selection.pending = false
	if ( selection.swappedAtLanding || selection.team != player.GetTeam() || !EastStarTitanLimit_InLandingWindow( player, selection ) )
	{
		string reason = "落地 15 秒内未交火才能换机。"
		if ( selection.swappedAtLanding )
			reason = "每次落地只能换机一次。"
		else if ( selection.team != player.GetTeam() )
			reason = "已换队，请在下次重生时换机。"
		else if ( DistanceSqr( player.GetOrigin(), selection.landing ) > EASTSTAR_TITAN_LANDING_RADIUS_SQ )
			reason = "距落点超过 450 单位，无法立即换机。"
		Chat_ServerPrivateMessage( player, reason, false )
		return
	}
	if ( !EastStarTitanLimit_HasSlot( player, selection.selected.titanClass ) )
	{
		Chat_ServerPrivateMessage( player, "机体名额已满，请重选。", false )
		return
	}

	selection.replacing = true
	bool replaced = EastStarTitan_ReplaceAtLanding( player, selection.selected )
	selection.replacing = false
	selection.swappedAtLanding = replaced
	if ( replaced )
		Chat_ServerPrivateMessage( player, "已原地换机。", false )
	else
		Chat_ServerPrivateMessage( player, "换机失败，下次重生生效。", false )
}
