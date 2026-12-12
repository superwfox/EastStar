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
	Chat_ServerPrivateMessage( player, title + "：" + message, false )
}

void function EastStarReport_Remind()
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_report" ) )
		return
	Chat_ServerBroadcast( "控制台举报：!report 玩家名 原因，Tab 补全名字。" )
}

bool function EastStarReport_Receive( entity reporter, array<string> args )
{
	if ( !GetConVarBool( "ns_eaststar_enabled" ) || !GetConVarBool( "ns_eaststar_report" ) )
	{
		EastStarReport_Message( reporter, "举报未发送", "本服务器未开启举报功能。" )
		return true
	}
	if ( args.len() != 2 )
		return true
	if ( GetGameState() != eGameState.Playing )
	{
		EastStarReport_Message( reporter, "举报未发送", "请在对局进行时举报。" )
		return true
	}

	array<entity> targets
	foreach ( entity player in GetPlayerArray() )
		if ( player != reporter && EastStarReport_Hex( player.GetPlayerName() ) == args[0] )
			targets.append( player )
	if ( targets.len() != 1 )
		EastStarReport_Message( reporter, "举报未发送", "请按 Tab 选择其他在场玩家。" )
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
				sent ? "等待维护者处理。" : "请确认玩家仍在场，举报需间隔 30 秒。" )
}
#endif
