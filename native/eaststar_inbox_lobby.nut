global function EastStarInboxLobby_Init

void function EastStarInboxLobby_Init()
{
	AddClientCommandCallback( "eaststar_inbox_apply", EastStarInboxLobby_Apply )
}

bool function EastStarInboxLobby_Apply( entity player, array<string> args )
{
	if ( !IsValid( player ) || args.len() != 0 )
		return true

	int delta = NSEastStarInboxBalanceDelta( player )
	if ( delta > 0 && GetAvailableCredits( player ) <= 2147483647 - delta &&
		player.GetPersistentVarAsInt( "netWorth" ) <= 2147483647 - delta )
	{
		// The Worker already awarded the credits. Replay only rewards absent from this live lobby snapshot.
		Player_GiveCredits( player, delta )
		NSEastStarInboxBalanceApplied( player )
	}
	return true
}
