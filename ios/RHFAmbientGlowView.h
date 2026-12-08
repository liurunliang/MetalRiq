#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <cstdint>

#if TARGET_OS_IOS && !TARGET_OS_TV
#import <UIKit/UIKit.h>
#endif

static constexpr uint32_t kRHFAmbientSrcWidth = 16;
static constexpr uint32_t kRHFAmbientSrcHeight = 9;
static constexpr uint32_t kRHFAmbientOutWidth = 64;
static constexpr uint32_t kRHFAmbientOutHeight = 36;

// Pure CPU synthesis helper (also used directly by host unit tests).
// smoothRGB: 16*9*3 floats in [0, 1].
// outRGBA: 64*36*4 bytes (RGBA8, alpha=255).
// vx0, vy0, vx1, vy1: normalized [0, 1] video rect inside the full screen bounds.
#ifdef __cplusplus
extern "C" {
#endif
void RHFAmbientSmoothStep(const uint8_t* srcRGBA16x9, float* smoothRGB, bool firstSample,
                          float alpha);
void RHFAmbientSynthesizeBorder(const float* smoothRGB, float vx0, float vy0, float vx1, float vy1,
                                uint8_t* outRGBA64x36);
#ifdef __cplusplus
}
#endif

#if TARGET_OS_IOS && !TARGET_OS_TV
NS_ASSUME_NONNULL_BEGIN

@interface RHFAmbientGlowView : UIView

@property(nonatomic, assign) CGRect videoFrame;
@property(nonatomic, assign) BOOL glowEnabled;

// Thread-safe: invoked asynchronously from Metal command-buffer completion handler.
- (void)updateWithRGBA16x9:(const uint8_t*)rgba width:(uint32_t)width height:(uint32_t)height;
- (void)resetGlow;

@end

NS_ASSUME_NONNULL_END
#endif
