#ifndef FLUTTER_PLUGIN_PROXY_PLUGIN_H_
#define FLUTTER_PLUGIN_PROXY_PLUGIN_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <map>
#include <memory>
#include <optional>
#include <string>

namespace proxy {

// One WinINet connection's settings as captured before this app changed them.
struct ProxyConnectionSettings {
  DWORD flags = 0;
  std::wstring proxy_server;
  std::wstring proxy_bypass;
  std::wstring autoconfig_url;
};

// The original settings for every connection present when the proxy started,
// together with the local port the app pointed them at.
struct ProxyBackup {
  DWORD port = 0;
  std::map<std::wstring, ProxyConnectionSettings> connections;
};

// Restores (or, without a backup, clears) a system proxy that still points at
// GVBoard's address while nothing listens on its port any more, the state a
// killed app leaves behind.
bool ClearStaleProxy();

class ProxyPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows *registrar);

  ProxyPlugin() = default;

  explicit ProxyPlugin(flutter::PluginRegistrarWindows* registrar);

  ~ProxyPlugin() override;

  ProxyPlugin(const ProxyPlugin&) = delete;
  ProxyPlugin& operator=(const ProxyPlugin&) = delete;

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  static bool IsSessionEnding(UINT message, WPARAM wparam);

  std::optional<LRESULT> HandleWindowProc(
      HWND window, UINT message, WPARAM wparam, LPARAM lparam);

 private:
  bool RestoreAppliedProxy();

  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  int window_proc_id_ = -1;
  // Present while this process is responsible for the system proxy.
  std::optional<ProxyBackup> backup_;
  int applied_port_ = 0;
};

}  // namespace proxy

#endif  // FLUTTER_PLUGIN_PROXY_PLUGIN_H_
