#import <Foundation/Foundation.h>

#import "RHFRhythmInputMixer.h"

#include <cstddef>
#include <cstdint>

typedef bool (* _Null_unspecified RHFGuestMemoryReadFn)(std::uint32_t guest_address,
                                                        void* _Nonnull dst, std::size_t size,
                                                        void* _Nullable memory_ctx);
typedef bool (* _Null_unspecified RHFGuestMemoryWriteFn)(std::uint32_t guest_address,
                                                         const void* _Nonnull src, std::size_t size,
                                                         void* _Nullable memory_ctx);

typedef NS_ENUM(NSInteger, RHFSceneTouchMode) {
  RHFSceneTouchModeTitleAB = 0,      // Scene 53 (CSceneTitle): whole screen = simultaneous A + B
  RHFSceneTouchModeTapAdvanceA = 1,  // Strap(51), Logo(52), Prologue(56), Epilogue(57), Grading(58/59), Perfect(60), Navi(61), Error(50), Mail(43)
  RHFSceneTouchModeDirectMenu = 2,   // Native direct hit-test menus (0, 54, 55, 62, 63, 64) or CPauseLayout active
  RHFSceneTouchModeGameplay1P = 3,
  RHFSceneTouchModeGameplay2P = 4,
};

typedef NS_ENUM(NSInteger, RHFLeftZoneKind) {
  RHFLeftZoneA = 0,
  RHFLeftZoneABChord = 1,
  RHFLeftZoneB = 2,
};

typedef struct RHFSceneTouchDescriptor {
  RHFSceneTouchMode mode;
  RHFLeftZoneKind leftZoneKind;
  BOOL twoPlayerUsesABChord;
  BOOL showsPageOrToyControls;
  BOOL showsBackButton;
  BOOL isPauseOverlay;
  BOOL isTransitionLoading;
} RHFSceneTouchDescriptor;

static inline BOOL RHFSceneTouchDescriptorsEqual(RHFSceneTouchDescriptor a,
                                                 RHFSceneTouchDescriptor b)
{
  return a.mode == b.mode && a.leftZoneKind == b.leftZoneKind &&
         a.twoPlayerUsesABChord == b.twoPlayerUsesABChord &&
         a.showsPageOrToyControls == b.showsPageOrToyControls &&
         a.showsBackButton == b.showsBackButton && a.isPauseOverlay == b.isPauseOverlay &&
         a.isTransitionLoading == b.isTransitionLoading;
}

static inline RHFSceneTouchDescriptor RHFDefaultMenuSceneDescriptor(void)
{
  RHFSceneTouchDescriptor desc{};
  desc.mode = RHFSceneTouchModeTapAdvanceA;
  desc.leftZoneKind = RHFLeftZoneA;
  desc.twoPlayerUsesABChord = NO;
  desc.showsPageOrToyControls = NO;
  desc.showsBackButton = NO;
  desc.isPauseOverlay = NO;
  desc.isTransitionLoading = NO;
  return desc;
}

NS_ASSUME_NONNULL_BEGIN

// Zero-JIT scene classifier & native direct menu touch bridge for SOMJ01
// (Rhythm Heaven Fever / みんなのリズム天国).
// Reads live CSceneManager / CLayoutManager / CExBtnPaneManager / nw4r::lyt::Pane state
// at 60 Hz on Dolphin's CPU thread (vi_end_field_event) with zero Wii IR pointer usage.
@interface RHFSceneTouchClassifier : NSObject

@property(nonatomic, readonly) RHFSceneTouchDescriptor currentDescriptor;

- (void)reset;

// Concise live scene, layout, coordinate, and last direct-tap diagnostic readout.
- (NSString*)diagnosticSummary;

// Feed a host or disc path opened by DirectoryBlob (used for pre-boot fallback & Remix
// sub-stage key accumulation). Returns YES and fills outDescriptor when descriptor changes
// or a loading transition pulse starts.
- (BOOL)feedDiscPath:(const char*)path outDescriptor:(RHFSceneTouchDescriptor* _Nullable)outDescriptor;

// Clears isTransitionLoading once the transition fade/load window has settled.
- (BOOL)clearTransitionLoadingOutDescriptor:(RHFSceneTouchDescriptor* _Nullable)outDescriptor;

// Queue a normalized 16:9 canvas tap (normX in [-1..+1] left..right, normY in [-1..+1] top..bottom)
// to be hit-tested against live SOMJ01 menu buttons on the next 60 Hz CPU frame.
- (void)enqueueDirectMenuTapNormalizedX:(double)normX normalizedY:(double)normY;

// Queue an incremental normalized pan/swipe delta (or gesture end) for scrollable menus
// (1P GameSelect horizontal columns, BonusSelect vertical list, CafeMenu / Reading page swipe).
- (void)enqueueDirectMenuPanDeltaX:(double)deltaNormX deltaY:(double)deltaNormY ended:(BOOL)ended;

// Executed once per emulated 60 Hz Wii frame on the CPU thread (vi_end_field_event).
// Updates live scene classification, processes queued direct-touch taps/pans, and drives
// frame-exact button pulses through inputMixer's menuBridgeMask (never touching Wii IR).
// Returns YES and writes outDescriptor if currentDescriptor changed.
- (BOOL)processCpuFrameWithRead:(RHFGuestMemoryReadFn)readFn
                          write:(RHFGuestMemoryWriteFn)writeFn
                  memoryContext:(void* _Nullable)memoryCtx
                     inputMixer:(RHFRhythmInputMixer* _Nullable)inputMixer
                  outDescriptor:(RHFSceneTouchDescriptor* _Nullable)outDescriptor;

@end

NS_ASSUME_NONNULL_END
