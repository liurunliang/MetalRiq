#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, RHFSceneTouchMode) {
  RHFSceneTouchModeMenu = 0,
  RHFSceneTouchModeGameplay1P = 1,
  RHFSceneTouchModeGameplay2P = 2,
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
  BOOL isTransitionLoading;
} RHFSceneTouchDescriptor;

static inline BOOL RHFSceneTouchDescriptorsEqual(RHFSceneTouchDescriptor a,
                                                 RHFSceneTouchDescriptor b)
{
  return a.mode == b.mode && a.leftZoneKind == b.leftZoneKind &&
         a.twoPlayerUsesABChord == b.twoPlayerUsesABChord &&
         a.showsPageOrToyControls == b.showsPageOrToyControls &&
         a.isTransitionLoading == b.isTransitionLoading;
}

static inline RHFSceneTouchDescriptor RHFDefaultMenuSceneDescriptor(void)
{
  RHFSceneTouchDescriptor desc{};
  desc.mode = RHFSceneTouchModeMenu;
  desc.leftZoneKind = RHFLeftZoneA;
  desc.twoPlayerUsesABChord = NO;
  desc.showsPageOrToyControls = NO;
  desc.isTransitionLoading = NO;
  return desc;
}

NS_ASSUME_NONNULL_BEGIN

// Zero-JIT scene & per-stage input classifier for SOMJ01 (Rhythm Heaven Fever / みんなのリズム天国).
// Inspired by MZhao-ouo/Touchable's rh_touch.c, mapped directly to SOMJ01's content2/ archives.
@interface RHFSceneTouchClassifier : NSObject

@property(nonatomic, readonly) RHFSceneTouchDescriptor currentDescriptor;

- (void)reset;
// Feed a host or disc path opened by DirectoryBlob. Returns YES and fills outDescriptor
// when the active scene layout changes or a new screen-transition loading pulse begins.
- (BOOL)feedDiscPath:(const char*)path outDescriptor:(RHFSceneTouchDescriptor* _Nullable)outDescriptor;
// Clears isTransitionLoading once the transition fade/load window has settled.
- (BOOL)clearTransitionLoadingOutDescriptor:(RHFSceneTouchDescriptor* _Nullable)outDescriptor;

@end

NS_ASSUME_NONNULL_END
