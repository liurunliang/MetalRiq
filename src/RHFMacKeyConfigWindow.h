#pragma once

#include <string>

namespace moderngekko
{
class Runtime;
}

namespace rhf::macos
{
// Installs "键位设置…" (Cmd+,) into the active macOS menu bar and wires it to
// edit <user_dir>/Config/WiimoteNew.ini with live hot-reload via Wiimote::LoadConfig().
void InstallKeyBindingMenu(const std::string& user_dir, moderngekko::Runtime* runtime);

// Closes the key-binding window (if open) and detaches runtime pointers before teardown.
void ShutdownKeyBindingMenu();
}  // namespace rhf::macos
