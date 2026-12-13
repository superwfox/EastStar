#include "eaststar-balance-scan.h"
#include "dedicated/dedicated.h"
#include <algorithm>

static bool EastStarClientScript(const Mod& mod, std::string path)
{
	using namespace EastStarScan;
	constexpr std::string_view root = "mod/scripts/vscripts/";
	if (!path.starts_with(root)) return false;
	path.erase(0, root.size());
	bool declared = false;
	for (const auto& script : mod.Scripts)
	{
		auto name = Lower(script.Path);
		std::replace(name.begin(), name.end(), '\\', '/');
		if (name != path) continue;
		declared = true;
		auto terms = Tokens(Lower(script.RunOn));
		for (size_t i = 0; i < terms.size(); ++i)
			if (terms[i] == "client" && (!i || terms[i - 1] != "!")) return true;
	}
	if (declared || path.starts_with("ui/") || path.starts_with("server/")) return false;
	auto base = path.substr(path.find_last_of('/') + 1);
	return path.starts_with("client/") || path.find("/client/") != path.npos || base.starts_with("cl_") ||
		base.starts_with("_cl_") || base.starts_with("sh_") || base.starts_with("_sh_");
}

static bool EastStarBalanceRisk(const Mod& mod)
{
	if (IsDedicatedServer() || mod.Name.starts_with("EastStar.") || mod.Name.starts_with("Northstar.")) return false;
	std::error_code ec;
	for (fs::recursive_directory_iterator it(mod.m_ModDirectory, fs::directory_options::skip_permission_denied, ec), end;
		 !ec && it != end; it.increment(ec))
	{
		if (!it->is_regular_file(ec) || it->is_symlink(ec)) continue;
		auto ext = EastStarScan::Lower(it->path().extension().string());
		if (ext != ".vmt" && ext != ".nut" && ext != ".gnut") continue;
		auto path = EastStarScan::Lower(it->path().lexically_relative(mod.m_ModDirectory).generic_string());
		if (ext != ".vmt" && !EastStarClientScript(mod, path)) continue;
		std::ifstream input(it->path(), std::ios::binary);
		std::string content((std::istreambuf_iterator<char>(input)), {});
		if (ext == ".vmt" ? EastStarScan::Material(content) : EastStarScan::Script(content))
		{
			spdlog::warn("[EastStar] Balance warning: {} {} ({})", mod.Name, mod.Version, path);
			return true;
		}
	}
	if (ec) spdlog::warn("[EastStar] Incomplete mod scan: {} ({})", mod.Name, ec.message());
	return false;
}
