// The IPv6 listener table needs winsock2.h, which has to come before the
// windows.h that proxy_plugin.h pulls in.
#include <winsock2.h>
#include <ws2ipdef.h>

#include "proxy_plugin.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <WinInet.h>
#include <Ras.h>
#include <RasError.h>
#include <iphlpapi.h>
#include <stdlib.h>
#include <algorithm>
#include <functional>
#include <map>
#include <string>
#include <utility>
#include <vector>

#pragma comment(lib, "wininet")
#pragma comment(lib, "Rasapi32")
#pragma comment(lib, "iphlpapi")

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>

namespace
{

constexpr int kMinProxyPort = 1;
constexpr int kMaxProxyPort = 65535;
constexpr wchar_t kProxyServerPrefix[] = L"127.0.0.1:";

// Kept across crashes so the next launch (or the installer) can put the
// user's original WinINet settings back instead of turning the proxy off.
constexpr wchar_t kProxyBackupRegistryPath[] =
    L"Software\\GVBoard\\ProxyBackup";
constexpr DWORD kProxyBackupVersion = 1;
constexpr size_t kMaxProxyBackupConnections = 256;

std::wstring Utf8ToWide(const std::string& value)
{
  if (value.empty())
  {
    return {};
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, 0, value.c_str(), static_cast<int>(value.size()), nullptr, 0);
  if (size <= 0)
  {
    return std::wstring(value.begin(), value.end());
  }
  std::wstring result(size, L'\0');
  MultiByteToWideChar(
      CP_UTF8, 0, value.c_str(), static_cast<int>(value.size()),
      result.data(), size);
  return result;
}

std::wstring BuildBypassList(const flutter::EncodableList& bypassDomain)
{
  std::wstring bypassList;
  for (const auto& domain : bypassDomain)
  {
    const auto& value = std::get<std::string>(domain);
    if (!bypassList.empty())
    {
      bypassList += L";";
    }
    bypassList += Utf8ToWide(value);
  }
  return bypassList;
}

bool IsStringList(const flutter::EncodableList& values)
{
  return std::all_of(
      values.begin(), values.end(), [](const auto& value)
      {
        return std::holds_alternative<std::string>(value);
      });
}

std::wstring IndexedValueName(const wchar_t* prefix, size_t index)
{
  return std::wstring(prefix) + std::to_wstring(index);
}

bool WriteDword(HKEY key, const std::wstring& name, DWORD value)
{
  return ::RegSetValueExW(
             key, name.c_str(), 0, REG_DWORD,
             reinterpret_cast<const BYTE*>(&value), sizeof(value)) ==
         ERROR_SUCCESS;
}

bool ReadDword(HKEY key, const std::wstring& name, DWORD* value)
{
  DWORD type = 0;
  DWORD size = sizeof(*value);
  if (::RegQueryValueExW(key, name.c_str(), nullptr, &type,
                         reinterpret_cast<LPBYTE>(value), &size) !=
      ERROR_SUCCESS)
  {
    return false;
  }
  return type == REG_DWORD && size == sizeof(*value);
}

bool WriteString(HKEY key, const std::wstring& name, const std::wstring& value)
{
  const DWORD bytes =
      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
  return ::RegSetValueExW(
             key, name.c_str(), 0, REG_SZ,
             reinterpret_cast<const BYTE*>(value.c_str()), bytes) ==
         ERROR_SUCCESS;
}

bool ReadString(HKEY key, const std::wstring& name, std::wstring* value)
{
  DWORD type = 0;
  DWORD size = 0;
  if (::RegQueryValueExW(key, name.c_str(), nullptr, &type, nullptr, &size) !=
      ERROR_SUCCESS)
  {
    return false;
  }
  if ((type != REG_SZ && type != REG_EXPAND_SZ) || size == 0 ||
      size % sizeof(wchar_t) != 0)
  {
    return false;
  }
  std::wstring buffer(size / sizeof(wchar_t), L'\0');
  DWORD written = size;
  if (::RegQueryValueExW(
          key, name.c_str(), nullptr, &type,
          reinterpret_cast<LPBYTE>(buffer.data()), &written) !=
          ERROR_SUCCESS ||
      written > size)
  {
    return false;
  }
  buffer.resize(written / sizeof(wchar_t));
  const size_t terminator = buffer.find(L'\0');
  if (terminator != std::wstring::npos)
  {
    buffer.resize(terminator);
  }
  *value = std::move(buffer);
  return true;
}

bool SavePersistedBackup(const proxy::ProxyBackup& backup)
{
  if (backup.connections.size() > kMaxProxyBackupConnections)
  {
    return false;
  }
  HKEY key = nullptr;
  if (::RegCreateKeyExW(
          HKEY_CURRENT_USER, kProxyBackupRegistryPath, 0, nullptr, 0,
          KEY_QUERY_VALUE | KEY_SET_VALUE, nullptr, &key, nullptr) !=
      ERROR_SUCCESS)
  {
    return false;
  }

  bool ok = WriteDword(key, L"Version", kProxyBackupVersion) &&
            WriteDword(key, L"Port", backup.port) &&
            WriteDword(
                key, L"Count",
                static_cast<DWORD>(backup.connections.size()));
  size_t index = 0;
  for (const auto& [connection, settings] : backup.connections)
  {
    if (!ok)
    {
      break;
    }
    ok = WriteString(key, IndexedValueName(L"Connection", index), connection) &&
         WriteDword(key, IndexedValueName(L"Flags", index), settings.flags) &&
         WriteString(
             key, IndexedValueName(L"ProxyServer", index),
             settings.proxy_server) &&
         WriteString(
             key, IndexedValueName(L"ProxyBypass", index),
             settings.proxy_bypass) &&
         WriteString(
             key, IndexedValueName(L"AutoConfigUrl", index),
             settings.autoconfig_url);
    ++index;
  }
  ::RegCloseKey(key);
  if (!ok)
  {
    ::RegDeleteKeyW(HKEY_CURRENT_USER, kProxyBackupRegistryPath);
  }
  return ok;
}

bool LoadPersistedBackup(proxy::ProxyBackup* backup)
{
  HKEY key = nullptr;
  if (::RegOpenKeyExW(
          HKEY_CURRENT_USER, kProxyBackupRegistryPath, 0, KEY_QUERY_VALUE,
          &key) != ERROR_SUCCESS)
  {
    return false;
  }

  DWORD version = 0;
  DWORD port = 0;
  DWORD count = 0;
  bool ok = ReadDword(key, L"Version", &version) &&
            version == kProxyBackupVersion &&
            ReadDword(key, L"Port", &port) && port >= kMinProxyPort &&
            port <= kMaxProxyPort &&
            ReadDword(key, L"Count", &count) &&
            count <= kMaxProxyBackupConnections;

  proxy::ProxyBackup loaded;
  loaded.port = port;
  for (DWORD i = 0; ok && i < count; ++i)
  {
    std::wstring connection;
    DWORD flags = 0;
    std::wstring proxy_server;
    std::wstring proxy_bypass;
    std::wstring autoconfig_url;
    ok = ReadString(
             key, IndexedValueName(L"Connection", i), &connection) &&
         ReadDword(key, IndexedValueName(L"Flags", i), &flags) &&
         ReadString(
             key, IndexedValueName(L"ProxyServer", i), &proxy_server) &&
         ReadString(
             key, IndexedValueName(L"ProxyBypass", i), &proxy_bypass) &&
         ReadString(
             key, IndexedValueName(L"AutoConfigUrl", i), &autoconfig_url);
    if (ok)
    {
      proxy::ProxyConnectionSettings settings;
      settings.flags = flags;
      settings.proxy_server = std::move(proxy_server);
      settings.proxy_bypass = std::move(proxy_bypass);
      settings.autoconfig_url = std::move(autoconfig_url);
      loaded.connections.emplace(
          std::move(connection), std::move(settings));
    }
  }
  ::RegCloseKey(key);
  if (!ok || loaded.connections.empty())
  {
    return false;
  }
  *backup = std::move(loaded);
  return true;
}

void DeletePersistedBackup()
{
  ::RegDeleteKeyW(HKEY_CURRENT_USER, kProxyBackupRegistryPath);
}

bool SetOptionsForConnection(
    INTERNET_PER_CONN_OPTION_LIST& list,
    LPTSTR connection)
{
  list.pszConnection = connection;
  return InternetSetOption(
      nullptr,
      INTERNET_OPTION_PER_CONNECTION_OPTION,
      &list,
      sizeof(list)) != FALSE;
}

bool ForEachConnection(const std::function<bool(LPTSTR)>& visit)
{
  bool success = visit(nullptr);

  DWORD size = 0;
  DWORD count = 0;
  auto ret = RasEnumEntries(nullptr, nullptr, nullptr, &size, &count);
  if (ret == ERROR_BUFFER_TOO_SMALL && count > 0)
  {
    std::vector<RASENTRYNAME> entries(count);
    for (auto& entry : entries)
    {
      entry.dwSize = sizeof(RASENTRYNAME);
    }
    ret = RasEnumEntries(nullptr, nullptr, entries.data(), &size, &count);
    if (ret == ERROR_SUCCESS)
    {
      for (DWORD i = 0; i < count; i++)
      {
        success = visit(entries[i].szEntryName) && success;
      }
    }
    else
    {
      success = false;
    }
  }
  else if (ret != ERROR_SUCCESS)
  {
    success = false;
  }

  return success;
}

bool ApplyOptionsToConnections(INTERNET_PER_CONN_OPTION_LIST& list)
{
  return ForEachConnection([&list](LPTSTR connection)
  {
    return SetOptionsForConnection(list, connection);
  });
}

bool NotifySettingsChanged()
{
  const bool changed = InternetSetOption(
      nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0) != FALSE;
  const bool refreshed = InternetSetOption(
      nullptr, INTERNET_OPTION_REFRESH, nullptr, 0) != FALSE;
  return changed && refreshed;
}

bool QueryConnectionProxySettings(
    LPTSTR connection, proxy::ProxyConnectionSettings* settings)
{
  INTERNET_PER_CONN_OPTION options[4] = {};
  options[0].dwOption = INTERNET_PER_CONN_FLAGS;
  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  options[3].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;

  INTERNET_PER_CONN_OPTION_LIST list = {};
  list.dwSize = sizeof(list);
  list.pszConnection = connection;
  list.dwOptionCount = 4;
  list.pOptions = options;

  DWORD size = sizeof(list);
  if (InternetQueryOption(
          nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION, &list, &size) ==
      FALSE)
  {
    for (size_t i = 1; i < 4; ++i)
    {
      if (options[i].Value.pszValue != nullptr)
      {
        ::GlobalFree(options[i].Value.pszValue);
      }
    }
    return false;
  }

  proxy::ProxyConnectionSettings result;
  result.flags = options[0].Value.dwValue;
  auto take_string = [](LPWSTR value, std::wstring* out)
  {
    if (value != nullptr)
    {
      *out = value;
      ::GlobalFree(value);
    }
  };
  take_string(options[1].Value.pszValue, &result.proxy_server);
  take_string(options[2].Value.pszValue, &result.proxy_bypass);
  take_string(options[3].Value.pszValue, &result.autoconfig_url);
  *settings = std::move(result);
  return true;
}

bool SetConnectionProxySettings(
    LPTSTR connection, const proxy::ProxyConnectionSettings& settings)
{
  std::wstring proxy_server = settings.proxy_server;
  std::wstring proxy_bypass = settings.proxy_bypass;
  std::wstring autoconfig_url = settings.autoconfig_url;

  INTERNET_PER_CONN_OPTION options[4] = {};
  options[0].dwOption = INTERNET_PER_CONN_FLAGS;
  options[0].Value.dwValue = settings.flags;
  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[1].Value.pszValue = proxy_server.data();
  options[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  options[2].Value.pszValue = proxy_bypass.data();
  options[3].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;
  options[3].Value.pszValue = autoconfig_url.data();

  INTERNET_PER_CONN_OPTION_LIST list = {};
  list.dwSize = sizeof(list);
  list.dwOptionCount = 4;
  list.pOptions = options;
  return SetOptionsForConnection(list, connection);
}

bool ClearProxyFlagForConnection(LPTSTR connection, DWORD flags)
{
  INTERNET_PER_CONN_OPTION option = {};
  option.dwOption = INTERNET_PER_CONN_FLAGS;
  option.Value.dwValue = (flags & ~PROXY_TYPE_PROXY) | PROXY_TYPE_DIRECT;

  INTERNET_PER_CONN_OPTION_LIST list = {};
  list.dwSize = sizeof(list);
  list.dwOptionCount = 1;
  list.pOptions = &option;
  return SetOptionsForConnection(list, connection);
}

bool startProxy(const int port, const flutter::EncodableList& bypassDomain)
{
  auto url = kProxyServerPrefix + std::to_wstring(port);
  auto bypassList = BuildBypassList(bypassDomain);
  std::vector<INTERNET_PER_CONN_OPTION> options(3);

  INTERNET_PER_CONN_OPTION_LIST list = {};
  list.dwSize = sizeof(list);
  list.dwOptionCount = static_cast<DWORD>(options.size());
  list.pOptions = options.data();

  options[0].dwOption = INTERNET_PER_CONN_FLAGS;
  options[0].Value.dwValue = PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY;

  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[1].Value.pszValue = url.data();

  options[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  options[2].Value.pszValue = bypassList.data();

  const bool optionsApplied = ApplyOptionsToConnections(list);
  const bool settingsNotified = NotifySettingsChanged();
  return optionsApplied && settingsNotified;
}

std::optional<int> ProxyPort(const std::wstring& server)
{
  const std::wstring prefix = kProxyServerPrefix;
  if (server.size() <= prefix.size() || server.size() > prefix.size() + 5 ||
      server.compare(0, prefix.size(), prefix) != 0)
  {
    return std::nullopt;
  }
  int port = 0;
  for (size_t i = prefix.size(); i < server.size(); i++)
  {
    if (server[i] < L'0' || server[i] > L'9')
    {
      return std::nullopt;
    }
    port = port * 10 + (server[i] - L'0');
  }
  if (port < kMinProxyPort || port > kMaxProxyPort)
  {
    return std::nullopt;
  }
  return port;
}

std::wstring ConnectionKey(LPTSTR connection)
{
  return connection != nullptr ? std::wstring(connection) : std::wstring();
}

bool UsesLocalProxyPort(
    const proxy::ProxyConnectionSettings& settings, int port)
{
  if ((settings.flags & PROXY_TYPE_PROXY) == 0)
  {
    return false;
  }
  const auto current = ProxyPort(settings.proxy_server);
  return current.has_value() && *current == port;
}

bool CaptureProxyBackup(proxy::ProxyBackup* backup)
{
  proxy::ProxyBackup captured;
  const bool captured_all = ForEachConnection(
      [&captured](LPTSTR connection)
      {
        proxy::ProxyConnectionSettings settings;
        if (!QueryConnectionProxySettings(connection, &settings))
        {
          return false;
        }
        captured.connections.emplace(
            ConnectionKey(connection), std::move(settings));
        return true;
      });
  if (!captured_all)
  {
    return false;
  }
  *backup = std::move(captured);
  return true;
}

// Only connections still pointing at the port this app applied are touched, so
// a proxy the user changed while the app was running is left alone.
bool RestoreProxyBackup(const proxy::ProxyBackup& backup, int applied_port)
{
  bool ok = true;
  const bool restored_all = ForEachConnection(
      [&backup, applied_port, &ok](LPTSTR connection)
      {
        proxy::ProxyConnectionSettings current;
        if (!QueryConnectionProxySettings(connection, &current))
        {
          ok = false;
          return false;
        }
        if (!UsesLocalProxyPort(current, applied_port))
        {
          return true;
        }
        const auto saved =
            backup.connections.find(ConnectionKey(connection));
        if (saved == backup.connections.end())
        {
          return ClearProxyFlagForConnection(connection, current.flags);
        }
        return SetConnectionProxySettings(connection, saved->second);
      });
  if (!restored_all || !ok)
  {
    return false;
  }
  return NotifySettingsChanged();
}

template <typename Table>
bool TableHasPort(const std::vector<BYTE>& buffer, int port)
{
  const auto* table = reinterpret_cast<const Table*>(buffer.data());
  for (DWORD i = 0; i < table->dwNumEntries; i++)
  {
    const auto localPort =
        _byteswap_ushort(static_cast<USHORT>(table->table[i].dwLocalPort));
    if (localPort == port)
    {
      return true;
    }
  }
  return false;
}

std::optional<bool> HasTcpListener(ULONG family, int port)
{
  std::vector<BYTE> buffer;
  DWORD size = 0;
  DWORD result = ERROR_INSUFFICIENT_BUFFER;
  for (int attempt = 0; attempt < 3 && result == ERROR_INSUFFICIENT_BUFFER;
       attempt++)
  {
    buffer.resize(size);
    result = GetExtendedTcpTable(
        buffer.empty() ? nullptr : buffer.data(), &size, FALSE, family,
        TCP_TABLE_OWNER_PID_LISTENER, 0);
  }
  if (result != NO_ERROR)
  {
    return std::nullopt;
  }
  return family == AF_INET
             ? TableHasPort<MIB_TCPTABLE_OWNER_PID>(buffer, port)
             : TableHasPort<MIB_TCP6TABLE_OWNER_PID>(buffer, port);
}

// A lookup that fails counts as listening, so a live proxy is never cleared.
bool IsPortListening(int port)
{
  for (const ULONG family : {static_cast<ULONG>(AF_INET),
                             static_cast<ULONG>(AF_INET6)})
  {
    if (HasTcpListener(family, port).value_or(true))
    {
      return true;
    }
  }
  return false;
}

// taskkill /f returns once TerminateProcess has been issued, which is before
// the killed Core has released its listening socket.
bool IsPortReleased(int port)
{
  for (int attempt = 0; attempt < 20; attempt++)
  {
    if (!IsPortListening(port))
    {
      return true;
    }
    Sleep(100);
  }
  return false;
}

}  // namespace

namespace proxy
{

  bool ClearStaleProxy()
  {
    ProxyBackup persisted;
    const bool has_persisted = LoadPersistedBackup(&persisted);
    std::map<int, bool> releasedPorts;
    bool ok = true;
    bool deferred = false;

    const bool scanned = ForEachConnection(
        [&persisted, has_persisted, &releasedPorts, &ok,
         &deferred](LPTSTR connection)
        {
          ProxyConnectionSettings current;
          if (!QueryConnectionProxySettings(connection, &current))
          {
            ok = false;
            return false;
          }
          if ((current.flags & PROXY_TYPE_PROXY) == 0)
          {
            return true;
          }
          const auto port = ProxyPort(current.proxy_server);
          if (!port)
          {
            return true;
          }
          const bool matches_backup =
              has_persisted &&
              *port == static_cast<int>(persisted.port);
          // A local proxy on another port is the user's own configuration if
          // we have a backup proving which port this app had applied.
          if (has_persisted && !matches_backup)
          {
            return true;
          }
          auto [released, unchecked] =
              releasedPorts.try_emplace(*port, false);
          if (unchecked)
          {
            released->second = IsPortReleased(*port);
          }
          if (!released->second)
          {
            if (matches_backup)
            {
              deferred = true;
            }
            return true;
          }
          if (matches_backup)
          {
            const auto saved =
                persisted.connections.find(ConnectionKey(connection));
            if (saved != persisted.connections.end())
            {
              return SetConnectionProxySettings(
                  connection, saved->second);
            }
          }
          return ClearProxyFlagForConnection(connection, current.flags);
        });
    if (!scanned || !ok)
    {
      return false;
    }
    if (has_persisted && !deferred)
    {
      DeletePersistedBackup();
    }
    const bool settingsNotified = NotifySettingsChanged();
    return settingsNotified;
  }

  // static
  void ProxyPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarWindows *registrar)
  {
    auto channel =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            registrar->messenger(), "proxy",
            &flutter::StandardMethodCodec::GetInstance());

    auto plugin = std::make_unique<ProxyPlugin>(registrar);

    channel->SetMethodCallHandler(
        [plugin_pointer = plugin.get()](const auto &call, auto result)
        {
          plugin_pointer->HandleMethodCall(call, std::move(result));
        });

    registrar->AddPlugin(std::move(plugin));
  }

  ProxyPlugin::ProxyPlugin(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar)
  {
    window_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
        [this](HWND window, UINT message, WPARAM wparam, LPARAM lparam)
        {
          return HandleWindowProc(window, message, wparam, lparam);
        });
  }

  ProxyPlugin::~ProxyPlugin()
  {
    if (backup_.has_value())
    {
      RestoreAppliedProxy();
    }
    if (registrar_ != nullptr)
    {
      registrar_->UnregisterTopLevelWindowProcDelegate(window_proc_id_);
    }
  }

  bool ProxyPlugin::RestoreAppliedProxy()
  {
    if (!backup_.has_value())
    {
      return true;
    }
    if (!RestoreProxyBackup(*backup_, applied_port_))
    {
      return false;
    }
    backup_.reset();
    applied_port_ = 0;
    DeletePersistedBackup();
    return true;
  }

  bool ProxyPlugin::IsSessionEnding(UINT message, WPARAM wparam)
  {
    return message == WM_ENDSESSION && wparam != FALSE;
  }

  // Shutting Windows down kills the process without running the Dart exit path,
  // so the setting survives into a boot with nothing listening behind it.
  std::optional<LRESULT> ProxyPlugin::HandleWindowProc(
      HWND window, UINT message, WPARAM wparam, LPARAM lparam)
  {
    if (backup_.has_value() && IsSessionEnding(message, wparam))
    {
      RestoreAppliedProxy();
    }
    return std::nullopt;
  }

  void ProxyPlugin::HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    if (method_call.method_name() == "StopProxy")
    {
      result->Success(RestoreAppliedProxy());
    }
    else if (method_call.method_name() == "StartProxy")
    {
      auto *arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
      if (arguments == nullptr)
      {
        result->Error("bad_args", "StartProxy requires argument map");
        return;
      }
      auto portIt = arguments->find(flutter::EncodableValue("port"));
      auto bypassDomainIt = arguments->find(flutter::EncodableValue("bypassDomain"));
      if (portIt == arguments->end() || bypassDomainIt == arguments->end())
      {
        result->Error("bad_args", "StartProxy requires port and bypassDomain");
        return;
      }
      auto *port = std::get_if<int>(&portIt->second);
      auto *bypassDomain = std::get_if<flutter::EncodableList>(&bypassDomainIt->second);
      if (port == nullptr || bypassDomain == nullptr)
      {
        result->Error("bad_args", "StartProxy argument types are invalid");
        return;
      }
      if (*port < kMinProxyPort || *port > kMaxProxyPort)
      {
        result->Error("bad_args", "StartProxy port must be between 1 and 65535");
        return;
      }
      if (!IsStringList(*bypassDomain))
      {
        result->Error(
            "bad_args", "StartProxy bypassDomain must contain only strings");
        return;
      }

      if (!backup_.has_value())
      {
        ProxyBackup persisted;
        if (LoadPersistedBackup(&persisted))
        {
          // A previous process may have crashed before restoring the proxy.
          ClearStaleProxy();
          if (LoadPersistedBackup(&persisted))
          {
            backup_ = std::move(persisted);
          }
        }
      }
      bool captured_now = false;
      if (!backup_.has_value())
      {
        ProxyBackup captured;
        if (!CaptureProxyBackup(&captured))
        {
          result->Success(false);
          return;
        }
        backup_ = std::move(captured);
        captured_now = true;
      }
      backup_->port = static_cast<DWORD>(*port);
      if (!SavePersistedBackup(*backup_))
      {
        if (captured_now)
        {
          backup_.reset();
        }
        result->Success(false);
        return;
      }
      applied_port_ = *port;
      result->Success(startProxy(*port, *bypassDomain));
    }
    else
    {
      result->NotImplemented();
    }
  }
} // namespace proxy
