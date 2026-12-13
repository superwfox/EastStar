#include "../native/eaststar-balance-scan.h"
#include <cassert>

int main()
{
	using namespace EastStarScan;
	for (auto name : {"GetOrigin", "GetWorldSpaceCenter", "EyePosition", "GetAttachmentOrigin", "damagePosition"})
		assert(Script(std::string("Hud . ToScreenSpace( player.") + name + " )"));
	for (auto name : {"RUI_TRACK_ABSORIGIN_FOLLOW", "RUI_TRACK_OVERHEAD_FOLLOW", "RUI_TRACK_POINT_FOLLOW"})
		assert(Script(std::string("RuiTrackFloat3( rui, pos, ent, ") + name + " )"));
	for (auto name : {"Highlight_SetEnemyHighlight", "Highlight_EnableOutline", "DebugDrawLine", "DebugDrawBox",
			"DebugDrawText", "DebugDrawSphere", "compilestring"})
		assert(Script(std::string(name) + "()"));
	assert(!Script("// DebugDrawBox()\nDamageFlyout( damagePosition, 30, 40 ) /* Hud.ToScreenSpace */"));
	assert(!Script("GetLocalClientPlayer().GetVelocity().Length()"));
	assert(!Script("printt(\"DebugDrawLine\") //compilestring\nRuiTrackFloat3(r, pos, p, OTHER)"));
	assert(!Script("Hud.ToScreenSpace(point)"));
	assert(!Script("player.GetOrigin()"));
	assert(Material("$ignorez 1"));
	assert(Material("\"$IgnoreZ\" \"-1\""));
	assert(!Material("// $ignorez 1\n \"$ignorez\" \"0.0\" /* $ignorez 2 */"));
}
