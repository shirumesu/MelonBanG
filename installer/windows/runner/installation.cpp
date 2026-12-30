#include "installation.h"

#include <windows.h>
#include <tlhelp32.h>

std::wstring InstalledLocation() {
  wchar_t value[MAX_PATH];
  DWORD size = sizeof(value);
  if (RegGetValueW(HKEY_CURRENT_USER, kUninstallKey, L"InstallLocation",
                   RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS) {
    return L"";
  }
  return value;
}

bool RunningIn(std::wstring directory) {
  while (!directory.empty() && directory.back() == L'\\') directory.pop_back();
  const std::wstring prefix = directory + L"\\";
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return true;
  PROCESSENTRY32W entry{sizeof(entry)};
  bool found = false;
  for (BOOL more = Process32FirstW(snapshot, &entry); more && !found;
       more = Process32NextW(snapshot, &entry)) {
    if (entry.th32ProcessID == GetCurrentProcessId()) continue;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
                                 entry.th32ProcessID);
    if (!process) continue;
    wchar_t path[MAX_PATH];
    DWORD size = MAX_PATH;
    found = QueryFullProcessImageNameW(process, 0, path, &size) &&
            size > prefix.size() &&
            CompareStringOrdinal(path, static_cast<int>(prefix.size()),
                                 prefix.c_str(),
                                 static_cast<int>(prefix.size()),
                                 TRUE) == CSTR_EQUAL;
    CloseHandle(process);
  }
  CloseHandle(snapshot);
  return found;
}
