global function EastStarDedicated_WarnRestart
global function EastStarDedicated_WaitForRestartWarning

const int EASTSTAR_RESTART_WARNING_SECONDS = 15

void function EastStarDedicated_WarnRestart()
{
	if ( IsLobby() || !NSEastStarRestartBeginWarning( EASTSTAR_RESTART_WARNING_SECONDS ) )
		return

	string title = "服务器即将重启"
	string subtitle = "服务器 TPS 低于正常值，将在 " + string( EASTSTAR_RESTART_WARNING_SECONDS ) + " 秒后、结算完成时重启"
	foreach ( entity player in GetPlayerArray() )
		NSSendAnnouncementMessageToPlayer( player, title, subtitle, <1, 0.7, 0.15>, 100, ANNOUNCEMENT_STYLE_BIG )
}

void function EastStarDedicated_WaitForRestartWarning()
{
	if ( IsLobby() )
		return

	EastStarDedicated_WarnRestart()
	while ( NSEastStarRestartWaitingForWarning() )
		WaitFrame()
}
