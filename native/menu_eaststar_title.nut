global function AddEastStarTitleMenu
global function OpenEastStarTitleMenu

struct
{
	var menu
	var entry
	var save
	var status
	bool busy = false
} file

void function AddEastStarTitleMenu()
{
	AddMenu( "EastStarTitleMenu", $"resource/ui/menus/eaststar_title.menu", InitEastStarTitleMenu )
}

void function OpenEastStarTitleMenu( var button )
{
	AdvanceMenu( file.menu )
}

void function InitEastStarTitleMenu()
{
	file.menu = GetMenu( "EastStarTitleMenu" )
	file.entry = Hud_GetChild( file.menu, "DialogMessage" )
	file.save = Hud_GetChild( file.menu, "SaveButton" )
	file.status = Hud_GetChild( file.menu, "Status" )
	AddMenuEventHandler( file.menu, eUIEvent.MENU_OPEN, OnEastStarTitleMenuOpen )
	AddButtonEventHandler( file.entry, UIE_CHANGE, UpdateEastStarTitleLength )
	AddButtonEventHandler( file.save, UIE_CLICK, SaveEastStarTitle )
	AddMenuFooterOption( file.menu, BUTTON_B, "#B_BUTTON_BACK", "#BACK" )
	RegisterButtonPressedCallback( KEY_ENTER, SaveEastStarTitle )
}

void function OnEastStarTitleMenuOpen()
{
	UI_SetPresentationType( ePresentationType.KNOWLEDGEBASE_SUB )
	if ( !file.busy )
		thread RequestEastStarTitle( false, "" )
}

void function UpdateEastStarTitleLength( var entry )
{
	if ( !file.busy )
		Hud_SetText( file.status, format( "%d / 15 bytes", Hud_GetUTF8Text( entry ).len() ) )
}

void function SaveEastStarTitle( var button )
{
	if ( file.busy || GetTopNonDialogMenu() != file.menu )
		return
	string title = Hud_GetUTF8Text( file.entry )
	if ( title.len() > 15 )
	{
		Hud_SetText( file.status, "頭銜最多 15 bytes" )
		return
	}
	thread RequestEastStarTitle( true, title )
}

void function RequestEastStarTitle( bool save, string title )
{
	if ( file.busy )
		return
	if ( !NSEastStarRequestTitle( save, title ) )
	{
		Hud_SetText( file.status, "無法連線至 EastStar" )
		return
	}

	file.busy = true
	Hud_SetEnabled( file.entry, false )
	Hud_SetEnabled( file.save, false )
	Hud_SetText( file.status, save ? "儲存中…" : "讀取中…" )
	string result = NSEastStarPollTitle()
	while ( result == "" )
	{
		WaitFrame()
		result = NSEastStarPollTitle()
	}
	file.busy = false
	Hud_SetEnabled( file.entry, true )
	Hud_SetEnabled( file.save, true )

	if ( result.len() >= 3 && result.slice( 0, 3 ) == "ok:" )
	{
		Hud_SetText( file.entry, result.slice( 3 ) )
		if ( save )
			Hud_SetText( file.status, "已儲存，下次加入時顯示" )
		else
			UpdateEastStarTitleLength( file.entry )
	}
	else
		Hud_SetText( file.status, save ? "儲存失敗，請重試" : "讀取失敗，請重開此頁" )
	if ( GetTopNonDialogMenu() == file.menu )
		Hud_SetFocused( file.entry )
}
