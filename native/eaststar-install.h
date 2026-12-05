#pragma once

#include <windows.h>
#include <filesystem>
#include <iterator>

namespace EastStarInstall
{
	inline bool IsNested()
	{
		static const bool nested = [] {
			wchar_t executable[32768];
			const DWORD length = GetModuleFileNameW(nullptr, executable, static_cast<DWORD>(std::size(executable)));
			if (!length || length == std::size(executable))
				return false;

			const std::filesystem::path path(executable);
			const auto directory = path.parent_path();
			const auto gameDirectory = directory.parent_path();
			const auto retailLauncher = std::filesystem::path(L"bin") / L"x64_retail" / L"launcher.dll";
			std::error_code error;
			return (_wcsicmp(path.filename().c_str(), L"NorthstarLauncher.exe") == 0 ||
				_wcsicmp(path.filename().c_str(), L"Titanfall2.exe") == 0) &&
				_wcsicmp(directory.filename().c_str(), L"EastStar") == 0 &&
				!std::filesystem::exists(directory / retailLauncher, error) && !error &&
				std::filesystem::is_regular_file(directory / L"R2Northstar" / L"Northstar.dll", error) &&
				std::filesystem::is_regular_file(gameDirectory / L"Titanfall2.exe", error) &&
				std::filesystem::is_regular_file(gameDirectory / retailLauncher, error);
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
