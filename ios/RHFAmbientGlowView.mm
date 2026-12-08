#import "RHFAmbientGlowView.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>

void RHFAmbientSmoothStep(const uint8_t* srcRGBA16x9, float* smoothRGB, bool firstSample,
                          float alpha)
{
  if (!srcRGBA16x9 || !smoothRGB)
    return;
  constexpr size_t kCells = kRHFAmbientSrcWidth * kRHFAmbientSrcHeight;
  constexpr float kInv255 = 1.0f / 255.0f;
  const float blend = firstSample ? 1.0f : std::clamp(alpha, 0.0f, 1.0f);
  for (size_t i = 0; i < kCells; ++i)
  {
    const float sr = static_cast<float>(srcRGBA16x9[i * 4 + 0]) * kInv255;
    const float sg = static_cast<float>(srcRGBA16x9[i * 4 + 1]) * kInv255;
    const float sb = static_cast<float>(srcRGBA16x9[i * 4 + 2]) * kInv255;
    if (firstSample)
    {
      smoothRGB[i * 3 + 0] = sr;
      smoothRGB[i * 3 + 1] = sg;
      smoothRGB[i * 3 + 2] = sb;
    }
    else
    {
      smoothRGB[i * 3 + 0] += (sr - smoothRGB[i * 3 + 0]) * blend;
      smoothRGB[i * 3 + 1] += (sg - smoothRGB[i * 3 + 1]) * blend;
      smoothRGB[i * 3 + 2] += (sb - smoothRGB[i * 3 + 2]) * blend;
    }
  }
}

namespace
{
inline void SampleBilinearRGB(const float* smoothRGB, float u, float v, float& outR, float& outG,
                              float& outB)
{
  const float gx = std::clamp(u, 0.0f, 1.0f) * static_cast<float>(kRHFAmbientSrcWidth - 1);
  const float gy = std::clamp(v, 0.0f, 1.0f) * static_cast<float>(kRHFAmbientSrcHeight - 1);
  const uint32_t x0 = static_cast<uint32_t>(gx);
  const uint32_t y0 = static_cast<uint32_t>(gy);
  const uint32_t x1 = std::min(x0 + 1u, kRHFAmbientSrcWidth - 1u);
  const uint32_t y1 = std::min(y0 + 1u, kRHFAmbientSrcHeight - 1u);
  const float tx = gx - static_cast<float>(x0);
  const float ty = gy - static_cast<float>(y0);

  const float w00 = (1.0f - tx) * (1.0f - ty);
  const float w10 = tx * (1.0f - ty);
  const float w01 = (1.0f - tx) * ty;
  const float w11 = tx * ty;

  const size_t i00 = (y0 * kRHFAmbientSrcWidth + x0) * 3;
  const size_t i10 = (y0 * kRHFAmbientSrcWidth + x1) * 3;
  const size_t i01 = (y1 * kRHFAmbientSrcWidth + x0) * 3;
  const size_t i11 = (y1 * kRHFAmbientSrcWidth + x1) * 3;

  outR = smoothRGB[i00 + 0] * w00 + smoothRGB[i10 + 0] * w10 + smoothRGB[i01 + 0] * w01 +
         smoothRGB[i11 + 0] * w11;
  outG = smoothRGB[i00 + 1] * w00 + smoothRGB[i10 + 1] * w10 + smoothRGB[i01 + 1] * w01 +
         smoothRGB[i11 + 1] * w11;
  outB = smoothRGB[i00 + 2] * w00 + smoothRGB[i10 + 2] * w10 + smoothRGB[i01 + 2] * w01 +
         smoothRGB[i11 + 2] * w11;
}
}  // namespace

void RHFAmbientSynthesizeBorder(const float* smoothRGB, float vx0, float vy0, float vx1, float vy1,
                                uint8_t* outRGBA64x36)
{
  if (!smoothRGB || !outRGBA64x36)
    return;

  const float vw = std::max(0.001f, vx1 - vx0);
  const float vh = std::max(0.001f, vy1 - vy0);
  constexpr float kHalfPi = 1.57079632679f;
  constexpr float kMaxIntensity = 0.62f;
  constexpr float kSaturationBoost = 1.15f;

  for (uint32_t py = 0; py < kRHFAmbientOutHeight; ++py)
  {
    const float ny = (static_cast<float>(py) + 0.5f) / static_cast<float>(kRHFAmbientOutHeight);
    const float v = std::clamp((ny - vy0) / vh, 0.0f, 1.0f);
    float dy = 0.0f;
    if (ny < vy0 && vy0 > 0.0005f)
      dy = (vy0 - ny) / vy0;
    else if (ny > vy1 && (1.0f - vy1) > 0.0005f)
      dy = (ny - vy1) / (1.0f - vy1);

    for (uint32_t px = 0; px < kRHFAmbientOutWidth; ++px)
    {
      const float nx = (static_cast<float>(px) + 0.5f) / static_cast<float>(kRHFAmbientOutWidth);
      const float u = std::clamp((nx - vx0) / vw, 0.0f, 1.0f);
      float dx = 0.0f;
      if (nx < vx0 && vx0 > 0.0005f)
        dx = (vx0 - nx) / vx0;
      else if (nx > vx1 && (1.0f - vx1) > 0.0005f)
        dx = (nx - vx1) / (1.0f - vx1);

      // Soften slightly along the edge axis as light radiates further outward into the bezel.
      const float dist = std::min(1.0f, std::hypot(dx, dy));
      float r = 0.0f, g = 0.0f, b = 0.0f;
      SampleBilinearRGB(smoothRGB, u, v, r, g, b);

      // Subtle saturation lift and raised-cosine radial falloff to black near the bezel.
      const float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
      r = std::clamp(luma + (r - luma) * kSaturationBoost, 0.0f, 1.0f);
      g = std::clamp(luma + (g - luma) * kSaturationBoost, 0.0f, 1.0f);
      b = std::clamp(luma + (b - luma) * kSaturationBoost, 0.0f, 1.0f);

      const float cosTerm = std::max(0.0f, std::cos(dist * kHalfPi));
      const float atten = kMaxIntensity * std::pow(cosTerm, 1.6f);

      const size_t dstIdx = (py * kRHFAmbientOutWidth + px) * 4;
      outRGBA64x36[dstIdx + 0] = static_cast<uint8_t>(std::clamp(r * atten, 0.0f, 1.0f) * 255.0f + 0.5f);
      outRGBA64x36[dstIdx + 1] = static_cast<uint8_t>(std::clamp(g * atten, 0.0f, 1.0f) * 255.0f + 0.5f);
      outRGBA64x36[dstIdx + 2] = static_cast<uint8_t>(std::clamp(b * atten, 0.0f, 1.0f) * 255.0f + 0.5f);
      outRGBA64x36[dstIdx + 3] = 255u;
    }
  }
}

#if TARGET_OS_IOS && !TARGET_OS_TV
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>

@implementation RHFAmbientGlowView
{
  std::mutex _gridMutex;
  std::array<uint8_t, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 4> _pendingRGBA;
  std::array<float, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 3> _smoothRGB;
  std::array<uint8_t, kRHFAmbientOutWidth * kRHFAmbientOutHeight * 4> _outRGBA;
  std::atomic<bool> _updateScheduled;
  BOOL _hasFirstSample;
  CGColorSpaceRef _colorSpace;
  CGContextRef _bitmapContext;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self)
  {
    self.backgroundColor = [UIColor blackColor];
    self.opaque = YES;
    self.userInteractionEnabled = NO;
    self.layer.magnificationFilter = kCAFilterLinear;
    self.layer.minificationFilter = kCAFilterLinear;
    self.layer.contentsGravity = kCAGravityResize;

    _glowEnabled = YES;
    _videoFrame = CGRectZero;
    _pendingRGBA.fill(0);
    _smoothRGB.fill(0.0f);
    _outRGBA.fill(0);
    _updateScheduled.store(false, std::memory_order_relaxed);
    _hasFirstSample = NO;

    _colorSpace = CGColorSpaceCreateDeviceRGB();
    _bitmapContext = CGBitmapContextCreate(
        _outRGBA.data(), kRHFAmbientOutWidth, kRHFAmbientOutHeight, 8, kRHFAmbientOutWidth * 4,
        _colorSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  }
  return self;
}

- (void)dealloc
{
  if (_bitmapContext)
  {
    CGContextRelease(_bitmapContext);
    _bitmapContext = nullptr;
  }
  if (_colorSpace)
  {
    CGColorSpaceRelease(_colorSpace);
    _colorSpace = nullptr;
  }
}

- (void)setGlowEnabled:(BOOL)glowEnabled
{
  if (_glowEnabled == glowEnabled)
    return;
  _glowEnabled = glowEnabled;
  if (!glowEnabled)
  {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contents = nil;
    [CATransaction commit];
  }
  else if (_hasFirstSample)
  {
    [self renderCurrentSmoothGrid];
  }
}

- (void)setVideoFrame:(CGRect)videoFrame
{
  if (CGRectEqualToRect(_videoFrame, videoFrame))
    return;
  _videoFrame = videoFrame;
  if (_glowEnabled && _hasFirstSample)
    [self renderCurrentSmoothGrid];
}

- (void)resetGlow
{
  {
    std::lock_guard lock(_gridMutex);
    _pendingRGBA.fill(0);
  }
  _smoothRGB.fill(0.0f);
  _outRGBA.fill(0);
  _hasFirstSample = NO;
  _updateScheduled.store(false, std::memory_order_relaxed);
  dispatch_block_t clearBlock = ^{
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contents = nil;
    [CATransaction commit];
  };
  if ([NSThread isMainThread])
    clearBlock();
  else
    dispatch_async(dispatch_get_main_queue(), clearBlock);
}

- (void)updateWithRGBA16x9:(const uint8_t*)rgba width:(uint32_t)width height:(uint32_t)height
{
  if (!rgba || width != kRHFAmbientSrcWidth || height != kRHFAmbientSrcHeight)
    return;
  {
    std::lock_guard lock(_gridMutex);
    std::memcpy(_pendingRGBA.data(), rgba, _pendingRGBA.size());
  }
  if (!_updateScheduled.exchange(true, std::memory_order_acq_rel))
  {
    __weak RHFAmbientGlowView* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf applyPendingGridOnMainThread];
    });
  }
}

- (void)applyPendingGridOnMainThread
{
  _updateScheduled.store(false, std::memory_order_release);
  if (!_glowEnabled)
    return;

  std::array<uint8_t, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 4> snapshot;
  {
    std::lock_guard lock(_gridMutex);
    snapshot = _pendingRGBA;
  }

  constexpr float kTemporalAlpha = 0.24f;
  RHFAmbientSmoothStep(snapshot.data(), _smoothRGB.data(), !_hasFirstSample, kTemporalAlpha);
  _hasFirstSample = YES;

  [self renderCurrentSmoothGrid];
}

- (void)renderCurrentSmoothGrid
{
  if (!_bitmapContext || !_glowEnabled)
    return;

  const CGSize sz = self.bounds.size;
  if (sz.width < 10.0 || sz.height < 10.0 || _videoFrame.size.width < 10.0 ||
      _videoFrame.size.height < 10.0)
    return;

  // Skip when the 16:9 canvas already fills the entire screen without visible letterbox bars.
  if (std::fabs(sz.width - _videoFrame.size.width) < 2.0 &&
      std::fabs(sz.height - _videoFrame.size.height) < 2.0)
  {
    if (self.layer.contents != nil)
    {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      self.layer.contents = nil;
      [CATransaction commit];
    }
    return;
  }

  const float vx0 = static_cast<float>(_videoFrame.origin.x / sz.width);
  const float vy0 = static_cast<float>(_videoFrame.origin.y / sz.height);
  const float vx1 = static_cast<float>(CGRectGetMaxX(_videoFrame) / sz.width);
  const float vy1 = static_cast<float>(CGRectGetMaxY(_videoFrame) / sz.height);

  RHFAmbientSynthesizeBorder(_smoothRGB.data(), vx0, vy0, vx1, vy1, _outRGBA.data());

  CGImageRef img = CGBitmapContextCreateImage(_bitmapContext);
  if (!img)
    return;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.layer.contents = (__bridge id)img;
  [CATransaction commit];
  CGImageRelease(img);
}

@end
#endif
