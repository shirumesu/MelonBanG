#ifndef RUNNER_SETUP_CHANNEL_H_
#define RUNNER_SETUP_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// A silent run has no [window].
void RegisterSetupChannel(flutter::BinaryMessenger* messenger, HWND window);

#endif  // RUNNER_SETUP_CHANNEL_H_
