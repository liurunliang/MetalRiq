#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^RHFImportProgressHandler)(double fraction, NSString* statusText);
typedef void (^RHFImportCompletionHandler)(BOOL success, NSString* _Nullable errorMessage);

@interface RHFDiscImporter : NSObject

+ (NSString*)appSupportDirectoryPath;
+ (NSString*)installedGameDataPath;
+ (nullable NSString*)bundledGameDataPath;
+ (nullable NSString*)activeGameDataPath;
+ (BOOL)isUsingBundledGameData;
+ (NSString*)userDirectoryPath;

+ (void)recoverInterruptedImportIfNeeded;
+ (BOOL)hasValidInstalledGameData;
+ (void)ensureDefaultWiimoteConfig;

/// Scans the app's Documents/ folder (Files.app / Finder sharing) for a .rvz/.iso/.wbfs or extracted SOMJ01 folder.
+ (nullable NSURL*)findCandidateInDocumentsDirectory;

/// Imports a user-supplied Wii disc image (.rvz/.iso/.wbfs/.gcz/.wia) or extracted SOMJ01 folder
/// atomically into Library/Application Support/RhythmHeavenWiiPort/GameData.
+ (void)importFromURL:(NSURL*)sourceURL
             progress:(RHFImportProgressHandler)progressHandler
           completion:(RHFImportCompletionHandler)completionHandler;

@end

NS_ASSUME_NONNULL_END
