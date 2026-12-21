global function EastStarSwitch_Send

void function EastStarSwitch_Send()
{
	entity player = GetLocalClientPlayer()
	if ( IsValid( player ) && GetConVarBool( "ns_eaststar_enabled" ) )
		player.ClientCommand( "changeteam" )
}
