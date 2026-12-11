#include "RHFMacControllerHost.h"
#include "RHFMacKeyConfigWindow.h"
#include "macos_host_bridge.h"
#include "moderngekko/module_abi.h"
#include "moderngekko/runtime.hpp"

#include <chrono>
#include <csignal>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string>
#include <thread>

extern "C" const ModernGekkoModuleDesc* staticrecomp_get_module(void);

namespace
{
volatile std::sig_atomic_t s_stop_requested = 0;

void HandleStopSignal(int)
{
  s_stop_requested = 1;
}

void PrintUsage(const char* argv0)
{
  std::cerr << "usage: " << argv0
            << " [--game <extracted-SOMJ01-dir>] [--user-dir <dir>]\n"
            << "       [--graphics <Metal|Null|Software>] [--audio <Cubeb|No audio output>]\n"
            << "       [--headless] [--fullscreen] [--background-input] [--hash-assets] [--title <text>]\n";
}

void ReportFatal(bool in_app_bundle, const std::string& title, const std::string& message)
{
  std::cerr << title << ": " << message << '\n';
  if (in_app_bundle)
    rhf::macos::ShowErrorAlert(title, message);
}
}  // namespace

int main(int argc, char** argv)
{
  const bool in_app_bundle = rhf::macos::IsRunningInsideAppBundle();

  const std::string app_display_name = rhf::macos::GetAppDisplayName();

  moderngekko::RuntimeConfig config;
  config.graphics.backend = "Metal";
  config.audio.backend = "Cubeb";
  config.window_title =
      in_app_bundle ? app_display_name : (app_display_name + " (SOMJ01 - Zero-JIT Static)");
  config.allow_interpreter = false;
  config.hash_assets = false;
  // Enable Dolphin's Wii input overrider so native macOS GameController (Xbox/PS/Switch 1P)
  // works out of the box alongside keyboard input without modifying WiimoteNew.ini.
  config.enable_touch_input_overrider = true;

  bool explicit_game = false;
  bool explicit_user_dir = false;

  for (int i = 1; i < argc; ++i)
  {
    const std::string arg = argv[i];
    if (arg.rfind("-psn_", 0) == 0)
      continue;  // Ignore macOS Finder / LaunchServices process serial number flag.

    const auto require_value = [&](const char* opt) -> const char* {
      if (i + 1 >= argc)
      {
        std::cerr << opt << " requires a value\n";
        std::exit(2);
      }
      return argv[++i];
    };

    if (arg == "--game")
    {
      config.game_root = require_value("--game");
      explicit_game = true;
    }
    else if (arg == "--user-dir")
    {
      config.user_directory = require_value("--user-dir");
      explicit_user_dir = true;
    }
    else if (arg == "--graphics")
      config.graphics.backend = require_value("--graphics");
    else if (arg == "--audio")
      config.audio.backend = require_value("--audio");
    else if (arg == "--title")
      config.window_title = require_value("--title");
    else if (arg == "--headless")
      config.headless = true;
    else if (arg == "--fullscreen")
      config.fullscreen = true;
    else if (arg == "--background-input")
      config.input.background_input = true;
    else if (arg == "--hash-assets")
      config.hash_assets = true;
    else if (arg == "--help" || arg == "-h")
    {
      PrintUsage(argv[0]);
      return 0;
    }
    else
    {
      std::cerr << "unknown option: " << arg << '\n';
      PrintUsage(argv[0]);
      return 2;
    }
  }

  if (!explicit_user_dir)
  {
    config.user_directory = in_app_bundle ? rhf::macos::GetDefaultUserDirectory() : "build/user-dir";
  }

  if (!explicit_game)
  {
    const std::string app_support_game = rhf::macos::GetDefaultGameDataDirectory();
    const std::string bundled_game = rhf::macos::GetBundledGameDataDirectory();
    if (!in_app_bundle && rhf::macos::IsValidSOMJ01Directory("extracted/SOMJ01"))
    {
      config.game_root = "extracted/SOMJ01";
    }
    else if (rhf::macos::IsValidSOMJ01Directory(app_support_game))
    {
      config.game_root = app_support_game;
    }
    else if (rhf::macos::IsValidSOMJ01Directory(bundled_game))
    {
      config.game_root = bundled_game;
    }
    else if (!config.headless)
    {
      if (!rhf::macos::PromptAndImportGameData(app_support_game))
        return 0;
      config.game_root = app_support_game;
    }
    else
    {
      config.game_root = "extracted/SOMJ01";
    }
  }

  const std::string user_dir = config.user_directory.string();
  const bool is_headless = config.headless;
  rhf::macos::EnsureDefaultConfig(user_dir);
  const bool allow_background_input = config.input.background_input;

  // Attach the statically linked SOMJ01 recompiled module descriptor directly (zero dlopen).
  const ModernGekkoModuleDesc* desc = staticrecomp_get_module();
  if (!desc)
  {
    ReportFatal(in_app_bundle, "启动失败", "内嵌静态重编译模块 (SOMJ01) 缺失。");
    return 1;
  }
  config.module = moderngekko::ModuleSource::AttachedDescriptor(desc);

  auto created = moderngekko::Runtime::Create(std::move(config));
  if (!created)
  {
    ReportFatal(in_app_bundle, "初始化失败", created.error->message);
    return 1;
  }

  if (!is_headless)
    rhf::macos::InstallKeyBindingMenu(user_dir, created.runtime.get());

  std::cout << "audio backend: " << created.runtime->GetConfig().audio.backend << '\n';
  std::cout.flush();

  rhf::MacControllerHost controller_host(allow_background_input);
  controller_host.AttachRuntime(created.runtime.get());
  controller_host.Start();

  std::signal(SIGINT, HandleStopSignal);
  std::signal(SIGTERM, HandleStopSignal);
  std::jthread signal_watcher([&](std::stop_token stop_token) {
    while (!stop_token.stop_requested())
    {
      if (s_stop_requested)
      {
        s_stop_requested = 0;
        created.runtime->RequestStop();
        return;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
  });

  const moderngekko::RuntimeRunResult result = created.runtime->Run();
  if (!is_headless)
    rhf::macos::ShutdownKeyBindingMenu();
  controller_host.Stop();
  signal_watcher.request_stop();
  if (result.error)
  {
    ReportFatal(in_app_bundle, "运行异常", result.error->message);
    return 1;
  }
  return 0;
}
