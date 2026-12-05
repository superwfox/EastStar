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
	const auto titanfall = directory / L"Titanfall2.exe";
	std::error_code error;
	const auto launcher = std::filesystem::is_regular_file(titanfall, error) ? titanfall : directory / L"NorthstarLauncher.exe";
	std::wstring command = L"\"" + launcher.wstring() + L"\" -eaststar-menu -multiple";
	STARTUPINFOW startup{};
	startup.cb = sizeof(startup);
	PROCESS_INFORMATION child{};
	if (!CreateProcessW(launcher.c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, directory.c_str(), &startup, &child))
	{
		const std::wstring message = L"Could not start " + launcher.filename().wstring() +
			L" from the EastStar folder. Re-extract the complete EastStar package beside the original Titanfall2.exe.";
		MessageBoxW(nullptr, message.c_str(), L"EastStar", MB_OK | MB_ICONERROR);
		return 1;
	}

	CloseHandle(child.hThread);
	CloseHandle(child.hProcess);
	return 0;
}
