#import "RHFRhythmTouchView.h"

#import <QuartzCore/QuartzCore.h>
#if __has_include(<UIKit/UIGlassEffect.h>)
#import <UIKit/UIGlassEffect.h>
#endif

#include <algorithm>
#include <cmath>
#include <map>

typedef NS_ENUM(NSInteger, RHFPadKind) {
  RHFPadKindNone = 0,
  RHFPadKindA,
  RHFPadKindABChord,
  RHFPadKindB,
  RHFPadKindBackB,
  RHFPadKindDPadUp,
  RHFPadKindDPadDown,
  RHFPadKindDPadLeft,
  RHFPadKindDPadRight,
  RHFPadKindPlus,
  RHFPadKindMinus,
  RHFPadKindOne,
  RHFPadKindTwo,
  RHFPadKindDPadToggle,
  RHFPadKindSettings,
};

typedef NS_ENUM(NSInteger, RHFGlowTone) {
  RHFGlowToneCoralA = 0,
  RHFGlowToneAmberAB = 1,
  RHFGlowToneCyanB = 2,
  RHFGlowToneWhitePointer = 3,
};

namespace
{
constexpr CGFloat kMenuTapMaxDragPt = 18.0;
constexpr double kMenuIRSettleSeconds = 0.045;  // ~3 Wii 60 Hz frames for KPAD DPD hover settle
constexpr uint32_t kMenuTapPulseMs = 36;
constexpr CGFloat kGlowDiameter = 140.0;
constexpr CGFloat kPointerRippleDiameter = 74.0;
constexpr CGFloat k2PTopABFraction = 0.38;

UIImage* CachedRadialGlowImage(RHFGlowTone tone, CGFloat diameter)
{
  static NSMutableDictionary<NSString*, UIImage*>* s_cache = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    s_cache = [NSMutableDictionary dictionary];
  });

  NSString* key = [NSString stringWithFormat:@"%ld_%.0f", (long)tone, diameter];
  UIImage* existing = s_cache[key];
  if (existing)
    return existing;

  UIColor* coreColor = nil;
  UIColor* midColor = nil;
  switch (tone)
  {
  case RHFGlowToneCoralA:
    coreColor = [UIColor colorWithRed:1.00 green:0.94 blue:0.92 alpha:0.62];
    midColor = [UIColor colorWithRed:0.98 green:0.42 blue:0.40 alpha:0.28];
    break;
  case RHFGlowToneAmberAB:
    coreColor = [UIColor colorWithRed:1.00 green:0.96 blue:0.86 alpha:0.64];
    midColor = [UIColor colorWithRed:0.99 green:0.70 blue:0.20 alpha:0.30];
    break;
  case RHFGlowToneCyanB:
    coreColor = [UIColor colorWithRed:0.90 green:0.97 blue:1.00 alpha:0.62];
    midColor = [UIColor colorWithRed:0.24 green:0.72 blue:0.98 alpha:0.28];
    break;
  case RHFGlowToneWhitePointer:
    coreColor = [UIColor colorWithWhite:1.0 alpha:0.48];
    midColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    break;
  }

  UIGraphicsImageRendererFormat* fmt = [UIGraphicsImageRendererFormat defaultFormat];
  fmt.opaque = NO;
  UIGraphicsImageRenderer* renderer =
      [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(diameter, diameter) format:fmt];
  UIImage* img = [renderer imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSArray* colors = @[
      (__bridge id)coreColor.CGColor,
      (__bridge id)midColor.CGColor,
      (__bridge id)[midColor colorWithAlphaComponent:0.0].CGColor,
    ];
    CGFloat locations[3] = {0.0, 0.42, 1.0};
    CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locations);
    CGPoint center = CGPointMake(diameter * 0.5, diameter * 0.5);
    CGContextDrawRadialGradient(ctx.CGContext, grad, center, 0.0, center, diameter * 0.5,
                                kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
  }];
  s_cache[key] = img;
  return img;
}
}  // namespace

// Pass-through container hosting iOS 26 UIGlassEffect views inside a single UIGlassContainerEffect.
@interface RHFGlassContainerView : UIVisualEffectView
@end

@implementation RHFGlassContainerView
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event
{
  (void)point;
  (void)event;
  // Raw UIResponder hit-testing is handled directly by RHFRhythmTouchView with 0 gesture delay.
  return nil;
}
@end

@interface RHFTouchGlowView : UIView
@property(nonatomic, strong) UIImageView* glowImageView;
@property(nonatomic, strong, nullable) UILabel* captionLabel;
- (instancetype)initWithTone:(RHFGlowTone)tone
                     caption:(nullable NSString*)caption
                    diameter:(CGFloat)diameter;
- (void)positionAtPoint:(CGPoint)pt inHostBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safe;
@end

@implementation RHFTouchGlowView

- (instancetype)initWithTone:(RHFGlowTone)tone
                     caption:(nullable NSString*)caption
                    diameter:(CGFloat)diameter
{
  self = [super initWithFrame:CGRectMake(0, 0, diameter, diameter)];
  if (self)
  {
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.clipsToBounds = NO;

    UIImageView* iv = [[UIImageView alloc] initWithImage:CachedRadialGlowImage(tone, diameter)];
    iv.frame = self.bounds;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.userInteractionEnabled = NO;
    [self addSubview:iv];
    _glowImageView = iv;

    if (caption.length > 0)
    {
      UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectMake(-30, -28, diameter + 60, 24)];
      lbl.text = caption;
      lbl.textAlignment = NSTextAlignmentCenter;
      lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
      lbl.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
      lbl.layer.shadowColor = [UIColor blackColor].CGColor;
      lbl.layer.shadowOpacity = 0.55f;
      lbl.layer.shadowRadius = 4.0f;
      lbl.layer.shadowOffset = CGSizeMake(0, 1);
      lbl.userInteractionEnabled = NO;
      [self addSubview:lbl];
      _captionLabel = lbl;
    }
  }
  return self;
}

- (void)positionAtPoint:(CGPoint)pt inHostBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safe
{
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.center = pt;
  if (self.captionLabel)
  {
    const CGFloat clampedX = MAX(safe.left + 28.0, MIN(pt.x, bounds.size.width - safe.right - 28.0));
    const CGFloat clampedY = MAX(safe.top + 22.0, pt.y - 58.0);
    self.captionLabel.center =
        CGPointMake(clampedX - self.frame.origin.x, clampedY - self.frame.origin.y);
  }
  [CATransaction commit];
}

@end

@interface RHFPadElement : NSObject
@property(nonatomic, assign) RHFPadKind kind;
@property(nonatomic, assign) CGRect frame;
@property(nonatomic, assign) CGFloat cornerRadius;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy, nullable) NSString* subtitle;
@property(nonatomic, strong) UIColor* accentColor;
@property(nonatomic, strong) UIView* containerView;
@property(nonatomic, strong, nullable) UIVisualEffectView* glassEffectView;
@property(nonatomic, strong, nullable) UIView* glassPressHighlightView;
@property(nonatomic, strong) UILabel* titleLabel;
@property(nonatomic, strong, nullable) UILabel* subtitleLabel;
@property(nonatomic, assign) BOOL highlighted;
@property(nonatomic, assign) BOOL isPrimaryRhythmPad;
@property(nonatomic, assign) BOOL usesGlassChrome;
@end

@implementation RHFPadElement
@end

struct ActiveZoneTouch
{
  int port = 0;
  RHFWiiButtonMask mask = RHFWiiButtonNone;
  __strong RHFTouchGlowView* glowView = nil;
};

@implementation RHFRhythmTouchView
{
  // Zone visual hints (below glass pills)
  UIView* _zoneBackdropView;
  UIView* _verticalDivider;
  UIView* _leftHorizontalDivider;
  UIView* _rightHorizontalDivider;
  UILabel* _leftMainWatermark;
  UILabel* _leftTopWatermark;
  UILabel* _rightMainWatermark;
  UILabel* _rightTopWatermark;
  UILabel* _leftPlayerBadge;
  UILabel* _rightPlayerBadge;
  UIView* _glowLayerView;

  // Classic pads & iOS 26 Liquid Glass container
  RHFGlassContainerView* _glassContainer;
  NSMutableArray<RHFPadElement*>* _pads;

  // Active raw touches
  std::map<UITouch*, RHFPadKind> _activePadTouches;
  std::map<UITouch*, ActiveZoneTouch> _activeZoneTouches;

  // Menu direct IR pointer touch state
  __weak UITouch* _menuPrimaryTouch;
  CGPoint _menuTouchStartPt;
  CFTimeInterval _menuTouchStartTime;
  BOOL _menuTwoFingerPending;
  BOOL _menuPointerCurrentlyVisible;
  uint64_t _menuTapGeneration;
  RHFTouchGlowView* _menuPointerGlow;

  // Pause overlay override in gameplay (tapping '+' enables direct IR tap on pause menu)
  BOOL _inGamePauseOverlayActive;

  // Haptics
  UIImpactFeedbackGenerator* _hapticPrimary;
  UIImpactFeedbackGenerator* _hapticSecondary;

  RHFWiiButtonMask _lastMask1P;
  RHFWiiButtonMask _lastMask2P;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self)
  {
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;

    _layoutStyle = RHFControlLayoutStyleTouchable;
    _sceneDescriptor = RHFDefaultMenuSceneDescriptor();
    _videoCanvasFrame = frame;
    _connectedControllerCount = 0;
    _hapticsEnabled = YES;
    _showDPadInOverlay = NO;
    _overlayOpacity = 0.72;
    _lastMask1P = RHFWiiButtonNone;
    _lastMask2P = RHFWiiButtonNone;
    _menuPointerCurrentlyVisible = NO;
    _menuTapGeneration = 0;
    _inGamePauseOverlayActive = NO;
    _pads = [NSMutableArray array];

    _hapticPrimary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    _hapticSecondary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [_hapticPrimary prepare];
    [_hapticSecondary prepare];

    [self buildZoneBackdrop];
    [self buildGlassContainer];
    [self buildPadElements];
  }
  return self;
}

- (UILabel*)makeWatermarkLabelWithFontSize:(CGFloat)fontSize weight:(UIFontWeight)weight
{
  UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
  lbl.textAlignment = NSTextAlignmentCenter;
  lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.22];
  lbl.font = [UIFont systemFontOfSize:fontSize weight:weight];
  lbl.userInteractionEnabled = NO;
  lbl.layer.shadowColor = [UIColor blackColor].CGColor;
  lbl.layer.shadowOpacity = 0.35f;
  lbl.layer.shadowRadius = 6.0f;
  lbl.layer.shadowOffset = CGSizeZero;
  return lbl;
}

- (void)buildZoneBackdrop
{
  _zoneBackdropView = [[UIView alloc] initWithFrame:self.bounds];
  _zoneBackdropView.userInteractionEnabled = NO;
  _zoneBackdropView.backgroundColor = [UIColor clearColor];
  [self addSubview:_zoneBackdropView];

  _verticalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _verticalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _verticalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_verticalDivider];

  _leftHorizontalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _leftHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _leftHorizontalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_leftHorizontalDivider];

  _rightHorizontalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _rightHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _rightHorizontalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_rightHorizontalDivider];

  _leftMainWatermark = [self makeWatermarkLabelWithFontSize:34.0 weight:UIFontWeightBold];
  _leftTopWatermark = [self makeWatermarkLabelWithFontSize:24.0 weight:UIFontWeightBold];
  _rightMainWatermark = [self makeWatermarkLabelWithFontSize:34.0 weight:UIFontWeightBold];
  _rightTopWatermark = [self makeWatermarkLabelWithFontSize:24.0 weight:UIFontWeightBold];
  _leftPlayerBadge = [self makeWatermarkLabelWithFontSize:13.0 weight:UIFontWeightHeavy];
  _rightPlayerBadge = [self makeWatermarkLabelWithFontSize:13.0 weight:UIFontWeightHeavy];

  [_zoneBackdropView addSubview:_leftMainWatermark];
  [_zoneBackdropView addSubview:_leftTopWatermark];
  [_zoneBackdropView addSubview:_rightMainWatermark];
  [_zoneBackdropView addSubview:_rightTopWatermark];
  [_zoneBackdropView addSubview:_leftPlayerBadge];
  [_zoneBackdropView addSubview:_rightPlayerBadge];

  _glowLayerView = [[UIView alloc] initWithFrame:self.bounds];
  _glowLayerView.userInteractionEnabled = NO;
  _glowLayerView.backgroundColor = [UIColor clearColor];
  _glowLayerView.clipsToBounds = NO;
  [self addSubview:_glowLayerView];
}

- (void)buildGlassContainer
{
  UIVisualEffect* containerEffect = nil;
#if __has_include(<UIKit/UIGlassEffect.h>)
  if (@available(iOS 26.0, *))
  {
    UIGlassContainerEffect* glassContainer = [[UIGlassContainerEffect alloc] init];
    glassContainer.spacing = 10.0;
    containerEffect = glassContainer;
  }
#endif
  _glassContainer = [[RHFGlassContainerView alloc] initWithEffect:containerEffect];
  _glassContainer.frame = self.bounds;
  _glassContainer.userInteractionEnabled = NO;
  _glassContainer.backgroundColor = [UIColor clearColor];
  [self addSubview:_glassContainer];
}

- (RHFPadElement*)makePad:(RHFPadKind)kind
                    title:(NSString*)title
                 subtitle:(nullable NSString*)subtitle
                    color:(UIColor*)color
                  primary:(BOOL)primary
               glassStyle:(BOOL)glassStyle
{
  RHFPadElement* pad = [[RHFPadElement alloc] init];
  pad.kind = kind;
  pad.title = title;
  pad.subtitle = subtitle;
  pad.accentColor = color;
  pad.isPrimaryRhythmPad = primary;
  pad.usesGlassChrome = glassStyle;

  if (glassStyle)
  {
    UIVisualEffect* effect = nil;
    BOOL isNativeLiquidGlass = NO;
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, *))
    {
      UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
      glass.interactive = YES;
      effect = glass;
      isNativeLiquidGlass = YES;
    }
#endif
    if (!effect)
    {
      effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    }

    UIVisualEffectView* ev = [[UIVisualEffectView alloc] initWithEffect:effect];
    ev.userInteractionEnabled = NO;
    ev.clipsToBounds = YES;
    ev.layer.cornerCurve = kCACornerCurveContinuous;
    if (!isNativeLiquidGlass)
    {
      ev.layer.borderWidth = 1.0;
      ev.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    }

    UIView* pressMark = [[UIView alloc] initWithFrame:CGRectZero];
    pressMark.userInteractionEnabled = NO;
    pressMark.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    pressMark.hidden = YES;
    [ev.contentView addSubview:pressMark];
    pad.glassPressHighlightView = pressMark;

    UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.65;
    lbl.layer.shadowColor = [UIColor blackColor].CGColor;
    lbl.layer.shadowOpacity = 0.35f;
    lbl.layer.shadowRadius = 2.0f;
    lbl.layer.shadowOffset = CGSizeMake(0, 0.5);
    [ev.contentView addSubview:lbl];
    pad.titleLabel = lbl;

    pad.glassEffectView = ev;
    pad.containerView = ev;
    [_glassContainer.contentView addSubview:ev];
  }
  else
  {
    UIView* v = [[UIView alloc] initWithFrame:CGRectZero];
    v.userInteractionEnabled = NO;
    v.layer.borderWidth = primary ? 2.0 : 1.25;
    v.layer.masksToBounds = YES;
    v.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:(primary ? 26.0 : 14.0)
                                 weight:(primary ? UIFontWeightHeavy : UIFontWeightSemibold)];
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.6;
    [v addSubview:lbl];
    pad.titleLabel = lbl;

    if (subtitle.length > 0)
    {
      UILabel* sub = [[UILabel alloc] initWithFrame:CGRectZero];
      sub.text = subtitle;
      sub.textAlignment = NSTextAlignmentCenter;
      sub.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
      sub.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
      [v addSubview:sub];
      pad.subtitleLabel = sub;
    }

    pad.containerView = v;
    [self addSubview:v];
  }

  [_pads addObject:pad];
  return pad;
}

- (void)buildPadElements
{
  UIColor* redAccent = [UIColor colorWithRed:0.96 green:0.32 blue:0.34 alpha:1.0];
  UIColor* amberAccent = [UIColor colorWithRed:0.98 green:0.68 blue:0.18 alpha:1.0];
  UIColor* cyanAccent = [UIColor colorWithRed:0.22 green:0.68 blue:0.96 alpha:1.0];
  UIColor* neutral = [UIColor colorWithWhite:0.86 alpha:1.0];

  // Classic large rhythm pads (only visible in RHFControlLayoutStyleClassic)
  [self makePad:RHFPadKindA title:@"A" subtitle:@"轻拍 / 长按" color:redAccent primary:YES glassStyle:NO];
  [self makePad:RHFPadKindABChord title:@"A + B" subtitle:@"一键齐按" color:amberAccent primary:YES glassStyle:NO];

  // Auxiliary Liquid Glass controls (shared cleanly across Touchable & Classic layouts)
  [self makePad:RHFPadKindBackB title:@"↩ B" subtitle:nil color:cyanAccent primary:NO glassStyle:YES];
  [self makePad:RHFPadKindB title:@"B" subtitle:nil color:cyanAccent primary:NO glassStyle:YES];
  [self makePad:RHFPadKindMinus title:@"−" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindPlus title:@"+" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindOne title:@"1" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindTwo title:@"2" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadToggle title:@"✢" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindSettings title:@"⚙" subtitle:nil color:neutral primary:NO glassStyle:YES];

  [self makePad:RHFPadKindDPadUp title:@"▲" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadDown title:@"▼" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadLeft title:@"◀" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadRight title:@"▶" subtitle:nil color:neutral primary:NO glassStyle:YES];

  // Keep Liquid Glass container above classic pads and glows.
  [self bringSubviewToFront:_glassContainer];
}

- (RHFPadElement*)padForKind:(RHFPadKind)kind
{
  for (RHFPadElement* p in _pads)
  {
    if (p.kind == kind)
      return p;
  }
  return nil;
}

#pragma mark - Properties

- (BOOL)physicalControllerConnected
{
  return _connectedControllerCount > 0;
}

- (void)setPhysicalControllerConnected:(BOOL)connected
{
  self.connectedControllerCount = connected ? MAX(1, _connectedControllerCount) : 0;
}

- (void)setConnectedControllerCount:(NSInteger)count
{
  const NSInteger clamped = MAX(0, count);
  if (_connectedControllerCount == clamped)
    return;
  _connectedControllerCount = clamped;
  if (clamped > 0)
  {
    [self hideMenuPointerIfNeeded];
    [self clearZoneTouches];
  }
  [self setNeedsLayout];
  if (self.bounds.size.width >= 10.0 && self.bounds.size.height >= 10.0)
    [self layoutIfNeeded];
}

- (void)setLayoutStyle:(RHFControlLayoutStyle)layoutStyle
{
  if (_layoutStyle == layoutStyle)
    return;
  _layoutStyle = layoutStyle;
  _inGamePauseOverlayActive = NO;
  if (layoutStyle == RHFControlLayoutStyleClassic)
  {
    _showDPadInOverlay = YES;
    [self hideMenuPointerIfNeeded];
  }
  else
  {
    _showDPadInOverlay = NO;
  }
  [self clearActiveTouches];
  [self setNeedsLayout];
}

- (void)setSceneDescriptor:(RHFSceneTouchDescriptor)sceneDescriptor
{
  const BOOL modeChanged = (_sceneDescriptor.mode != sceneDescriptor.mode);
  const BOOL layoutChanged = (_sceneDescriptor.leftZoneKind != sceneDescriptor.leftZoneKind ||
                              _sceneDescriptor.twoPlayerUsesABChord !=
                                  sceneDescriptor.twoPlayerUsesABChord);
  if (RHFSceneTouchDescriptorsEqual(_sceneDescriptor, sceneDescriptor))
    return;

  _sceneDescriptor = sceneDescriptor;
  if (modeChanged || layoutChanged)
  {
    _inGamePauseOverlayActive = NO;
    // Drop latched rhythm-zone touches so a held finger does not hold a button from the prior scene.
    [self clearZoneTouches];
    if (sceneDescriptor.mode != RHFSceneTouchModeMenu)
      [self hideMenuPointerIfNeeded];
  }

  [self setNeedsLayout];
}

- (void)setVideoCanvasFrame:(CGRect)videoCanvasFrame
{
  if (CGRectEqualToRect(_videoCanvasFrame, videoCanvasFrame))
    return;
  _videoCanvasFrame = videoCanvasFrame;
  [self setNeedsLayout];
}

- (void)setShowDPadInOverlay:(BOOL)showDPadInOverlay
{
  if (_showDPadInOverlay == showDPadInOverlay)
    return;
  _showDPadInOverlay = showDPadInOverlay;
  [self setNeedsLayout];
}

- (void)setOverlayOpacity:(CGFloat)overlayOpacity
{
  _overlayOpacity = MAX(0.20, MIN(1.0, overlayOpacity));
  [self refreshStyles];
}

- (BOOL)isPauseMenuTouchActive
{
  return _inGamePauseOverlayActive;
}

- (BOOL)isDirectMenuPointerActive
{
  if (_layoutStyle != RHFControlLayoutStyleTouchable)
    return NO;
  if (_connectedControllerCount >= 1)
    return NO;
  return (_sceneDescriptor.mode == RHFSceneTouchModeMenu) || _inGamePauseOverlayActive;
}

#pragma mark - Layout

- (void)layoutSubviews
{
  [super layoutSubviews];

  const CGRect bounds = self.bounds;
  const UIEdgeInsets safe = self.safeAreaInsets;
  const CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);
  if (safeRect.size.width < 10.0 || safeRect.size.height < 10.0)
    return;

  _zoneBackdropView.frame = bounds;
  _glowLayerView.frame = bounds;
  _glassContainer.frame = bounds;

  if (_layoutStyle == RHFControlLayoutStyleClassic)
    [self layoutClassicOverlayInSafeRect:safeRect];
  else
    [self layoutTouchableOverlayInBounds:bounds safeRect:safeRect];

  for (RHFPadElement* pad in _pads)
  {
    pad.containerView.frame = pad.frame;
    pad.containerView.layer.cornerRadius = pad.cornerRadius;
    if (pad.glassPressHighlightView)
    {
      pad.glassPressHighlightView.frame = pad.containerView.bounds;
      pad.glassPressHighlightView.layer.cornerRadius = pad.cornerRadius;
    }

    const CGSize sz = pad.frame.size;
    if (pad.subtitleLabel)
    {
      pad.titleLabel.frame = CGRectMake(6, sz.height * 0.22, sz.width - 12, sz.height * 0.40);
      pad.subtitleLabel.frame = CGRectMake(6, sz.height * 0.62, sz.width - 12, sz.height * 0.24);
    }
    else
    {
      pad.titleLabel.frame = CGRectMake(4, 2, sz.width - 8, sz.height - 4);
    }
  }

  [self refreshStyles];
}

- (void)layoutTouchableOverlayInBounds:(CGRect)bounds safeRect:(CGRect)safeRect
{
  const BOOL isLoading = _sceneDescriptor.isTransitionLoading;
  const BOOL isMenu = (_sceneDescriptor.mode == RHFSceneTouchModeMenu) || _inGamePauseOverlayActive;
  const BOOL is2P = (_sceneDescriptor.mode == RHFSceneTouchModeGameplay2P) && !_inGamePauseOverlayActive;
  const BOOL is1P = (_sceneDescriptor.mode == RHFSceneTouchModeGameplay1P) && !_inGamePauseOverlayActive;
  const BOOL hide1PControls = (_connectedControllerCount >= 1);
  const BOOL hideAll2PControls = (_connectedControllerCount >= 2);
  const BOOL isSingleControllerPlusTouch2P = is2P && (_connectedControllerCount == 1);

  // Classic large corner pads stay hidden in Touchable mode.
  [self placePad:RHFPadKindA frame:CGRectZero radius:0 hidden:YES];
  [self placePad:RHFPadKindABChord frame:CGRectZero radius:0 hidden:YES];

  // iPad letterbox bar placement: when >= 40 pt vertical letterbox room sits above the 16:9 canvas,
  // place all auxiliary Liquid Glass pills in that top bar so 0 pixels of the picture are covered.
  const CGFloat pillH = 34.0;
  const CGFloat topLetterboxHeight = _videoCanvasFrame.origin.y - safeRect.origin.y;
  const BOOL useTopLetterboxBar =
      (_videoCanvasFrame.size.height > 10.0 && topLetterboxHeight >= 40.0);
  const CGFloat barY = useTopLetterboxBar
                           ? floor(safeRect.origin.y + (topLetterboxHeight - pillH) * 0.5)
                           : (safeRect.origin.y + 8.0);
  const CGFloat x0 = safeRect.origin.x + 12.0;
  const CGFloat maxX = CGRectGetMaxX(safeRect) - 12.0;
  const CGFloat maxY = CGRectGetMaxY(safeRect) - 12.0;
  const CGFloat gap = 8.0;

  // Settings gear pill is always reachable (top-right).
  const CGFloat gearSize = 36.0;
  [self placePad:RHFPadKindSettings
           frame:CGRectMake(maxX - gearSize, barY - 1.0, gearSize, gearSize)
          radius:gearSize * 0.5
          hidden:NO];

  const BOOL hideAux = isLoading || (is2P ? hideAll2PControls : hide1PControls);

  if (isMenu)
  {
    // Minimalist menu bar: top-left Back (B), top-right Pad Toggle beside Settings.
    [self placePad:RHFPadKindBackB
             frame:CGRectMake(x0, barY, 64.0, pillH)
            radius:pillH * 0.5
            hidden:hideAux];
    [self placePad:RHFPadKindB frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindMinus frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindPlus
             frame:CGRectMake(x0 + 72.0, barY, 44.0, pillH)
            radius:pillH * 0.5
            hidden:hideAux || !_inGamePauseOverlayActive];

    const CGFloat toggleW = 40.0;
    [self placePad:RHFPadKindDPadToggle
             frame:CGRectMake(maxX - gearSize - gap - toggleW, barY, toggleW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];

    const BOOL showExtraMenuKeys = !hideAux && (_showDPadInOverlay || _sceneDescriptor.showsPageOrToyControls);
    [self placePad:RHFPadKindOne
             frame:CGRectMake(maxX - gearSize - gap - toggleW - gap - 36.0 - gap - 36.0, barY, 36.0, pillH)
            radius:pillH * 0.5
            hidden:!(!hideAux && _showDPadInOverlay)];
    [self placePad:RHFPadKindTwo
             frame:CGRectMake(maxX - gearSize - gap - toggleW - gap - 36.0, barY, 36.0, pillH)
            radius:pillH * 0.5
            hidden:!(!hideAux && _showDPadInOverlay)];

    [self placeCompactGlassDPadAtOriginX:x0
                                 bottomY:maxY
                                   hidden:!showExtraMenuKeys];
  }
  else
  {
    // Gameplay minimal bar: B, − (skip practice), + (pause); 1/2/D-Pad only when toy needs them or toggled.
    [self placePad:RHFPadKindBackB frame:CGRectZero radius:0 hidden:YES];

    const CGFloat pillW = 44.0;
    [self placePad:RHFPadKindMinus
             frame:CGRectMake(x0, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];
    [self placePad:RHFPadKindPlus
             frame:CGRectMake(x0 + pillW + gap, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];
    [self placePad:RHFPadKindB
             frame:CGRectMake(x0 + (pillW + gap) * 2, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux || is2P];

    const BOOL showToyPills = !hideAux && is1P && _sceneDescriptor.showsPageOrToyControls;
    [self placePad:RHFPadKindOne
             frame:CGRectMake(x0 + (pillW + gap) * 3, barY, 38.0, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];
    [self placePad:RHFPadKindTwo
             frame:CGRectMake(x0 + (pillW + gap) * 3 + 38.0 + gap, barY, 38.0, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];

    const CGFloat toggleW = 38.0;
    [self placePad:RHFPadKindDPadToggle
             frame:CGRectMake(maxX - gearSize - gap - toggleW, barY, toggleW, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];

    [self placeCompactGlassDPadAtOriginX:x0
                                 bottomY:maxY
                                   hidden:!(showToyPills && _showDPadInOverlay)];
  }

  // Adaptive split-screen zone dividers & subtle watermarks.
  _verticalDivider.hidden = YES;
  _leftHorizontalDivider.hidden = YES;
  _rightHorizontalDivider.hidden = YES;
  _leftMainWatermark.hidden = YES;
  _leftTopWatermark.hidden = YES;
  _rightMainWatermark.hidden = YES;
  _rightTopWatermark.hidden = YES;
  _leftPlayerBadge.hidden = YES;
  _rightPlayerBadge.hidden = YES;

  if (isLoading || isMenu)
    return;

  const CGFloat w = bounds.size.width;
  const CGFloat h = bounds.size.height;
  const CGFloat halfW = w * 0.5;
  const CGFloat divTop = MAX(safeRect.origin.y + pillH + 20.0, h * 0.14);
  const CGFloat bottomInset = self.safeAreaInsets.bottom;
  const CGFloat divH = MAX(0.0, h - divTop - MAX(bottomInset + 18.0, h * 0.10));

  if (is1P && !hide1PControls)
  {
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneA)
    {
      // Pure-A stage: whole screen is A (unobstructed; single subtle lower watermark).
      _rightMainWatermark.hidden = NO;
      _rightMainWatermark.text = @"A";
      _rightMainWatermark.frame = CGRectMake(halfW - 60.0, maxY - 56.0, 120.0, 40.0);
    }
    else
    {
      _verticalDivider.hidden = NO;
      _verticalDivider.frame = CGRectMake(floor(halfW) - 0.5, divTop, 1.0, divH);

      _leftMainWatermark.hidden = NO;
      _leftMainWatermark.text =
          (_sceneDescriptor.leftZoneKind == RHFLeftZoneB) ? @"B" : @"A + B";
      _leftMainWatermark.frame = CGRectMake(0.0, maxY - 64.0, halfW, 44.0);

      _rightMainWatermark.hidden = NO;
      _rightMainWatermark.text = @"A";
      _rightMainWatermark.frame = CGRectMake(halfW, maxY - 64.0, halfW, 44.0);
    }
  }
  else if (is2P && !hideAll2PControls)
  {
    _verticalDivider.hidden = NO;
    _verticalDivider.frame = CGRectMake(floor(halfW) - 0.5, divTop, 1.0, divH);

    const CGFloat splitY = floor(h * k2PTopABFraction);
    if (!isSingleControllerPlusTouch2P)
    {
      _leftPlayerBadge.hidden = NO;
      _leftPlayerBadge.text = @"1P";
      _leftPlayerBadge.textColor = [UIColor colorWithRed:1.0 green:0.58 blue:0.55 alpha:0.55];
      _leftPlayerBadge.frame = CGRectMake(x0, maxY - 26.0, 44.0, 20.0);

      _leftMainWatermark.hidden = NO;
      _leftMainWatermark.text = @"A";
      _leftMainWatermark.frame = CGRectMake(0.0, maxY - 64.0, halfW, 44.0);

      if (_sceneDescriptor.twoPlayerUsesABChord)
      {
        _leftHorizontalDivider.hidden = NO;
        _leftHorizontalDivider.frame = CGRectMake(x0 + 16.0, splitY, halfW - x0 - 32.0, 1.0);
        _leftTopWatermark.hidden = NO;
        _leftTopWatermark.text = @"A + B";
        _leftTopWatermark.frame = CGRectMake(0.0, splitY - 46.0, halfW, 36.0);
      }
    }

    _rightPlayerBadge.hidden = NO;
    _rightPlayerBadge.text = @"2P";
    _rightPlayerBadge.textColor = [UIColor colorWithRed:0.48 green:0.84 blue:1.0 alpha:0.55];
    _rightPlayerBadge.frame = CGRectMake(maxX - 44.0, maxY - 26.0, 44.0, 20.0);

    _rightMainWatermark.hidden = NO;
    _rightMainWatermark.text = @"A";
    _rightMainWatermark.frame = CGRectMake(halfW, maxY - 64.0, halfW, 44.0);

    if (_sceneDescriptor.twoPlayerUsesABChord)
    {
      _rightHorizontalDivider.hidden = NO;
      _rightHorizontalDivider.frame = CGRectMake(halfW + 16.0, splitY, maxX - halfW - 32.0, 1.0);
      _rightTopWatermark.hidden = NO;
      _rightTopWatermark.text = @"A + B";
      _rightTopWatermark.frame = CGRectMake(halfW, splitY - 46.0, halfW, 36.0);
    }
  }
}

- (void)placeCompactGlassDPadAtOriginX:(CGFloat)x0 bottomY:(CGFloat)maxY hidden:(BOOL)hidden
{
  const CGFloat dBtn = 40.0;
  const CGFloat step = 42.0;
  const CGFloat cx = x0 + step + dBtn * 0.5;
  const CGFloat cy = maxY - step - dBtn * 0.5;

  [self placePad:RHFPadKindDPadUp
           frame:CGRectMake(cx - dBtn * 0.5, cy - step - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadDown
           frame:CGRectMake(cx - dBtn * 0.5, cy + step - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadLeft
           frame:CGRectMake(cx - step - dBtn * 0.5, cy - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadRight
           frame:CGRectMake(cx + step - dBtn * 0.5, cy - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
}

// Legacy classic corner overlay layout (selectable in Quick Settings).
- (void)layoutClassicOverlayInSafeRect:(CGRect)safeRect
{
  _verticalDivider.hidden = YES;
  _leftHorizontalDivider.hidden = YES;
  _rightHorizontalDivider.hidden = YES;
  _leftMainWatermark.hidden = YES;
  _leftTopWatermark.hidden = YES;
  _rightMainWatermark.hidden = YES;
  _rightTopWatermark.hidden = YES;
  _leftPlayerBadge.hidden = YES;
  _rightPlayerBadge.hidden = YES;

  const BOOL hideGameplayPads = (_connectedControllerCount >= 1);
  const CGFloat x0 = safeRect.origin.x + 10.0;
  const CGFloat y0 = safeRect.origin.y + 8.0;
  const CGFloat maxX = CGRectGetMaxX(safeRect) - 10.0;
  const CGFloat maxY = CGRectGetMaxY(safeRect) - 10.0;
  const CGFloat w = maxX - x0;
  const CGFloat h = maxY - y0;

  const CGFloat pillH = 32.0;
  const CGFloat pillW = 44.0;
  const CGFloat gap = 6.0;

  [self placePad:RHFPadKindBackB frame:CGRectZero radius:0 hidden:YES];
  [self placePad:RHFPadKindMinus frame:CGRectMake(x0, y0, pillW, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindPlus frame:CGRectMake(x0 + (pillW + gap), y0, pillW, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindOne frame:CGRectMake(x0 + (pillW + gap) * 2, y0, 36.0, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindTwo frame:CGRectMake(x0 + (pillW + gap) * 2 + 42.0, y0, 36.0, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindDPadToggle frame:CGRectMake(x0 + (pillW + gap) * 2 + 86.0, y0, 42.0, pillH) radius:16.0 hidden:hideGameplayPads];

  [self placePad:RHFPadKindSettings
           frame:CGRectMake(maxX - 36.0, y0, 36.0, 36.0)
          radius:18.0
          hidden:NO];

  const CGFloat aSize = MIN(156.0, MAX(112.0, MIN(w * 0.21, h * 0.44)));
  [self placePad:RHFPadKindA
           frame:CGRectMake(maxX - aSize, maxY - aSize, aSize, aSize)
          radius:aSize * 0.5
          hidden:hideGameplayPads];

  const CGFloat abW = MIN(148.0, MAX(108.0, w * 0.19));
  const CGFloat abH = MIN(118.0, MAX(86.0, h * 0.32));
  [self placePad:RHFPadKindABChord
           frame:CGRectMake(x0, maxY - abH, abW, abH)
          radius:26.0
          hidden:hideGameplayPads];

  const CGFloat bSize = MIN(66.0, MAX(52.0, abH * 0.62));
  [self placePad:RHFPadKindB
           frame:CGRectMake(x0 + abW + 10.0, maxY - bSize, bSize, bSize)
          radius:bSize * 0.5
          hidden:hideGameplayPads];

  const BOOL hideDPad = hideGameplayPads || !_showDPadInOverlay;
  const CGFloat dBtn = MIN(42.0, MAX(34.0, h * 0.11));
  const CGFloat dCenterX = x0 + dBtn * 1.55;
  const CGFloat dCenterY = y0 + pillH + 14.0 + dBtn * 1.35;

  [self placePad:RHFPadKindDPadUp
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY - dBtn * 1.25, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadDown
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY + dBtn * 0.25, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadLeft
           frame:CGRectMake(dCenterX - dBtn * 1.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadRight
           frame:CGRectMake(dCenterX + dBtn * 0.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
}

- (void)placePad:(RHFPadKind)kind frame:(CGRect)frame radius:(CGFloat)radius hidden:(BOOL)hidden
{
  RHFPadElement* pad = [self padForKind:kind];
  if (!pad)
    return;
  pad.frame = frame;
  pad.cornerRadius = radius;
  pad.containerView.hidden = hidden;
}

- (void)refreshStyles
{
  const CGFloat baseAlpha = _overlayOpacity;
  const CGFloat wmAlpha = MAX(0.08, MIN(0.36, baseAlpha * 0.30));
  _leftMainWatermark.textColor = [UIColor colorWithWhite:1.0 alpha:wmAlpha];
  _leftTopWatermark.textColor = [UIColor colorWithWhite:1.0 alpha:wmAlpha];
  _rightMainWatermark.textColor = [UIColor colorWithWhite:1.0 alpha:wmAlpha];
  _rightTopWatermark.textColor = [UIColor colorWithWhite:1.0 alpha:wmAlpha];

  const CGFloat divAlpha = MAX(0.05, MIN(0.20, baseAlpha * 0.16));
  _verticalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:divAlpha];
  _leftHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:divAlpha];
  _rightHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:divAlpha];

  for (RHFPadElement* pad in _pads)
  {
    if (pad.usesGlassChrome)
    {
      // Keep UIVisualEffectView alpha == 1.0 so iOS 26 Liquid Glass refraction remains crisp.
      pad.containerView.alpha = 1.0;
      if (pad.glassPressHighlightView)
        pad.glassPressHighlightView.hidden = !pad.highlighted;
      pad.titleLabel.alpha =
          (_connectedControllerCount >= 1 && pad.kind == RHFPadKindSettings) ? 0.55 : 0.94;
      continue;
    }

    const CGFloat bgAlpha =
        pad.highlighted ? MIN(0.95, baseAlpha * 0.65) : (pad.isPrimaryRhythmPad ? baseAlpha * 0.26 : baseAlpha * 0.18);
    const CGFloat borderAlpha = pad.highlighted ? 1.0 : baseAlpha * 0.85;
    pad.containerView.backgroundColor = [pad.accentColor colorWithAlphaComponent:bgAlpha];
    pad.containerView.layer.borderColor = [pad.accentColor colorWithAlphaComponent:borderAlpha].CGColor;
    pad.titleLabel.alpha = pad.highlighted ? 1.0 : MAX(0.75, baseAlpha);
    pad.subtitleLabel.alpha = pad.highlighted ? 0.95 : MAX(0.55, baseAlpha * 0.85);
  }
}

#pragma mark - Hit Testing & Mask Computation

- (RHFPadKind)hitTestPadAtPoint:(CGPoint)pt
{
  // Check top glass controls first so they always take precedence over background zones.
  for (NSInteger i = (NSInteger)_pads.count - 1; i >= 0; --i)
  {
    RHFPadElement* pad = _pads[i];
    if (pad.containerView.hidden)
      continue;
    const CGFloat slop = pad.isPrimaryRhythmPad ? -6.0 : -7.0;
    if (CGRectContainsPoint(CGRectInset(pad.frame, slop, slop), pt))
      return pad.kind;
  }
  return RHFPadKindNone;
}

- (RHFWiiButtonMask)maskForPadKind:(RHFPadKind)kind
{
  switch (kind)
  {
  case RHFPadKindA:
    return RHFWiiButtonA;
  case RHFPadKindABChord:
    return RHFWiiButtonA | RHFWiiButtonB;
  case RHFPadKindB:
  case RHFPadKindBackB:
    return RHFWiiButtonB;
  case RHFPadKindDPadUp:
    return RHFWiiButtonDPadUp;
  case RHFPadKindDPadDown:
    return RHFWiiButtonDPadDown;
  case RHFPadKindDPadLeft:
    return RHFWiiButtonDPadLeft;
  case RHFPadKindDPadRight:
    return RHFWiiButtonDPadRight;
  case RHFPadKindPlus:
    return RHFWiiButtonPlus;
  case RHFPadKindMinus:
    return RHFWiiButtonMinus;
  case RHFPadKindOne:
    return RHFWiiButtonOne;
  case RHFPadKindTwo:
    return RHFWiiButtonTwo;
  default:
    return RHFWiiButtonNone;
  }
}

- (BOOL)isDPadKind:(RHFPadKind)kind
{
  return kind == RHFPadKindDPadUp || kind == RHFPadKindDPadDown ||
         kind == RHFPadKindDPadLeft || kind == RHFPadKindDPadRight;
}

- (BOOL)resolveTouchableZoneAtPoint:(CGPoint)pt
                            outPort:(int*)outPort
                            outMask:(RHFWiiButtonMask*)outMask
                            outTone:(RHFGlowTone*)outTone
                         outCaption:(NSString* __autoreleasing*)outCaption
{
  if (_layoutStyle != RHFControlLayoutStyleTouchable)
    return NO;

  const CGFloat halfW = self.bounds.size.width * 0.5;
  const CGFloat h = self.bounds.size.height;
  const BOOL isLeft = (pt.x < halfW);

  if (_sceneDescriptor.mode == RHFSceneTouchModeGameplay2P && !_inGamePauseOverlayActive)
  {
    if (_connectedControllerCount >= 2)
      return NO;
    if (_connectedControllerCount == 1 && isLeft)
      return NO;  // Controller 1 owns 1P; right half touch drives 2P.

    const int port = isLeft ? 0 : 1;
    const BOOL isUpperAB =
        _sceneDescriptor.twoPlayerUsesABChord && (pt.y < h * k2PTopABFraction);
    *outPort = port;
    *outMask = isUpperAB ? (RHFWiiButtonA | RHFWiiButtonB) : RHFWiiButtonA;
    *outTone = isUpperAB ? RHFGlowToneAmberAB : (port == 0 ? RHFGlowToneCoralA : RHFGlowToneCyanB);
    *outCaption = isUpperAB ? (port == 0 ? @"1P · A+B" : @"2P · A+B")
                            : (port == 0 ? @"1P · A" : @"2P · A");
    return YES;
  }

  if (_sceneDescriptor.mode == RHFSceneTouchModeGameplay1P && !_inGamePauseOverlayActive)
  {
    if (_connectedControllerCount >= 1)
      return NO;

    *outPort = 0;
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneA || !isLeft)
    {
      *outMask = RHFWiiButtonA;
      *outTone = RHFGlowToneCoralA;
      *outCaption = @"A";
      return YES;
    }
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneB)
    {
      *outMask = RHFWiiButtonB;
      *outTone = RHFGlowToneCyanB;
      *outCaption = @"B";
      return YES;
    }
    *outMask = RHFWiiButtonA | RHFWiiButtonB;
    *outTone = RHFGlowToneAmberAB;
    *outCaption = @"A + B";
    return YES;
  }

  return NO;
}

- (void)fadeOutAndRemoveGlow:(nullable RHFTouchGlowView*)glow
{
  if (!glow)
    return;
  [UIView animateWithDuration:0.16
                        delay:0.0
                      options:(UIViewAnimationOptionBeginFromCurrentState |
                               UIViewAnimationOptionAllowUserInteraction)
                   animations:^{
                     glow.alpha = 0.0;
                     glow.transform = CGAffineTransformMakeScale(1.12, 1.12);
                   }
                   completion:^(BOOL finished) {
                     (void)finished;
                     [glow removeFromSuperview];
                   }];
}

- (void)clearZoneTouches
{
  for (auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    if (active.glowView)
    {
      [active.glowView.layer removeAllAnimations];
      [active.glowView removeFromSuperview];
    }
  }
  _activeZoneTouches.clear();
  [self recomputeMasksAndNotify];
}

- (void)hideMenuPointerIfNeeded
{
  _menuPrimaryTouch = nil;
  _menuTwoFingerPending = NO;
  ++_menuTapGeneration;
  if (_menuPointerGlow)
  {
    [_menuPointerGlow.layer removeAllAnimations];
    [_menuPointerGlow removeFromSuperview];
    _menuPointerGlow = nil;
  }
  if (_menuPointerCurrentlyVisible)
  {
    _menuPointerCurrentlyVisible = NO;
    if (self.onMenuPointerUpdated)
      self.onMenuPointerUpdated(0.0, 0.0, NO);
  }
}

- (BOOL)normalizedPointerForPoint:(CGPoint)pt outX:(double*)outX outY:(double*)outY
{
  const CGRect canvas =
      (_videoCanvasFrame.size.width > 10.0 && _videoCanvasFrame.size.height > 10.0)
          ? _videoCanvasFrame
          : self.bounds;
  if (canvas.size.width <= 1.0 || canvas.size.height <= 1.0)
    return NO;

  // Allow small edge slop around the 16:9 canvas so corner menu buttons are effortless to tap.
  const CGRect generous = CGRectInset(canvas, -24.0, -24.0);
  if (!CGRectContainsPoint(generous, pt))
    return NO;

  const double nx = (pt.x - CGRectGetMidX(canvas)) / (canvas.size.width * 0.5);
  const double ny = (pt.y - CGRectGetMidY(canvas)) / (canvas.size.height * 0.5);
  *outX = std::max(-1.0, std::min(1.0, nx));
  *outY = std::max(-1.0, std::min(1.0, ny));
  return YES;
}

- (void)recomputeMasksAndNotify
{
  RHFWiiButtonMask mask1P = RHFWiiButtonNone;
  RHFWiiButtonMask mask2P = RHFWiiButtonNone;

  for (RHFPadElement* pad in _pads)
    pad.highlighted = NO;

  for (const auto& [touch, kind] : _activePadTouches)
  {
    (void)touch;
    mask1P |= [self maskForPadKind:kind];
    RHFPadElement* pad = [self padForKind:kind];
    if (pad)
      pad.highlighted = YES;
  }

  for (const auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    if (active.port == 1)
      mask2P |= active.mask;
    else
      mask1P |= active.mask;
  }

  [self refreshStyles];

  if (mask1P != _lastMask1P)
  {
    _lastMask1P = mask1P;
    if (self.onTouchMaskChanged)
      self.onTouchMaskChanged(mask1P);
  }
  if (mask2P != _lastMask2P)
  {
    _lastMask2P = mask2P;
    if (self.onSecondaryTouchMaskChanged)
      self.onSecondaryTouchMaskChanged(mask2P);
  }
}

- (void)clearActiveTouches
{
  _activePadTouches.clear();
  for (auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    if (active.glowView)
    {
      [active.glowView.layer removeAllAnimations];
      [active.glowView removeFromSuperview];
    }
  }
  _activeZoneTouches.clear();
  [self hideMenuPointerIfNeeded];
  [self recomputeMasksAndNotify];
}

- (void)triggerHapticPrimary:(BOOL)primary
{
  if (!_hapticsEnabled)
    return;
  if (primary)
  {
    [_hapticPrimary impactOccurred];
    [_hapticPrimary prepare];
  }
  else
  {
    [_hapticSecondary impactOccurred];
    [_hapticSecondary prepare];
  }
}

#pragma mark - Raw UIResponder Touch Callbacks (Zero Gesture Delay)

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  const BOOL directMenu = [self isDirectMenuPointerActive];
  BOOL sawNonPadMenuTouch = NO;
  NSUInteger activeCanvasMenuTouches = 0;
  if (directMenu && event)
  {
    for (UITouch* t in [event touchesForView:self])
    {
      if (t.phase == UITouchPhaseBegan || t.phase == UITouchPhaseMoved ||
          t.phase == UITouchPhaseStationary)
      {
        if ([self hitTestPadAtPoint:[t locationInView:self]] == RHFPadKindNone)
          ++activeCanvasMenuTouches;
      }
    }
  }

  for (UITouch* touch in touches)
  {
    const CGPoint pt = [touch locationInView:self];
    const RHFPadKind kind = [self hitTestPadAtPoint:pt];
    if (kind == RHFPadKindSettings)
    {
      [self triggerHapticPrimary:NO];
      if (self.onSettingsButtonTapped)
        self.onSettingsButtonTapped();
      continue;
    }
    if (kind == RHFPadKindDPadToggle)
    {
      [self triggerHapticPrimary:NO];
      self.showDPadInOverlay = !self.showDPadInOverlay;
      continue;
    }
    if (kind != RHFPadKindNone)
    {
      _activePadTouches[touch] = kind;
      if ([self isDPadKind:kind])
        [self hideMenuPointerIfNeeded];

      if (_layoutStyle == RHFControlLayoutStyleTouchable)
      {
        if (kind == RHFPadKindPlus && _sceneDescriptor.mode != RHFSceneTouchModeMenu)
        {
          _inGamePauseOverlayActive = !_inGamePauseOverlayActive;
          if (!_inGamePauseOverlayActive)
            [self hideMenuPointerIfNeeded];
          [self setNeedsLayout];
        }
        else if ((kind == RHFPadKindBackB || kind == RHFPadKindB) && _inGamePauseOverlayActive)
        {
          _inGamePauseOverlayActive = NO;
          [self hideMenuPointerIfNeeded];
          [self setNeedsLayout];
        }
      }

      [self triggerHapticPrimary:(kind == RHFPadKindA || kind == RHFPadKindABChord)];
      continue;
    }

    // Outside auxiliary pills: route to Menu Direct IR Pointer or Adaptive Split Rhythm Zone.
    if (directMenu)
    {
      sawNonPadMenuTouch = YES;
      if (activeCanvasMenuTouches >= 2)
      {
        _menuTwoFingerPending = YES;
        _menuPrimaryTouch = nil;
        ++_menuTapGeneration;
        continue;
      }
      double nx = 0.0, ny = 0.0;
      if (!_menuPrimaryTouch && [self normalizedPointerForPoint:pt outX:&nx outY:&ny])
      {
        _menuPrimaryTouch = touch;
        _menuTouchStartPt = pt;
        _menuTouchStartTime = CACurrentMediaTime();
        _menuPointerCurrentlyVisible = YES;
        ++_menuTapGeneration;
        if (self.onMenuPointerUpdated)
          self.onMenuPointerUpdated(nx, ny, YES);

        if (_menuPointerGlow)
        {
          [_menuPointerGlow.layer removeAllAnimations];
          [_menuPointerGlow removeFromSuperview];
        }
        _menuPointerGlow = [[RHFTouchGlowView alloc] initWithTone:RHFGlowToneWhitePointer
                                                          caption:nil
                                                         diameter:kPointerRippleDiameter];
        [_glowLayerView addSubview:_menuPointerGlow];
        [_menuPointerGlow positionAtPoint:pt
                             inHostBounds:self.bounds
                               safeInsets:self.safeAreaInsets];
        [self triggerHapticPrimary:NO];
      }
      continue;
    }

    int port = 0;
    RHFWiiButtonMask zoneMask = RHFWiiButtonNone;
    RHFGlowTone tone = RHFGlowToneCoralA;
    NSString* caption = nil;
    if ([self resolveTouchableZoneAtPoint:pt
                                  outPort:&port
                                  outMask:&zoneMask
                                  outTone:&tone
                               outCaption:&caption])
    {
      RHFTouchGlowView* glow = [[RHFTouchGlowView alloc] initWithTone:tone
                                                              caption:caption
                                                             diameter:kGlowDiameter];
      [_glowLayerView addSubview:glow];
      [glow positionAtPoint:pt inHostBounds:self.bounds safeInsets:self.safeAreaInsets];
      _activeZoneTouches[touch] = ActiveZoneTouch{port, zoneMask, glow};
      [self triggerHapticPrimary:YES];
    }
  }

  (void)sawNonPadMenuTouch;
  [self recomputeMasksAndNotify];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  BOOL padChanged = NO;
  for (UITouch* touch in touches)
  {
    auto padIt = _activePadTouches.find(touch);
    if (padIt != _activePadTouches.end())
    {
      const RHFPadKind current = padIt->second;
      if ([self isDPadKind:current])
      {
        const RHFPadKind hit = [self hitTestPadAtPoint:[touch locationInView:self]];
        if ([self isDPadKind:hit] && hit != current)
        {
          padIt->second = hit;
          padChanged = YES;
        }
      }
      continue;
    }

    // Rhythm zone fingers stay latched to the button they pressed; only the visual glow follows.
    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      if (zoneIt->second.glowView)
      {
        [zoneIt->second.glowView positionAtPoint:[touch locationInView:self]
                                    inHostBounds:self.bounds
                                      safeInsets:self.safeAreaInsets];
      }
      continue;
    }

    if (touch == _menuPrimaryTouch && !_menuTwoFingerPending)
    {
      const CGPoint pt = [touch locationInView:self];
      double nx = 0.0, ny = 0.0;
      if ([self normalizedPointerForPoint:pt outX:&nx outY:&ny])
      {
        _menuPointerCurrentlyVisible = YES;
        if (self.onMenuPointerUpdated)
          self.onMenuPointerUpdated(nx, ny, YES);
        if (_menuPointerGlow)
        {
          [_menuPointerGlow positionAtPoint:pt
                               inHostBounds:self.bounds
                                 safeInsets:self.safeAreaInsets];
        }
      }
    }
  }

  if (padChanged)
    [self recomputeMasksAndNotify];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  for (UITouch* touch in touches)
  {
    _activePadTouches.erase(touch);

    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      [self fadeOutAndRemoveGlow:zoneIt->second.glowView];
      _activeZoneTouches.erase(zoneIt);
    }

    if (touch == _menuPrimaryTouch)
    {
      const CGPoint endPt = [touch locationInView:self];
      const CGFloat moved = hypot(endPt.x - _menuTouchStartPt.x, endPt.y - _menuTouchStartPt.y);
      const CFTimeInterval elapsed = CACurrentMediaTime() - _menuTouchStartTime;
      _menuPrimaryTouch = nil;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;

      if (!_menuTwoFingerPending && moved <= kMenuTapMaxDragPt && [self isDirectMenuPointerActive])
      {
        double nx = 0.0, ny = 0.0;
        if ([self normalizedPointerForPoint:endPt outX:&nx outY:&ny] && self.onMenuPointerUpdated)
          self.onMenuPointerUpdated(nx, ny, YES);

        const uint64_t gen = ++_menuTapGeneration;
        const BOOL clearPauseAfterTap = _inGamePauseOverlayActive;
        const double remaining = kMenuIRSettleSeconds - elapsed;
        __weak RHFRhythmTouchView* weakSelf = self;
        dispatch_block_t fireClick = ^{
          RHFRhythmTouchView* strongSelf = weakSelf;
          if (!strongSelf || strongSelf->_menuTapGeneration != gen)
            return;
          if (strongSelf.onPulseButtonsRequested)
            strongSelf.onPulseButtonsRequested(RHFWiiButtonA, kMenuTapPulseMs, 0);
          if (clearPauseAfterTap)
          {
            strongSelf->_inGamePauseOverlayActive = NO;
            [strongSelf setNeedsLayout];
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kMenuTapPulseMs + 16) * NSEC_PER_MSEC)),
                dispatch_get_main_queue(), ^{
                  RHFRhythmTouchView* inner = weakSelf;
                  if (inner && !inner->_inGamePauseOverlayActive &&
                      inner->_sceneDescriptor.mode != RHFSceneTouchModeMenu)
                  {
                    [inner hideMenuPointerIfNeeded];
                  }
                });
          }
        };
        if (remaining > 0.002)
        {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)),
                         dispatch_get_main_queue(), fireClick);
        }
        else
        {
          fireClick();
        }
      }
    }
  }

  if (_menuTwoFingerPending)
  {
    BOOL anyRemaining = NO;
    if (event)
    {
      for (UITouch* t in [event touchesForView:self])
      {
        if (t.phase == UITouchPhaseBegan || t.phase == UITouchPhaseMoved ||
            t.phase == UITouchPhaseStationary)
        {
          anyRemaining = YES;
          break;
        }
      }
    }
    if (!anyRemaining)
    {
      _menuTwoFingerPending = NO;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;
      if ([self isDirectMenuPointerActive])
      {
        [self triggerHapticPrimary:NO];
        if (self.onPulseButtonsRequested)
          self.onPulseButtonsRequested(RHFWiiButtonB, kMenuTapPulseMs, 0);
        if (_inGamePauseOverlayActive)
        {
          _inGamePauseOverlayActive = NO;
          [self hideMenuPointerIfNeeded];
          [self setNeedsLayout];
        }
      }
    }
  }

  [self recomputeMasksAndNotify];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  for (UITouch* touch in touches)
  {
    _activePadTouches.erase(touch);
    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      [self fadeOutAndRemoveGlow:zoneIt->second.glowView];
      _activeZoneTouches.erase(zoneIt);
    }
    if (touch == _menuPrimaryTouch)
    {
      _menuPrimaryTouch = nil;
      ++_menuTapGeneration;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;
    }
  }
  _menuTwoFingerPending = NO;
  [self recomputeMasksAndNotify];
}

@end
