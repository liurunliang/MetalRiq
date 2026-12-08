#import "RHFSceneTouchClassifier.h"

#include <cstring>
#include <mutex>
#include <string>
#include <string_view>

namespace
{
constexpr unsigned kKeyA = 1u << 0;
constexpr unsigned kKeyAB = 1u << 1;
constexpr unsigned kKeyBIndep = 1u << 2;
constexpr unsigned kExtraToyControls = 1u << 3;

bool StartsWith(std::string_view s, std::string_view prefix)
{
  return s.size() >= prefix.size() && s.compare(0, prefix.size(), prefix) == 0;
}

bool EndsWith(std::string_view s, std::string_view suffix)
{
  return s.size() >= suffix.size() &&
         s.compare(s.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool IsIgnoredContentPath(std::string_view rel)
{
  if (rel == "layout/layout_msg.szs" || rel == "layout/layout_common.szs" ||
      rel == "layout/layout_fader.szs" || rel == "rev_tengoku.brsar" ||
      rel == "Riq_I4_28_RodinNTLGProDB.szs" || rel == "RFLRes01.arc")
    return true;

  if (StartsWith(rel, "cellanim/permanent/") || StartsWith(rel, "cellanim/prologue/") ||
      StartsWith(rel, "cellanim/endless/") || StartsWith(rel, "cellanim/navi/") ||
      StartsWith(rel, "message/") || StartsWith(rel, "saveBanner") ||
      StartsWith(rel, "saveIcon"))
    return true;

  return false;
}

bool IsInherent2PStage(std::string_view stage)
{
  return stage == "boat" || stage == "kungfu" || stage == "sword" || stage == "omochi" ||
         stage == "rhythmFighterVS";
}

unsigned StageKeysForName(std::string_view stage)
{
  // Pure A-only stages (verified against SOMJ01 riq_J.bmg and main.dol):
  if (stage == "baseball" || stage == "seesaw" || stage == "date" || stage == "fork" ||
      stage == "rotation" || stage == "watch" || stage == "badminton" || stage == "muscle" ||
      stage == "flea" || stage == "fishing" || stage == "batting" || stage == "rocket" ||
      stage == "concons" || stage == "receive" || stage == "rap" || stage == "tap" ||
      stage == "metronome" || stage == "agbClap" || stage == "agbGhost" ||
      stage == "agbKanji" || stage == "agbTap" || stage == "alarm" || stage == "torchRelay" ||
      stage == "boat" || stage == "sword" || stage == "omochi")
  {
    return kKeyA;
  }

  // Stages using A + A+B chord (squeeze):
  if (stage == "robot" || stage == "tambourine" || stage == "bun" || stage == "seal" ||
      stage == "interview" || stage == "sort" || stage == "samurai" || stage == "goma" ||
      stage == "birds" || stage == "shrimp" || stage == "panel" || stage == "karateman" ||
      stage == "nightWalk" || stage == "credit" || stage == "tutorial" || stage == "frog" ||
      stage == "eatmen" || stage == "shooting" || stage == "manzai" || stage == "basket" ||
      stage == "choro" || stage == "kungfu" || stage == "rhythmFighterVS")
  {
    return kKeyA | kKeyAB;
  }

  // Hi-Hat Rhythm Toy: independent B pedal + A stick + backing-track controls (1/2/D-Pad).
  if (stage == "hihat")
    return kKeyA | kKeyBIndep | kExtraToyControls;

  // Remix wrapper adds no keys itself; its sub-scenes accumulate them.
  if (stage == "remix")
    return 0u;

  // Safe superset for any unrecognized stage name.
  return kKeyA | kKeyAB;
}

bool IsMenuLayoutPath(std::string_view rel, bool* out_shows_page_or_toy)
{
  *out_shows_page_or_toy = false;
  if (rel == "layout/layout_reading.szs" || rel == "layout/layout_mail.szs")
  {
    *out_shows_page_or_toy = true;
    return true;
  }
  return rel == "layout/layout_title.szs" || rel == "layout/layout_fileSelect.szs" ||
         rel == "layout/layout_gameSelect.szs" || rel == "layout/layout_bonusSelect.szs" ||
         rel == "layout/layout_cafe.szs" || rel == "layout/layout_cafeMenu.szs" ||
         rel == "layout/layout_grading.szs" || rel == "layout/layout_grading2P.szs" ||
         rel == "layout/layout_epilogue.szs" || rel == "layout/layout_perfect.szs" ||
         rel == "layout/layout_error.szs" || rel == "layout/layout_cafeTest.szs" ||
         rel == "layout/layout_menuTest.szs";
}

bool IsMenuCellanimDir(std::string_view dir, bool* out_shows_page_or_toy)
{
  *out_shows_page_or_toy = false;
  if (dir == "reading" || dir == "mail")
  {
    *out_shows_page_or_toy = true;
    return true;
  }
  return dir == "strap" || dir == "logo" || dir == "title" || dir == "bonusSelect" ||
         dir == "cafe" || dir == "cafeMenu" || dir == "grading" || dir == "grading2P";
}

}  // namespace

@implementation RHFSceneTouchClassifier
{
  std::mutex _mutex;
  bool _active;
  bool _is2P;
  bool _isRemix;
  bool _menuPageOrToy;
  bool _loading;
  unsigned _keyFlags;
  std::string _activeStage;
  RHFSceneTouchDescriptor _descriptor;
}

- (instancetype)init
{
  self = [super init];
  if (self)
  {
    [self resetLocked];
  }
  return self;
}

- (void)resetLocked
{
  _active = false;
  _is2P = false;
  _isRemix = false;
  _menuPageOrToy = false;
  _loading = false;
  _keyFlags = 0u;
  _activeStage.clear();
  _descriptor = RHFDefaultMenuSceneDescriptor();
}

- (RHFSceneTouchDescriptor)buildDescriptorLocked
{
  RHFSceneTouchDescriptor desc{};
  desc.isTransitionLoading = _loading ? YES : NO;
  if (!_active)
  {
    desc.mode = RHFSceneTouchModeMenu;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.twoPlayerUsesABChord = NO;
    desc.showsPageOrToyControls = _menuPageOrToy ? YES : NO;
    return desc;
  }

  desc.showsPageOrToyControls = ((_keyFlags & kExtraToyControls) != 0u) ? YES : NO;
  if (_is2P)
  {
    desc.mode = RHFSceneTouchModeGameplay2P;
    desc.twoPlayerUsesABChord = ((_keyFlags & kKeyAB) != 0u) ? YES : NO;
    desc.leftZoneKind = desc.twoPlayerUsesABChord ? RHFLeftZoneABChord : RHFLeftZoneA;
    return desc;
  }

  desc.mode = RHFSceneTouchModeGameplay1P;
  desc.twoPlayerUsesABChord = NO;
  if ((_keyFlags & kKeyAB) != 0u)
    desc.leftZoneKind = RHFLeftZoneABChord;
  else if ((_keyFlags & kKeyBIndep) != 0u)
    desc.leftZoneKind = RHFLeftZoneB;
  else
    desc.leftZoneKind = RHFLeftZoneA;
  return desc;
}

- (RHFSceneTouchDescriptor)currentDescriptor
{
  std::lock_guard lock(_mutex);
  return _descriptor;
}

- (void)reset
{
  std::lock_guard lock(_mutex);
  [self resetLocked];
}

- (BOOL)clearTransitionLoadingOutDescriptor:(RHFSceneTouchDescriptor*)outDescriptor
{
  std::lock_guard lock(_mutex);
  if (!_loading)
  {
    if (outDescriptor)
      *outDescriptor = _descriptor;
    return NO;
  }
  _loading = false;
  _descriptor = [self buildDescriptorLocked];
  if (outDescriptor)
    *outDescriptor = _descriptor;
  return YES;
}

- (BOOL)feedDiscPath:(const char*)path outDescriptor:(RHFSceneTouchDescriptor*)outDescriptor
{
  if (!path || !*path)
    return NO;

  const char* anchor = std::strstr(path, "content2/");
  if (!anchor)
    return NO;

  std::string_view rel(anchor + 9);  // after "content2/"
  if (rel.empty() || IsIgnoredContentPath(rel))
    return NO;

  std::lock_guard lock(_mutex);
  const RHFSceneTouchDescriptor before = _descriptor;
  bool triggeredLoadingPulse = false;
  bool handled = false;

  // Epilogue cellanim archive always returns to menu/result presentation.
  if (EndsWith(rel, "/cellanim_epilogue.szs"))
  {
    _active = false;
    _is2P = false;
    _isRemix = false;
    _menuPageOrToy = false;
    _keyFlags = 0u;
    _activeStage.clear();
    handled = true;
  }
  else if (StartsWith(rel, "layout/layout_prologue_") && EndsWith(rel, ".szs"))
  {
    constexpr std::string_view kPrefix = "layout/layout_prologue_";
    constexpr std::string_view kSuffix = ".szs";
    std::string_view stem = rel.substr(kPrefix.size(), rel.size() - kPrefix.size() - kSuffix.size());
    const size_t sep = stem.rfind('_');
    if (sep != std::string_view::npos && sep > 0 && sep + 1 < stem.size())
    {
      std::string_view stage = stem.substr(0, sep);
      std::string_view variant = stem.substr(sep + 1);
      _active = true;
      _menuPageOrToy = false;
      _keyFlags = 0u;
      _activeStage.assign(stage);
      if (variant == "2play")
      {
        _is2P = true;
        _isRemix = false;
        _keyFlags = StageKeysForName(stage);
      }
      else if (stage == "remix")
      {
        _is2P = false;
        _isRemix = true;
        _keyFlags = 0u;  // Accumulated by sub-scene cellanim/<substage>/remix<NN>/cellanim.szs
      }
      else
      {
        _is2P = IsInherent2PStage(stage);
        _isRemix = false;
        _keyFlags = StageKeysForName(stage);
      }
      _loading = true;
      triggeredLoadingPulse = true;
      handled = true;
    }
  }
  else if (StartsWith(rel, "layout/"))
  {
    bool pageOrToy = false;
    if (IsMenuLayoutPath(rel, &pageOrToy))
    {
      _active = false;
      _is2P = false;
      _isRemix = false;
      _menuPageOrToy = pageOrToy;
      _keyFlags = 0u;
      _activeStage.clear();
      _loading = true;
      triggeredLoadingPulse = true;
      handled = true;
    }
    else if (StartsWith(rel, "layout/layout_") && EndsWith(rel, ".szs"))
    {
      // Stage-owned HUD layout (e.g. layout_baseball.szs, layout_hihat.szs, layout_nightWalk.szs,
      // layout_credit.szs, layout_robot.szs, layout_shrimp.szs).
      constexpr std::string_view kPrefix = "layout/layout_";
      constexpr std::string_view kSuffix = ".szs";
      std::string_view stage =
          rel.substr(kPrefix.size(), rel.size() - kPrefix.size() - kSuffix.size());
      if (!stage.empty())
      {
        if (!_active)
        {
          _active = true;
          _is2P = IsInherent2PStage(stage);
          _isRemix = false;
          _keyFlags = 0u;
          _activeStage.assign(stage);
          _loading = true;
          triggeredLoadingPulse = true;
        }
        _menuPageOrToy = false;
        _keyFlags |= StageKeysForName(stage);
        handled = true;
      }
    }
  }
  else if (StartsWith(rel, "cellanim/"))
  {
    std::string_view rest = rel.substr(9);  // after "cellanim/"
    const size_t slash1 = rest.find('/');
    if (slash1 != std::string_view::npos && slash1 > 0)
    {
      std::string_view stage = rest.substr(0, slash1);
      std::string_view afterStage = rest.substr(slash1 + 1);
      const size_t slash2 = afterStage.find('/');
      std::string_view variant =
          (slash2 != std::string_view::npos) ? afterStage.substr(0, slash2) : std::string_view{};

      bool pageOrToy = false;
      if (IsMenuCellanimDir(stage, &pageOrToy))
      {
        _active = false;
        _is2P = false;
        _isRemix = false;
        _menuPageOrToy = pageOrToy;
        _keyFlags = 0u;
        _activeStage.clear();
        handled = true;
      }
      else
      {
        const bool isRemixSubscene = StartsWith(variant, "remix");
        if (stage == "remix")
        {
          if (!_active)
          {
            _active = true;
            _is2P = false;
            _keyFlags = 0u;
            _activeStage = "remix";
          }
          _isRemix = true;
        }
        else if (!_active)
        {
          _active = true;
          _is2P = false;
          _isRemix = isRemixSubscene;
          _keyFlags = 0u;
          _activeStage.assign(stage);
        }
        else if (!_isRemix && !isRemixSubscene && _activeStage != stage)
        {
          // Direct stage-to-stage transition outside a remix (do not leak previous stage's keys).
          _is2P = false;
          _keyFlags = 0u;
          _activeStage.assign(stage);
        }
        if (isRemixSubscene)
          _isRemix = true;

        if (variant == "2play" || IsInherent2PStage(stage))
          _is2P = true;

        _menuPageOrToy = false;
        _keyFlags |= StageKeysForName(stage);
        handled = true;
      }
    }
  }

  if (!handled)
    return NO;

  _descriptor = [self buildDescriptorLocked];
  if (outDescriptor)
    *outDescriptor = _descriptor;

  return (!RHFSceneTouchDescriptorsEqual(before, _descriptor) || triggeredLoadingPulse) ? YES : NO;
}

@end
