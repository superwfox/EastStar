// prepare-upstream generates eastStarServerNames from the shipped directories.
static bool EastStarServerName(const char* name)
{
	for (const char* shipped : eastStarServerNames)
		if (_stricmp(name, shipped) == 0)
			return true;
	return false;
}

static bool EastStarLegacyMod(const fs::path& path)
{
	if (path.parent_path() != GetModFolderPath())
		return false;
	const auto filename = path.filename();
	const char* name = nullptr;
	for (const char* shipped : eastStarServerNames)
		if (_wcsicmp(filename.c_str(), fs::path(shipped).c_str()) == 0)
		{
			name = shipped;
			break;
		}
	if (!name)
		return false;

	std::ifstream file(path / "mod.json");
	if (!file)
		return false;
	std::stringstream contents;
	contents << file.rdbuf();
	rapidjson_document manifest;
	manifest.Parse<rapidjson::kParseCommentsFlag | rapidjson::kParseTrailingCommasFlag>(contents.str().c_str());
	if (!manifest.IsObject() || !manifest.HasMember("Name") || !manifest["Name"].IsString())
		return false;
	return _stricmp(manifest["Name"].GetString(), name) == 0;
}

static void EastStarCollectServerMods(std::vector<fs::path>& modDirs)
{
	const auto profile = GetModFolderPath().parent_path();
	const auto server = profile / "ServerMods";
	const auto backup = profile / "LegacyServerMods";
	// Move old copies before opening the classic iterator. Never merge old scripts into a new release.
	for (const char* name : eastStarServerNames)
	{
		const auto old = GetModFolderPath() / name;
		std::error_code ec;
		if (!fs::is_directory(old, ec) || !EastStarLegacyMod(old))
			continue;
		fs::create_directories(backup, ec);
		auto target = backup / name;
		for (unsigned i = 1; !ec && fs::exists(target, ec); ++i)
			target = backup / (std::string(name) + "." + std::to_string(i));
		if (!ec)
			fs::rename(old, target, ec);
		if (ec)
			spdlog::warn("Ignoring legacy mod {}: {}", name, ec.message());
		else
			spdlog::info("Archived legacy mod to {}", target.string());
	}
	if (!IsDedicatedServer())
		return;

	std::error_code ec;
	for (fs::directory_iterator it(server, ec), end; !ec && it != end; it.increment(ec))
	{
		std::error_code readError;
		if (fs::is_regular_file(it->path() / "mod.json", readError))
			modDirs.push_back(it->path());
	}
	if (ec)
		spdlog::warn("Cannot scan ServerMods: {}", ec.message());
}

static void EastStarResetModConfig(rapidjson_document& config)
{
	if (IsDedicatedServer() || !config.IsObject())
	{
		config.SetObject();
		return;
	}
	// The client and dedicated server share enabledmods.json.
	for (auto it = config.MemberBegin(); it != config.MemberEnd();)
	{
		if (EastStarServerName(it->name.GetString()) && it->value.IsObject())
			++it;
		else
			it = config.RemoveMember(it);
	}
}
