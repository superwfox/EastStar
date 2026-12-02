#if CLIENT
global function EastStarReport_FillCandidates
global function EastStarReport_Send
#endif

#if SERVER
global function EastStarReport_Init
global function EastStarReport_Result
#endif

string function EastStarReport_Hex( string value )
{
	string result = ""
	for ( int i = 0; i < value.len(); i++ )
		result += format( "%02x", expect int( value[i] ) & 255 )
	return result
}

#if CLIENT
void function EastStarReport_FillCandidates()
{
	foreach ( entity player in GetPlayerArray() )
		if ( player != GetLocalClientPlayer() )
			NSEastStarReportCandidate( player.GetPlayerName() )
}

void function EastStarReport_Send( string target, string reason )
{
	entity player = GetLocalClientPlayer()
	if ( !IsValid( player ) || !GetConVarBool( "ns_eaststar_enabled" ) )
		return
	player.ClientCommand( "eaststar_player_report " + EastStarReport_Hex( target ) + " " + EastStarReport_Hex( reason ) )
}
#endif

#if SERVER
void function EastStarReport_Init()
{
	AddClientCommandCallback( "eaststar_player_report", EastStarReport_Receive )
	AddCallback_GameStateEnter( eGameState.Playing, EastStarReport_Remind )
}

void function EastStarReport_Message( entity player, string title, string message )
{
	NSSendAnnouncementMessageToPlayer( player, title, message, <1, 0.8, 0.3>, 100, ANNOUNCEMENT_STYLE_BIG )
}

void function EastStarReport_Remind()
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_report" ) )
		return
	foreach ( entity player in GetPlayerArray() )
		EastStarReport_Message( player, "对局举报", "控制台：!report <玩家名> <原因>，按 Tab 补全玩家名" )
}

bool function EastStarReport_Receive( entity reporter, array<string> args )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_report" ) )
	{
		EastStarReport_Message( reporter, "举报未发送", "本服务器未开启举报功能。" )
		return true
	}
	if ( args.len() != 2 || GetGameState() != eGameState.Playing )
		return true

	array<entity> targets
	foreach ( entity player in GetPlayerArray() )
		if ( player != reporter && EastStarReport_Hex( player.GetPlayerName() ) == args[0] )
			targets.append( player )
	if ( targets.len() != 1 )
		EastStarReport_Message( reporter, "举报未发送", "没有找到唯一的在场玩家，请按 Tab 选择。" )
	else
	{
		string target = targets[0].GetUID()
		if ( !NSEastStarSubmitPlayerReport( reporter.GetUID(), target, args[1], EastStarAim_ReportMatch( target ) ) )
			EastStarReport_Message( reporter, "举报未发送", "请检查原因长度，或稍后重试。" )
	}
	return true
}

void function EastStarReport_Result( string reporterId, string target, string warnedMatch, string reportId, bool sent )
{
	if ( sent )
		EastStarAim_ReportAccepted( target, warnedMatch, reportId )
	foreach ( entity player in GetPlayerArray() )
		if ( player.GetUID() == reporterId )
			EastStarReport_Message( player, sent ? "举报已提交" : "举报未发送",
				sent ? "维护者可在官网查看。" : "请确认目标玩家仍在本局，两次举报间隔至少 30 秒。" )
}
#endif
