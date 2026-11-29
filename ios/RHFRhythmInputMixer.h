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
- (void)setTouchMask:(RHFWiiButtonMask)mask;
- (void)setControllerMask:(RHFWiiButtonMask)mask;
- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs;
- (void)clearControllerInputsImmediately;
- (void)clearAllTransientInputs;

@end

NS_ASSUME_NONNULL_END
