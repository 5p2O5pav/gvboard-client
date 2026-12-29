#ifndef FLUTTER_PLUGIN_WINDOW_RUNNING_INSTANCE_H_
#define FLUTTER_PLUGIN_WINDOW_RUNNING_INSTANCE_H_

#include <windows.h>

namespace window {

UINT GetActivateMessage();

// Lets a lower-integrity relaunch reach an elevated |root| with
// GetActivateMessage(); UIPI drops it otherwise.
void AllowRelaunchMessagesThroughUipi(HWND root);

HWND FindRunningWindow();
void ActivateWindow(HWND window);

}  // namespace window

#endif  // FLUTTER_PLUGIN_WINDOW_RUNNING_INSTANCE_H_
