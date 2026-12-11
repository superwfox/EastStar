global function AddEastStarInboxMenu
global function EastStarInbox_LobbyOpened
global function EastStarInbox_Unclaimed
global function EastStarInbox_Open

const int EASTSTAR_INBOX_PAGE_SIZE = 6

struct EastStarInboxMail
{
	string id
	string author
	string mapName
	string date
	string body
	int nativeId = -1
	bool claimed
}

struct
{
	var menu
	var title
	var sender
	var date
	var body
	var claim
	var previous
	var next
	var pageText
	var status
	array<var> rows
	array<EastStarInboxMail> rewards
	array<EastStarInboxMail> visibleMail
	int page = 0
	int selected = 0
	int unclaimed = 0
	int rewardRevision = 0
	string cursor = ""
	string requestedCursor = ""
	string nextCursor = ""
	bool watching = false
	bool claiming = false
	bool refreshNow = false
} file

void function AddEastStarInboxMenu()
{
	AddMenu( "EastStarInbox", $"resource/ui/menus/eaststar_inbox.menu", EastStarInbox_Init )
}

void function EastStarInbox_Init()
{
	var menu = GetMenu( "EastStarInbox" )
	file.menu = menu
	file.title = Hud_GetChild( menu, "Subject" )
	file.sender = Hud_GetChild( menu, "Sender" )
	file.date = Hud_GetChild( menu, "Date" )
	file.body = Hud_GetChild( menu, "Body" )
	file.claim = Hud_GetChild( menu, "Claim" )
	file.previous = Hud_GetChild( menu, "PreviousPage" )
	file.next = Hud_GetChild( menu, "NextPage" )
	file.pageText = Hud_GetChild( menu, "PageText" )
	file.status = Hud_GetChild( menu, "Status" )
	for ( int i = 0; i < EASTSTAR_INBOX_PAGE_SIZE; i++ )
	{
		var row = Hud_GetChild( menu, "Mail" + i )
		Hud_AddEventHandler( row, UIE_CLICK, EastStarInbox_Select )
		file.rows.append( row )
	}

	AddMenuEventHandler( menu, eUIEvent.MENU_OPEN, EastStarInbox_MenuOpened )
	Hud_AddEventHandler( file.claim, UIE_CLICK, EastStarInbox_Claim )
	Hud_AddEventHandler( file.previous, UIE_CLICK, EastStarInbox_Previous )
	Hud_AddEventHandler( file.next, UIE_CLICK, EastStarInbox_Next )
	Hud_AddEventHandler( Hud_GetChild( menu, "StockInbox" ), UIE_CLICK, OnInboxButton_Activate )
	AddMenuFooterOption( menu, BUTTON_B, "#B_BUTTON_BACK", "#BACK" )
}

bool function EastStarInbox_Active()
{
	return GetConVarBool( "ns_eaststar_enabled" ) && GetUIPlayer() != null &&
		IsPersistenceAvailable() && NSEastStarCanUseInbox()
}

void function EastStarInbox_LobbyOpened()
{
	file.requestedCursor = ""
	file.refreshNow = true
	if ( !file.watching && GetConVarBool( "ns_eaststar_enabled" ) )
	{
		file.watching = true
		thread EastStarInbox_RefreshWhileOpen()
	}
}

int function EastStarInbox_Unclaimed()
{
	return EastStarInbox_Active() ? file.unclaimed : 0
}

void function EastStarInbox_Open( var button )
{
	if ( !EastStarInbox_Active() || file.rewards.len() == 0 )
	{
		OnInboxButton_Activate( button )
		return
	}

	AdvanceMenu( file.menu )
}

bool function EastStarInbox_OnInboxScreen()
{
	var active = GetTopNonDialogMenu()
	return active == GetMenu( "LobbyMenu" ) || active == file.menu ||
		active == GetMenu( "InboxFrontMenu" ) || active == GetMenu( "Inbox" )
}

void function EastStarInbox_RefreshWhileOpen()
{
	OnThreadEnd( function() : ()
	{
		file.watching = false
		if ( !EastStarInbox_Active() )
		{
			file.rewards.clear()
			file.unclaimed = 0
			file.rewardRevision = 0
			file.cursor = ""
			file.requestedCursor = ""
			file.nextCursor = ""
		}
	} )

	wait 0.1
	while ( EastStarInbox_OnInboxScreen() && GetConVarBool( "ns_eaststar_enabled" ) )
	{
		if ( EastStarInbox_Active() )
			EastStarInbox_Fetch()
		for ( int i = 0; i < 20 && EastStarInbox_OnInboxScreen() && !file.refreshNow; i++ )
			wait 0.5
		file.refreshNow = false
	}
}

string function EastStarInbox_Date( int timestamp )
{
	table date = GetUnixTimeParts( timestamp )
	return format( "%04d-%02d-%02d %02d:%02d UTC", expect int( date["year"] ), expect int( date["month"] ),
		expect int( date["day"] ), timestamp / 3600 % 24, timestamp / 60 % 60 )
}

void function EastStarInbox_Fetch()
{
	// A previous UI VM may have closed while a request was pending.
	string response = NSEastStarPollInbox()
	if ( response == "" )
	{
		bool fetched = file.requestedCursor == "" ? NSEastStarFetchInbox() : NSEastStarFetchOlderInbox( file.requestedCursor )
		if ( !fetched )
			return
		response = NSEastStarPollInbox()
		while ( response == "" )
		{
			if ( !EastStarInbox_Active() )
				return
			wait 0.1
			response = NSEastStarPollInbox()
		}
	}
	if ( !EastStarInbox_Active() || response == "error" )
		return

	table result = DecodeJSON( response )
	int revision = expect int( result.commendation_credits )
	if ( revision < file.rewardRevision )
		return
	file.rewardRevision = revision
	string cursor = expect string( result.before )
	if ( cursor != file.requestedCursor )
	{
		file.refreshNow = true
		return
	}
	if ( cursor != file.cursor )
	{
		file.cursor = cursor
		file.page = 0
		file.selected = 0
	}
	file.nextCursor = expect string( result.next_before )
	array<EastStarInboxMail> rewards
	foreach ( entry in expect array( result.messages ) )
	{
		table data = expect table( entry )
		EastStarInboxMail mail
		mail.id = expect string( data.id )
		mail.author = expect string( data.from_name )
		mail.mapName = expect string( data.map_name )
		mail.claimed = expect bool( data.claimed )
		mail.date = EastStarInbox_Date( expect int( data.created_at ) )
		rewards.append( mail )
	}
	file.rewards = rewards
	file.unclaimed = expect int( result.unclaimed_count )
	ClientCommand( "eaststar_inbox_apply" )
	if ( GetTopNonDialogMenu() == file.menu )
		EastStarInbox_BuildList()
	Lobby_UpdateInboxButtons()
}

void function EastStarInbox_MenuOpened()
{
	UI_SetPresentationType( ePresentationType.NO_MODELS )
	Hud_SetUTF8Text( file.status, "" )
	file.page = 0
	file.selected = 0
	EastStarInbox_BuildList()
	if ( file.visibleMail.len() > 0 )
		Hud_SetFocused( file.rows[0] )
}

void function EastStarInbox_BuildList()
{
	file.visibleMail.clear()
	file.visibleMail.extend( file.rewards )
	int count = file.cursor == "" ? Inbox_GetTotalMessageCount() : 0
	for ( int i = 0; i < count; i++ )
	{
		int id = Inbox_GetMessageIdByIndex( i )
		InboxMessage nativeMail = Inbox_GetMessage( id )
		if ( nativeMail.messageId < 0 )
			continue
		EastStarInboxMail mail
		mail.nativeId = id
		mail.author = Localize( nativeMail.senderName )
		mail.date = Localize( nativeMail.dateSent )
		mail.body = Localize( nativeMail.messageText )
		file.visibleMail.append( mail )
	}
	EastStarInbox_Render()
}

void function EastStarInbox_Render()
{
	int count = file.visibleMail.len()
	int pages = maxint( 1, (count + EASTSTAR_INBOX_PAGE_SIZE - 1) / EASTSTAR_INBOX_PAGE_SIZE )
	file.page = minint( file.page, pages - 1 )
	Hud_SetUTF8Text( file.pageText, format( "%d / %d", file.page + 1, pages ) )
	Hud_SetEnabled( file.previous, file.page > 0 || file.cursor != "" )
	Hud_SetEnabled( file.next, file.page + 1 < pages || file.nextCursor != "" )
	SetButtonRuiText( file.previous, file.page == 0 && file.cursor != "" ? "回到最新" : "上一页" )
	SetButtonRuiText( file.next, file.page + 1 >= pages && file.nextCursor != "" ? "更早邮件" : "下一页" )
	foreach ( int i, var row in file.rows )
	{
		int index = file.page * EASTSTAR_INBOX_PAGE_SIZE + i
		Hud_SetVisible( row, index < count )
		if ( index >= count )
			continue
		EastStarInboxMail mail = file.visibleMail[index]
		string label = mail.nativeId >= 0 ? "原版邮件 · " + mail.author : "战地嘉奖 · " + mail.author
		string state = mail.nativeId >= 0 ? "" : (mail.claimed ? "  已领取" : "  未领取")
		SetButtonRuiText( row, label + "\n" + mail.date + state )
	}

	if ( count == 0 )
	{
		Hud_SetUTF8Text( file.title, "" )
		Hud_SetUTF8Text( file.sender, "" )
		Hud_SetUTF8Text( file.date, "" )
		Hud_SetUTF8Text( file.body, "" )
		Hud_Hide( file.claim )
		return
	}
	file.selected = minint( file.selected, count - 1 )
	EastStarInboxMail chosen = file.visibleMail[ file.selected ]
	bool stock = chosen.nativeId >= 0
	Hud_SetUTF8Text( file.title, stock ? "原版邮件" : "战地嘉奖" )
	Hud_SetUTF8Text( file.sender, chosen.author )
	Hud_SetUTF8Text( file.date, chosen.date )
	if ( stock )
		Hud_SetUTF8Text( file.body, chosen.body )
	else
	{
		string mapName = Localize( GetMapDisplayName( chosen.mapName ) )
		if ( mapName == "" || mapName.find( "#" ) == 0 )
			mapName = chosen.mapName
		Hud_SetUTF8Text( file.body, "铁驭，你好：\n在" + mapName + "的战斗中，你表现出色，\n" +
			chosen.author + " 让我们知道了这点，现核发 200 点数作为嘉奖。\n期待你未来的进步！" )
	}
	Hud_Show( file.claim )
	Hud_SetEnabled( file.claim, !file.claiming && (stock || !chosen.claimed) )
	SetButtonRuiText( file.claim, stock ? "打开原版收件箱" : (chosen.claimed ? "已领取" : "领取 200 点数") )
}

void function EastStarInbox_Select( var button )
{
	foreach ( int i, var row in file.rows )
	{
		if ( row != button )
			continue
		int index = file.page * EASTSTAR_INBOX_PAGE_SIZE + i
		if ( index >= file.visibleMail.len() )
			return
		file.selected = index
		EastStarInboxMail mail = file.visibleMail[index]
		if ( mail.nativeId >= 0 )
			Inbox_MarkMessageRead( mail.nativeId )
		Hud_SetUTF8Text( file.status, "" )
		EastStarInbox_Render()
		return
	}
}

void function EastStarInbox_Previous( var button )
{
	if ( file.page > 0 )
	{
		file.page--
		file.selected = file.page * EASTSTAR_INBOX_PAGE_SIZE
		EastStarInbox_Render()
	}
	else if ( file.cursor != "" )
	{
		file.requestedCursor = ""
		file.refreshNow = true
	}
}

void function EastStarInbox_Next( var button )
{
	if ( (file.page + 1) * EASTSTAR_INBOX_PAGE_SIZE < file.visibleMail.len() )
	{
		file.page++
		file.selected = file.page * EASTSTAR_INBOX_PAGE_SIZE
		EastStarInbox_Render()
	}
	else if ( file.nextCursor != "" )
	{
		file.requestedCursor = file.nextCursor
		file.refreshNow = true
	}
}

void function EastStarInbox_Claim( var button )
{
	if ( file.claiming || file.visibleMail.len() == 0 )
		return
	EastStarInboxMail mail = file.visibleMail[ file.selected ]
	if ( mail.nativeId >= 0 )
	{
		OnInboxButton_Activate( button )
		return
	}
	if ( !mail.claimed && EastStarInbox_Active() )
	{
		file.claiming = true
		Hud_SetUTF8Text( file.status, "正在领取…" )
		EastStarInbox_Render()
		thread EastStarInbox_ClaimAsync( mail.id )
	}
}

void function EastStarInbox_ClaimAsync( string id )
{
	string response = NSEastStarPollClaimInboxMail()
	if ( response != "" )
	{
		ClientCommand( "eaststar_inbox_apply" )
		file.refreshNow = true
	}
	if ( NSEastStarClaimInboxMail( id ) )
	{
		response = NSEastStarPollClaimInboxMail()
		while ( response == "" )
		{
			wait 0.1
			response = NSEastStarPollClaimInboxMail()
		}
	}
	else
		response = "error"

	file.claiming = false
	if ( response == "ok:200" )
	{
		ClientCommand( "eaststar_inbox_apply" )
		foreach ( int index, EastStarInboxMail mail in file.rewards )
		{
			if ( mail.id != id || mail.claimed )
				continue
			file.rewards[index].claimed = true
			file.unclaimed = maxint( 0, file.unclaimed - 1 )
			break
		}
		Lobby_UpdateInboxButtons()
		Hud_SetUTF8Text( file.status, "已领取 200 点数。" )
	}
	else if ( response == "save_pending" )
		Hud_SetUTF8Text( file.status, "上局存档同步中，请稍后再试" )
	else if ( response == "already_claimed" )
		Hud_SetUTF8Text( file.status, "该嘉奖已领取。" )
	else if ( response == "revoked" )
		Hud_SetUTF8Text( file.status, "這封嘉獎已撤回。" )
	else
		Hud_SetUTF8Text( file.status, "暂时无法确认领取结果，正在刷新收件箱。" )
	file.refreshNow = true
	if ( GetTopNonDialogMenu() == file.menu )
		EastStarInbox_BuildList()
}
