"Resource/UI/HudScoreboard.res"
{
	EastStarScoreboardCommendHint
	{
		ControlName             Label
		pin_to_sibling          ScoreboardGamepadFooter
		pin_corner_to_sibling   TOP_LEFT
		pin_to_sibling_corner   TOP_RIGHT
		xpos                    -24
		wide                    116
		tall                    35
		zpos                    1012
		visible                 0
		font                    Default_28_ShadowGlow
		textAlignment           west
		textinsetx               4
	}

	EastStarScoreboardMetrics
	{
		ControlName             Label
		pin_to_sibling          ScoreboardPingText
		pin_corner_to_sibling   TOP_RIGHT
		pin_to_sibling_corner   TOP_RIGHT
		wide                    513
		tall                    35
		zpos                    1012
		visible                 0
		font                    Default_21_ShadowGlow
		textAlignment           east
		textinsetx               6
	}
}
