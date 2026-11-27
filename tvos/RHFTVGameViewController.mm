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
  std::atomic<bool> _settingsVisible;
  std::atomic<bool> _homeWasPressed;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor blackColor];
  // Intercept controller & Siri Remote Menu presses during gameplay so pausing doesn't exit to tvOS Home.
  self.controllerUserInteractionEnabled = NO;

  _inputMixer = [[RHFRhythmInputMixer alloc] init];

  _metalView = [[RHFMetalView alloc] initWithFrame:self.view.bounds];
  [self.view addSubview:_metalView];

  _toastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
  _toastLabel.backgroundColor = [[UIColor colorWithWhite:0.08 alpha:0.88] colorWithAlphaComponent:0.88];
  _toastLabel.textColor = [UIColor whiteColor];
  _toastLabel.font = [UIFont systemFontOfSize:26.0 weight:UIFontWeightSemibold];
  _toastLabel.textAlignment = NSTextAlignmentCenter;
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
  _hintBanner.text = @"请连接 Xbox / PS5 / Switch 蓝牙手柄开始游玩 · 按遥控器 播放/暂停 或 Menu 键打开设置";
  [self.view addSubview:_hintBanner];

  // Siri Remote Play/Pause & Menu open the tvOS Quick Settings & Save Unlocker sheet.
  UITapGestureRecognizer* playPauseTap =
      [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMenuTrigger)];
  playPauseTap.allowedPressTypes = @[ @(UIPressTypePlayPause) ];
  [self.view addGestureRecognizer:playPauseTap];

  UITapGestureRecognizer* menuTap =
      [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMenuTrigger)];
  menuTap.allowedPressTypes = @[ @(UIPressTypeMenu) ];
  [self.view addGestureRecognizer:menuTap];

  __weak RHFTVGameViewController* weakSelf = self;
  _metalView.onDrawableLayoutChanged = ^(CGSize pixelSize, CGFloat scale) {
    (void)pixelSize;
    (void)scale;
    RHFTVGameViewController* strongSelf = weakSelf;
    if (strongSelf && strongSelf->_runtime)
      strongSelf->_runtime->NotifySurfaceResized();
  };

  _controllerBridge = [[RHFGameControllerBridge alloc] init];
  _controllerBridge.onControllerMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFTVGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    const bool homeNow = (mask & RHFWiiButtonHome) != 0;
    const bool homePrev = strongSelf->_homeWasPressed.exchange(homeNow, std::memory_order_relaxed);
    // Use gamepad Home button to open tvOS Quick Settings (do not forward Home into Wii menu).
    if (homeNow && !homePrev)
    {
      dispatch_async(dispatch_get_main_queue(), ^{
        [strongSelf handleMenuTrigger];
      });
    }
    if (!strongSelf->_settingsVisible.load(std::memory_order_relaxed))
      [strongSelf->_inputMixer setControllerMask:(mask & ~RHFWiiButtonHome)];
  };

  _controllerBridge.onConnectionChanged = ^(BOOL connected) {
    RHFTVGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    [strongSelf refreshControllerHint];
    if (connected)
    {
      NSString* name = strongSelf->_controllerBridge.connectedControllerName ?: @"蓝牙手柄";
      [strongSelf showToast:[NSString stringWithFormat:@"已连接：%@（L2/R2 一键 A+B）", name]];
    }
    else
    {
      [strongSelf showToast:@"手柄已断开连接"];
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

  [self layoutViewsForSize:self.view.bounds.size];
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [self layoutViewsForSize:self.view.bounds.size];
  [self startRuntimeIfNeeded];
  [self checkAudioLatencyToast];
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

  const CGFloat toastW = MIN(920.0, size.width - 160.0);
  _toastLabel.frame = CGRectMake((size.width - toastW) * 0.5, 48.0, toastW, 60.0);

  const CGFloat hintW = MIN(1180.0, size.width - 160.0);
  _hintBanner.frame = CGRectMake((size.width - hintW) * 0.5, size.height - 104.0, hintW, 56.0);
}

- (void)refreshControllerHint
{
  _hintBanner.hidden = _controllerBridge.hasConnectedController;
}

- (void)showToast:(NSString*)text
{
  _toastLabel.text = text;
  _toastLabel.alpha = 1.0;
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeOutToast) object:nil];
  [self performSelector:@selector(fadeOutToast) withObject:nil afterDelay:3.5];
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
  if (audio.isHighLatencyBluetoothRoute)
  {
    [self showToast:[NSString stringWithFormat:@"当前音频输出延迟较高 (%.0f ms)，建议开启电视游戏模式",
                                               audio.currentOutputLatencyMs]];
  }
}

- (void)startRuntimeIfNeeded
{
  if (_bootStarted.exchange(true))
    return;

  [RHFTVSaveSync ensureDefaultConfigAndRestoreSaveIfNeeded];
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
}

- (void)handleDidBecomeActive
{
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [[RHFAudioSessionManager sharedManager] reactivateSession];
  if (_runtime && _isPausedByLifecycle.exchange(false) && !_settingsVisible.load())
  {
    _runtime->Resume();
    _runtime->NotifySurfaceResized();
  }
}

- (void)applicationWillTerminate:(NSNotification*)notification
{
  [self stopRuntimeSynchronously];
}

- (void)handleAudioPauseNotification
{
  if (_runtime)
    _runtime->Pause();
}

- (void)handleAudioResumeNotification
{
  if (_runtime && !_isPausedByLifecycle.load() && !_settingsVisible.load())
    _runtime->Resume();
}

- (void)handleMenuTrigger
{
  if (self.presentedViewController != nil)
    return;
  if (_settingsVisible.exchange(true))
    return;

  [_inputMixer clearAllTransientInputs];
  if (_runtime)
    _runtime->Pause();
  [RHFTVSaveSync backupSaveToUserDefaults];

  // Re-enable tvOS focus engine so Siri Remote & gamepad D-pad navigate the menu cleanly.
  self.controllerUserInteractionEnabled = YES;

  NSString* userDir = [RHFTVSaveSync userDirectoryPath];
  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  const double fps = _runtime ? _runtime->GetCurrentFPS() : 0.0;
  NSString* controllerDesc =
      _controllerBridge.hasConnectedController
          ? (_controllerBridge.connectedControllerName ?: @"已连接蓝牙手柄")
          : @"未连接蓝牙手柄";
  NSString* saveSummary = [RHFSaveUnlocker statusSummaryForUserDir:userDir];

  NSString* msg = [NSString
      stringWithFormat:@"帧率：%.1f FPS\n手柄：%@\n音频：%@\n存档：%@",
                       fps, controllerDesc, audio.currentRouteSummary, saveSummary];

  UIAlertController* menu =
      [UIAlertController alertControllerWithTitle:@"みんなのリズム天国 · Apple TV"
                                          message:msg
                                   preferredStyle:UIAlertControllerStyleAlert];

  auto closeMenuAndResume = ^{
    self->_settingsVisible.store(false);
    self.controllerUserInteractionEnabled = NO;
    if (self->_runtime && !self->_isPausedByLifecycle.load())
      self->_runtime->Resume();
  };

  [menu addAction:[UIAlertAction actionWithTitle:@"返回游戏"
                                           style:UIAlertActionStyleCancel
                                         handler:^(UIAlertAction* a) {
                                           (void)a;
                                           closeMenuAndResume();
                                         }]];

  [menu addAction:[UIAlertAction
                      actionWithTitle:@"解锁全关卡 (50 1P + 8 2P，保留 0 金牌)"
                                style:UIAlertActionStyleDefault
                              handler:^(UIAlertAction* a) {
                                (void)a;
                                [self performSaveUnlock:RHFUnlockModeStagesOnly];
                              }]];

  [menu addAction:[UIAlertAction actionWithTitle:@"解锁全金牌 (含玩具 / 无尽 / GBA)"
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction* a) {
                                           (void)a;
                                           [self performSaveUnlock:RHFUnlockModeAllMedals];
                                         }]];

  [menu addAction:[UIAlertAction actionWithTitle:@"解锁 100% 全完美"
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction* a) {
                                           (void)a;
                                           [self performSaveUnlock:RHFUnlockModeAllPerfect];
                                         }]];

  if ([RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
  {
    [menu addAction:[UIAlertAction actionWithTitle:@"恢复原始存档备份"
                                             style:UIAlertActionStyleDestructive
                                           handler:^(UIAlertAction* a) {
                                             (void)a;
                                             [self performSaveRestore];
                                           }]];
  }

  [menu addAction:[UIAlertAction actionWithTitle:@"重启游戏"
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction* a) {
                                           (void)a;
                                           self->_settingsVisible.store(false);
                                           self.controllerUserInteractionEnabled = NO;
                                           [self restartRuntime];
                                         }]];

  [self presentViewController:menu animated:YES completion:nil];
}

- (void)performSaveUnlock:(RHFUnlockMode)mode
{
  NSString* userDir = [RHFTVSaveSync userDirectoryPath];
  if (![RHFSaveUnlocker hasSaveFileInUserDir:userDir])
  {
    _settingsVisible.store(false);
    self.controllerUserInteractionEnabled = NO;
    if (_runtime && !_isPausedByLifecycle.load())
      _runtime->Resume();
    [self showToast:@"尚未检测到有效存档，请先进入游戏标题画面创建存档后再解锁"];
    return;
  }

  [self stopRuntimeSynchronously];

  NSError* err = nil;
  const BOOL ok = [RHFSaveUnlocker unlockSaveInUserDir:userDir mode:mode error:&err];
  if (ok)
    [RHFTVSaveSync backupSaveToUserDefaults];

  _settingsVisible.store(false);
  _isPausedByLifecycle.store(false);
  self.controllerUserInteractionEnabled = NO;
  [self startRuntimeIfNeeded];

  if (ok)
    [self showToast:@"存档已解锁并重新加载！"];
  else
    [self showToast:err.localizedDescription ?: @"存档解锁失败，请先进入标题画面创建存档"];
}

- (void)performSaveRestore
{
  NSString* userDir = [RHFTVSaveSync userDirectoryPath];
  if (![RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
  {
    _settingsVisible.store(false);
    self.controllerUserInteractionEnabled = NO;
    if (_runtime && !_isPausedByLifecycle.load())
      _runtime->Resume();
    [self showToast:@"尚未找到解锁前的原始存档备份"];
    return;
  }

  [self stopRuntimeSynchronously];

  NSError* err = nil;
  const BOOL ok = [RHFSaveUnlocker restoreBackupInUserDir:userDir error:&err];
  if (ok)
    [RHFTVSaveSync backupSaveToUserDefaults];

  _settingsVisible.store(false);
  _isPausedByLifecycle.store(false);
  self.controllerUserInteractionEnabled = NO;
  [self startRuntimeIfNeeded];

  if (ok)
    [self showToast:@"已恢复原始存档备份并重新加载！"];
  else
    [self showToast:err.localizedDescription ?: @"恢复备份失败"];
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
