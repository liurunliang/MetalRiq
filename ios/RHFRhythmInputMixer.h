#import <Foundation/Foundation.h>

#include <cstdint>

namespace moderngekko
{
class Runtime;
}

typedef NS_OPTIONS(uint32_t, RHFWiiButtonMask) {
  RHFWiiButtonNone      = 0,
  RHFWiiButtonA         = 1u << 0,
  RHFWiiButtonB         = 1u << 1,
  RHFWiiButtonOne       = 1u << 2,
  RHFWiiButtonTwo       = 1u << 3,
  RHFWiiButtonPlus      = 1u << 4,
  RHFWiiButtonMinus     = 1u << 5,
  RHFWiiButtonHome      = 1u << 6,
  RHFWiiButtonDPadUp    = 1u << 7,
  RHFWiiButtonDPadDown  = 1u << 8,
  RHFWiiButtonDPadLeft  = 1u << 9,
  RHFWiiButtonDPadRight = 1u << 10,
};

NS_ASSUME_NONNULL_BEGIN

@interface RHFRhythmInputMixer : NSObject

- (void)attachRuntime:(moderngekko::Runtime* _Nullable)runtime;

// Legacy 1P convenience API (forwards to port 0; shared across iOS, tvOS, and macOS).
- (void)setTouchMask:(RHFWiiButtonMask)mask;
- (void)setControllerMask:(RHFWiiButtonMask)mask;
- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs;
- (void)clearControllerInputsImmediately;
- (void)clearAllTransientInputs;

// Multi-port (0 = 1P, 1 = 2P) & Wii IR pointer API.
- (void)setTouchMask:(RHFWiiButtonMask)mask forPort:(int)port;
- (void)setControllerMask:(RHFWiiButtonMask)mask forPort:(int)port;
- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs forPort:(int)port;
- (void)clearControllerInputsImmediatelyForPort:(int)port;

// normX: [-1 (left), +1 (right)], normY: UIKit [-1 (top), +1 (bottom)].
// Internally converts normY to Dolphin WIIMOTE_IR_Y (+1 top, -1 bottom).
- (void)setPointerNormalizedX:(double)normX
                  normalizedY:(double)normY
                      visible:(BOOL)visible
                      forPort:(int)port;
- (void)hidePointerForPort:(int)port;

@end

NS_ASSUME_NONNULL_END
