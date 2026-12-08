#import "RHFDiscImporter.h"

#include "DiscIO/DiscExtractor.h"
#include "DiscIO/Filesystem.h"
#include "DiscIO/Volume.h"

#include <atomic>
#include <filesystem>
#include <memory>
#include <string>

namespace fs = std::filesystem;

namespace
{
constexpr const char* kExpectedDiscID = "SOMJ01";

void ExcludePathFromBackup(NSString* path)
{
  NSURL* url = [NSURL fileURLWithPath:path];
  [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
}

BOOL IsValidExtractedSOMJ01Dir(NSString* dirPath)
{
  NSFileManager* fm = [NSFileManager defaultManager];
  NSString* bootBin = [dirPath stringByAppendingPathComponent:@"sys/boot.bin"];
  NSString* mainDol = [dirPath stringByAppendingPathComponent:@"sys/main.dol"];
  NSString* filesDir = [dirPath stringByAppendingPathComponent:@"files"];
  BOOL isDir = NO;
  if (![fm fileExistsAtPath:bootBin] || ![fm fileExistsAtPath:mainDol] ||
      ![fm fileExistsAtPath:filesDir isDirectory:&isDir] || !isDir)
    return NO;

  NSFileHandle* fh = [NSFileHandle fileHandleForReadingAtPath:bootBin];
  NSData* header = [fh readDataOfLength:6];
  [fh closeFile];
  if (header.length < 6)
    return NO;
  NSString* discID = [[NSString alloc] initWithData:header encoding:NSASCIIStringEncoding];
  return [discID isEqualToString:@(kExpectedDiscID)];
}
}  // namespace

@implementation RHFDiscImporter

+ (NSString*)appSupportDirectoryPath
{
  NSArray<NSString*>* dirs =
      NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
  NSString* base = dirs.firstObject ?: NSTemporaryDirectory();
  NSString* appDir = [base stringByAppendingPathComponent:@"MetalRiq"];
  [[NSFileManager defaultManager] createDirectoryAtPath:appDir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  ExcludePathFromBackup(appDir);
  return appDir;
}

+ (NSString*)installedGameDataPath
{
  return [[self appSupportDirectoryPath] stringByAppendingPathComponent:@"GameData"];
}

+ (nullable NSString*)bundledGameDataPath
{
  NSString* bundled = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"GameData"];
  return IsValidExtractedSOMJ01Dir(bundled) ? bundled : nil;
}

+ (nullable NSString*)activeGameDataPath
{
  NSString* sandboxPath = [self installedGameDataPath];
  if (IsValidExtractedSOMJ01Dir(sandboxPath))
    return sandboxPath;
  return [self bundledGameDataPath];
}

+ (BOOL)isUsingBundledGameData
{
  if (IsValidExtractedSOMJ01Dir([self installedGameDataPath]))
    return NO;
  return [self bundledGameDataPath] != nil;
}

+ (NSString*)userDirectoryPath
{
  NSString* userDir = [[self appSupportDirectoryPath] stringByAppendingPathComponent:@"UserDir"];
  [[NSFileManager defaultManager] createDirectoryAtPath:userDir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  ExcludePathFromBackup(userDir);
  return userDir;
}

+ (void)recoverInterruptedImportIfNeeded
{
  NSFileManager* fm = [NSFileManager defaultManager];
  NSString* root = [self appSupportDirectoryPath];
  NSString* livePath = [self installedGameDataPath];
  NSArray<NSString*>* items = [fm contentsOfDirectoryAtPath:root error:nil];

  for (NSString* name in items)
  {
    NSString* full = [root stringByAppendingPathComponent:name];
    if ([name hasPrefix:@"GameData.import-"])
    {
      [fm removeItemAtPath:full error:nil];
    }
    else if ([name hasPrefix:@"GameData.rollback-"])
    {
      if (!IsValidExtractedSOMJ01Dir(livePath) && IsValidExtractedSOMJ01Dir(full))
      {
        [fm removeItemAtPath:livePath error:nil];
        [fm moveItemAtPath:full toPath:livePath error:nil];
      }
      else
      {
        [fm removeItemAtPath:full error:nil];
      }
    }
  }
}

+ (BOOL)hasValidInstalledGameData
{
  return [self activeGameDataPath] != nil;
}

+ (void)ensureDefaultWiimoteConfig
{
  NSString* configDir = [[self userDirectoryPath] stringByAppendingPathComponent:@"Config"];
  NSFileManager* fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:configDir withIntermediateDirectories:YES attributes:nil error:nil];

  NSString* wiimoteIni = [configDir stringByAppendingPathComponent:@"WiimoteNew.ini"];
  if (![fm fileExistsAtPath:wiimoteIni])
  {
    // Upright Wiimotes on Ports 1 & 2 (Rhythm Heaven Fever uses upright orientation; Sideways = False).
    // Port 2 IR stays hidden (NaN) so no P2 cursor appears in menus while 2P modes work out of the box.
    NSString* content =
        @"[Wiimote1]\n"
        @"Source = 1\n"
        @"Options/Sideways Wiimote = False\n"
        @"Options/Upright Wiimote = False\n"
        @"[Wiimote2]\n"
        @"Source = 1\n"
        @"Options/Sideways Wiimote = False\n"
        @"Options/Upright Wiimote = False\n"
        @"[Wiimote3]\n"
        @"Source = 0\n"
        @"[Wiimote4]\n"
        @"Source = 0\n";
    [content writeToFile:wiimoteIni atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
  else
  {
    // Upgrade legacy installs where Wiimote2 had Source = 0 so 2P shared-screen / dual-controller works.
    NSString* existing = [NSString stringWithContentsOfFile:wiimoteIni
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
    if (existing && [existing containsString:@"[Wiimote2]\nSource = 0\n"])
    {
      NSString* upgraded = [existing
          stringByReplacingOccurrencesOfString:@"[Wiimote2]\nSource = 0\n"
                                    withString:@"[Wiimote2]\n"
                                               @"Source = 1\n"
                                               @"Options/Sideways Wiimote = False\n"
                                               @"Options/Upright Wiimote = False\n"];
      [upgraded writeToFile:wiimoteIni atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
  }

  NSString* dolphinIni = [configDir stringByAppendingPathComponent:@"Dolphin.ini"];
  if (![fm fileExistsAtPath:dolphinIni])
  {
    NSString* content =
        @"[Core]\n"
        @"SyncOnSkipIdle = True\n"
        @"CPUThread = True\n"
        @"DSPHLE = True\n"
        @"SkipIPL = True\n"
        @"FastDiscSpeed = False\n"
        @"[DSP]\n"
        @"EnableJIT = False\n"
        @"Backend = CoreAudio\n"
        @"[Interface]\n"
        @"OnScreenDisplayMessages = False\n";
    [content writeToFile:dolphinIni atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
}

+ (nullable NSURL*)findCandidateInDocumentsDirectory
{
  NSArray<NSString*>* docs =
      NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
  NSString* docsPath = docs.firstObject;
  if (!docsPath)
    return nil;

  NSFileManager* fm = [NSFileManager defaultManager];
  NSArray<NSString*>* items = [fm contentsOfDirectoryAtPath:docsPath error:nil];
  NSSet<NSString*>* discExts = [NSSet setWithObjects:@"rvz", @"iso", @"wbfs", @"gcz", @"wia", nil];

  for (NSString* item in items)
  {
    NSString* full = [docsPath stringByAppendingPathComponent:item];
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:full isDirectory:&isDir])
    {
      if (isDir && IsValidExtractedSOMJ01Dir(full))
        return [NSURL fileURLWithPath:full];
      if (!isDir && [discExts containsObject:item.pathExtension.lowercaseString])
        return [NSURL fileURLWithPath:full];
    }
  }
  return nil;
}

+ (void)importFromURL:(NSURL*)sourceURL
             progress:(RHFImportProgressHandler)progressHandler
           completion:(RHFImportCompletionHandler)completionHandler
{
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    auto emitProgress = ^(double fraction, NSString* text) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (progressHandler)
          progressHandler(fraction, text);
      });
    };
    auto finish = ^(BOOL ok, NSString* _Nullable errMsg) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (completionHandler)
          completionHandler(ok, errMsg);
      });
    };

    const BOOL scoped = [sourceURL startAccessingSecurityScopedResource];
    NSFileCoordinator* coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    __block NSError* coordError = nil;
    __block BOOL ok = NO;
    __block NSString* errMsg = nil;

    [coordinator
        coordinateReadingItemAtURL:sourceURL
                           options:0
                             error:&coordError
                        byAccessor:^(NSURL* readableURL) {
                          NSFileManager* fm = [NSFileManager defaultManager];
                          NSString* root = [self appSupportDirectoryPath];
                          NSString* uuid = [NSUUID UUID].UUIDString;
                          NSString* stagePath = [root
                              stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"GameData.import-%@", uuid]];
                          NSString* livePath = [self installedGameDataPath];
                          NSString* rollbackPath = [root
                              stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"GameData.rollback-%@", uuid]];

                          auto cleanupStage = ^{
                            [fm removeItemAtPath:stagePath error:nil];
                          };

                          BOOL isDir = NO;
                          if (![fm fileExistsAtPath:readableURL.path isDirectory:&isDir])
                          {
                            errMsg = @"找不到所选文件或文件夹。";
                            return;
                          }

                          if (isDir)
                          {
                            emitProgress(0.15, @"正在校验已解包目录 (SOMJ01)…");
                            if (!IsValidExtractedSOMJ01Dir(readableURL.path))
                            {
                              errMsg = @"该目录不是有效的日版 SOMJ01 解包目录（缺少 sys/boot.bin、sys/main.dol 或 files/）。";
                              return;
                            }
                            emitProgress(0.40, @"正在复制游戏数据至应用沙盒…");
                            NSError* copyErr = nil;
                            if (![fm copyItemAtPath:readableURL.path toPath:stagePath error:&copyErr])
                            {
                              errMsg = [NSString stringWithFormat:@"复制目录失败：%@",
                                                                  copyErr.localizedDescription];
                              cleanupStage();
                              return;
                            }
                          }
                          else
                          {
                            emitProgress(0.05, @"正在打开 Wii 镜像文件…");
                            const std::string srcPath = readableURL.path.UTF8String;
                            std::unique_ptr<DiscIO::Volume> volume = DiscIO::CreateVolume(srcPath);
                            if (!volume)
                            {
                              errMsg = @"无法解析该镜像文件。请确认其为合法的 .rvz / .iso / .wbfs / .gcz / .wia Wii 镜像。";
                              return;
                            }

                            const DiscIO::Partition partition = volume->GetGamePartition();
                            const std::string gameID = volume->GetGameID(partition);
                            if (gameID != kExpectedDiscID)
                            {
                              errMsg = [NSString
                                  stringWithFormat:
                                      @"镜像版本不匹配：检测到 %s，但当前静态重编译包仅支持日版 %s。",
                                      gameID.empty() ? "未知" : gameID.c_str(), kExpectedDiscID];
                              return;
                            }

                            const DiscIO::FileSystem* filesystem = volume->GetFileSystem(partition);
                            if (!filesystem)
                            {
                              errMsg = @"无法读取 Wii 镜像文件系统（分区数据可能已损坏）。";
                              return;
                            }

                            std::error_code ec;
                            fs::create_directories(fs::path(stagePath.UTF8String) / "files", ec);
                            if (ec)
                            {
                              errMsg = @"无法创建沙盒暂存目录。";
                              cleanupStage();
                              return;
                            }

                            emitProgress(0.12, @"正在解包系统分区 (main.dol / FST / 证书)…");
                            if (!DiscIO::ExportSystemData(*volume, partition, stagePath.UTF8String))
                            {
                              errMsg = @"解包 Wii 系统分区失败。";
                              cleanupStage();
                              return;
                            }

                            // Count files first so progress bar is smooth and accurate.
                            size_t totalFiles = 0;
                            const auto countFiles = [&](auto& selfRef,
                                                        const DiscIO::FileInfo& node) -> void {
                              for (const auto& child : node)
                              {
                                ++totalFiles;
                                if (child.IsDirectory())
                                  selfRef(selfRef, child);
                              }
                            };
                            countFiles(countFiles, filesystem->GetRoot());
                            if (totalFiles == 0)
                              totalFiles = 1;

                            size_t extractedCount = 0;
                            const std::string filesDest =
                                (fs::path(stagePath.UTF8String) / "files").string();
                            DiscIO::ExportDirectory(
                                *volume, partition, filesystem->GetRoot(), true, "", filesDest,
                                [&](const std::string& path) -> bool {
                                  ++extractedCount;
                                  if ((extractedCount % 8) == 0 || extractedCount == totalFiles)
                                  {
                                    const double frac =
                                        0.15 + 0.80 * (static_cast<double>(extractedCount) /
                                                       static_cast<double>(totalFiles));
                                    NSString* label = [NSString
                                        stringWithFormat:@"正在解包资源 (%zu / %zu)…",
                                                         extractedCount, totalFiles];
                                    emitProgress(frac, label);
                                  }
                                  (void)path;
                                  return false;
                                });
                          }

                          emitProgress(0.96, @"正在校验并完成沙盒部署…");
                          if (!IsValidExtractedSOMJ01Dir(stagePath))
                          {
                            errMsg = @"解包后校验失败：未找到完整的 SOMJ01 数据文件。";
                            cleanupStage();
                            return;
                          }

                          ExcludePathFromBackup(stagePath);

                          // Atomic directory swap with rollback protection.
                          BOOL hadPrevious = [fm fileExistsAtPath:livePath];
                          if (hadPrevious)
                          {
                            NSError* moveOldErr = nil;
                            if (![fm moveItemAtPath:livePath toPath:rollbackPath error:&moveOldErr])
                            {
                              errMsg = [NSString stringWithFormat:@"替换旧数据失败：%@",
                                                                  moveOldErr.localizedDescription];
                              cleanupStage();
                              return;
                            }
                          }

                          NSError* promoteErr = nil;
                          if (![fm moveItemAtPath:stagePath toPath:livePath error:&promoteErr])
                          {
                            if (hadPrevious)
                              [fm moveItemAtPath:rollbackPath toPath:livePath error:nil];
                            errMsg = [NSString stringWithFormat:@"部署新数据失败：%@",
                                                                promoteErr.localizedDescription];
                            cleanupStage();
                            return;
                          }

                          if (hadPrevious)
                            [fm removeItemAtPath:rollbackPath error:nil];

                          [self ensureDefaultWiimoteConfig];
                          emitProgress(1.0, @"导入完成，准备启动游戏！");
                          ok = YES;
                        }];

    if (scoped)
      [sourceURL stopAccessingSecurityScopedResource];

    if (coordError && !errMsg)
      errMsg = [NSString stringWithFormat:@"文件访问失败：%@", coordError.localizedDescription];

    finish(ok, errMsg);
  });
}

@end
