// The stock match-state and player-report scripts also run without these server mods.
#if !HAS_EASTSTAR_LOW_TPS_RESTART
global function EastStarDedicated_WarnRestart
global function EastStarDedicated_WaitForRestartWarning
#endif

#if !HAS_EASTSTAR_ANTICHEAT
global function EastStarAim_ReportMatch
global function EastStarAim_ReportAccepted
#endif

#if !HAS_EASTSTAR_LOW_TPS_RESTART
void function EastStarDedicated_WarnRestart() {}
void function EastStarDedicated_WaitForRestartWarning() {}
#endif

#if !HAS_EASTSTAR_ANTICHEAT
string function EastStarAim_ReportMatch( string uid )
{
	return ""
}

void function EastStarAim_ReportAccepted( string uid, string match, string report ) {}
#endif
