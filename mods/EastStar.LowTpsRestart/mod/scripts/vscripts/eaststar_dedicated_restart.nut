global function EastStarDedicated_WarnRestart
global function EastStarDedicated_WaitForRestartWarning

const int EASTSTAR_RESTART_WARNING_SECONDS = 15

void function EastStarDedicated_WarnRestart()
{
	if ( IsLobby() || !NSEastStarRestartBeginWarning( EASTSTAR_RESTART_WARNING_SECONDS ) )
		return

	string title = "伺服器即將重新啟動"
	string subtitle = "伺服器 TPS 低於正常值，將於 " + string( EASTSTAR_RESTART_WARNING_SECONDS ) + " 秒後、結算完成時重新啟動。"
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
	NSEastStarRestartMatchSettled()
}
