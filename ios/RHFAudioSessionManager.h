#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const RHFAudioSessionShouldPauseNotification;
extern NSNotificationName const RHFAudioSessionShouldResumeNotification;
extern NSNotificationName const RHFAudioSessionRouteLatencyChangedNotification;

@interface RHFAudioSessionManager : NSObject

+ (instancetype)sharedManager;

- (void)configureForLowLatency;
- (void)reactivateSession;

@property(nonatomic, readonly) double currentIOBufferDurationMs;
@property(nonatomic, readonly) double currentOutputLatencyMs;
@property(nonatomic, readonly) double currentSampleRate;
@property(nonatomic, readonly) BOOL isHighLatencyBluetoothRoute;
@property(nonatomic, readonly, copy) NSString* currentRouteSummary;

@end

NS_ASSUME_NONNULL_END
