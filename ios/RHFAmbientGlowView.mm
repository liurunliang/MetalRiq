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

#include <chrono>
#include <vector>

namespace
{
struct AmbientLUTPixel
{
  uint16_t i00;
  uint16_t i10;
  uint16_t i01;
  uint16_t i11;
  float w00;
  float w10;
  float w01;
  float w11;
  float atten;
};

// Precompute bilinear indices/weights and radial falloff once per (bounds, videoFrame) change,
// avoiding 2,304 hypot()/cos()/pow() calls on every ambient frame.
void BuildAmbientLUT(float vx0, float vy0, float vx1, float vy1,
                     std::vector<AmbientLUTPixel>& outLUT)
{
  constexpr size_t kOutPixels = kRHFAmbientOutWidth * kRHFAmbientOutHeight;
  outLUT.resize(kOutPixels);

  const float vw = std::max(0.001f, vx1 - vx0);
  const float vh = std::max(0.001f, vy1 - vy0);
  constexpr float kHalfPi = 1.57079632679f;
  constexpr float kMaxIntensity = 0.62f;

  for (uint32_t py = 0; py < kRHFAmbientOutHeight; ++py)
  {
    const float ny = (static_cast<float>(py) + 0.5f) / static_cast<float>(kRHFAmbientOutHeight);
    const float v = std::clamp((ny - vy0) / vh, 0.0f, 1.0f);
    float dy = 0.0f;
    if (ny < vy0 && vy0 > 0.0005f)
      dy = (vy0 - ny) / vy0;
    else if (ny > vy1 && (1.0f - vy1) > 0.0005f)
      dy = (ny - vy1) / (1.0f - vy1);

    const float gy = v * static_cast<float>(kRHFAmbientSrcHeight - 1);
    const uint32_t y0 = static_cast<uint32_t>(gy);
    const uint32_t y1 = std::min(y0 + 1u, kRHFAmbientSrcHeight - 1u);
    const float ty = gy - static_cast<float>(y0);

    for (uint32_t px = 0; px < kRHFAmbientOutWidth; ++px)
    {
      const float nx = (static_cast<float>(px) + 0.5f) / static_cast<float>(kRHFAmbientOutWidth);
      const float u = std::clamp((nx - vx0) / vw, 0.0f, 1.0f);
      float dx = 0.0f;
      if (nx < vx0 && vx0 > 0.0005f)
        dx = (vx0 - nx) / vx0;
      else if (nx > vx1 && (1.0f - vx1) > 0.0005f)
        dx = (nx - vx1) / (1.0f - vx1);

      const float gx = u * static_cast<float>(kRHFAmbientSrcWidth - 1);
      const uint32_t x0 = static_cast<uint32_t>(gx);
      const uint32_t x1 = std::min(x0 + 1u, kRHFAmbientSrcWidth - 1u);
      const float tx = gx - static_cast<float>(x0);

      const float dist = std::min(1.0f, std::hypot(dx, dy));
      const float cosTerm = std::max(0.0f, std::cos(dist * kHalfPi));
      const float atten = kMaxIntensity * std::pow(cosTerm, 1.6f);

      AmbientLUTPixel& p = outLUT[py * kRHFAmbientOutWidth + px];
      p.i00 = static_cast<uint16_t>((y0 * kRHFAmbientSrcWidth + x0) * 3u);
      p.i10 = static_cast<uint16_t>((y0 * kRHFAmbientSrcWidth + x1) * 3u);
      p.i01 = static_cast<uint16_t>((y1 * kRHFAmbientSrcWidth + x0) * 3u);
      p.i11 = static_cast<uint16_t>((y1 * kRHFAmbientSrcWidth + x1) * 3u);
      p.w00 = (1.0f - tx) * (1.0f - ty);
      p.w10 = tx * (1.0f - ty);
      p.w01 = (1.0f - tx) * ty;
      p.w11 = tx * ty;
      p.atten = atten;
    }
  }
}

uint32_t SynthesizeBorderWithLUT(const float* smoothRGB, const std::vector<AmbientLUTPixel>& lut,
                                 uint8_t* outRGBA)
{
  constexpr float kSaturationBoost = 1.15f;
  uint32_t maxDelta = 0;
  const size_t count = lut.size();
  for (size_t idx = 0; idx < count; ++idx)
  {
    const AmbientLUTPixel& p = lut[idx];
    float r = smoothRGB[p.i00 + 0] * p.w00 + smoothRGB[p.i10 + 0] * p.w10 +
              smoothRGB[p.i01 + 0] * p.w01 + smoothRGB[p.i11 + 0] * p.w11;
    float g = smoothRGB[p.i00 + 1] * p.w00 + smoothRGB[p.i10 + 1] * p.w10 +
              smoothRGB[p.i01 + 1] * p.w01 + smoothRGB[p.i11 + 1] * p.w11;
    float b = smoothRGB[p.i00 + 2] * p.w00 + smoothRGB[p.i10 + 2] * p.w10 +
              smoothRGB[p.i01 + 2] * p.w01 + smoothRGB[p.i11 + 2] * p.w11;

    const float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
    r = std::clamp(luma + (r - luma) * kSaturationBoost, 0.0f, 1.0f);
    g = std::clamp(luma + (g - luma) * kSaturationBoost, 0.0f, 1.0f);
    b = std::clamp(luma + (b - luma) * kSaturationBoost, 0.0f, 1.0f);

    const uint8_t nr = static_cast<uint8_t>(std::clamp(r * p.atten, 0.0f, 1.0f) * 255.0f + 0.5f);
    const uint8_t ng = static_cast<uint8_t>(std::clamp(g * p.atten, 0.0f, 1.0f) * 255.0f + 0.5f);
    const uint8_t nb = static_cast<uint8_t>(std::clamp(b * p.atten, 0.0f, 1.0f) * 255.0f + 0.5f);

    const size_t dstIdx = idx * 4u;
    const uint32_t dr = static_cast<uint32_t>(std::abs(static_cast<int>(nr) - outRGBA[dstIdx + 0]));
    const uint32_t dg = static_cast<uint32_t>(std::abs(static_cast<int>(ng) - outRGBA[dstIdx + 1]));
    const uint32_t db = static_cast<uint32_t>(std::abs(static_cast<int>(nb) - outRGBA[dstIdx + 2]));
    maxDelta = std::max(maxDelta, std::max(dr, std::max(dg, db)));

    outRGBA[dstIdx + 0] = nr;
    outRGBA[dstIdx + 1] = ng;
    outRGBA[dstIdx + 2] = nb;
    outRGBA[dstIdx + 3] = 255u;
  }
  return maxDelta;
}

constexpr auto kMinAmbientUpdateInterval = std::chrono::milliseconds(50);  // ~20 Hz max
}  // namespace

@implementation RHFAmbientGlowView
{
  std::mutex _gridMutex;
  std::array<uint8_t, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 4> _pendingRGBA;
  std::chrono::steady_clock::time_point _lastEnqueueTime;
  CGSize _cachedBoundsSize;
  CGRect _cachedVideoFrame;
  bool _hasPendingSample;

  // Accessed exclusively on _synthQueue.
  dispatch_queue_t _synthQueue;
  std::array<float, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 3> _smoothRGB;
  std::array<uint8_t, kRHFAmbientOutWidth * kRHFAmbientOutHeight * 4> _outRGBA;
  std::vector<AmbientLUTPixel> _lut;
  CGSize _lutBoundsSize;
  CGRect _lutVideoFrame;
  bool _hasFirstSample;
  bool _hasPublishedImage;
  CGColorSpaceRef _colorSpace;
  CGContextRef _bitmapContext;

  std::atomic<bool> _glowEnabledAtomic;
  std::atomic<bool> _updateScheduled;
  std::atomic<bool> _forceRedraw;
  std::atomic<uint64_t> _generation;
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
    _cachedBoundsSize = frame.size;
    _cachedVideoFrame = CGRectZero;
    _pendingRGBA.fill(0);
    _smoothRGB.fill(0.0f);
    _outRGBA.fill(0);
    _lutBoundsSize = CGSizeZero;
    _lutVideoFrame = CGRectZero;
    _hasPendingSample = false;
    _hasFirstSample = false;
    _hasPublishedImage = false;
    _lastEnqueueTime = std::chrono::steady_clock::time_point{};

    _glowEnabledAtomic.store(true, std::memory_order_relaxed);
    _updateScheduled.store(false, std::memory_order_relaxed);
    _forceRedraw.store(true, std::memory_order_relaxed);
    _generation.store(1, std::memory_order_relaxed);

    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    _synthQueue = dispatch_queue_create("dev.rhf.ambient.synth", attr);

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

- (void)setFrame:(CGRect)frame
{
  [super setFrame:frame];
  [self syncBoundsToState];
}

- (void)setBounds:(CGRect)bounds
{
  [super setBounds:bounds];
  [self syncBoundsToState];
}

- (void)syncBoundsToState
{
  const CGSize sz = self.bounds.size;
  bool changed = false;
  {
    std::lock_guard lock(_gridMutex);
    if (!CGSizeEqualToSize(_cachedBoundsSize, sz))
    {
      _cachedBoundsSize = sz;
      changed = true;
    }
  }
  if (changed)
  {
    _forceRedraw.store(true, std::memory_order_release);
    if (_glowEnabled)
      [self scheduleSynthPass];
  }
}

- (void)setGlowEnabled:(BOOL)glowEnabled
{
  if (_glowEnabled == glowEnabled)
    return;
  _glowEnabled = glowEnabled;
  _glowEnabledAtomic.store(glowEnabled ? true : false, std::memory_order_release);
  if (!glowEnabled)
  {
    _generation.fetch_add(1, std::memory_order_acq_rel);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contents = nil;
    [CATransaction commit];
  }
  else
  {
    _forceRedraw.store(true, std::memory_order_release);
    [self scheduleSynthPass];
  }
}

- (void)setVideoFrame:(CGRect)videoFrame
{
  if (CGRectEqualToRect(_videoFrame, videoFrame))
    return;
  _videoFrame = videoFrame;
  {
    std::lock_guard lock(_gridMutex);
    _cachedVideoFrame = videoFrame;
  }
  _forceRedraw.store(true, std::memory_order_release);
  if (_glowEnabled)
    [self scheduleSynthPass];
}

- (void)resetGlow
{
  _generation.fetch_add(1, std::memory_order_acq_rel);
  {
    std::lock_guard lock(_gridMutex);
    _pendingRGBA.fill(0);
    _hasPendingSample = false;
    _lastEnqueueTime = std::chrono::steady_clock::time_point{};
  }
  _updateScheduled.store(false, std::memory_order_release);
  _forceRedraw.store(true, std::memory_order_release);

  __weak RHFAmbientGlowView* weakSelf = self;
  dispatch_async(_synthQueue, ^{
    RHFAmbientGlowView* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    strongSelf->_smoothRGB.fill(0.0f);
    strongSelf->_outRGBA.fill(0);
    strongSelf->_hasFirstSample = false;
    strongSelf->_hasPublishedImage = false;
  });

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

- (void)scheduleSynthPass
{
  if (!_updateScheduled.exchange(true, std::memory_order_acq_rel))
  {
    __weak RHFAmbientGlowView* weakSelf = self;
    dispatch_async(_synthQueue, ^{
      [weakSelf processPendingGridOnSynthQueue];
    });
  }
}

- (void)updateWithRGBA16x9:(const uint8_t*)rgba width:(uint32_t)width height:(uint32_t)height
{
  if (!rgba || width != kRHFAmbientSrcWidth || height != kRHFAmbientSrcHeight)
    return;
  if (!_glowEnabledAtomic.load(std::memory_order_acquire))
    return;

  const auto now = std::chrono::steady_clock::now();
  {
    std::lock_guard lock(_gridMutex);
    if (_hasPendingSample && (now - _lastEnqueueTime) < kMinAmbientUpdateInterval)
      return;
    std::memcpy(_pendingRGBA.data(), rgba, _pendingRGBA.size());
    _hasPendingSample = true;
    _lastEnqueueTime = now;
  }
  [self scheduleSynthPass];
}

- (void)processPendingGridOnSynthQueue
{
  _updateScheduled.store(false, std::memory_order_release);
  if (!_bitmapContext || !_glowEnabledAtomic.load(std::memory_order_acquire))
    return;

  const uint64_t gen = _generation.load(std::memory_order_acquire);

  std::array<uint8_t, kRHFAmbientSrcWidth * kRHFAmbientSrcHeight * 4> snapshot;
  CGSize sz = CGSizeZero;
  CGRect vf = CGRectZero;
  bool hasSample = false;
  {
    std::lock_guard lock(_gridMutex);
    hasSample = _hasPendingSample;
    if (hasSample)
      snapshot = _pendingRGBA;
    sz = _cachedBoundsSize;
    vf = _cachedVideoFrame;
  }

  if (!hasSample || sz.width < 10.0 || sz.height < 10.0 || vf.size.width < 10.0 ||
      vf.size.height < 10.0)
    return;

  // Skip when the 16:9 canvas already fills the entire screen without visible letterbox bars.
  if (std::fabs(sz.width - vf.size.width) < 2.0 && std::fabs(sz.height - vf.size.height) < 2.0)
  {
    if (_hasPublishedImage)
    {
      _hasPublishedImage = false;
      __weak RHFAmbientGlowView* weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        RHFAmbientGlowView* strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_generation.load(std::memory_order_acquire) != gen)
          return;
        if (strongSelf.layer.contents != nil)
        {
          [CATransaction begin];
          [CATransaction setDisableActions:YES];
          strongSelf.layer.contents = nil;
          [CATransaction commit];
        }
      });
    }
    return;
  }

  // Smooth step tuned for ~20 Hz cadence (visually equivalent to 0.24 @ 60 Hz).
  constexpr float kTemporalAlpha = 0.36f;
  RHFAmbientSmoothStep(snapshot.data(), _smoothRGB.data(), !_hasFirstSample, kTemporalAlpha);
  _hasFirstSample = true;

  bool lutRebuilt = false;
  if (_lut.empty() || !CGSizeEqualToSize(_lutBoundsSize, sz) || !CGRectEqualToRect(_lutVideoFrame, vf))
  {
    const float vx0 = static_cast<float>(vf.origin.x / sz.width);
    const float vy0 = static_cast<float>(vf.origin.y / sz.height);
    const float vx1 = static_cast<float>(CGRectGetMaxX(vf) / sz.width);
    const float vy1 = static_cast<float>(CGRectGetMaxY(vf) / sz.height);
    BuildAmbientLUT(vx0, vy0, vx1, vy1, _lut);
    _lutBoundsSize = sz;
    _lutVideoFrame = vf;
    lutRebuilt = true;
  }

  const bool forced = _forceRedraw.exchange(false, std::memory_order_acq_rel) || lutRebuilt ||
                      !_hasPublishedImage;
  const uint32_t maxDelta = SynthesizeBorderWithLUT(_smoothRGB.data(), _lut, _outRGBA.data());

  // Avoid CoreGraphics image creation and Main-Thread CoreAnimation commits when border colors
  // have already settled (e.g. static menus or constant-color gameplay backgrounds).
  if (!forced && maxDelta <= 1u)
    return;

  CGImageRef img = CGBitmapContextCreateImage(_bitmapContext);
  if (!img)
    return;

  _hasPublishedImage = true;
  __weak RHFAmbientGlowView* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    RHFAmbientGlowView* strongSelf = weakSelf;
    if (strongSelf && strongSelf->_glowEnabledAtomic.load(std::memory_order_acquire) &&
        strongSelf->_generation.load(std::memory_order_acquire) == gen)
    {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      strongSelf.layer.contents = (__bridge id)img;
      [CATransaction commit];
    }
    CGImageRelease(img);
  });
}

@end
#endif
