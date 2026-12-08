#import "RHFAudioSessionManager.h"

#import <AVFoundation/AVFoundation.h>
#import <TargetConditionals.h>

NSNotificationName const RHFAudioSessionShouldPauseNotification =
    @"RHFAudioSessionShouldPauseNotification";
NSNotificationName const RHFAudioSessionShouldResumeNotification =
    @"RHFAudioSessionShouldResumeNotification";
NSNotificationName const RHFAudioSessionRouteLatencyChangedNotification =
    @"RHFAudioSessionRouteLatencyChangedNotification";

@interface RHFAudioSessionManager ()
@property(nonatomic, assign) BOOL configured;
@end

@implementation RHFAudioSessionManager

+ (instancetype)sharedManager
{
  static RHFAudioSessionManager* s_instance = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    s_instance = [[RHFAudioSessionManager alloc] init];
  });
  return s_instance;
}

- (void)applySessionCategory
{
  AVAudioSession* session = [AVAudioSession sharedInstance];
  NSError* error = nil;

#if TARGET_OS_IOS && !TARGET_OS_TV
  if (_voicePlayEnabled)
  {
    const AVAudioSessionCategoryOptions opts = AVAudioSessionCategoryOptionDefaultToSpeaker |
                                               AVAudioSessionCategoryOptionAllowBluetoothA2DP |
                                               AVAudioSessionCategoryOptionAllowAirPlay;
    [session setCategory:AVAudioSessionCategoryPlayAndRecord
                    mode:AVAudioSessionModeDefault
                 options:opts
                   error:&error];
    if (error)
      NSLog(@"[RHFAudio] setCategory(PlayAndRecord) failed: %@", error);

    error = nil;
    [session setPreferredSampleRate:48000.0 error:&error];
    if (error)
      NSLog(@"[RHFAudio] setPreferredSampleRate failed: %@", error);

    // ~5.3 ms IO buffer balances VoiceProcessingIO AEC stability and tight onset latency.
    error = nil;
    [session setPreferredIOBufferDuration:(256.0 / 48000.0) error:&error];
    if (error)
      NSLog(@"[RHFAudio] setPreferredIOBufferDuration(256) failed: %@", error);
    return;
  }
#endif

  // Playback category bypasses silent switch and gives lowest deterministic output latency.
  [session setCategory:AVAudioSessionCategoryPlayback
                  mode:AVAudioSessionModeDefault
               options:0
                 error:&error];
  if (error)
    NSLog(@"[RHFAudio] setCategory failed: %@", error);

  error = nil;
  [session setPreferredSampleRate:48000.0 error:&error];
  if (error)
    NSLog(@"[RHFAudio] setPreferredSampleRate failed: %@", error);

  // Request 128 frames @ 48 kHz (~2.67 ms) for tight Rhythm Heaven timing.
  error = nil;
  [session setPreferredIOBufferDuration:(128.0 / 48000.0) error:&error];
  if (error)
    NSLog(@"[RHFAudio] setPreferredIOBufferDuration failed: %@", error);
}

- (void)setVoicePlayEnabled:(BOOL)voicePlayEnabled
{
#if TARGET_OS_IOS && !TARGET_OS_TV
  if (_voicePlayEnabled == voicePlayEnabled)
    return;
  _voicePlayEnabled = voicePlayEnabled;
  if (self.configured)
  {
    [self applySessionCategory];
    [self reactivateSession];
  }
#else
  (void)voicePlayEnabled;
  _voicePlayEnabled = NO;
#endif
}

+ (void)requestMicrophonePermission:(void (^)(BOOL granted))completion
{
#if TARGET_OS_IOS && !TARGET_OS_TV
  if (@available(iOS 17.0, *))
  {
    [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (completion)
          completion(granted);
      });
    }];
  }
  else
  {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL granted) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (completion)
          completion(granted);
      });
    }];
#pragma clang diagnostic pop
  }
#else
  if (completion)
    completion(NO);
#endif
}

- (void)configureForLowLatency
{
  if (self.configured)
  {
    [self applySessionCategory];
    [self reactivateSession];
    return;
  }
  self.configured = YES;

  [self applySessionCategory];
  [self reactivateSession];

  AVAudioSession* session = [AVAudioSession sharedInstance];
  NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
  [center addObserver:self
             selector:@selector(handleInterruption:)
                 name:AVAudioSessionInterruptionNotification
               object:session];
  [center addObserver:self
             selector:@selector(handleRouteChange:)
                 name:AVAudioSessionRouteChangeNotification
               object:session];
  [center addObserver:self
             selector:@selector(handleMediaServicesReset:)
                 name:AVAudioSessionMediaServicesWereResetNotification
               object:session];
}

- (void)reactivateSession
{
  AVAudioSession* session = [AVAudioSession sharedInstance];
  NSError* error = nil;
  [session setActive:YES error:&error];
  if (error)
    NSLog(@"[RHFAudio] setActive:YES failed: %@", error);
}

- (double)currentIOBufferDurationMs
{
  return [AVAudioSession sharedInstance].IOBufferDuration * 1000.0;
}

- (double)currentOutputLatencyMs
{
  return [AVAudioSession sharedInstance].outputLatency * 1000.0;
}

- (double)currentSampleRate
{
  return [AVAudioSession sharedInstance].sampleRate;
}

- (BOOL)isHighLatencyBluetoothRoute
{
  // Judge strictly by actual measured output latency rather than port type, so low-latency
  // wired / USB-C / LE AirPods Pro (~20-35 ms) do not trigger false warnings.
  return ([AVAudioSession sharedInstance].outputLatency * 1000.0) >= 80.0;
}

- (NSString*)currentRouteSummary
{
  AVAudioSession* session = [AVAudioSession sharedInstance];
  AVAudioSessionPortDescription* outPort = session.currentRoute.outputs.firstObject;
  NSString* name = outPort.portName ?: @"Speaker";
  return [NSString stringWithFormat:@"%@ · %.1f ms 缓冲 / %.1f ms 输出延迟",
                                    name, self.currentIOBufferDurationMs,
                                    self.currentOutputLatencyMs];
}

- (void)handleInterruption:(NSNotification*)note
{
  NSNumber* typeNum = note.userInfo[AVAudioSessionInterruptionTypeKey];
  if (!typeNum)
    return;
  AVAudioSessionInterruptionType type =
      (AVAudioSessionInterruptionType)typeNum.unsignedIntegerValue;
  if (type == AVAudioSessionInterruptionTypeBegan)
  {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:RHFAudioSessionShouldPauseNotification
                      object:self];
  }
  else if (type == AVAudioSessionInterruptionTypeEnded)
  {
    [self reactivateSession];
    NSNumber* optsNum = note.userInfo[AVAudioSessionInterruptionOptionKey];
    if (!optsNum || (optsNum.unsignedIntegerValue & AVAudioSessionInterruptionOptionShouldResume))
    {
      [[NSNotificationCenter defaultCenter]
          postNotificationName:RHFAudioSessionShouldResumeNotification
                        object:self];
    }
  }
}

- (void)handleRouteChange:(NSNotification*)note
{
  (void)note;
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:RHFAudioSessionRouteLatencyChangedNotification
                      object:self];
  });
}

- (void)handleMediaServicesReset:(NSNotification*)note
{
  (void)note;
  self.configured = NO;
  [self configureForLowLatency];
}

@end
