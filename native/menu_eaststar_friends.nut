untyped

global function AddEastStarFriendsMenu
global function OpenEastStarFriends
global function EastStarFriendsTitle
global function EastStarFriendsError
global function EastStarJoinFriendServer

struct FriendDestination
{
	string label
	string sessionText = ""
	string target = ""
	string prompt = ""
	int kind = 0
}

struct
{
	var menu
	array<var> rows
	array<FriendDestination> entries
	int selectedKind
	string selectedTarget
	int page = 0
	int generation = 0
	float noticeUntil = 0.0
	bool auditRequested = false
	bool refresh = false
} file

string function FriendText( string cn, string en )
{
	string lang = GetLanguage().tolower()
	return lang.find( "chinese" ) != null ? cn : en
}

string function EastStarFriendsTitle()
{
	return FriendText( "好友", "Friends" )
}

void function AddEastStarFriendsMenu()
{
	if ( NSEastStarMenuEnabled() )
		AddMenu( "EastStarFriendsMenu", $"resource/ui/menus/eaststar_friends.menu", InitEastStarFriends )
}

void function ClearFriendFooterRuiText( var menu )
{
	RuiSetString( Hud_GetRui( Hud_GetChild( menu, "PreviousPage" ) ), "buttonText", "" )
	RuiSetString( Hud_GetRui( Hud_GetChild( menu, "NextPage" ) ), "buttonText", "" )
	RuiSetString( Hud_GetRui( Hud_GetChild( menu, "Refresh" ) ), "buttonText", "" )
}

void function InitEastStarFriends()
{
	var menu = GetMenu( "EastStarFriendsMenu" )
	file.menu = menu
	Hud_SetUTF8Text( Hud_GetChild( menu, "MenuHeader" ), EastStarFriendsTitle() )
	for ( int i = 0; i < 6; i++ )
	{
		var row = Hud_GetChild( menu, "Friend" + i )
		file.rows.append( row )
		Hud_AddEventHandler( row, UIE_CLICK, SelectFriendRow )
	}
	ClearFriendFooterRuiText( menu )
	Hud_AddEventHandler( Hud_GetChild( menu, "PreviousPage" ), UIE_CLICK, FriendPrevious )
	Hud_AddEventHandler( Hud_GetChild( menu, "NextPage" ), UIE_CLICK, FriendNext )
	Hud_AddEventHandler( Hud_GetChild( menu, "Refresh" ), UIE_CLICK, RefreshFriends )
	AddMenuEventHandler( menu, eUIEvent.MENU_OPEN, FriendsOpened )
	AddMenuEventHandler( menu, eUIEvent.MENU_CLOSE, FriendsClosed )
	AddMenuFooterOption( menu, BUTTON_B, "#B_BUTTON_BACK", "#BACK" )
}

void function OpenEastStarFriends( var button )
{
	AdvanceMenu( file.menu )
}

void function FriendsClosed()
{
	file.generation++
}

void function FriendsOpened()
{
	file.generation++
	file.page = 0
	file.noticeUntil = 0.0
	file.refresh = true
	file.entries.clear()
	RenderFriends()
	thread WatchFriends( file.generation )
}

void function FriendPrevious( var button )
{
	file.page--
	RenderFriends()
}

void function FriendNext( var button )
{
	file.page++
	RenderFriends()
}

void function RefreshFriends( var button )
{
	file.refresh = true
	if ( GetConVarInt( "ns_has_agreed_to_send_token" ) != NS_AGREED_TO_SEND_TOKEN )
		NorthstarMasterServerAuthDialog()
}

void function RenderFriends()
{
	ClearFriendFooterRuiText( file.menu )
	int pages = maxint( 1, (file.entries.len() + 5) / 6 )
	file.page = maxint( 0, minint( file.page, pages - 1 ) )
	Hud_SetUTF8Text( Hud_GetChild( file.menu, "PageText" ), format( "%d/%d", file.page + 1, pages ) )
	Hud_SetEnabled( Hud_GetChild( file.menu, "PreviousPage" ), file.page > 0 )
	Hud_SetEnabled( Hud_GetChild( file.menu, "NextPage" ), file.page + 1 < pages )
	foreach ( int i, var row in file.rows )
	{
		int index = file.page * 6 + i
		var sessionLabel = Hud_GetChild( file.menu, "FriendStatus" + i )
		Hud_SetVisible( sessionLabel, false )
		Hud_SetVisible( row, index < file.entries.len() )
		if ( index >= file.entries.len() )
			continue
		SetButtonRuiText( row, file.entries[index].label )
		if ( file.entries[index].sessionText != "" )
		{
			Hud_SetUTF8Text( sessionLabel, file.entries[index].sessionText )
			Hud_SetVisible( sessionLabel, true )
		}
		Hud_SetEnabled( row, true )
	}
}

void function MergeFriends( FriendsData data, table servers )
{
	table<string, string> parties = NSEastStarGetOfficialFriendParties()
	array<FriendDestination> waiting
	bool audit = file.auditRequested
	file.auditRequested = false
	int samples = 0
	file.entries.clear()
	foreach ( Friend person in data.friends )
	{
		if ( person.status != eFriendStatus.ONLINE_INVITABLE )
			continue
		string uid = person.id
		if ( audit && samples < 20 )
		{
			printt( "[EastStar friends] UI uid", uid, "party", (uid in parties) )
			samples++
		}
		FriendDestination item
		item.label = person.name
		if ( uid in servers )
		{
			var info = servers[uid]
			if ( info.max_players <= 0 || info.player_count < info.max_players )
			{
				item.kind = 2
				item.target = expect string( info.server_id )
				item.sessionText = format( "ES · %s · %s  %d/%d", info.name, info.map, info.player_count, info.max_players )
				if ( info.has_password )
					item.sessionText += FriendText( "  密碼", "  Password" )
				item.prompt = format( FriendText( "加入 %s 所在的伺服器（%s）？", "Join %s on %s?" ), person.name, info.name )
			}
		}
		if ( item.kind == 0 && (uid in parties) )
		{
			item.kind = 1
			item.target = parties[uid]
			item.sessionText = FriendText( "官服派對", "EA party" )
			item.prompt = format( FriendText( "加入 %s 的官服派對？", "Join %s's EA party?" ), person.name )
		}
		if ( item.kind == 0 )
		{
			item.sessionText = FriendText( "在線（未在官服派對或 ES 專服）", "Online (no EA party or ES server)" )
			if ( uid in servers )
				item.sessionText = FriendText( "在線（ES 專服已滿）", "Online (ES server full)" )
			waiting.append( item )
		}
		else
			file.entries.append( item )
	}
	file.entries.extend( waiting )
	RenderFriends()
}

void function SetFriendsStatus( var status, string message )
{
	if ( Time() >= file.noticeUntil )
		Hud_SetUTF8Text( status, message )
}

void function WatchFriends( int generation )
{
	WaitFrame()
	float next = 0.0
	bool pending = false
	bool authRequested = false
	FriendsData data
	var status = Hud_GetChild( file.menu, "Status" )
	while ( generation == file.generation && GetTopNonDialogMenu() == file.menu )
	{
		if ( GetActiveMenu() != file.menu )
		{
			wait 0.2
			continue
		}
		string response = NSEastStarPollFriendStatuses()
		if ( pending && response != "" )
		{
			pending = false
			try
			{
				if ( response == "error" )
					throw "No friend status"
				table result = DecodeJSON( response )
				MergeFriends( data, expect table( result.friends ) )
				SetFriendsStatus( status, "" )
			}
			catch ( ex )
			{
				MergeFriends( data, {} )
				SetFriendsStatus( status, FriendText( "ES 狀態暫不可用", "ES status unavailable" ) )
			}
		}
		if ( !pending && (file.refresh || Time() >= next) )
		{
			if ( file.refresh )
			{
				authRequested = false
				file.auditRequested = true
			}
			file.refresh = false
			next = Time() + 5.0
			data = GetFriendsData()
			array<string> ids
			foreach ( Friend person in data.friends )
			{
				if ( person.status != eFriendStatus.ONLINE_INVITABLE )
					continue
				string uid = person.id
				if ( !ids.contains( uid ) && uid != "" && uid != "0" )
					ids.append( uid )
				if ( ids.len() == 200 )
					break
			}
			string message = ""
			if ( !data.isValid )
				message = FriendText( "暫無好友資料", "No friend data" )
			else if ( ids.len() == 0 )
				message = FriendText( "暫無好友在線", "No friends online" )
			else if ( authRequested && NSIsMasterServerAuthenticated() && !NSGetMasterServerAuthResult().success )
				message = FriendText( "登入失敗，請按刷新", "Sign in failed. Press Refresh." )
			else if ( !NSEastStarBeginFriendsAuth() )
				message = FriendText( "請刷新並登入 EastStar", "Refresh to sign in to EastStar" )
			else if ( NSIsMasterServerAuthenticated() && NSGetMasterServerAuthResult().success )
			{
				string csv = ""
				foreach ( string id in ids )
					csv += (csv == "" ? "" : ",") + id
				pending = NSEastStarFetchFriendStatuses( csv )
				if ( !pending )
					message = FriendText( "ES 狀態暫不可用", "ES status unavailable" )
			}
			else
			{
				authRequested = true
				next = Time() + 2.0
				message = FriendText( "正在登入 EastStar", "Signing in to EastStar" )
			}
			if ( !pending || file.entries.len() == 0 )
				MergeFriends( data, {} )
			SetFriendsStatus( status, message )
		}
		wait 0.2
	}
}

void function EastStarFriendsError( string message )
{
	NSEastStarClearPendingFriendJoin()
	DialogData dialog
	dialog.header = EastStarFriendsTitle()
	dialog.message = message
	AddDialogButton( dialog, "#OK" )
	OpenDialog( dialog )
}

void function SelectFriendRow( var button )
{
	int i = file.rows.find( button )
	int index = file.page * 6 + i
	if ( i < 0 || index >= file.entries.len() )
		return
	if ( file.entries[index].kind == 0 )
	{
		file.noticeUntil = Time() + 3.0
		Hud_SetUTF8Text( Hud_GetChild( file.menu, "Status" ), FriendText( "該好友當前未在可加入的官服派對或 EastStar 專服中", "This friend has no joinable EA party or EastStar server." ) )
		return
	}
	file.selectedKind = file.entries[index].kind
	file.selectedTarget = file.entries[index].target
	DialogData dialog
	dialog.header = EastStarFriendsTitle()
	dialog.message = file.entries[index].prompt
	AddDialogButton( dialog, "#YES", ConfirmFriendJoin )
	AddDialogButton( dialog, "#CANCEL", CancelFriendJoin )
	OpenDialog( dialog )
}

void function CancelFriendJoin()
{
	NSEastStarClearPendingFriendJoin()
}

void function ConfirmFriendJoin()
{
	thread StartFriendJoin( file.selectedKind, file.selectedTarget )
}

void function StartFriendJoin( int kind, string target )
{
	WaitFrame()
	if ( GetActiveMenu() != file.menu )
		return
	CloseActiveMenu()
	if ( (kind == 1) == (VANILLA != 0) )
	{
		if ( kind == 2 )
			thread EastStarJoinFriendServer( target )
		else if ( !NSEastStarJoinOfficialParty( target ) )
			EastStarFriendsError( FriendText( "EA 派對暫不可用", "Party unavailable" ) )
		return
	}
	NSEastStarSetPendingFriendJoin( kind, target )
	if ( IsConnected() )
		ClientCommand( "disconnect" )
	else
		thread EastStarResumeFriendJoin()
}

void function EastStarJoinFriendServer( string target )
{
	DialogData dialog
	dialog.header = EastStarFriendsTitle()
	dialog.message = "#DIALOG_AUTHENTICATING_MASTERSERVER"
	dialog.showSpinner = true
	AddDialogButton( dialog, "#CANCEL", CancelFriendJoin )
	OpenDialog( dialog )
	float deadline = Time() + 20.0
	bool started = NSBeginEastStarMasterAuth()
	while ( IsDialogActive( dialog ) && Time() < deadline && (!started || !NSIsMasterServerAuthenticated()) )
	{
		WaitFrame()
		if ( !started && IsDialogActive( dialog ) )
			started = NSBeginEastStarMasterAuth()
	}
	if ( !IsDialogActive( dialog ) )
		return
	CloseActiveMenu()
	if ( !started || !NSIsMasterServerAuthenticated() || !NSGetMasterServerAuthResult().success )
		EastStarFriendsError( FriendText( "登入失敗，請再試一次", "Sign in failed" ) )
	else
		EastStarBrowseFriendServer( target )
}
