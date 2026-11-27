#import "RHFTVSaveSync.h"

#import "RHFSaveUnlocker.h"

namespace
{
NSString* const kDefaultsRiqDataKey = @"rhf.tvos.save.riqdat";
NSString* const kDefaultsBannerKey = @"rhf.tvos.save.bannerbin";
NSString* const kDefaultsBackupKey = @"rhf.tvos.save.riqbak";
constexpr const char* kExpectedDiscID = "SOMJ01";

BOOL IsValidBundledSOMJ01Dir(NSString* dirPath)
{
  NSFileManager* fm = [NSFileManager defaultManager];
  NSString* bootBin = [dirPath stringByAppendingPathComponent:@"sys/boot.bin"];
  NSString* mainDol = [dirPath stringByAppendingPathComponent:@"sys/main.dol"];
  NSString* filesDir = [dirPath stringByAppendingPathComponent:@"files"];
  BOOL isDir = NO;
  if (![fm fileExistsAtPath:bootBin] || ![fm fileExistsAtPath:mainDol] ||
      ![fm fileExistsAtPath:filesDir isDirectory:&isDir] || !isDir)
  {
    return NO;
  }
  NSFileHandle* fh = [NSFileHandle fileHandleForReadingAtPath:bootBin];
  NSData* header = [fh readDataOfLength:6];
  [fh closeFile];
  if (header.length < 6)
    return NO;
  NSString* discID = [[NSString alloc] initWithData:header encoding:NSASCIIStringEncoding];
  return [discID isEqualToString:@(kExpectedDiscID)];
}
}  // namespace

@implementation RHFTVSaveSync

+ (nullable NSString*)bundledGameDataPath
{
  NSString* bundled = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"GameData"];
  return IsValidBundledSOMJ01Dir(bundled) ? bundled : nil;
}

+ (NSString*)userDirectoryPath
{
  // tvOS apps can only write to NSCachesDirectory (Library/Caches) and NSTemporaryDirectory.
  NSArray<NSString*>* dirs =
      NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
  NSString* base = dirs.firstObject ?: NSTemporaryDirectory();
  NSString* userDir = [base stringByAppendingPathComponent:@"RhythmHeavenWiiPort/UserDir"];
  [[NSFileManager defaultManager] createDirectoryAtPath:userDir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  return userDir;
}

+ (void)ensureDefaultConfigAndRestoreSaveIfNeeded
{
  NSString* userDir = [self userDirectoryPath];
  NSString* configDir = [userDir stringByAppendingPathComponent:@"Config"];
  NSFileManager* fm = [NSFileManager defaultManager];
  [fm createDirectoryAtPath:configDir withIntermediateDirectories:YES attributes:nil error:nil];

  NSString* wiimoteIni = [configDir stringByAppendingPathComponent:@"WiimoteNew.ini"];
  if (![fm fileExistsAtPath:wiimoteIni])
  {
    NSString* content =
        @"[Wiimote1]\n"
        @"Source = 1\n"
        @"Options/Sideways Wiimote = False\n"
        @"Options/Upright Wiimote = False\n"
        @"[Wiimote2]\n"
        @"Source = 0\n"
        @"[Wiimote3]\n"
        @"Source = 0\n"
        @"[Wiimote4]\n"
        @"Source = 0\n";
    [content writeToFile:wiimoteIni atomically:YES encoding:NSUTF8StringEncoding error:nil];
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

  // Restore persisted save data if tvOS evicted Library/Caches.
  NSString* savePath = [RHFSaveUnlocker saveFilePathForUserDir:userDir];
  if (![fm fileExistsAtPath:savePath])
  {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSData* savedRiq = [defaults dataForKey:kDefaultsRiqDataKey];
    if (savedRiq.length == 2592)
    {
      NSString* dataDir = [RHFSaveUnlocker saveDataDirectoryForUserDir:userDir];
      [fm createDirectoryAtPath:dataDir withIntermediateDirectories:YES attributes:nil error:nil];
      [savedRiq writeToFile:savePath atomically:YES];

      NSData* savedBanner = [defaults dataForKey:kDefaultsBannerKey];
      if (savedBanner.length > 0)
      {
        NSString* bannerPath = [dataDir stringByAppendingPathComponent:@"banner.bin"];
        [savedBanner writeToFile:bannerPath atomically:YES];
      }

      NSData* savedBak = [defaults dataForKey:kDefaultsBackupKey];
      if (savedBak.length == 2592)
      {
        NSString* bakPath = [RHFSaveUnlocker backupFilePathForUserDir:userDir];
        [savedBak writeToFile:bakPath atomically:YES];
      }
      NSLog(@"[RHFTV] Restored Riq.dat from NSUserDefaults persistent backup.");
    }
  }
}

+ (void)backupSaveToUserDefaults
{
  NSString* userDir = [self userDirectoryPath];
  NSString* savePath = [RHFSaveUnlocker saveFilePathForUserDir:userDir];
  NSData* riq = [NSData dataWithContentsOfFile:savePath];
  if (riq.length != 2592)
    return;

  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  [defaults setObject:riq forKey:kDefaultsRiqDataKey];

  NSString* dataDir = [RHFSaveUnlocker saveDataDirectoryForUserDir:userDir];
  NSData* banner = [NSData dataWithContentsOfFile:[dataDir stringByAppendingPathComponent:@"banner.bin"]];
  if (banner.length > 0)
    [defaults setObject:banner forKey:kDefaultsBannerKey];

  NSData* bak = [NSData dataWithContentsOfFile:[RHFSaveUnlocker backupFilePathForUserDir:userDir]];
  if (bak.length == 2592)
    [defaults setObject:bak forKey:kDefaultsBackupKey];
}

@end
