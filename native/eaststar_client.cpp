#include <windows.h>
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

	const std::wstring executable(modulePath, length);
	const std::wstring directory = executable.substr(0, executable.find_last_of(L"\\/"));
	const std::wstring launcher = directory + L"\\NorthstarLauncher.exe";
	std::wstring command = L"\"" + launcher + L"\" -eaststar-menu -multiple";
	STARTUPINFOW startup{};
	startup.cb = sizeof(startup);
	PROCESS_INFORMATION child{};
	if (!CreateProcessW(launcher.c_str(), command.data(), nullptr, nullptr, FALSE, 0, nullptr, directory.c_str(), &startup, &child))
	{
		MessageBoxW(nullptr, L"Could not start NorthstarLauncher.exe from the game directory.", L"EastStar", MB_OK | MB_ICONERROR);
		return 1;
	}

	CloseHandle(child.hThread);
	CloseHandle(child.hProcess);
	return 0;
}
