#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RHFTVSaveSync : NSObject

+ (nullable NSString*)bundledGameDataPath;
+ (NSString*)userDirectoryPath;

/// Writes default Dolphin/Wiimote config into Library/Caches and restores Riq.dat/banner.bin
/// from NSUserDefaults if tvOS previously purged Caches.
+ (void)ensureDefaultConfigAndRestoreSaveIfNeeded;

/// Mirrors Riq.dat (2.5 KB), Riq.dat.orig.bak, and banner.bin into NSUserDefaults so tvOS
/// cache eviction can never erase player progress.
+ (void)backupSaveToUserDefaults;

@end

NS_ASSUME_NONNULL_END
