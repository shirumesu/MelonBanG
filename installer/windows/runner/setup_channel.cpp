#include "setup_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <memory>
#include <optional>
#include <string>

#include "installation.h"
#include "utils.h"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

// Where the app's 开机自启 puts itself, and where Task Manager records it
// being switched off.
constexpr wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kStartupApprovedKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved"
    L"\\Run";

std::wstring Wide(const std::string& text) {
  if (text.empty()) return L"";
  const int length = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()),
                                         nullptr, 0);
  std::wstring result(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      result.data(), length);
  return result;
}

std::string Narrow(const wchar_t* text) { return Utf8FromUtf16(text); }

std::string Argument(const EncodableMap& arguments, const char* name) {
  return std::get<std::string>(arguments.at(EncodableValue(name)));
}

// The path of a folder, also of one that is missing now, such as a desktop
// on a drive that is not connected; null when Windows knows none.
EncodableValue KnownFolder(REFKNOWNFOLDERID id) {
  wchar_t* path = nullptr;
  const HRESULT found =
      SHGetKnownFolderPath(id, KF_FLAG_DONT_VERIFY, nullptr, &path);
  const EncodableValue result =
      SUCCEEDED(found) ? EncodableValue(Narrow(path)) : EncodableValue();
  CoTaskMemFree(path);
  return result;
}

std::optional<std::string> PickFolder(HWND owner, const std::wstring& initial) {
  IFileOpenDialog* dialog = nullptr;
  if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&dialog)))) {
    return std::nullopt;
  }
  FILEOPENDIALOGOPTIONS options;
  dialog->GetOptions(&options);
  dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
  dialog->SetTitle(L"选择安装位置");
  IShellItem* folder = nullptr;
  if (SUCCEEDED(SHCreateItemFromParsingName(initial.c_str(), nullptr,
                                            IID_PPV_ARGS(&folder)))) {
    dialog->SetFolder(folder);
    folder->Release();
  }
  std::optional<std::string> result;
  IShellItem* item = nullptr;
  if (SUCCEEDED(dialog->Show(owner)) && SUCCEEDED(dialog->GetResult(&item))) {
    wchar_t* path = nullptr;
    if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
      result = Narrow(path);
      CoTaskMemFree(path);
    }
    item->Release();
  }
  dialog->Release();
  return result;
}

HRESULT CreateShortcut(const std::wstring& link, const std::wstring& target,
                       const std::wstring& directory) {
  IShellLinkW* shortcut = nullptr;
  HRESULT result = CoCreateInstance(CLSID_ShellLink, nullptr,
                                    CLSCTX_INPROC_SERVER,
                                    IID_PPV_ARGS(&shortcut));
  if (FAILED(result)) return result;
  shortcut->SetPath(target.c_str());
  shortcut->SetWorkingDirectory(directory.c_str());
  shortcut->SetIconLocation(target.c_str(), 0);
  IPersistFile* file = nullptr;
  result = shortcut->QueryInterface(IID_PPV_ARGS(&file));
  if (SUCCEEDED(result)) {
    result = file->Save(link.c_str(), TRUE);
    file->Release();
  }
  shortcut->Release();
  return result;
}

LSTATUS Register(const std::wstring& location, const std::wstring& version,
                 DWORD size_kb) {
  HKEY key;
  LSTATUS status =
      RegCreateKeyExW(HKEY_CURRENT_USER, kUninstallKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr);
  if (status != ERROR_SUCCESS) return status;
  const auto set = [&](const wchar_t* name, DWORD type, const void* data,
                       size_t size) {
    if (status != ERROR_SUCCESS) return;
    status = RegSetValueExW(key, name, 0, type, static_cast<const BYTE*>(data),
                            static_cast<DWORD>(size));
  };
  const auto text = [&](const wchar_t* name, const std::wstring& value) {
    set(name, REG_SZ, value.c_str(), (value.size() + 1) * sizeof(wchar_t));
  };
  const auto number = [&](const wchar_t* name, DWORD value) {
    set(name, REG_DWORD, &value, sizeof(value));
  };
  const std::wstring uninstall = L"\"" + location + L"\\uninstall.exe\"";
  text(L"DisplayName", L"MelonBanG");
  text(L"DisplayVersion", version);
  text(L"Publisher", L"MelonBanG");
  text(L"URLInfoAbout", L"https://github.com/shirumesu/MelonBanG");
  text(L"InstallLocation", location);
  text(L"DisplayIcon", location + L"\\melonbang.exe");
  text(L"UninstallString", uninstall);
  text(L"QuietUninstallString", uninstall + L" /S");
  number(L"EstimatedSize", size_kb);
  number(L"NoModify", 1);
  number(L"NoRepair", 1);
  RegCloseKey(key);
  return status;
}

}  // namespace

void RegisterSetupChannel(flutter::BinaryMessenger* messenger, HWND window) {
  // The channel lives as long as the engine, which outlives every call.
  static std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel;
  channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "melonbang/setup",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([window](const auto& call, auto result) {
    const std::string& method = call.method_name();
    const auto* arguments = std::get_if<EncodableMap>(call.arguments());
    if (method == "folders") {
      result->Success(EncodableMap{
          {EncodableValue("localAppData"),
           KnownFolder(FOLDERID_LocalAppData)},
          {EncodableValue("desktop"), KnownFolder(FOLDERID_Desktop)},
          {EncodableValue("programs"), KnownFolder(FOLDERID_Programs)},
      });
    } else if (method == "installedLocation") {
      const std::wstring location = InstalledLocation();
      result->Success(location.empty()
                          ? EncodableValue()
                          : EncodableValue(Narrow(location.c_str())));
    } else if (method == "pickFolder") {
      const auto folder =
          PickFolder(window, Wide(Argument(*arguments, "initial")));
      result->Success(folder ? EncodableValue(*folder) : EncodableValue());
    } else if (method == "isRunning") {
      result->Success(
          EncodableValue(RunningIn(Wide(Argument(*arguments, "directory")))));
    } else if (method == "createShortcut") {
      const HRESULT created = CreateShortcut(
          Wide(Argument(*arguments, "link")),
          Wide(Argument(*arguments, "target")),
          Wide(Argument(*arguments, "directory")));
      if (SUCCEEDED(created)) {
        result->Success();
      } else {
        result->Error("shortcut", "无法创建快捷方式",
                      EncodableValue(static_cast<int>(created)));
      }
    } else if (method == "register") {
      const LSTATUS status = Register(
          Wide(Argument(*arguments, "location")),
          Wide(Argument(*arguments, "version")),
          static_cast<DWORD>(
              std::get<int>(arguments->at(EncodableValue("sizeKb")))));
      if (status == ERROR_SUCCESS) {
        result->Success();
      } else {
        result->Error("register", "无法写入已安装应用列表",
                      EncodableValue(static_cast<int>(status)));
      }
    } else if (method == "unregister") {
      RegDeleteTreeW(HKEY_CURRENT_USER, kUninstallKey);
      RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, L"MelonBanG");
      RegDeleteKeyValueW(HKEY_CURRENT_USER, kStartupApprovedKey, L"MelonBanG");
      result->Success();
    } else if (method == "open") {
      ShellExecuteW(window, L"open", Wide(Argument(*arguments, "target")).c_str(),
                    nullptr, nullptr, SW_SHOWNORMAL);
      result->Success();
    } else if (method == "startDrag") {
      ReleaseCapture();
      SendMessage(window, WM_NCLBUTTONDOWN, HTCAPTION, 0);
      result->Success();
    } else if (method == "minimize") {
      ShowWindow(window, SW_MINIMIZE);
      result->Success();
    } else if (method == "close") {
      PostMessage(window, WM_CLOSE, 0, 0);
      result->Success();
    } else if (method == "finish") {
      PostQuitMessage(std::get<int>(arguments->at(EncodableValue("code"))));
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}
