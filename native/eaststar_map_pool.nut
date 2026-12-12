untyped

#if CLIENT
global function EastStarMapPool_VoteSkipSend
#endif

#if SERVER
global function EastStarMapPool_Init
global function EastStarMapPool_ApplyCommand
global function EastStarMapPool_SkipCommand
#endif

#if CLIENT
void function EastStarMapPool_VoteSkipSend()
{
	entity player = GetLocalClientPlayer()
	if ( !IsValid( player ) )
		return

	player.ClientCommand( "eaststar_vote_skip" )
}
#endif

#if SERVER
struct EastStarResolvedMode
{
	bool valid = false
	string playlist = ""
	string gamemode = ""
}

struct
{
	bool switching = false
	bool windowActive = false
	int windowToken = 0
	int windowVotes = 0
	table<string, bool> matchVotedUids
} file

bool function EastStarMapPool_HasMapMod()
{
	return GetConVarBool( "ns_eaststar_map_mod_active" )
}

array<string> function EastStarMapPool_GetPool()
{
	array<string> maps
	table<string, bool> seen
	string raw = GetConVarString( "ns_eaststar_map_pool" )
	if ( strip( raw ) == "" )
		return maps

	foreach ( string token in split( raw, "," ) )
	{
		string name = strip( token ).tolower()
		if ( name == "" || name == "mp_lobby" || ( name in seen ) )
			continue

		seen[name] <- true
		maps.append( name )
	}
	return maps
}

bool function EastStarMapPool_TrySetPlaylist( string playlist )
{
	if ( playlist == "" )
		return false

	try
	{
		if ( GetCurrentPlaylistName() != playlist )
			SetCurrentPlaylist( playlist )
		return true
	}
	catch ( ex )
	{
	}
	return false
}

EastStarResolvedMode function EastStarMapPool_ResolveMode( string rawMode )
{
	EastStarResolvedMode resolved
	string clean = strip( rawMode ).tolower()
	if ( clean == "" || clean == "none" || clean == "private_match" || clean == "mp_lobby" || clean == "lobby" )
		return resolved

	if ( clean == "speedball" || clean == "lf" )
	{
		resolved.playlist = "lf"
		resolved.gamemode = "speedball"
		resolved.valid = true
		return resolved
	}

	if ( clean == "fd" )
	{
		resolved.playlist = "fd"
		resolved.gamemode = "fd"
		resolved.valid = true
		return resolved
	}

	resolved.playlist = clean
	if ( clean in GAMETYPE_TEXT )
		resolved.gamemode = clean
	else
		resolved.gamemode = ""
	resolved.valid = true
	return resolved
}

bool function EastStarMapPool_ApplyPlaylistAndMode( EastStarResolvedMode resolved )
{
	if ( !resolved.valid )
		return false

	if ( resolved.playlist == "fd" )
	{
		if ( !EastStarMapPool_TrySetPlaylist( "fd" ) )
			EastStarMapPool_TrySetPlaylist( "fd_normal" )
		if ( resolved.gamemode == "" )
			resolved.gamemode = "fd"
		return true
	}

	if ( resolved.playlist != "" && EastStarMapPool_TrySetPlaylist( resolved.playlist ) )
	{
		if ( resolved.gamemode == "" )
		{
			try
			{
				resolved.gamemode = GetPlaylistGamemodeByIndex( GetCurrentPlaylistName(), 0 )
			}
			catch ( ex )
			{
			}
		}
		if ( resolved.gamemode == "" )
			resolved.gamemode = resolved.playlist
		return true
	}

	if ( resolved.gamemode == "" && ( resolved.playlist in GAMETYPE_TEXT ) )
		resolved.gamemode = resolved.playlist

	if ( resolved.gamemode == "" )
		return false

	EastStarMapPool_TrySetPlaylist( "private_match" )
	return true
}

bool function EastStarMapPool_IsConfigured()
{
	if ( !NSIsDedicated() || !GetConVarBool( "ns_eaststar_enabled" )
		|| !GetConVarBool( "ns_eaststar_map_pool_enabled" ) || EastStarMapPool_HasMapMod() )
		return false

	EastStarResolvedMode resolved = EastStarMapPool_ResolveMode( GetConVarString( "ns_eaststar_mode" ) )
	if ( !resolved.valid )
		return false

	return EastStarMapPool_GetPool().len() > 0
}

string function EastStarMapPool_PickNextMap( array<string> pool )
{
	if ( pool.len() == 0 )
		return ""
	if ( pool.len() == 1 )
		return pool[0]

	string current = GetMapName().tolower()
	array<string> candidates
	foreach ( string mapName in pool )
	{
		if ( mapName != current )
			candidates.append( mapName )
	}

	if ( candidates.len() == 0 )
		return pool[0]

	return candidates[RandomInt( candidates.len() )]
}

bool function EastStarMapPool_SwitchToPool( string reason )
{
	if ( file.switching )
		return false

	array<string> pool = EastStarMapPool_GetPool()
	if ( pool.len() == 0 )
		return false

	EastStarResolvedMode resolved = EastStarMapPool_ResolveMode( GetConVarString( "ns_eaststar_mode" ) )
	if ( !EastStarMapPool_ApplyPlaylistAndMode( resolved ) )
		return false

	string nextMap = EastStarMapPool_PickNextMap( pool )
	if ( nextMap == "" )
		return false

	SetConVarBool( "ns_should_return_to_lobby", false )
	file.switching = true
	printt( "[EastStar] 切换地图 (" + reason + "): playlist=" + GetCurrentPlaylistName()
		+ " mode=" + resolved.gamemode + " map=" + nextMap )
	try
	{
		GameRules_ChangeMap( nextMap, resolved.gamemode )
		return true
	}
	catch ( ex )
	{
		file.switching = false
		printt( "[EastStar] 切换地图失败: " + ex )
	}
	return false
}

void function EastStarMapPool_Init()
{
	if ( !NSIsDedicated() )
		return

	EastStarMapPool_SetMatchOverCallback( EastStarMapPool_OnMatchOver )
	AddClientCommandCallback( "eaststar_vote_skip", EastStarMapPool_ClientVoteSkip )
	AddCallback_OnReceivedSayTextMessage( EastStarMapPool_Chat )
	AddCallback_GameStateEnter( eGameState.Playing, EastStarMapPool_Remind )

	if ( !EastStarMapPool_IsConfigured() )
		return

	SetConVarBool( "ns_should_return_to_lobby", false )
	if ( IsLobby() )
		thread EastStarMapPool_AutoEnterOnBoot()
}

void function EastStarMapPool_AutoEnterOnBoot()
{
	WaitEndFrame()
	wait 0.5

	if ( IsLobby() && !file.switching && EastStarMapPool_IsConfigured() )
		EastStarMapPool_SwitchToPool( "boot" )
}

bool function EastStarMapPool_OnMatchOver()
{
	if ( !EastStarMapPool_IsConfigured() )
		return false

	return EastStarMapPool_SwitchToPool( "match_over" )
}

void function EastStarMapPool_ApplyCommand( array<string> args = [] )
{
	if ( !NSIsDedicated() )
		return

	if ( EastStarMapPool_HasMapMod() )
	{
		printt( "[EastStar] 检测到第三方改图模组，跳过内置模式与地图池应用。" )
		return
	}

	string rawMode = strip( GetConVarString( "ns_eaststar_mode" ) ).tolower()
	if ( rawMode == "" || rawMode == "none" || !GetConVarBool( "ns_eaststar_map_pool_enabled" ) )
	{
		SetConVarBool( "ns_should_return_to_lobby", true )
		if ( !IsLobby() && !file.switching )
		{
			file.switching = true
			EastStarMapPool_TrySetPlaylist( "private_match" )
			printt( "[EastStar] 模式已重置为默认私人大厅，正在返回大厅。" )
			try
			{
				GameRules_ChangeMap( "mp_lobby", GAMETYPE )
			}
			catch ( ex )
			{
				file.switching = false
			}
		}
		return
	}

	if ( !EastStarMapPool_IsConfigured() )
	{
		printt( "[EastStar] 未配置有效模式或地图池，请先使用 /mode 完成设置。" )
		return
	}

	EastStarMapPool_SwitchToPool( "apply" )
}

void function EastStarMapPool_SkipCommand( array<string> args = [] )
{
	if ( !NSIsDedicated() )
		return

	if ( EastStarMapPool_HasMapMod() )
	{
		printt( "[EastStar] 当前改图配置由第三方模组管理。" )
		return
	}

	if ( !EastStarMapPool_IsConfigured() || IsLobby() )
	{
		printt( "[EastStar] 尚未配置自定义模式与地图池或当前处于大厅，请先输入 /mode 配置。" )
		return
	}

	EastStarMapPool_SwitchToPool( "console_skip" )
}

void function EastStarMapPool_Remind()
{
	if ( !IsLobby() && !EastStarMapPool_HasMapMod() && GetConVarBool( "ns_eaststar_enabled" ) && GetConVarBool( "ns_eaststar_vote_skip" ) )
		Chat_ServerBroadcast( "!skip 投票跳图，票数达到房间容量的一半即通过。" )
}

bool function EastStarMapPool_IsVoteSkipChat( string raw )
{
	string text = strip( raw )
	string rest = ""
	if ( text.find( "！" ) == 0 )
		rest = text.slice( "！".len() )
	else if ( text.find( "!" ) == 0 )
		rest = text.slice( 1 )
	else
		return false

	return strip( rest ).tolower() == "skip"
}

ClServer_MessageStruct function EastStarMapPool_Chat( ClServer_MessageStruct message )
{
	if ( !NSIsDedicated() || EastStarMapPool_HasMapMod() )
		return message

	if ( EastStarMapPool_IsVoteSkipChat( message.message ) )
	{
		message.shouldBlock = true
		if ( IsValid( message.player ) )
			EastStarMapPool_ProcessVote( message.player )
	}
	return message
}

bool function EastStarMapPool_ClientVoteSkip( entity player, array<string> args )
{
	if ( IsValid( player ) )
		EastStarMapPool_ProcessVote( player )
	return true
}

void function EastStarMapPool_ProcessVote( entity player )
{
	if ( !NSIsDedicated() || !IsValid( player ) || player.IsBot() )
		return
	if ( EastStarMapPool_HasMapMod() )
	{
		Chat_ServerPrivateMessage( player, "本服由地图模组管理跳图。", false )
		return
	}

	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_vote_skip" ) )
	{
		Chat_ServerPrivateMessage( player, "本服未开启投票跳图。", false )
		return
	}

	if ( IsLobby() || !GamePlaying() || file.switching )
	{
		Chat_ServerPrivateMessage( player, file.switching ? "正在切换地图。" : "仅在对局中可投票跳图。", false )
		return
	}

	string uid = player.GetUID()
	if ( uid == "" )
		uid = player.GetPlayerName()

	if ( uid in file.matchVotedUids )
	{
		Chat_ServerPrivateMessage( player, "本局已投票，每人一票。", false )
		return
	}

	file.matchVotedUids[uid] <- true
	file.windowVotes++
	file.windowToken++
	file.windowActive = true

	int maxPlayers = GetCurrentPlaylistVarInt( "max_players", 12 )
	if ( maxPlayers < 1 )
		maxPlayers = 1
	int threshold = ( maxPlayers + 1 ) / 2

	if ( file.windowVotes >= threshold )
	{
		int passedVotes = file.windowVotes
		file.windowActive = false
		file.windowVotes = 0
		Chat_ServerBroadcast( format( "跳图通过（%d/%d 票），即将结束本局。", passedVotes, threshold ) )
		thread EastStarMapPool_ExecuteVoteSkip()
		return
	}

	Chat_ServerBroadcast( format( "跳图 %d/%d 票，30 秒内输入 !skip 接票。", file.windowVotes, threshold ) )
	thread EastStarMapPool_RunVoteWindow( file.windowToken )
}

void function EastStarMapPool_ExecuteVoteSkip()
{
	file.switching = true
	wait 0.5

	if ( !GamePlaying() || IsLobby() || EastStarMapPool_HasMapMod() )
	{
		file.switching = false
		return
	}

	if ( EastStarMapPool_IsConfigured() )
	{
		file.switching = false
		if ( !EastStarMapPool_SwitchToPool( "vote_skip" ) )
			GameRules_EndMatch()
		return
	}

	GameRules_EndMatch()
}

void function EastStarMapPool_RunVoteWindow( int token )
{
	wait 30.0

	if ( token != file.windowToken || !file.windowActive || file.switching )
		return

	if ( !GamePlaying() || IsLobby() || EastStarMapPool_HasMapMod()
		|| !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_vote_skip" ) )
	{
		file.windowActive = false
		file.windowVotes = 0
		return
	}

	int votes = file.windowVotes
	file.windowActive = false
	file.windowVotes = 0
	if ( votes <= 0 )
		return

	EastStarMapPool_AdvanceMatchTime( votes )
}

string function EastStarMapPool_FormatDuration( float seconds )
{
	int totalSec = int( seconds + 0.5 )
	if ( totalSec < 1 )
		totalSec = 1

	int mins = totalSec / 60
	int secs = totalSec % 60
	if ( mins > 0 && secs > 0 )
		return format( "%d 分 %d 秒", mins, secs )
	if ( mins > 0 )
		return format( "%d 分钟", mins )
	return format( "%d 秒", secs )
}

void function EastStarMapPool_AdvanceMatchTime( int votes )
{
	int maxPlayers = GetCurrentPlaylistVarInt( "max_players", 12 )
	if ( maxPlayers < 1 )
		maxPlayers = 1

	bool roundBased = IsRoundBased()
	float minutes = roundBased ? GetCurrentPlaylistVarFloat( "roundtimelimit", 0.0 ) : 0.0
	if ( minutes <= 0.0 )
		minutes = GetCurrentPlaylistVarFloat( "timelimit", 10.0 )
	if ( minutes <= 0.0 )
		minutes = 10.0

	float gameDuration = minutes * 60.0
	float advanceSec = ( float( votes ) / float( maxPlayers ) ) * gameDuration
	float now = Time()

	string varName = roundBased ? "roundEndTime" : "gameEndTime"
	float currentEnd = 0.0
	try
	{
		currentEnd = expect float( GetServerVar( varName ) )
	}
	catch ( ex )
	{
		currentEnd = 0.0
	}

	if ( currentEnd <= 0.0 && roundBased )
	{
		varName = "gameEndTime"
		try
		{
			currentEnd = expect float( GetServerVar( varName ) )
		}
		catch ( ex )
		{
			currentEnd = 0.0
		}
	}

	if ( currentEnd <= 0.0 )
	{
		Chat_ServerBroadcast( format( "跳图未通过（%d 票），没有可缩短的计时。", votes ) )
		return
	}

	float newEnd = currentEnd - advanceSec
	if ( newEnd < now )
		newEnd = now

	SetServerVar( varName, newEnd )
	if ( newEnd <= now )
		Chat_ServerBroadcast( format( "跳图未通过（%d 票），剩余时间已扣完。", votes ) )
	else
		Chat_ServerBroadcast( format( "跳图未通过（%d 票），计时缩短 %s。", votes, EastStarMapPool_FormatDuration( advanceSec ) ) )
}
#endif
