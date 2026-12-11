#include "macos_host_bridge.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "DiscIO/DiscExtractor.h"
#include "DiscIO/Filesystem.h"
#include "DiscIO/Volume.h"

#include <atomic>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>

namespace fs = std::filesystem;

namespace
{
constexpr const char* kExpectedDiscID = "SOMJ01";

NSApplication* EnsureCocoaApplication()
{
  // Use Dolphin PlatformMacos's Application subclass if linked so PlatformMacOS::Init()
  // can safely call [NSApp setPlatform:this] later without selector mismatch.
  Class appClass = NSClassFromString(@"Application");
  if (!appClass)
    appClass = [NSApplication class];
  NSApplication* app = [appClass sharedApplication];
  [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  [app activateIgnoringOtherApps:YES];
  return app;
}

NSString* AppSupportRoot()
{
  NSArray<NSString*>* dirs =
      NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
  NSString* base = dirs.firstObject ?: NSHomeDirectory();
  NSString* root = [base stringByAppendingPathComponent:@"MetalRiq"];
  [[NSFileManager defaultManager] createDirectoryAtPath:root
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  return root;
}
}  // namespace

namespace rhf::macos
{
bool IsRunningInsideAppBundle()
{
  @autoreleasepool
  {
    NSString* path = [[NSBundle mainBundle] bundlePath];
    return [path hasSuffix:@".app"];
  }
}

std::string GetAppDisplayName()
{
  @autoreleasepool
  {
    NSBundle* bundle = [NSBundle mainBundle];
    NSString* name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (![name isKindOfClass:[NSString class]] || name.length == 0)
      name = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
    if ([name isKindOfClass:[NSString class]] && name.length > 0)
      return name.UTF8String;
    return "MetalRiq";
  }
}

std::string GetDefaultUserDirectory()
{
  @autoreleasepool
  {
    NSString* dir = [AppSupportRoot() stringByAppendingPathComponent:@"UserDir"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir.UTF8String;
  }
}

std::string GetDefaultGameDataDirectory()
{
  @autoreleasepool
  {
    NSString* dir = [AppSupportRoot() stringByAppendingPathComponent:@"GameData"];
    return dir.UTF8String;
  }
}

std::string GetBundledGameDataDirectory()
{
  @autoreleasepool
  {
    NSString* res = [[NSBundle mainBundle] resourcePath];
    if (!res)
      return {};
    NSString* dir = [res stringByAppendingPathComponent:@"GameData"];
    return dir.UTF8String;
  }
}

bool IsValidSOMJ01Directory(const std::string& dir_path)
{
  if (dir_path.empty())
    return false;
  std::error_code ec;
  const fs::path root(dir_path);
  const fs::path boot_bin = root / "sys" / "boot.bin";
  const fs::path main_dol = root / "sys" / "main.dol";
  const fs::path files_dir = root / "files";
  if (!fs::is_regular_file(boot_bin, ec) || !fs::is_regular_file(main_dol, ec) ||
      !fs::is_directory(files_dir, ec))
  {
    return false;
  }

  std::ifstream in(boot_bin, std::ios::binary);
  char id[6] = {};
  if (!in.read(id, sizeof(id)))
    return false;
  return std::string(id, sizeof(id)) == kExpectedDiscID;
}

void EnsureDefaultConfig(const std::string& user_dir)
{
  std::error_code ec;
  const fs::path config_dir = fs::path(user_dir) / "Config";
  fs::create_directories(config_dir, ec);

  const fs::path wiimote_ini = config_dir / "WiimoteNew.ini";
  if (!fs::exists(wiimote_ini, ec))
  {
    std::ofstream out(wiimote_ini);
    out << "[Wiimote1]\n"
        << "Device = Quartz/0/Keyboard & Mouse\n"
        << "Source = 1\n"
        << "Buttons/A = `Z` | `J` | `Space`\n"
        << "Buttons/B = `X` | `K` | `Left Shift`\n"
        << "Buttons/1 = `1`\n"
        << "Buttons/2 = `2`\n"
        << "Buttons/+ = `Return`\n"
        << "Buttons/- = `Backspace`\n"
        << "Buttons/Home = `Escape`\n"
        << "D-Pad/Up = `Up Arrow` | `W`\n"
        << "D-Pad/Down = `Down Arrow` | `S`\n"
        << "D-Pad/Left = `Left Arrow` | `A`\n"
        << "D-Pad/Right = `Right Arrow` | `D`\n"
        << "IR/Up = `Cursor Y-`\n"
        << "IR/Down = `Cursor Y+`\n"
        << "IR/Left = `Cursor X-`\n"
        << "IR/Right = `Cursor X+`\n"
        << "Extension = None\n"
        << "Options/Sideways Wiimote = False\n"
        << "[Wiimote2]\n"
        << "Source = 0\n"
        << "[Wiimote3]\n"
        << "Source = 0\n"
        << "[Wiimote4]\n"
        << "Source = 0\n"
        << "[BalanceBoard]\n"
        << "Source = 0\n";
  }

  const fs::path dolphin_ini = config_dir / "Dolphin.ini";
  if (!fs::exists(dolphin_ini, ec))
  {
    std::ofstream out(dolphin_ini);
    out << "[Core]\n"
        << "SyncOnSkipIdle = True\n"
        << "CPUThread = True\n"
        << "DSPHLE = True\n"
        << "SkipIPL = True\n"
        << "FastDiscSpeed = False\n"
        << "[Display]\n"
        << "RenderWindowWidth = 1280\n"
        << "RenderWindowHeight = 720\n"
        << "[DSP]\n"
        << "EnableJIT = False\n"
        << "Backend = Cubeb\n";
  }
}

bool PromptAndImportGameData(const std::string& dest_game_dir)
{
  @autoreleasepool
  {
    NSApplication* app = EnsureCocoaApplication();

    NSAlert* intro = [[NSAlert alloc] init];
    intro.messageText = @"导入 SOMJ01 游戏镜像";
    intro.informativeText =
        @"MetalRiq 为纯净零 JIT 静态重编译运行时，不含任何游戏资产。\n\n"
        @"请选择你合法备份的日版 SOMJ01 光盘镜像（.rvz / .iso / .wbfs / .gcz / .wia）或已解包的 SOMJ01 文件夹。\n"
        @"导入仅需一次，数据将保存至 ~/Library/Application Support/MetalRiq/GameData。";
    [intro addButtonWithTitle:@"选择镜像或文件夹…"];
    [intro addButtonWithTitle:@"退出"];
    if ([intro runModal] != NSAlertFirstButtonReturn)
      return false;

    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.title = @"选择 SOMJ01 镜像文件或已解包目录";
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.resolvesAliases = YES;

    if ([panel runModal] != NSModalResponseOK || !panel.URL)
      return false;

    NSURL* selectedURL = panel.URL;
    NSString* selectedPath = selectedURL.path;
    const char* selectedFSPath = selectedURL.fileSystemRepresentation;
    if (selectedPath.length == 0 || !selectedFSPath || selectedFSPath[0] == '\0')
      return false;
    const std::string selectedPathStr(selectedFSPath);

    // Show lightweight progress window while DiscIO extracts on a background queue.
    // Under ARC, NSWindow defaults to releasedWhenClosed = YES; disable it so calling
    // [progressWindow close] does not over-release the strong ARC reference on scope exit.
    NSRect winRect = NSMakeRect(0, 0, 460, 128);
    NSWindow* progressWindow = [[NSWindow alloc] initWithContentRect:winRect
                                                           styleMask:NSWindowStyleMaskTitled
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
    progressWindow.releasedWhenClosed = NO;
    progressWindow.title = @"MetalRiq · 正在导入 SOMJ01";
    [progressWindow center];

    NSTextField* statusLabel = [NSTextField labelWithString:@"正在准备导入…"];
    statusLabel.frame = NSMakeRect(20, 74, 420, 24);
    statusLabel.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
    [progressWindow.contentView addSubview:statusLabel];

    NSProgressIndicator* progressBar =
        [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 38, 420, 20)];
    progressBar.indeterminate = NO;
    progressBar.minValue = 0.0;
    progressBar.maxValue = 1.0;
    progressBar.doubleValue = 0.05;
    [progressWindow.contentView addSubview:progressBar];

    [progressWindow makeKeyAndOrderFront:nil];

    __block BOOL importOK = NO;
    __block NSString* errorMsg = nil;
    auto done = std::make_shared<std::atomic<bool>>(false);

    NSString* destPath = [NSString stringWithUTF8String:dest_game_dir.c_str()];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      @autoreleasepool
      {
        BOOL workerOK = NO;
        NSString* workerErr = nil;

        auto updateUI = ^(double value, NSString* text) {
          dispatch_async(dispatch_get_main_queue(), ^{
            progressBar.doubleValue = value;
            statusLabel.stringValue = text;
          });
        };

        NSFileManager* fm = [NSFileManager defaultManager];
        NSString* parentDir = [destPath stringByDeletingLastPathComponent];
        [fm createDirectoryAtPath:parentDir withIntermediateDirectories:YES attributes:nil error:nil];

        // Clean up any leftover staging directories from previously interrupted imports.
        NSArray<NSString*>* existingItems = [fm contentsOfDirectoryAtPath:parentDir error:nil];
        for (NSString* item in existingItems)
        {
          if ([item hasPrefix:@"GameData.import-"] || [item hasPrefix:@"GameData.rollback-"])
            [fm removeItemAtPath:[parentDir stringByAppendingPathComponent:item] error:nil];
        }

        NSString* uuid = [NSUUID UUID].UUIDString;
        NSString* stagePath =
            [parentDir stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"GameData.import-%@", uuid]];
        NSString* rollbackPath =
            [parentDir stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"GameData.rollback-%@", uuid]];

        BOOL isDir = NO;
        if (![fm fileExistsAtPath:selectedPath isDirectory:&isDir])
        {
          workerErr = @"找不到所选文件或文件夹。";
        }
        else if (isDir)
        {
          updateUI(0.25, @"正在校验并复制 SOMJ01 目录…");
          if (!IsValidSOMJ01Directory(selectedPathStr))
          {
            workerErr = @"所选目录不是有效的日版 SOMJ01 解包目录（缺少 sys/boot.bin、sys/main.dol 或 files/）。";
          }
          else
          {
            NSError* copyErr = nil;
            if (![fm copyItemAtPath:selectedPath toPath:stagePath error:&copyErr])
            {
              workerErr =
                  [NSString stringWithFormat:@"复制失败：%@", copyErr.localizedDescription];
            }
            else
            {
              workerOK = YES;
            }
          }
        }
        else
        {
          updateUI(0.08, @"正在解析 Wii 镜像…");
          std::unique_ptr<DiscIO::Volume> volume = DiscIO::CreateVolume(selectedPathStr);
          if (!volume)
          {
            workerErr = @"无法打开该镜像文件，请确认其为合法的 .rvz / .iso / .wbfs / .gcz / .wia 镜像。";
          }
          else
          {
            const DiscIO::Partition partition = volume->GetGamePartition();
            const std::string game_id = volume->GetGameID(partition);
            if (game_id != kExpectedDiscID)
            {
              workerErr = [NSString
                  stringWithFormat:@"镜像版本不匹配：检测到 %s，需要日版 %s。",
                                   game_id.empty() ? "未知" : game_id.c_str(), kExpectedDiscID];
            }
            else if (const DiscIO::FileSystem* filesystem = volume->GetFileSystem(partition);
                     !filesystem)
            {
              workerErr = @"无法读取 Wii 镜像文件系统。";
            }
            else
            {
              std::error_code ec;
              fs::create_directories(fs::path(stagePath.fileSystemRepresentation) / "files", ec);
              updateUI(0.15, @"正在解包系统分区 (main.dol / FST)…");
              if (!DiscIO::ExportSystemData(*volume, partition, stagePath.fileSystemRepresentation))
              {
                workerErr = @"解包 Wii 系统分区失败。";
              }
              else
              {
                size_t total = 0;
                const auto countFiles = [&](auto& selfRef, const DiscIO::FileInfo& node) -> void {
                  for (const auto& child : node)
                  {
                    ++total;
                    if (child.IsDirectory())
                      selfRef(selfRef, child);
                  }
                };
                countFiles(countFiles, filesystem->GetRoot());
                if (total == 0)
                  total = 1;

                size_t current = 0;
                const std::string filesDest =
                    (fs::path(stagePath.fileSystemRepresentation) / "files").string();
                DiscIO::ExportDirectory(
                    *volume, partition, filesystem->GetRoot(), true, "", filesDest,
                    [&](const std::string&) -> bool {
                      ++current;
                      if ((current % 8) == 0 || current == total)
                      {
                        @autoreleasepool
                        {
                          const double frac =
                              0.18 +
                              0.78 * (static_cast<double>(current) / static_cast<double>(total));
                          updateUI(frac, [NSString stringWithFormat:@"正在解包资源 (%zu / %zu)…",
                                                                    current, total]);
                        }
                      }
                      return false;
                    });
                workerOK = IsValidSOMJ01Directory(stagePath.fileSystemRepresentation);
                if (!workerOK)
                  workerErr = @"解包后校验失败：缺少完整的 SOMJ01 数据。";
              }
            }
          }
        }

        if (workerOK)
        {
          updateUI(0.98, @"正在部署到 Application Support…");
          BOOL hadOld = [fm fileExistsAtPath:destPath];
          if (hadOld)
            [fm moveItemAtPath:destPath toPath:rollbackPath error:nil];
          NSError* moveErr = nil;
          if (![fm moveItemAtPath:stagePath toPath:destPath error:&moveErr])
          {
            if (hadOld)
              [fm moveItemAtPath:rollbackPath toPath:destPath error:nil];
            workerOK = NO;
            workerErr = [NSString stringWithFormat:@"部署目录失败：%@", moveErr.localizedDescription];
          }
          else if (hadOld)
          {
            [fm removeItemAtPath:rollbackPath error:nil];
          }
        }
        if (!workerOK)
          [fm removeItemAtPath:stagePath error:nil];

        // Commit results and mark done on the serial main queue so every prior updateUI block
        // finishes before progressWindow is closed and torn down.
        dispatch_async(dispatch_get_main_queue(), ^{
          importOK = workerOK;
          errorMsg = workerErr;
          done->store(true, std::memory_order_release);
          [app postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                            location:NSZeroPoint
                                       modifierFlags:0
                                           timestamp:0
                                        windowNumber:0
                                             context:nil
                                             subtype:0
                                               data1:0
                                               data2:0]
                 atStart:YES];
        });
      }
    });

    while (!done->load(std::memory_order_acquire))
    {
      @autoreleasepool
      {
        NSEvent* ev = [app nextEventMatchingMask:NSEventMaskAny
                                       untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]
                                          inMode:NSDefaultRunLoopMode
                                         dequeue:YES];
        if (ev)
          [app sendEvent:ev];
      }
    }

    [progressWindow orderOut:nil];
    [progressWindow close];

    if (!importOK)
    {
      ShowErrorAlert("导入失败", errorMsg ? errorMsg.UTF8String : "未知错误");
      return false;
    }
    return true;
  }
}

void ShowErrorAlert(const std::string& title, const std::string& message)
{
  @autoreleasepool
  {
    EnsureCocoaApplication();
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = [NSString stringWithUTF8String:title.c_str()];
    alert.informativeText = [NSString stringWithUTF8String:message.c_str()];
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
  }
}
}  // namespace rhf::macos
