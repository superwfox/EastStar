global function EastStarTpsServer_Init

void function EastStarTpsServer_Init()
{
	thread EastStarTps_Broadcast()
}

void function EastStarTps_Broadcast()
{
	bool wasSharing = false
	while ( true )
	{
		int tenths = NSEastStarMeasureTps()
		bool sharing = GetConVarBool( "ns_eaststar_share_tps" ) && tenths >= 0
		if ( sharing || wasSharing )
		{
			string command = format( "EastStarTps %d", sharing ? tenths : -1 )
			foreach ( entity player in GetPlayerArray() )
				ServerToClientStringCommand( player, command )
		}
		wasSharing = sharing
		wait 2.0
	}
}
