#pragma once

#include <windows.h>
#include <filesystem>

namespace EastStarInstall
{
	inline bool IsNested()
	{
		static const bool nested = [] {
			wchar_t executable[4096];
			const DWORD length = GetModuleFileNameW(nullptr, executable, _countof(executable));
			if (!length || length == _countof(executable))
				return false;

			const std::filesystem::path path(executable);
			const auto directory = path.parent_path();
			std::error_code error;
			return _wcsicmp(path.filename().c_str(), L"NorthstarLauncher.exe") == 0 &&
				_wcsicmp(directory.filename().c_str(), L"EastStar") == 0 &&
				!std::filesystem::exists(directory / L"Titanfall2.exe", error) &&
				std::filesystem::is_regular_file(directory.parent_path() / L"Titanfall2.exe", error);
		}();
		return nested;
	}

	inline std::filesystem::path PackageFile(const wchar_t* name)
	{
		return IsNested() ? std::filesystem::path(L"EastStar") / name : std::filesystem::path(name);
	}

	inline const char* DefaultProfile()
	{
		return IsNested() ? "EastStar/R2Northstar" : "R2Northstar";
	}
}
