#pragma once

#include <memory>

namespace moderngekko
{
class Runtime;
}

namespace rhf
{
// Native macOS 1P physical gamepad host backed by Apple's GameController.framework.
// Supports Xbox, PlayStation (DualShock 4 / DualSense), Nintendo Switch (Pro / Joy-Con),
// and MFi/HID controllers with automatic hot-plug and zero-config coexistence with keyboard.
class MacControllerHost final
{
public:
  explicit MacControllerHost(bool allow_background_input = false);
  ~MacControllerHost();

  MacControllerHost(const MacControllerHost&) = delete;
  MacControllerHost& operator=(const MacControllerHost&) = delete;

  void AttachRuntime(moderngekko::Runtime* runtime);
  void Start();
  void Stop();
  bool IsConnected() const;

private:
  struct Impl;
  std::unique_ptr<Impl> m_impl;
};
}  // namespace rhf
