#import "RHFGameViewController.h"

#import "RHFAmbientGlowView.h"
#import "RHFAudioSessionManager.h"
#import "RHFDiscImporter.h"
#import "RHFGameControllerBridge.h"
#import "RHFMetalView.h"
#import "RHFRhythmInputMixer.h"
#import "RHFRhythmTouchView.h"
#import "RHFSaveUnlocker.h"
#import "RHFSceneTouchClassifier.h"

#include "moderngekko/module_abi.h"
#include "moderngekko/runtime.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <memory>
#include <pthread.h>
#include <thread>

extern "C" const ModernGekkoModuleDesc* staticrecomp_get_module(void);

namespace
{
NSString* const kPrefHapticsKey = @"rhf.hapticsEnabled";
NSString* const kPrefOpacityKey = @"rhf.overlayOpacity";
NSString* const kPrefLayoutStyleKey = @"rhf.touchLayoutStyle";
NSString* const kPrefAmbientGlowKey = @"rhf.ambientGlowEnabled";
NSString* const kPrefVoicePlayKey = @"rhf.voicePlayEnabled";
NSString* const kPrefVoiceSensitivityKey = @"rhf.voicePlaySensitivity";
NSString* const kPrefVoiceDelayHintShownKey = @"rhf.voiceDelayHintShown";

constexpr int kVoiceSensitivityLow = 0;
constexpr int kVoiceSensitivityMedium = 1;
constexpr int kVoiceSensitivityHigh = 2;

struct VoiceThreshold
{
  float floorLevel;
  float ratio;
  NSString* label;
};

VoiceThreshold ThresholdForSensitivity(int level)
{
  switch (level)
  {
  case kVoiceSensitivityLow:
    return {0.18f, 6.0f, @"低"};
  case kVoiceSensitivityHigh:
    return {0.05f, 4.0f, @"高"};
  default:
    return {0.10f, 5.0f, @"中"};
  }
}

struct VoiceDetectorState
{
  std::atomic<bool> armed{false};
  std::atomic<float> floorLevel{0.10f};
  std::atomic<float> ratio{5.0f};
  float runningAverage = 0.0f;
  double quietSeconds = 1.0;
  __unsafe_unretained RHFRhythmInputMixer* mixer = nil;
};

void RHFVoiceInputCallback(const float* samples, std::uint32_t frames, int sample_rate,
                           void* user_data)
{
  auto* state = static_cast<VoiceDetectorState*>(user_data);
  if (!state || !samples || frames == 0 || sample_rate <= 0)
    return;

  const float floorLevel = state->floorLevel.load(std::memory_order_relaxed);
  const float ratio = state->ratio.load(std::memory_order_relaxed);
  const double invRate = 1.0 / static_cast<double>(sample_rate);

  for (std::uint32_t start = 0; start < frames; start += 32)
  {
    const std::uint32_t end = std::min(frames, start + 32);
    float peak = 0.0f;
    for (std::uint32_t i = start; i < end; ++i)
      peak = std::max(peak, std::fabs(samples[i]));

    state->quietSeconds += static_cast<double>(end - start) * invRate;
    if (peak > floorLevel && peak > state->runningAverage * ratio + 0.01f &&
        state->quietSeconds > 0.095)
    {
      state->quietSeconds = 0.0;
      if (state->armed.load(std::memory_order_relaxed) && state->mixer)
        [state->mixer pulseButtons:RHFWiiButtonA durationMs:24 forPort:0];
    }
    state->runningAverage += (peak - state->runningAverage) * 0.005f;
  }
}

void RHFAmbientGridCallbackBridge(const std::uint8_t* rgba, std::uint32_t width,
                                  std::uint32_t height, void* user_data)
{
  RHFAmbientGlowView* glowView = (__bridge RHFAmbientGlowView*)user_data;
  if (glowView)
    [glowView updateWithRGBA16x9:rgba width:width height:height];
}

void RHFDiscFileReadCallbackBridge(const char* path, void* user_data);
void RHFCpuFrameCallbackBridge(moderngekko::Runtime::GuestMemoryReadFn read_fn,
                               moderngekko::Runtime::GuestMemoryWriteFn write_fn,
                               void* memory_ctx, void* user_data);
}  // namespace

@interface RHFGameViewController ()
- (void)handleDiscFileReadPath:(const char*)path;
- (void)handleCpuFrameWithRead:(RHFGuestMemoryReadFn)readFn
                         write:(RHFGuestMemoryWriteFn)writeFn
                 memoryContext:(void*)memoryCtx;
@end

namespace
{
void RHFDiscFileReadCallbackBridge(const char* path, void* user_data)
{
  RHFGameViewController* vc = (__bridge RHFGameViewController*)user_data;
  if (vc)
    [vc handleDiscFileReadPath:path];
}

void RHFCpuFrameCallbackBridge(moderngekko::Runtime::GuestMemoryReadFn read_fn,
                               moderngekko::Runtime::GuestMemoryWriteFn write_fn,
                               void* memory_ctx, void* user_data)
{
  RHFGameViewController* vc = (__bridge RHFGameViewController*)user_data;
  if (vc)
    [vc handleCpuFrameWithRead:read_fn write:write_fn memoryContext:memory_ctx];
}
}  // namespace

@implementation RHFGameViewController
{
  RHFAmbientGlowView* _ambientGlowView;
  RHFMetalView* _metalView;
  RHFRhythmTouchView* _touchView;
  UILabel* _bannerLabel;
  UILabel* _controllerToastLabel;
  uint64_t _controllerToastToken;
  uint64_t _loadingClearToken;
  RHFRhythmInputMixer* _inputMixer;
  RHFGameControllerBridge* _controllerBridge;
  RHFSceneTouchClassifier* _sceneClassifier;

  BOOL _voicePlayEnabled;
  int _voiceSensitivity;
  BOOL _settingsPresented;
  VoiceDetectorState _voiceState;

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
  const RHFControlLayoutStyle layoutStyle =
      ([defaults objectForKey:kPrefLayoutStyleKey] != nil)
          ? static_cast<RHFControlLayoutStyle>([defaults integerForKey:kPrefLayoutStyleKey])
          : RHFControlLayoutStyleTouchable;
  const BOOL ambientGlow = ([defaults objectForKey:kPrefAmbientGlowKey] != nil)
                               ? [defaults boolForKey:kPrefAmbientGlowKey]
                               : YES;
  _voicePlayEnabled = ([defaults objectForKey:kPrefVoicePlayKey] != nil)
                          ? [defaults boolForKey:kPrefVoicePlayKey]
                          : NO;
  _voiceSensitivity = ([defaults objectForKey:kPrefVoiceSensitivityKey] != nil)
                          ? static_cast<int>([defaults integerForKey:kPrefVoiceSensitivityKey])
                          : kVoiceSensitivityMedium;
  _settingsPresented = NO;

  _inputMixer = [[RHFRhythmInputMixer alloc] init];
  _sceneClassifier = [[RHFSceneTouchClassifier alloc] init];

  _voiceState.mixer = _inputMixer;
  [self syncVoiceThresholdAtomics];

  _ambientGlowView = [[RHFAmbientGlowView alloc] initWithFrame:self.view.bounds];
  _ambientGlowView.glowEnabled = ambientGlow;
  [self.view addSubview:_ambientGlowView];

  _metalView = [[RHFMetalView alloc] initWithFrame:self.view.bounds];
  [self.view addSubview:_metalView];

  _touchView = [[RHFRhythmTouchView alloc] initWithFrame:self.view.bounds];
  _touchView.layoutStyle = layoutStyle;
  _touchView.hapticsEnabled = haptics;
  _touchView.overlayOpacity = opacity;
  _touchView.sceneDescriptor = _sceneClassifier.currentDescriptor;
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
    {
      [strongSelf->_inputMixer setTouchMask:mask forPort:0];
      [strongSelf refreshVoicePlayArmedState];
    }
  };

  _touchView.onSecondaryTouchMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_inputMixer setTouchMask:mask forPort:1];
  };

  _touchView.onDirectMenuTap = ^(double normX, double normY) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_sceneClassifier enqueueDirectMenuTapNormalizedX:normX normalizedY:normY];
  };

  _touchView.onDirectMenuPan = ^(double deltaNormX, double deltaNormY, BOOL ended) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_sceneClassifier enqueueDirectMenuPanDeltaX:deltaNormX
                                                        deltaY:deltaNormY
                                                         ended:ended];
  };

  _touchView.onPulseButtonsRequested = ^(RHFWiiButtonMask mask, uint32_t durationMs, int port) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
    {
      [strongSelf->_inputMixer pulseButtons:mask durationMs:durationMs forPort:port];
      [strongSelf refreshVoicePlayArmedState];
    }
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
      [strongSelf->_inputMixer setControllerMask:mask forPort:0];
  };
  _controllerBridge.onSecondaryControllerMaskChanged = ^(RHFWiiButtonMask mask) {
    RHFGameViewController* strongSelf = weakSelf;
    if (strongSelf)
      [strongSelf->_inputMixer setControllerMask:mask forPort:1];
  };
  _controllerBridge.onConnectionChanged = ^(BOOL connected) {
    RHFGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    const NSInteger count = strongSelf->_controllerBridge.connectedControllerCount;
    strongSelf->_touchView.connectedControllerCount = count;
    if (!connected)
      [strongSelf->_inputMixer clearControllerInputsImmediately];
    else if (count < 2)
      [strongSelf->_inputMixer clearControllerInputsImmediatelyForPort:1];

    if (count >= 2)
    {
      NSString* p1 = strongSelf->_controllerBridge.connectedControllerName ?: @"1P 手柄";
      NSString* p2 = strongSelf->_controllerBridge.secondaryControllerName ?: @"2P 手柄";
      [strongSelf showControllerToast:
                      [NSString stringWithFormat:@"已连接双人手柄：%@ / %@（触控已隐藏）", p1, p2]];
    }
    else if (connected)
    {
      NSString* name = strongSelf->_controllerBridge.connectedControllerName ?: @"物理手柄";
      [strongSelf showControllerToast:
                      [NSString stringWithFormat:@"已连接 1P 手柄：%@（1P 触控已隐藏）", name]];
    }
    else
    {
      [strongSelf showControllerToast:@"手柄已断开（已恢复触屏控制）"];
    }
  };
  [_controllerBridge startObserving];
  _touchView.connectedControllerCount = _controllerBridge.connectedControllerCount;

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

#pragma mark - Scene Classifier & Voice Play Helpers

- (void)handleDiscFileReadPath:(const char*)path
{
  RHFSceneTouchDescriptor updated{};
  if (![_sceneClassifier feedDiscPath:path outDescriptor:&updated])
    return;

  __weak RHFGameViewController* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    RHFGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    strongSelf->_touchView.sceneDescriptor = updated;
    [strongSelf refreshVoicePlayArmedState];

    if (updated.isTransitionLoading)
    {
      const uint64_t token = ++strongSelf->_loadingClearToken;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(450 * NSEC_PER_MSEC)),
                     dispatch_get_main_queue(), ^{
                       RHFGameViewController* inner = weakSelf;
                       if (!inner || inner->_loadingClearToken != token)
                         return;
                       RHFSceneTouchDescriptor settled{};
                       if ([inner->_sceneClassifier clearTransitionLoadingOutDescriptor:&settled])
                       {
                         inner->_touchView.sceneDescriptor = settled;
                         [inner refreshVoicePlayArmedState];
                       }
                     });
    }
  });
}

- (void)handleCpuFrameWithRead:(RHFGuestMemoryReadFn)readFn
                         write:(RHFGuestMemoryWriteFn)writeFn
                 memoryContext:(void*)memoryCtx
{
  RHFSceneTouchDescriptor updated{};
  if (![_sceneClassifier processCpuFrameWithRead:readFn
                                           write:writeFn
                                   memoryContext:memoryCtx
                                      inputMixer:_inputMixer
                                   outDescriptor:&updated])
  {
    return;
  }

  __weak RHFGameViewController* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    RHFGameViewController* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    strongSelf->_touchView.sceneDescriptor = updated;
    [strongSelf refreshVoicePlayArmedState];
  });
}

- (void)syncVoiceThresholdAtomics
{
  const VoiceThreshold t = ThresholdForSensitivity(_voiceSensitivity);
  _voiceState.floorLevel.store(t.floorLevel, std::memory_order_relaxed);
  _voiceState.ratio.store(t.ratio, std::memory_order_relaxed);
}

- (void)refreshVoicePlayArmedState
{
  const RHFSceneTouchDescriptor desc = _touchView.sceneDescriptor;
  const bool armed = _voicePlayEnabled && (desc.mode == RHFSceneTouchModeGameplay1P) &&
                     !_isPausedByLifecycle.load(std::memory_order_relaxed) &&
                     !_touchView.isPauseMenuTouchActive && !_settingsPresented;
  _voiceState.armed.store(armed, std::memory_order_relaxed);
}

- (void)syncAmbientCallbackWithRuntime
{
  if (!_runtime)
    return;
  if (_ambientGlowView.glowEnabled)
  {
    _runtime->SetAmbientGridCallback(&RHFAmbientGridCallbackBridge,
                                     (__bridge void*)_ambientGlowView);
  }
  else
  {
    _runtime->SetAmbientGridCallback(nullptr, nullptr);
  }
}

- (void)applyVoicePlayEnabled:(BOOL)enabled showHintIfFirstTime:(BOOL)showHint
{
  _voicePlayEnabled = enabled;
  [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kPrefVoicePlayKey];

  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  audio.voicePlayEnabled = enabled;

  if (enabled)
  {
    _voiceState.runningAverage = 0.0f;
    _voiceState.quietSeconds = 1.0;
    [self syncVoiceThresholdAtomics];
    moderngekko::Runtime::SetVoiceInputConfig(true, &RHFVoiceInputCallback, &_voiceState);
    if (showHint)
    {
      NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
      if (![defaults boolForKey:kPrefVoiceDelayHintShownKey])
      {
        [defaults setBool:YES forKey:kPrefVoiceDelayHintShownKey];
        [self showSimpleAlertWithTitle:@"声音游玩已开启"
                               message:@"在单人节奏关卡中，拍手或轻敲桌面将触发按键 A（已启用硬件回声消除，菜单与双人关卡中自动暂停）。\n\n佩戴有线耳机或在安静环境下识别最准确；若感觉略慢，可适当提高灵敏度。"];
      }
    }
  }
  else
  {
    _voiceState.armed.store(false, std::memory_order_relaxed);
    moderngekko::Runtime::SetVoiceInputConfig(false, nullptr, nullptr);
  }

  [self refreshVoicePlayArmedState];
}

#pragma mark - Layout

// Landscape-only centered 16:9 Metal canvas with fullscreen ambient letterbox glow behind it
// and Touchable adaptive overlay above it.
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
  const CGRect videoFrame = CGRectMake(floor(videoX), floor(videoY), floor(videoW), floor(videoH));

  _ambientGlowView.frame = bounds;
  _ambientGlowView.videoFrame = videoFrame;
  _metalView.frame = videoFrame;
  _touchView.frame = bounds;
  _touchView.videoCanvasFrame = videoFrame;

  const CGFloat bannerW = MIN(340.0, safeRect.size.width - 140.0);
  _bannerLabel.frame = CGRectMake(safeRect.origin.x + (safeRect.size.width - bannerW) * 0.5,
                                  safeRect.origin.y + 8.0, bannerW, 26.0);

  const CGFloat toastW = MIN(380.0, safeRect.size.width - 48.0);
  _controllerToastLabel.frame =
      CGRectMake(safeRect.origin.x + (safeRect.size.width - toastW) * 0.5,
                 CGRectGetMaxY(safeRect) - 36.0, toastW, 28.0);
}

#pragma mark - Runtime Lifecycle

- (void)startRuntimeIfNeeded
{
  if (_bootStarted.exchange(true))
    return;

  [_sceneClassifier reset];
  _touchView.sceneDescriptor = _sceneClassifier.currentDescriptor;
  [_ambientGlowView resetGlow];

  [RHFDiscImporter ensureDefaultWiimoteConfig];
  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  audio.voicePlayEnabled = _voicePlayEnabled;
  [audio configureForLowLatency];

  if (_voicePlayEnabled)
  {
    _voiceState.runningAverage = 0.0f;
    _voiceState.quietSeconds = 1.0;
    [self syncVoiceThresholdAtomics];
    moderngekko::Runtime::SetVoiceInputConfig(true, &RHFVoiceInputCallback, &_voiceState);
    [RHFAudioSessionManager requestMicrophonePermission:^(BOOL granted) {
      if (!granted)
        [self applyVoicePlayEnabled:NO showHintIfFirstTime:NO];
    }];
  }
  else
  {
    moderngekko::Runtime::SetVoiceInputConfig(false, nullptr, nullptr);
  }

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
  config.disc_file_read_callback = &RHFDiscFileReadCallbackBridge;
  config.disc_file_read_user_data = (__bridge void*)self;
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
  _runtime->SetCpuFrameCallback(&RHFCpuFrameCallbackBridge, (__bridge void*)self);
  [self syncAmbientCallbackWithRuntime];
  [self refreshVoicePlayArmedState];

  // Run ModernGekko::Runtime on a dedicated background thread so UIKit main thread
  // remains 100% responsive for raw touchesBegan / touchesEnded and touch glow animations.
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
  _voiceState.armed.store(false, std::memory_order_relaxed);
  moderngekko::Runtime::SetVoiceInputConfig(false, nullptr, nullptr);
  ++_loadingClearToken;

  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];
  [_inputMixer attachRuntime:nullptr];

  if (_runtime)
  {
    _runtime->SetCpuFrameCallback(nullptr, nullptr);
    _runtime->SetAmbientGridCallback(nullptr, nullptr);
    _runtime->RequestStop();
  }
  if (_runtimeThread.joinable())
    _runtimeThread.join();
  _runtime.reset();
  [_ambientGlowView resetGlow];
  _bootStarted.store(false);
}

- (void)handleWillResignActive
{
  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];
  [UIApplication sharedApplication].idleTimerDisabled = NO;
  if (_runtime && !_isPausedByLifecycle.exchange(true))
  {
    [self refreshVoicePlayArmedState];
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
    [self refreshVoicePlayArmedState];
  }
}

- (void)handleAudioPauseNotification
{
  _voiceState.armed.store(false, std::memory_order_relaxed);
  if (_runtime)
    _runtime->Pause();
}

- (void)handleAudioResumeNotification
{
  if (_runtime && !_isPausedByLifecycle.load())
  {
    _runtime->Resume();
    [self refreshVoicePlayArmedState];
  }
}

#pragma mark - Banners & Toasts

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

#pragma mark - Quick Settings

- (void)markSettingsClosed
{
  _settingsPresented = NO;
  [self refreshVoicePlayArmedState];
}

- (NSString*)sceneStatusSummary
{
  const RHFSceneTouchDescriptor d = _touchView.sceneDescriptor;
  switch (d.mode)
  {
  case RHFSceneTouchModeTitleAB:
    return @"标题画面（全屏 A+B）";
  case RHFSceneTouchModeTapAdvanceA:
    return @"过场 / 结算（轻触继续）";
  case RHFSceneTouchModeDirectMenu:
    return d.isPauseOverlay ? @"暂停菜单（原生直触）" : @"菜单（原生直触）";
  case RHFSceneTouchModeGameplay2P:
    return d.twoPlayerUsesABChord ? @"双人同屏（1P/2P · A + A+B）" : @"双人同屏（1P/2P · 纯 A）";
  case RHFSceneTouchModeGameplay1P:
    if (d.leftZoneKind == RHFLeftZoneA)
      return @"单人关卡（全屏 A）";
    if (d.leftZoneKind == RHFLeftZoneB)
      return @"单人关卡（左 B / 右 A）";
    return @"单人关卡（左 A+B / 右 A）";
  }
  return @"菜单";
}

- (void)presentQuickSettings
{
  [_touchView clearActiveTouches];
  [_inputMixer clearAllTransientInputs];
  _settingsPresented = YES;
  [self refreshVoicePlayArmedState];

  RHFAudioSessionManager* audio = [RHFAudioSessionManager sharedManager];
  const double fps = _runtime ? _runtime->GetCurrentFPS() : 0.0;
  NSString* dataSource =
      [RHFDiscImporter isUsingBundledGameData] ? @"内置资源 (SOMJ01)" : @"沙盒导入 (SOMJ01)";
  NSString* controllerStatus = nil;
  if (_controllerBridge.connectedControllerCount >= 2)
  {
    controllerStatus = [NSString
        stringWithFormat:@"%@ + %@（1P/2P）",
                         _controllerBridge.connectedControllerName ?: @"1P",
                         _controllerBridge.secondaryControllerName ?: @"2P"];
  }
  else if (_controllerBridge.hasConnectedController)
  {
    controllerStatus = [NSString
        stringWithFormat:@"%@（1P 手柄）",
                         _controllerBridge.connectedControllerName ?: @"物理手柄"];
  }
  else
  {
    controllerStatus = @"未连接（触屏模式）";
  }
  const CGSize viewSz = self.view.bounds.size;
  const CGRect canvas = _touchView.videoCanvasFrame;
  NSString* touchDiag = [NSString
      stringWithFormat:@"%@ · V%.0fx%.0f C(%.0f,%.0f %.0fx%.0f)",
                       [_sceneClassifier diagnosticSummary], viewSz.width, viewSz.height,
                       canvas.origin.x, canvas.origin.y, canvas.size.width, canvas.size.height];
  NSString* msg =
      [NSString stringWithFormat:@"帧率：%.1f FPS · 场景：%@\n资源：%@\n手柄：%@\n音频：%@\n诊断：%@",
                                 fps, [self sceneStatusSummary], dataSource, controllerStatus,
                                 audio.currentRouteSummary, touchDiag];

  UIAlertController* sheet =
      [UIAlertController alertControllerWithTitle:@"节奏天国 · 快捷设置"
                                          message:msg
                                   preferredStyle:UIAlertControllerStyleActionSheet];

  const BOOL isTouchable = (_touchView.layoutStyle == RHFControlLayoutStyleTouchable);
  NSString* layoutTitle =
      isTouchable ? @"触控模式：Touchable 全屏自适应盲操（点击切换）"
                  : @"触控模式：经典虚拟按键（点击切换）";
  [sheet addAction:[UIAlertAction
                       actionWithTitle:layoutTitle
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 const RHFControlLayoutStyle next =
                                     isTouchable ? RHFControlLayoutStyleClassic
                                                 : RHFControlLayoutStyleTouchable;
                                 self->_touchView.layoutStyle = next;
                                 [[NSUserDefaults standardUserDefaults]
                                     setInteger:static_cast<NSInteger>(next)
                                         forKey:kPrefLayoutStyleKey];
                                 [self markSettingsClosed];
                               }]];

  NSString* glowTitle =
      _ambientGlowView.glowEnabled ? @"环境光黑边：已开启" : @"环境光黑边：已关闭";
  [sheet addAction:[UIAlertAction
                       actionWithTitle:glowTitle
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 const BOOL next = !self->_ambientGlowView.glowEnabled;
                                 self->_ambientGlowView.glowEnabled = next;
                                 [[NSUserDefaults standardUserDefaults] setBool:next
                                                                         forKey:kPrefAmbientGlowKey];
                                 [self syncAmbientCallbackWithRuntime];
                                 [self markSettingsClosed];
                               }]];

  const VoiceThreshold vt = ThresholdForSensitivity(_voiceSensitivity);
  NSString* voiceTitle =
      _voicePlayEnabled
          ? [NSString stringWithFormat:@"声音游玩（拍手触发 A）：已开启 · 灵敏度 %@", vt.label]
          : @"声音游玩（拍手触发 A）：已关闭";
  [sheet addAction:[UIAlertAction
                       actionWithTitle:voiceTitle
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self presentVoicePlayMenu];
                               }]];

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
                                 [self markSettingsClosed];
                               }]];

  NSString* opacityTitle =
      [NSString stringWithFormat:@"覆盖层 / 水印透明度：%.0f%%（点击切换）",
                                 _touchView.overlayOpacity * 100.0];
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
                                 [self markSettingsClosed];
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
                                 [self markSettingsClosed];
                                 [self.delegate gameViewControllerDidRequestReimport:self];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"返回游戏"
                                 style:UIAlertActionStyleCancel
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self markSettingsClosed];
                               }]];

  [self anchorPopoverIfNeeded:sheet];
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentVoicePlayMenu
{
  const VoiceThreshold cur = ThresholdForSensitivity(_voiceSensitivity);
  NSString* msg = [NSString
      stringWithFormat:@"当前状态：%@（灵敏度：%@）\n\n使用 Apple 硬件回声消除（VoiceProcessingIO）过滤游戏扬声器声音，仅在单人关卡内识别拍手/敲击并触发 A 键。",
                       _voicePlayEnabled ? @"已开启" : @"已关闭", cur.label];

  UIAlertController* sheet =
      [UIAlertController alertControllerWithTitle:@"声音游玩（实验性）"
                                          message:msg
                                   preferredStyle:UIAlertControllerStyleActionSheet];

  NSString* toggleTitle = _voicePlayEnabled ? @"关闭声音游玩" : @"开启声音游玩";
  [sheet addAction:[UIAlertAction
                       actionWithTitle:toggleTitle
                                 style:_voicePlayEnabled ? UIAlertActionStyleDestructive
                                                         : UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 if (self->_voicePlayEnabled)
                                 {
                                   [self applyVoicePlayEnabled:NO showHintIfFirstTime:NO];
                                   [self markSettingsClosed];
                                 }
                                 else
                                 {
                                   [RHFAudioSessionManager
                                       requestMicrophonePermission:^(BOOL granted) {
                                         if (granted)
                                         {
                                           [self applyVoicePlayEnabled:YES
                                                   showHintIfFirstTime:YES];
                                         }
                                         else
                                         {
                                           [self showSimpleAlertWithTitle:@"未授予麦克风权限"
                                                                  message:@"请在 iOS「设置 > 隐私与安全性 > 麦克风」中允许本应用访问麦克风后再开启声音游玩。"];
                                         }
                                         [self markSettingsClosed];
                                       }];
                                 }
                               }]];

  NSArray<NSString*>* names = @[ @"灵敏度：低（防误触）", @"灵敏度：中（默认）", @"灵敏度：高（轻拍即触发）" ];
  for (int i = 0; i < 3; ++i)
  {
    NSString* title =
        (_voiceSensitivity == i) ? [NSString stringWithFormat:@"✓ %@", names[i]] : names[i];
    [sheet addAction:[UIAlertAction
                         actionWithTitle:title
                                   style:UIAlertActionStyleDefault
                                 handler:^(UIAlertAction* a) {
                                   (void)a;
                                   self->_voiceSensitivity = i;
                                   [[NSUserDefaults standardUserDefaults]
                                       setInteger:i
                                           forKey:kPrefVoiceSensitivityKey];
                                   [self syncVoiceThresholdAtomics];
                                   [self markSettingsClosed];
                                 }]];
  }

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"返回"
                                 style:UIAlertActionStyleCancel
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self markSettingsClosed];
                               }]];

  [self anchorPopoverIfNeeded:sheet];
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
                                 [self markSettingsClosed];
                                 [self applySaveUnlockMode:RHFUnlockModeStagesOnly];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"解锁全关卡 + 全奖牌（含玩具/无尽/GBA）"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self markSettingsClosed];
                                 [self applySaveUnlockMode:RHFUnlockModeAllMedals];
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"100% 全要素全完美（含音乐与读物）"
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self markSettingsClosed];
                                 [self applySaveUnlockMode:RHFUnlockModeAllPerfect];
                               }]];

  if ([RHFSaveUnlocker hasOriginalBackupInUserDir:userDir])
  {
    [sheet addAction:[UIAlertAction
                         actionWithTitle:@"恢复解锁前的原始存档"
                                   style:UIAlertActionStyleDestructive
                                 handler:^(UIAlertAction* a) {
                                   (void)a;
                                   [self markSettingsClosed];
                                   [self applySaveRestore];
                                 }]];
  }

  [sheet addAction:[UIAlertAction
                       actionWithTitle:@"取消"
                                 style:UIAlertActionStyleCancel
                               handler:^(UIAlertAction* a) {
                                 (void)a;
                                 [self markSettingsClosed];
                               }]];

  [self anchorPopoverIfNeeded:sheet];
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)anchorPopoverIfNeeded:(UIAlertController*)sheet
{
  if (sheet.popoverPresentationController)
  {
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(self.view.bounds.size.width - 44.0, self.view.safeAreaInsets.top + 24.0, 20, 20);
  }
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
