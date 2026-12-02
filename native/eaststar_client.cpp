#include <windows.h>
#include <filesystem>
#include <iterator>
#include <string>

int WINAPI WinMain(HINSTANCE, HINSTANCE, LPSTR, int)
{
	wchar_t modulePath[32768];
	const DWORD length = GetModuleFileNameW(nullptr, modulePath, static_cast<DWORD>(std::size(modulePath)));
	if (length == 0 || length == std::size(modulePath))
	{
		MessageBoxW(nullptr, L"Could not locate the EastStar game directory.", L"EastStar", MB_OK | MB_ICONERROR);
		return 1;
	}

	const auto directory = std::filesystem::path(std::wstring(modulePath, length)).parent_path();
	const auto gameDirectory = directory.parent_path();
	const auto titanfall = gameDirectory / L"Titanfall2.exe";
	std::error_code error;
	const bool useOriginalProcess = std::filesystem::is_regular_file(titanfall, error) &&
		std::filesystem::is_regular_file(gameDirectory / L"bin" / L"x64_retail" / L"wsock32.dll", error) &&
		std::filesystem::is_regular_file(directory / L"R2Northstar" / L"Northstar.dll", error);

	const auto launcher = useOriginalProcess ? titanfall : directory / L"NorthstarLauncher.exe";
	const auto& workingDirectory = useOriginalProcess ? gameDirectory : directory;
	std::wstring command = L"\"" + launcher.wstring() + L"\" -eaststar-menu -multiple";
	if (useOriginalProcess)
	{
		command += L" -northstar -profile=\"" + (directory.filename() / L"R2Northstar").generic_wstring() + L"\"";
		// Only the game launched by this process inherits the high-DPI compatibility setting.
		if (GetEnvironmentVariableW(L"__COMPAT_LAYER", nullptr, 0) == 0 && GetLastError() == ERROR_ENVVAR_NOT_FOUND)
			SetEnvironmentVariableW(L"__COMPAT_LAYER", L"HIGHDPIAWARE");
	}
	STARTUPINFOW startup{};
	startup.cb = sizeof(startup);
	PROCESS_INFORMATION child{};
	if (!CreateProcessW(launcher.c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, workingDirectory.c_str(), &startup, &child))
	{
		MessageBoxW(nullptr, useOriginalProcess ? L"Could not start Titanfall2.exe from the game directory." :
			L"Could not start NorthstarLauncher.exe from the game directory.", L"EastStar", MB_OK | MB_ICONERROR);
		return 1;
	}

	CloseHandle(child.hThread);
	CloseHandle(child.hProcess);
	return 0;
}
