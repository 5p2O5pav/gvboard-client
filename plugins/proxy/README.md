# proxy

GVBoard's desktop system-proxy integration.

- Windows uses a Flutter method channel and WinINet settings. Before enabling
  the proxy it snapshots every connection's WinINet options (flags, proxy
  server, bypass list, and autoconfig URL) in the registry under
  `HKCU\Software\GVBoard\ProxyBackup`, and restores them when stopped. The
  backup survives a crash and is consumed by the next launch or the
  installer's `--clear-stale-proxy` cleanup, so the user's existing proxy or
  PAC setup is not lost.
- macOS uses `/usr/sbin/networksetup` for each active network service.
- Linux uses GNOME/MATE `gsettings` or KDE `kwriteconfig` based on the active
  desktop environment.

The public `Proxy` API validates the port, applies HTTP, HTTPS, and SOCKS
settings to `127.0.0.1`, and returns `false` when the selected platform backend
is unavailable or a command fails.
