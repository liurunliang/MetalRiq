#import "RHFGameViewController.h"

#import "RHFAudioSessionManager.h"
#import "RHFDiscImporter.h"
#import "RHFGameControllerBridge.h"
#import "RHFMetalView.h"
#import "RHFRhythmInputMixer.h"
#import "RHFRhythmTouchView.h"
#import "RHFSaveUnlocker.h"

#include "moderngekko/module_abi.h"
#include "moderngekko/runtime.hpp"

#include <atomic>
#include <memory>
#include <pthread.h>
#include <thread>

extern "C" const ModernGekkoModuleDesc* staticrecomp_get_module(void);

namespace
{
NSString* const kPrefHapticsKey = @"rhf.hapticsEnabled";
NSString* const kPrefOpacityKey = @"rhf.overlayOpacity";
}  // namespace

@implementation RHFGameViewController
{
  RHFMetalView* _metalView;
  RHFRhythmTouchView* _touchView;
  UILabel* _bannerLabel;
  UILabel* _controllerToastLabel;
  uint64_t _controllerToastToken;
  RHFRhythmInputMixer* _inputMixer;
  RHFGameControllerBridge* _controllerBridge;

  std::unique_ptr<moderngekko::Runtime> _runtime;
  std::thread _runtimeThread;
  std::atomic<bool> _bootStarted;
  std::atomic<bool> _isPausedByLifecycle;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor blackColor];

  NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
  const BOOL haptics =
      ([defaults objectForKey:kPrefHapticsKey] != nil) ? [defaults boolForKey:kPrefHapticsKey] : YES;
  const CGFloat opacity = ([defaults objectForKey:kPrefOpacityKey] != nil)
                              ? [defaults doubleForKey:kPrefOpacityKey]
                              : 0.72;

  _inputMixer = [[RHFRhythmInputMixer alloc] init];

  _metalView = [[RHFMetalView alloc] initWithFrame:self.view.bounds];
  [self.view addSubview:_metalView];

  _touchView = [[RHFRhythmTouchView alloc] initWithFrame:self.view.bounds];
  _touchView.hapticsEnabled = haptics;
  _touchView.overlayOpacity = opacity;
  [self.view addSubview:_touchView];

  _bannerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
  _bannerLabel.backgroundColor = [[UIColor colorWithRed:0.85 green:0.45 blue:0.08 alpha:1.0]
      colorWithAlphaComponent:0.92];
  _bannerLabel.textColor = [UIColor whiteColor];
  _bannerLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
  _bannerLabel.textAlignment = NSTextAlignmentCenter;
  _bannerLabel.layer.cornerRadius = 10.0;
  _bannerLabel.layer.masksToBounds = YES;
  _bannerLabel.hidden = YES;
  _bannerLabel.userInteractionEnabled = NO;
  [self.view addSubview:_bannerLabel];

  _controllerToastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
  _controllerToastLabel.backgroundColor = [[UIColor colorWithWhite:0.08 alpha:1.0]
      colorWithAlphaComponent:0.86];
  _controllerToastLabel.textColor = [UIColor whiteColor];
  _controllerToastLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
  _controllerToastLabel.textAlignment = NSTextAlignmentCenter;
  _controllerToastLabel.layer.cornerRadius = 11.0;
  _controllerToastLabel.layer.masksToBounds = YES;
  _controllerToastLabel.layer.borderWidth = 1.0;
  _controllerToastLabel.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
  _controllerToastLabel.hidden = YES;
  _controllerToastLabel.alpha = 0.0;
  _controllerToastLabel.userInteractionEnabled = NO;
  [self.view addSubview:_controllerToastLabel];

  __weak RHFGameViewController* weakSelf = self;
  _metalView.onDrawableLayoutChanged = ^(CGSize pixelSize, CGFloat scale) {
    (void)pixelSize;
    (void)scale;
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf && strongSelf->_runtime)
      strongSelf->_runtime->NotifySurfaceResized();
  };

  _touchView.onTouchMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_inputMixer setTouchMask:mask];
  };

  _touchView.onSettingsButtonTapped = ^{
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf presentQuickSettings];
  };

  _controllerBridge = [[RHFGameControllerBridge alloc] init];
  _controllerBridge.onControllerMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_inputMixer setControllerMask:mask];
  };
  _controllerBridge.onConnectionChanged = ^(BOOL connected) {
    RHFGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    strongSelf->_touchView.physicalControllerConnected = connected;
    if (!connected)
      [strongSelf->_inputMixer clearControllerInputsImmediately];

    if (connected)
    {
      NSString* name = strongSelf->_controllerBridge.connectedControllerName ?: @"物理手柄";
      [strongSelf showControllerToast:[NSString stringWithFormat:@"已连接 1P 手柄：%@（控制 UI 已隐藏）", name]];
    }
    else
    {
      [strongSelf showControllerToast:@"1P 手柄已断开（已恢复触屏控制）"];
    }
  };
  [_controllerBridge startObserving];
  _touchView.physicalControllerConnected = _controllerBridge.hasConnectedController;

  NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
  [nc addObserver:self
         selector:@selector(handleAudioPauseNotification)
             name:RHFAudioSessionShouldPauseNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleAudioResumeNotification)
             name:RHFAudioSessionShouldResumeNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(updateBluetoothLatencyBanner)
             name:RHFAudioSessionRouteLatencyChangedNotification
           object:nil];

  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
  [self updateBluetoothLatencyBanner];
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [self setNeedsUpdateOfSupportedInterfaceOrientations];
  if (@available(iOS 26.0, *))
  {
    [self setNeedsUpdateOfPrefersInterfaceOrientationLocked];
  }
  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
  [self startRuntimeIfNeeded];
}

- (void)viewSafeAreaInsetsDidChange
{
  [super viewSafeAreaInsetsDidChange];
  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
}

- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator
{
  [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
  [coordinator
      animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [self updateAdaptiveLayoutForSize:size];
      }
                      completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                        (void)ctx;
                        [self updateAdaptiveLayoutForSize:self.view.bounds.size];
                        if (@available(iOS 26.0, *))
                        {
                          [self setNeedsUpdateOfPrefersInterfaceOrientationLocked];
                        }
                        if (self->_runtime)
                          self->_runtime->NotifySurfaceResized();
                      }];
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [_controllerBridge stopObserving];
  [self stopRuntimeSynchronously];
}

// Landscape-only centered 16:9 Metal canvas with translucent touch overlay inside safe area.
- (void)updateAdaptiveLayoutForSize:(CGSize)size
{
  if (size.width < 10.0 || size.height < 10.0)
    return;

  const UIEdgeInsets safe = self.view.safeAreaInsets;
  const CGRect bounds = CGRectMake(0, 0, size.width, size.height);
  const CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);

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
  _touchView.frame = bounds;

  const CGFloat bannerW = MIN(340.0, safeRect.size.width - 96.0);
  _bannerLabel.frame = CGRectMake(safeRect.origin.x + (safeRect.size.width - bannerW) * 0.5,
                                  safeRect.origin.y + 8.0, bannerW, 26.0);

  const CGFloat toastW = MIN(360.0, safeRect.size.width - 48.0);
  _controllerToastLabel.frame =
      CGRectMake(safeRect.origin.x + (safeRect.size.width - toastW) * 0.5,
                 CGRectGetMaxY(safeRect) - 36.0, toastW, 28.0);
}

- (void)startRuntimeIfNeeded
{
  if (_bootStarted.exchange(true))
    return;

  [RHFDiscImporter ensureDefaultWiimoteConfig];
  [[RHFAudioSessionManager sharedManager] configureForLowLatency];

  const ModernGekkoModuleDesc* desc = staticrecomp_get_module();
  if (!desc)
  {
    [self showFatalError:@"内嵌静态重编译模块 (SOMJ01) 缺失。"];
    return;
  }

  NSString* gameRootPath = [RHFDiscImporter activeGameDataPath];
  if (!gameRootPath)
  {
    [self showFatalError:@"未找到有效的 SOMJ01 游戏数据目录。"];
    return;
  }

  moderngekko::RuntimeConfig config;
  config.game_root = gameRootPath.UTF8String;
  config.user_directory = [RHFDiscImporter userDirectoryPath].UTF8String;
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

  // Run ModernGekko::Runtime on a dedicated user-interactive background thread so UIKit main thread
  // remains 100% responsive for raw touchesBegan / touchesEnded and iPhone Duo layout transitions.
  moderngekko::Runtime* rawRuntime = _runtime.get();
  __weak RHFGameViewController* weakSelf = self;
  _runtimeThread = std::thread([rawRuntime, weakSelf]() {
    pthread_setname_np("RHF.HostLoop");
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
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
  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];
  [_inputMixer attachRuntime:nullptr];

  if (_runtime)
    _runtime->RequestStop();
  if (_runtimeThread.joinable())
    _runtimeThread.join();
  _runtime.reset();
  _bootStarted.store(false);
}

- (void)handleWillResignActive
{
  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];
  [UIApplication sharedApplication].idleTimerDisabled = NO;
  if (_runtime && !_isPausedByLifecycle.exchange(true))
  {
    _runtime->Pause();
    _runtime->WaitUntilPaused(400);
  }
}

- (void)handleDidEnterBackground
{
  if (_runtime)
  {
    _runtime->Pause();
    _runtime->WaitUntilPaused(500);
  }
}

- (void)handleDidBecomeActive
{
  [UIApplication sharedApplication].idleTimerDisabled = YES;
  [[RHFAudioSessionManager sharedManager] reactivateSession];
  [self updateBluetoothLatencyBanner];
  if (_runtime && _isPausedByLifecycle.exchange(false))
  {
    _runtime->Resume();
    _runtime->NotifySurfaceResized();
  }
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

- (void)updateBluetoothLatencyBanner
{
  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  if (audio.isHighLatencyBluetoothRoute)
  {
    _bannerLabel.text = [NSString
        stringWithFormat:@"音频输出高延迟 (%.0f ms)，建议使用扬声器或有线耳机",
                         audio.currentOutputLatencyMs];
    _bannerLabel.hidden = NO;
  }
  else
  {
    _bannerLabel.hidden = YES;
  }
}

- (void)showControllerToast:(NSString*)text
{
  const uint64_t token = ++_controllerToastToken;
  _controllerToastLabel.text = text;
  _controllerToastLabel.hidden = NO;
  [UIView animateWithDuration:0.18
                   animations:^{
                     self->_controllerToastLabel.alpha = 1.0;
                   }];

  __weak RHFGameViewController* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   RHFGameViewController* strongSelf = weakSelf;
                   if (!strongSelf || strongSelf->_controllerToastToken != token)
                     return;
                   [UIView animateWithDuration:0.25
                       animations:^{
                         strongSelf->_controllerToastLabel.alpha = 0.0;
                       }
                       completion:^(BOOL finished) {
                         (void)finished;
                         if (strongSelf->_controllerToastToken == token)
                           strongSelf->_controllerToastLabel.hidden = YES;
                       }];
                 });
}

- (void)presentQuickSettings
{
  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];

  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  const double fps = _runtime ? _runtime->GetCurrentFPS() : 0.0;
  NSString* dataSource =
      [RHFDiscImporter isUsingBundledGameData] ? @"内置资源 (SOMJ01)" : @"沙盒导入 (SOMJ01)";
  NSString* controllerStatus =
      _controllerBridge.hasConnectedController
          ? [NSString stringWithFormat:@"%@（1P · 控制 UI 已隐藏）",
                                       _controllerBridge.connectedControllerName ?: @"物理手柄"]
          : @"未连接（触屏模式）";
  NSString* msg = [NSString stringWithFormat:@"帧率：%.1f FPS\n资源：%@\n手柄：%@\n音频：%@", fps,
                                             dataSource, controllerStatus,
                                             audio.currentRouteSummary];

  UIAlertController* sheet =
      [UIAlertController alertControllerWithTitle:@"节奏天国 · 快捷设置"
                                          message:msg
                                   preferredStyle:UIAlertControllerStyleActionSheet];

  NSString* hapticTitle =
      _touchView.hapticsEnabled ? @"触觉震动反馈：已开启" : @"触觉震动反馈：已关闭";
  [sheet addAction:[UIAlertAction
                       actionWithTitle:hapticTitle
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 self->_touchView.hapticsEnabled = !self->_touchView.hapticsEnabled;
                                 [[NSUserDefaults standardUserDefaults]
                                     setBool:self->_touchView.hapticsEnabled
                                      forKey:kPrefHapticsKey];
                               }]];

  NSString* opacityTitle =
      [NSString stringWithFormat:@"覆盖层透明度：%.0f%% (点击切换)", _touchView.overlayOpacity * 100.0];
  [sheet addAction:[UIAlertAction
                       actionWithTitle:opacityTitle
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 CGFloat next = self->_touchView.overlayOpacity - 0.22;
                                 if (next < 0.28)
                                   next = 0.92;
                                 self->_touchView.overlayOpacity = next;
                                 [[NSUserDefaults standardUserDefaults] setDouble:next
                                                                           forKey:kPrefOpacityKey];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"关卡解锁 / 存档管理"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self presentSaveUnlockMenu];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"重新导入游戏镜像 (BYOD)"
                                 style:UIAlertActionStyleDestructive
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self.delegate gameViewControllerDidRequestReimport:self];
                               }]];

  [sheet addAction:[UIAlertAction actionWithTitle:@"返回游戏"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

  if (sheet.popoverPresentationController)
  {
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(self.view.bounds.size.width - 44.0, self.view.safeAreaInsets.top + 24.0, 20, 20);
  }
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentSaveUnlockMenu
{
  NSString* userDir = [RHFDiscImporter userDirectoryPath];
  NSString* status = [RHFSaveUnlocker statusSummaryForUserDir:userDir];
  NSString* msg = [NSString
      stringWithFormat:@"%@\n\n首次修改会自动备份原存档；应用后游戏将短暂重启以重新加载存档。", status];

  UIAlertController* sheet =
      [UIAlertController alertControllerWithTitle:@"关卡解锁 / 存档管理"
                                          message:msg
                                   preferredStyle:UIAlertControllerStyleActionSheet];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"解锁全关卡游玩（50 主线 + 8 双人，不刷奖牌）"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self applySaveUnlockMode:RHFUnlockModeStagesOnly];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"解锁全关卡 + 全奖牌（含玩具/无尽/GBA）"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self applySaveUnlockMode:RHFUnlockModeAllMedals];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"100% 全要素全完美（含音乐与读物）"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self applySaveUnlockMode:RHFUnlockModeAllPerfect];
                               }]];

  if ([RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
  {
    [sheet addAction:[UIAlertAction
                         actionWithTitle:@"恢复解锁前的原始存档"
                                   style:UIAlertActionStyleDestructive
                                 handler:^(UIAlertAction* a) {
                                   (void)a;
                                   [self applySaveRestore];
                                 }]];
  }

  [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

  if (sheet.popoverPresentationController)
  {
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(self.view.bounds.size.width - 44.0, self.view.safeAreaInsets.top + 24.0, 20, 20);
  }
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)applySaveUnlockMode:(RHFUnlockMode)mode
{
  NSString* userDir = [RHFDiscImporter userDirectoryPath];
  if (![RHFSaveUnlocker hasSaveFileInUserDir:userDir])
  {
    [self showSimpleAlertWithTitle:@"尚未创建存档"
                           message:@"请先进入游戏标题画面让游戏自动创建一次存档，然后再点击解锁。"];
    return;
  }

  [self stopRuntimeSynchronously];

  NSError* err = nil;
  const BOOL ok = [RHFSaveUnlocker unlockSaveInUserDir:userDir mode:mode error:&err];

  _isPausedByLifecycle.store(false);
  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
  [self startRuntimeIfNeeded];

  if (!ok)
  {
    [self showSimpleAlertWithTitle:@"解锁失败"
                           message:err.localizedDescription ?: @"无法修改存档文件。"];
  }
}

- (void)applySaveRestore
{
  NSString* userDir = [RHFDiscImporter userDirectoryPath];
  if (![RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
  {
    [self showSimpleAlertWithTitle:@"没有可恢复的备份"
                           message:@"尚未找到解锁前的原始存档备份。"];
    return;
  }

  [self stopRuntimeSynchronously];

  NSError* err = nil;
  const BOOL ok = [RHFSaveUnlocker restoreBackupInUserDir:userDir error:&err];

  _isPausedByLifecycle.store(false);
  [self updateAdaptiveLayoutForSize:self.view.bounds.size];
  [self startRuntimeIfNeeded];

  if (!ok)
  {
    [self showSimpleAlertWithTitle:@"恢复失败"
                           message:err.localizedDescription ?: @"无法恢复原始存档。"];
  }
}

- (void)showSimpleAlertWithTitle:(NSString*)title message:(NSString*)message
{
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:title
                                                                 message:message
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                            style:UIAlertActionStyleDefault
                                          handler:nil]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)showFatalError:(NSString*)message
{
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"启动失败"
                                                                 message:message
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"重新导入镜像"
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction* a) {
                                            (void)a;
                                            [self.delegate gameViewControllerDidRequestReimport:self];
                                          }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
  return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation
{
  return UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersInterfaceOrientationLocked
{
  UIWindowScene* windowScene = self.viewIfLoaded.window.windowScene;
  if (!windowScene)
    return NO;
  return UIInterfaceOrientationIsLandscape(windowScene.effectiveGeometry.interfaceOrientation);
}

- (BOOL)prefersStatusBarHidden
{
  return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden
{
  return YES;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures
{
  // Prevent accidental swipe-up / edge gestures during fast rhythm tapping.
  return UIRectEdgeAll;
}

@end
