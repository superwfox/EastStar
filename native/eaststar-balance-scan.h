#pragma once
#include <string>
#include <string_view>
#include <cctype>
#include <cstdlib>
#include <unordered_set>
#include <vector>

namespace EastStarScan
{
inline std::string Lower(std::string text)
{
	for (char& ch : text) ch = char(std::tolower(static_cast<unsigned char>(ch)));
	return text;
}

// Preserve quoted KeyValues, but never interpret Squirrel strings as code.
inline std::vector<std::string> Tokens(std::string_view s, bool material = false)
{
	std::vector<std::string> out;
	for (size_t i = 0; i < s.size();)
	{
		if (s.substr(i, 2) == "//") { i = s.find_first_of("\r\n", i + 2); continue; }
		if (s.substr(i, 2) == "/*")
		{
			i = s.find("*/", i + 2);
			if (i == s.npos) break;
			i += 2;
			continue;
		}
		char c = s[i++];
		if (c == '"' || c == '\'')
		{
			size_t start = i;
			while (i < s.size() && s[i] != c)
			{
				if (s[i] == '\\' && i + 1 < s.size()) ++i;
				++i;
			}
			if (material) out.emplace_back(s.substr(start, i - start));
			if (i < s.size()) ++i;
			continue;
		}
		if (std::isspace(static_cast<unsigned char>(c))) continue;
		size_t start = i - 1;
		auto word = [material](unsigned char x) {
			return std::isalnum(x) || x == '_' || (material && (x == '$' || x == '.' || x == '-' || x == '+'));
		};
		if (word(c)) while (i < s.size() && word(s[i])) ++i;
		out.emplace_back(s.substr(start, i - start));
	}
	return out;
}

inline bool Material(std::string_view s)
{
	auto t = Tokens(s, true);
	for (size_t i = 1; i < t.size(); ++i)
		if (Lower(t[i - 1]) == "$ignorez")
		{
			char* end = nullptr;
			double n = std::strtod(t[i].c_str(), &end);
			if (*end == 0 && n != 0) return true;
		}
	return false;
}

inline bool Script(std::string_view s)
{
	bool project = false, position = false, track = false, follow = false;
	static const std::unordered_set<std::string> single = {"Highlight_SetEnemyHighlight", "Highlight_EnableOutline",
		"DebugDrawLine", "DebugDrawBox", "DebugDrawText", "DebugDrawSphere", "compilestring"};
	auto t = Tokens(s);
	for (size_t i = 0; i < t.size(); ++i)
	{
		const auto& x = t[i];
		if (single.count(x)) return true;
		if (i >= 2 && x == "ToScreenSpace" && t[i-1] == "." && t[i-2] == "Hud") project = true;
		if (x == "GetOrigin" || x == "GetWorldSpaceCenter" || x == "EyePosition" || x == "GetAttachmentOrigin" ||
			x == "damagePosition") position = true;
		if (x == "RuiTrackFloat3") track = true;
		if (x == "RUI_TRACK_ABSORIGIN_FOLLOW" || x == "RUI_TRACK_OVERHEAD_FOLLOW" || x == "RUI_TRACK_POINT_FOLLOW") follow = true;
	}
	return (project && position) || (track && follow);
}
}
