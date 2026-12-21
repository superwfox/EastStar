global function EastStarTpsClient_Init

struct
{
	int tenths = -1
	float receivedAt = 0.0
} file

void function EastStarTpsClient_Init()
{
	AddServerToClientStringCommandCallback( "EastStarTps", EastStarTps_Receive )
	AddScoreboardShowCallback( EastStarTps_OnScoreboardShow )
}

void function EastStarTps_Receive( array<string> args )
{
	if ( args.len() != 1 || args[0].len() > 5 )
		return

	int value
	try
	{
		value = args[0].tointeger()
	}
	catch ( ignored )
	{
		return
	}
	if ( value < -1 || value > 10000 )
		return

	file.tenths = value
	file.receivedAt = Time()
}

void function EastStarTps_OnScoreboardShow()
{
	thread EastStarTps_UpdateScoreboard()
}

void function EastStarTps_UpdateScoreboard()
{
	EndSignal( clGlobal.signalDummy, "OnHideScoreboard" )
	WaitFrame()

	var scoreboard = HudElement( "Scoreboard" )
	var ping = HudElement( "ScoreboardPingText", scoreboard )
	var metrics
	try
	{
		metrics = HudElement( "EastStarScoreboardMetrics", scoreboard )
	}
	catch ( ignored )
	{
		return
	}
	OnThreadEnd( function() : ( ping, metrics )
	{
		Hud_SetVisible( metrics, false )
		Hud_SetVisible( ping, true )
	} )

	while ( true )
	{
		bool show = GetConVarBool( "ns_eaststar_show_tps" ) && file.tenths >= 0 && Time() - file.receivedAt <= 7.0
		if ( show )
			Hud_SetText( metrics, format( "Ping %d ms  |  TPS %.1f", MyPing(), float( file.tenths ) / 10.0 ) )
		Hud_SetVisible( ping, !show )
		Hud_SetVisible( metrics, show )
		wait 0.25
	}
}
