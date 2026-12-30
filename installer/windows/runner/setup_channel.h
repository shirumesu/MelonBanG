#ifndef RUNNER_SETUP_CHANNEL_H_
#define RUNNER_SETUP_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// Windows operations the installer needs: known folders, the folder picker,
// shortcuts, the installed-apps entry, opening links, moving the frameless
// window and ending a silent run, which has no [window], with its exit code.
void RegisterSetupChannel(flutter::BinaryMessenger* messenger, HWND window);

#endif  // RUNNER_SETUP_CHANNEL_H_
