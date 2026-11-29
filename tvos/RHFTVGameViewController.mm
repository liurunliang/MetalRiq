#import "RHFTVGameViewController.h"

#import "RHFAudioSessionManager.h"
#import "RHFGameControllerBridge.h"
#import "RHFMetalView.h"
#import "RHFRhythmInputMixer.h"
#import "RHFSaveUnlocker.h"
#import "RHFTVSaveSync.h"

#include "moderngekko/module_abi.h"
#include "moderngekko/runtime.hpp"

#include <atomic>
#include <memory>
#include <pthread.h>
#include <thread>

extern "C" const ModernGekkoModuleDesc* staticrecomp_get_module(void);

namespace
{
NSString* const kSettingsRemotePlayPauseModeKey = @"rhf.tvos.settings.remotePlayPauseMode";
NSString* const kSettingsPendingSaveActionKey = @"rhf.tvos.settings.pendingSaveAction";
NSString* const kSettingsPendingRestartKey = @"rhf.tvos.settings.pendingRestart";

NSString* const kStatusFPSKey = @"rhf.tvos.status.fps";
NSString* const kStatusControllerKey = @"rhf.tvos.status.controller";
NSString* const kStatusAudioKey = @"rhf.tvos.status.audio";
NSString* const kStatusSaveKey = @"rhf.tvos.status.save";

NSString* const kRemotePlayPauseModeAB = @"ab";
NSString* const kRemotePlayPauseModeB = @"b";

NSString* const kSaveActionNone = @"none";
NSString* const kSaveActionStages = @"stages";
NSString* const kSaveActionMedals = @"medals";
NSString* const kSaveActionPerfect = @"perfect";
NSString* const kSaveActionRestore = @"restore";

constexpr NSTimeInterval kRemoteMenuDoublePressWindowSec = 0.32;
constexpr uint32_t kRemotePausePulseDurationMs = 65;

RHFRemotePlayPauseMode RemotePlayPauseModeFromString(NSString* _Nullable value)
{
  if ([value isEqualToString:kRemotePlayPauseModeB])
    return RHFRemotePlayPauseModeB;
  return RHFRemotePlayPauseModeABChord;
}

NSString* RemoteControlsToastForMode(RHFRemotePlayPauseMode mode)
{
  if (mode == RHFRemotePlayPauseModeB)
    return @"Apple TV 遥控器：中心=A · ▶⏸=B · 中心+▶⏸=A+B · 外环=方向 · <=+（双击=-）";
  return @"Apple TV 遥控器：中心=A · ▶⏸=A+B · 外环=方向 · <=+（双击=-）";
}

NSString* RemoteModeSwitchedToastForMode(RHFRemotePlayPauseMode mode)
{
  if (mode == RHFRemotePlayPauseModeB)
    return @"遥控器 ▶⏸ 已切换：独立 B 键（中心 + ▶⏸ = A+B）";
  return @"遥控器 ▶⏸ 已切换：一键 A + B 齐按";
}
}  // namespace

@implementation RHFTVGameViewController
{
  RHFMetalView* _metalView;
  UILabel* _toastLabel;
  UILabel* _hintBanner;
  RHFRhythmInputMixer* _inputMixer;
  RHFGameControllerBridge* _controllerBridge;

  std::unique_ptr<moderngekko::Runtime> _runtime;
  std::thread _runtimeThread;
  std::atomic<bool> _bootStarted;
  std::atomic<bool> _isPausedByLifecycle;
  BOOL _isUpdatingDefaults;
  BOOL _pendingRemoteMenuSinglePress;
  uint64_t _remoteMenuPressToken;
  double _lastLiveFPS;
  NSString* _deferredLaunchToast;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor blackColor];
  // Intercept controller & Siri Remote Menu presses during gameplay so pausing doesn't exit to tvOS Home.
  self.controllerUserInteractionEnabled = NO;

  [self registerDefaultSettings];

  _inputMixer = [[RHFRhythmInputMixer alloc] init];

  _metalView = [[RHFMetalView alloc] initWithFrame:self.view.bounds];
  [self.view addSubview:_metalView];

  _toastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
  _toastLabel.backgroundColor = [[UIColor colorWithWhite:0.08 alpha:0.88] colorWithAlphaComponent:0.88];
  _toastLabel.textColor = [UIColor whiteColor];
  _toastLabel.font = [UIFont systemFontOfSize:26.0 weight:UIFontWeightSemibold];
  _toastLabel.textAlignment = NSTextAlignmentCenter;
  _toastLabel.adjustsFontSizeToFitWidth = YES;
  _toastLabel.minimumScaleFactor = 0.72;
  _toastLabel.layer.cornerRadius = 16.0;
  _toastLabel.layer.masksToBounds = YES;
  _toastLabel.alpha = 0.0;
  [self.view addSubview:_toastLabel];

  _hintBanner = [[UILabel alloc] initWithFrame:CGRectZero];
  _hintBanner.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.78];
  _hintBanner.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.92];
  _hintBanner.font = [UIFont systemFontOfSize:24.0 weight:UIFontWeightMedium];
  _hintBanner.textAlignment = NSTextAlignmentCenter;
  _hintBanner.layer.cornerRadius = 14.0;
  _hintBanner.layer.masksToBounds = YES;
  _hintBanner.text = @"请唤醒 Apple TV 遥控器或连接 Xbox / PS5 / Switch 蓝牙手柄开始游玩";
  [self.view addSubview:_hintBanner];

  __weak RHFTVGameViewController* weakSelf = self;
  _metalView.onDrawableLayoutChanged = ^(CGSize pixelSize, CGFloat scale) {
    (void)pixelSize;
    (void)scale;
    RHFTVGameViewController* strongSelf = weakSelf;
    if (strongSelf && strongSelf->_runtime)
      strongSelf->_runtime->NotifySurfaceResized();
  };

  _controllerBridge = [[RHFGameControllerBridge alloc] init];
  _controllerBridge.allowRemoteControlDevices = YES;
  _controllerBridge.remotePlayPauseMode = [self loadRemotePlayPauseModeFromDefaults];

  _controllerBridge.onControllerMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFTVGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    [strongSelf->_inputMixer setControllerMask:(mask & ~RHFWiiButtonHome)];
  };

  _controllerBridge.onRemoteMenuPressed = ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf handleRemoteMenuButtonPressed];
    });
  };

  _controllerBridge.onConnectionChanged = ^(BOOL connected) {
    RHFTVGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    [strongSelf refreshControllerHint];
    [strongSelf publishDebugStatusToDefaults];
    if (connected)
    {
      if (strongSelf->_controllerBridge.isUsingAppleTVRemote)
      {
        [strongSelf
            showToast:RemoteControlsToastForMode(strongSelf->_controllerBridge.remotePlayPauseMode)
             duration:5.5];
      }
      else
      {
        NSString* name = strongSelf->_controllerBridge.connectedControllerName ?: @"蓝牙手柄";
        [strongSelf showToast:[NSString stringWithFormat:@"已连接：%@（L2/R2 一键 A+B）", name]
                     duration:3.5];
      }
    }
    else
    {
      [strongSelf showToast:@"控制器已断开连接" duration:3.5];
    }
  };
  [_controllerBridge startObserving];
  [self refreshControllerHint];

  NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
  [nc addObserver:self
         selector:@selector(applicationWillTerminate:)
             name:UIApplicationWillTerminateNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleAudioPauseNotification)
             name:RHFAudioSessionShouldPauseNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleAudioResumeNotification)
             name:RHFAudioSessionShouldResumeNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(checkAudioLatencyToast)
             name:RHFAudioSessionRouteLatencyChangedNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleUserDefaultsDidChange:)
             name:NSUserDefaultsDidChangeNotification
           object:nil];

  [self layoutViewsForSize:self.view.bounds.size];
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [self layoutViewsForSize:self.view.bounds.size];
  [self startRuntimeIfNeeded];
  if (_deferredLaunchToast.length > 0)
  {
    NSString* toast = _deferredLaunchToast;
    _deferredLaunchToast = nil;
    [self showToast:toast duration:4.0];
  }
  [self checkAudioLatencyToast];
  [self publishDebugStatusToDefaults];
}

- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  [self layoutViewsForSize:self.view.bounds.size];
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [_controllerBridge stopObserving];
  [self stopRuntimeSynchronously];
}

- (void)registerDefaultSettings
{
  _isUpdatingDefaults = YES;
  [[NSUserDefaults standardUserDefaults] registerDefaults:@{
    kSettingsRemotePlayPauseModeKey : kRemotePlayPauseModeAB,
    kSettingsPendingSaveActionKey : kSaveActionNone,
    kSettingsPendingRestartKey : @NO,
    kStatusFPSKey : @"尚未运行",
    kStatusControllerKey : @"尚未运行",
    kStatusAudioKey : @"尚未运行",
    kStatusSaveKey : @"尚未检测到存档",
  }];
  _isUpdatingDefaults = NO;
}

- (RHFRemotePlayPauseMode)loadRemotePlayPauseModeFromDefaults
{
  NSString* raw = [[NSUserDefaults standardUserDefaults] stringForKey:kSettingsRemotePlayPauseModeKey];
  return RemotePlayPauseModeFromString(raw);
}

- (void)layoutViewsForSize:(CGSize)size
{
  if (size.width < 10.0 || size.height < 10.0)
    return;

  constexpr CGFloat kWiiWideAspect = 16.0 / 9.0;
  CGFloat videoW = size.width;
  CGFloat videoH = videoW / kWiiWideAspect;
  if (videoH > size.height)
  {
    videoH = size.height;
    videoW = videoH * kWiiWideAspect;
  }
  const CGFloat videoX = (size.width - videoW) * 0.5;
  const CGFloat videoY = (size.height - videoH) * 0.5;
  _metalView.frame = CGRectMake(floor(videoX), floor(videoY), floor(videoW), floor(videoH));

  const CGFloat toastW = MIN(1440.0, size.width - 120.0);
  _toastLabel.frame = CGRectMake((size.width - toastW) * 0.5, 48.0, toastW, 64.0);

  const CGFloat hintW = MIN(1240.0, size.width - 160.0);
  _hintBanner.frame = CGRectMake((size.width - hintW) * 0.5, size.height - 104.0, hintW, 56.0);
}

- (void)refreshControllerHint
{
  _hintBanner.hidden = _controllerBridge.hasConnectedController;
}

- (void)showToast:(NSString*)text
{
  [self showToast:text duration:3.5];
}

- (void)showToast:(NSString*)text duration:(NSTimeInterval)duration
{
  _toastLabel.text = text;
  _toastLabel.alpha = 1.0;
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeOutToast) object:nil];
  [self performSelector:@selector(fadeOutToast) withObject:nil afterDelay:duration];
}

- (void)fadeOutToast
{
  [UIView animateWithDuration:0.35
                   animations:^{
                     self->_toastLabel.alpha = 0.0;
                   }];
}

- (void)checkAudioLatencyToast
{
  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  [self publishDebugStatusToDefaults];
  if (audio.isHighLatencyBluetoothRoute)
  {
    [self showToast:[NSString stringWithFormat:@"当前音频输出延迟较高 (%.0f ms)，建议开启电视游戏模式",
                                               audio.currentOutputLatencyMs]
           duration:4.0];
  }
}

- (void)cancelPendingRemoteMenuPress
{
  _pendingRemoteMenuSinglePress = NO;
  ++_remoteMenuPressToken;
}

- (void)handleRemoteMenuButtonPressed
{
  if (_isPausedByLifecycle.load(std::memory_order_relaxed))
    return;

  if (_pendingRemoteMenuSinglePress)
  {
    [self cancelPendingRemoteMenuPress];
    [_inputMixer pulseButtons:RHFWiiButtonMinus durationMs:kRemotePausePulseDurationMs];
    return;
  }

  _pendingRemoteMenuSinglePress = YES;
  const uint64_t token = ++_remoteMenuPressToken;
  __weak RHFTVGameViewController* weakSelf = self;
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRemoteMenuDoublePressWindowSec * NSEC_PER_SEC)),
      dispatch_get_main_queue(), ^{
        RHFTVGameViewController* strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_remoteMenuPressToken != token)
          return;
        strongSelf->_pendingRemoteMenuSinglePress = NO;
        if (strongSelf->_isPausedByLifecycle.load(std::memory_order_relaxed))
          return;
        [strongSelf->_inputMixer pulseButtons:RHFWiiButtonPlus
                                   durationMs:kRemotePausePulseDurationMs];
      });
}

- (void)publishDebugStatusToDefaults
{
  NSString* userDir = [RHFTVSaveSync userDirectoryPath];
  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];

  if (_runtime)
  {
    const double currentFPS = _runtime->GetCurrentFPS();
    if (currentFPS > 0.5)
      _lastLiveFPS = currentFPS;
  }

  NSString* fpsStr =
      (_lastLiveFPS > 0.5) ? [NSString stringWithFormat:@"%.1f FPS", _lastLiveFPS] : @"尚未运行";
  NSString* controllerStr = @"未连接";
  if (_controllerBridge.isUsingAppleTVRemote)
  {
    NSString* baseName = _controllerBridge.connectedControllerName ?: @"Apple TV 遥控器";
    NSString* modeTag =
        (_controllerBridge.remotePlayPauseMode == RHFRemotePlayPauseModeABChord) ? @"A+B" : @"B";
    controllerStr = [NSString stringWithFormat:@"%@ (▶⏸=%@)", baseName, modeTag];
  }
  else if (_controllerBridge.hasConnectedController)
  {
    controllerStr = _controllerBridge.connectedControllerName ?: @"蓝牙手柄";
  }

  NSString* audioStr = audio.currentRouteSummary.length > 0 ? audio.currentRouteSummary : @"默认音频";
  NSString* saveStr = [RHFSaveUnlocker statusSummaryForUserDir:userDir] ?: @"尚未检测到存档";

  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSDictionary<NSString*, NSString*>* updates = @{
    kStatusFPSKey : fpsStr,
    kStatusControllerKey : controllerStr,
    kStatusAudioKey : audioStr,
    kStatusSaveKey : saveStr,
  };

  BOOL anyChanged = NO;
  for (NSString* key in updates)
  {
    NSString* existing = [defaults stringForKey:key];
    if (![existing isEqualToString:updates[key]])
    {
      anyChanged = YES;
      break;
    }
  }
  if (!anyChanged)
    return;

  _isUpdatingDefaults = YES;
  for (NSString* key in updates)
  {
    NSString* existing = [defaults stringForKey:key];
    if (![existing isEqualToString:updates[key]])
      [defaults setObject:updates[key] forKey:key];
  }
  _isUpdatingDefaults = NO;
}

- (nullable NSString*)executeSaveAction:(NSString*)action
                              inUserDir:(NSString*)userDir
                            didModify:(BOOL*)didModify
{
  if (didModify)
    *didModify = NO;

  if ([action isEqualToString:kSaveActionRestore])
  {
    if (![RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
      return @"尚未找到解锁前的原始存档备份";
    NSError* err = nil;
    const BOOL ok = [RHFSaveUnlocker restoreBackupInUserDir:userDir error:&err];
    if (ok)
    {
      if (didModify)
        *didModify = YES;
      [RHFTVSaveSync backupSaveToUserDefaults];
      return @"已恢复原始存档备份并重新加载！";
    }
    return err.localizedDescription ?: @"恢复原始存档备份失败";
  }

  RHFUnlockMode mode = RHFUnlockModeStagesOnly;
  NSString* modeLabel = nil;
  if ([action isEqualToString:kSaveActionStages])
  {
    mode = RHFUnlockModeStagesOnly;
    modeLabel = @"全关卡";
  }
  else if ([action isEqualToString:kSaveActionMedals])
  {
    mode = RHFUnlockModeAllMedals;
    modeLabel = @"全金牌";
  }
  else if ([action isEqualToString:kSaveActionPerfect])
  {
    mode = RHFUnlockModeAllPerfect;
    modeLabel = @"100% 全完美";
  }
  else
  {
    return nil;
  }

  if (![RHFSaveUnlocker hasSaveFileInUserDir:userDir])
    return @"尚未检测到有效存档，请先进入游戏标题画面创建存档后再解锁";

  NSError* err = nil;
  const BOOL ok = [RHFSaveUnlocker unlockSaveInUserDir:userDir mode:mode error:&err];
  if (ok)
  {
    if (didModify)
      *didModify = YES;
    [RHFTVSaveSync backupSaveToUserDefaults];
    return [NSString stringWithFormat:@"存档已解锁（%@）并重新加载！", modeLabel];
  }
  return err.localizedDescription ?: @"存档解锁失败，请先进入标题画面创建存档";
}

- (void)applyPendingColdLaunchSettingsIfNeeded
{
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  NSString* pendingAction = [defaults stringForKey:kSettingsPendingSaveActionKey] ?: kSaveActionNone;
  const BOOL pendingRestart = [defaults boolForKey:kSettingsPendingRestartKey];

  if ([pendingAction isEqualToString:kSaveActionNone] && !pendingRestart)
    return;

  _isUpdatingDefaults = YES;
  [defaults setObject:kSaveActionNone forKey:kSettingsPendingSaveActionKey];
  [defaults setBool:NO forKey:kSettingsPendingRestartKey];
  _isUpdatingDefaults = NO;

  if (![pendingAction isEqualToString:kSaveActionNone])
  {
    BOOL modified = NO;
    NSString* toast = [self executeSaveAction:pendingAction
                                    inUserDir:[RHFTVSaveSync userDirectoryPath]
                                    didModify:&modified];
    if (toast.length > 0)
      _deferredLaunchToast = toast;
  }
}

- (BOOL)applySystemSettingsIfNeededAllowingRestart:(BOOL)allowRestart
{
  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];

  const RHFRemotePlayPauseMode desiredMode = [self loadRemotePlayPauseModeFromDefaults];
  if (_controllerBridge && _controllerBridge.remotePlayPauseMode != desiredMode)
  {
    _controllerBridge.remotePlayPauseMode = desiredMode;
    [self publishDebugStatusToDefaults];
    if (_controllerBridge.isUsingAppleTVRemote)
      [self showToast:RemoteModeSwitchedToastForMode(desiredMode) duration:3.5];
  }

  if (!allowRestart || !_bootStarted.load(std::memory_order_relaxed))
    return NO;

  NSString* pendingAction = [defaults stringForKey:kSettingsPendingSaveActionKey] ?: kSaveActionNone;
  const BOOL pendingRestart = [defaults boolForKey:kSettingsPendingRestartKey];

  if (![pendingAction isEqualToString:kSaveActionNone])
  {
    _isUpdatingDefaults = YES;
    [defaults setObject:kSaveActionNone forKey:kSettingsPendingSaveActionKey];
    [defaults setBool:NO forKey:kSettingsPendingRestartKey];
    _isUpdatingDefaults = NO;

    NSString* userDir = [RHFTVSaveSync userDirectoryPath];
    const BOOL isRestore = [pendingAction isEqualToString:kSaveActionRestore];
    const BOOL canRun = isRestore ? [RHFSaveUnlocker hasOriginalBackupInUserDir:userDir]
                                  : [RHFSaveUnlocker hasSaveFileInUserDir:userDir];
    if (!canRun)
    {
      NSString* errToast = isRestore ? @"尚未找到解锁前的原始存档备份"
                                     : @"尚未检测到有效存档，请先进入游戏标题画面创建存档后再解锁";
      [self publishDebugStatusToDefaults];
      [self showToast:errToast duration:4.0];
      return NO;
    }

    [self stopRuntimeSynchronously];
    BOOL modified = NO;
    NSString* toast = [self executeSaveAction:pendingAction inUserDir:userDir didModify:&modified];
    _isPausedByLifecycle.store(false);
    [self startRuntimeIfNeeded];
    [self publishDebugStatusToDefaults];
    if (toast.length > 0)
      [self showToast:toast duration:4.0];
    return YES;
  }

  if (pendingRestart)
  {
    _isUpdatingDefaults = YES;
    [defaults setBool:NO forKey:kSettingsPendingRestartKey];
    _isUpdatingDefaults = NO;

    [self restartRuntime];
    [self publishDebugStatusToDefaults];
    [self showToast:@"已重启游戏" duration:3.0];
    return YES;
  }

  [self publishDebugStatusToDefaults];
  return NO;
}

- (void)handleUserDefaultsDidChange:(NSNotification*)notification
{
  (void)notification;
  if (_isUpdatingDefaults)
    return;
  __weak RHFTVGameViewController* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    RHFTVGameViewController* strongSelf = weakSelf;
    if (!strongSelf || strongSelf->_isUpdatingDefaults)
      return;
    const BOOL isActive =
        ([UIApplication sharedApplication].applicationState == UIApplicationStateActive);
    [strongSelf applySystemSettingsIfNeededAllowingRestart:isActive];
  });
}

- (void)startRuntimeIfNeeded
{
  if (_bootStarted.exchange(true))
    return;

  [RHFTVSaveSync ensureDefaultConfigAndRestoreSaveIfNeeded];
  [self applyPendingColdLaunchSettingsIfNeeded];
  [[RHFAudioSessionManager sharedManager] configureForLowLatency];

  NSString* gameRoot = [RHFTVSaveSync bundledGameDataPath];
  if (!gameRoot)
  {
    [self showFatalError:@"安装包内未找到完整的 SOMJ01 GameData 资源，请使用 --bundle-game-data 重新打包。"];
    return;
  }

  const ModernGekkoModuleDesc* desc = staticrecomp_get_module();
  if (!desc)
  {
    [self showFatalError:@"内嵌静态重编译模块 (SOMJ01) 缺失。"];
    return;
  }

  moderngekko::RuntimeConfig config;
  config.game_root = gameRoot.UTF8String;
  config.user_directory = [RHFTVSaveSync userDirectoryPath].UTF8String;
  config.module = moderngekko::ModuleSource::AttachedDescriptor(desc);
  config.graphics.backend = "Metal";
  config.audio.backend = "CoreAudio";
  config.allow_interpreter = false;
  config.hash_assets = false;
  config.show_fps_in_title = false;
  config.enable_touch_input_overrider = true;
  config.native_render_surface = (__bridge void*)_metalView.metalLayer;
  config.native_render_scale = (float)_metalView.metalLayer.contentsScale;

  auto created = moderngekko::Runtime::Create(std::move(config));
  if (!created)
  {
    NSString* msg = [NSString stringWithUTF8String:created.error->message.c_str()];
    [self showFatalError:[NSString stringWithFormat:@"运行时初始化失败：%@", msg]];
    return;
  }

  _runtime = std::move(created.runtime);
  [_inputMixer attachRuntime:_runtime.get()];

  moderngekko::Runtime* rawRuntime = _runtime.get();
  __weak RHFTVGameViewController* weakSelf = self;
  _runtimeThread = std::thread([rawRuntime, weakSelf]() {
    pthread_setname_np("RHF.TVHostLoop");
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    const moderngekko::RuntimeRunResult res = rawRuntime->Run();
    if (res.error)
    {
      NSString* err = [NSString stringWithUTF8String:res.error->message.c_str()];
      dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf showFatalError:[NSString stringWithFormat:@"游戏运行异常：%@", err]];
      });
    }
  });
}

- (void)stopRuntimeSynchronously
{
  [self cancelPendingRemoteMenuPress];
  [_inputMixer clearAllTransientInputs];
  [_inputMixer attachRuntime:nullptr];

  if (_runtime)
    _runtime->RequestStop();
  if (_runtimeThread.joinable())
    _runtimeThread.join();
  _runtime.reset();
  _bootStarted.store(false);
  [RHFTVSaveSync backupSaveToUserDefaults];
}

- (void)restartRuntime
{
  [self stopRuntimeSynchronously];
  _isPausedByLifecycle.store(false);
  [self startRuntimeIfNeeded];
}

- (void)handleWillResignActive
{
  [self cancelPendingRemoteMenuPress];
  // Snapshot live FPS & debug status before pausing so tvOS Settings -> Apps displays fresh info.
  [self publishDebugStatusToDefaults];
  [_inputMixer clearAllTransientInputs];
  [UIApplication sharedApplication].idleTimerDisabled = NO;
  if (_runtime && !_isPausedByLifecycle.exchange(true))
  {
    _runtime->Pause();
    _runtime->WaitUntilPaused(400);
  }
  [RHFTVSaveSync backupSaveToUserDefaults];
}

- (void)handleDidEnterBackground
{
  if (_runtime)
  {
    _runtime->Pause();
    _runtime->WaitUntilPaused(500);
  }
  [RHFTVSaveSync backupSaveToUserDefaults];
  [self publishDebugStatusToDefaults];
}

- (void)handleDidBecomeActive
{
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [[RHFAudioSessionManager sharedManager] reactivateSession];

  const BOOL restartedBySettings = [self applySystemSettingsIfNeededAllowingRestart:YES];
  if (!restartedBySettings && _runtime && _isPausedByLifecycle.exchange(false))
  {
    _runtime->Resume();
    _runtime->NotifySurfaceResized();
  }
}

- (void)applicationWillTerminate:(NSNotification*)notification
{
  (void)notification;
  [self stopRuntimeSynchronously];
}

- (void)handleAudioPauseNotification
{
  if (_runtime)
    _runtime->Pause();
}

- (void)handleAudioResumeNotification
{
  if (_runtime && !_isPausedByLifecycle.load())
    _runtime->Resume();
}

- (void)showFatalError:(NSString*)message
{
  self.controllerUserInteractionEnabled = YES;
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"启动失败"
                                                                 message:message
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
  [self presentViewController:alert animated:YES completion:nil];
}

@end
