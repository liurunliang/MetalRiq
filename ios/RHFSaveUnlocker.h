#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, RHFUnlockMode) {
  // All 50 single-player stages + 8 two-player stages playable (state 3 = OK, 0 Medals, 0 Perfects).
  RHFUnlockModeStagesOnly = 0,
  // All 50 1P Medals + 8 2P Medals (unlocks all Toys, 1P/2P Endless, and GBA Extra games; keeps Perfects playable).
  RHFUnlockModeAllMedals = 1,
  // 100% complete: 50 Perfects + 8 2P Medals (unlocks all 88 Cafe music tracks & readings too).
  RHFUnlockModeAllPerfect = 2,
};

@interface RHFSaveUnlocker : NSObject

+ (NSString*)saveDataDirectoryForUserDir:(NSString*)userDir;
+ (NSString*)saveFilePathForUserDir:(NSString*)userDir;
+ (NSString*)backupFilePathForUserDir:(NSString*)userDir;

+ (BOOL)hasSaveFileInUserDir:(NSString*)userDir;
+ (BOOL)hasOriginalBackupInUserDir:(NSString*)userDir;

// Returns a short localized summary of active slots & unlock progress.
+ (NSString*)statusSummaryForUserDir:(NSString*)userDir;

// Patches Riq.dat in place (creating a one-time Riq.dat.orig.bak backup before first modification)
// and updates both CRC32 fields (0xA00 data CRC32 + 0xA04 banner.bin CRC32).
+ (BOOL)unlockSaveInUserDir:(NSString*)userDir
                       mode:(RHFUnlockMode)mode
                      error:(NSError* _Nullable* _Nullable)error;

// Restores Riq.dat from Riq.dat.orig.bak (re-verifying banner.bin CRC32).
+ (BOOL)restoreBackupInUserDir:(NSString*)userDir
                         error:(NSError* _Nullable* _Nullable)error;

@end

NS_ASSUME_NONNULL_END
