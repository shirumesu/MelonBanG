#ifndef RUNNER_INSTALLATION_H_
#define RUNNER_INSTALLATION_H_

#include <string>

// The installed apps entry, under HKEY_CURRENT_USER.
inline constexpr wchar_t kUninstallKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\MelonBanG";

// The install location recorded by the installer; empty when there is none,
// as for a portable copy.
std::wstring InstalledLocation();

// Whether any process but this one runs an executable from inside
// [directory]: the app, or anything it started from there. A running image
// can still be opened for reading, so the process list is the reliable check.
// True as well when Windows gives no list, since files must not change under
// a program that may be running.
bool RunningIn(std::wstring directory);

#endif  // RUNNER_INSTALLATION_H_
