#import "RHFSceneTouchClassifier.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <mutex>
#include <string>
#include <string_view>

namespace
{
constexpr unsigned kKeyA = 1u << 0;
constexpr unsigned kKeyAB = 1u << 1;
constexpr unsigned kKeyBIndep = 1u << 2;
constexpr unsigned kExtraToyControls = 1u << 3;

// Verified SOMJ01 (main.dol, r13 = 0x8032E3E0) global addresses & vtables.
constexpr uint32_t kAddrSceneManagerPtr = 0x8032769Cu;
constexpr uint32_t kAddrLayoutManagerPtr = 0x803276C8u;
constexpr uint32_t kAddrIsTwoPlayer = 0x803277B4u;
constexpr uint32_t kAddrGameSelectPointerMode = 0x803279D0u;

constexpr uint32_t kVtableSceneManager = 0x802F4780u;
constexpr uint32_t kVtableExBtnPaneManager = 0x802F4AC0u;
constexpr uint32_t kVtableGameSelectBtnMgr = 0x802F3828u;

constexpr uint32_t kVtablePauseLayout = 0x802F0FDCu;
// Note: 0x802F0FA0 is CCursorLayout (not a pause overlay) and 0x802F7670 is CBatteryLayout.
constexpr uint32_t kVtableCommonDialogLayout = 0x802F39C0u;
constexpr uint32_t kVtableIconSelectLayout = 0x802F7CB0u;
constexpr uint32_t kVtableFileSelectLayout = 0x802F5150u;
constexpr uint32_t kVtableGameSelect1PLayout = 0x802ECFA4u;
constexpr uint32_t kVtableGameSelect2PLayout = 0x802F72FCu;
constexpr uint32_t kVtableBonusSelectLayout = 0x802F6774u;
constexpr uint32_t kVtableCafeLayout = 0x802F5A60u;
constexpr uint32_t kVtableCafeMenuLayout = 0x802F74E0u;
constexpr uint32_t kVtableReadingLayout = 0x802F75FCu;

constexpr int kMaxPaneDepth = 16;
constexpr uint8_t kMaxLayoutCount = 32;
constexpr float kButtonTouchPad = 10.0f;
constexpr float kCornerTouchPad = 18.0f;

constexpr bool IsValidGuestAddr(uint32_t addr)
{
  return (addr >= 0x80000000u && addr <= 0x817FFFC0u) ||
         (addr >= 0x90000000u && addr <= 0x93FFFFC0u);
}

struct GuestMem
{
  RHFGuestMemoryReadFn read = nullptr;
  RHFGuestMemoryWriteFn write = nullptr;
  void* ctx = nullptr;

  bool ReadU8(uint32_t addr, uint8_t* out) const
  {
    if (!read || !IsValidGuestAddr(addr))
      return false;
    return read(addr, out, 1, ctx);
  }

  uint8_t ReadU8Or(uint32_t addr, uint8_t fallback = 0) const
  {
    uint8_t v = fallback;
    return ReadU8(addr, &v) ? v : fallback;
  }

  int8_t ReadS8Or(uint32_t addr, int8_t fallback = -1) const
  {
    uint8_t v = 0;
    return ReadU8(addr, &v) ? static_cast<int8_t>(v) : fallback;
  }

  bool ReadU32BE(uint32_t addr, uint32_t* out) const
  {
    if (!read || !IsValidGuestAddr(addr))
      return false;
    uint32_t raw = 0;
    if (!read(addr, &raw, 4, ctx))
      return false;
    *out = __builtin_bswap32(raw);
    return true;
  }

  uint32_t ReadU32BEOr(uint32_t addr, uint32_t fallback = 0) const
  {
    uint32_t v = fallback;
    return ReadU32BE(addr, &v) ? v : fallback;
  }

  int32_t ReadS32BEOr(uint32_t addr, int32_t fallback = 0) const
  {
    uint32_t v = 0;
    return ReadU32BE(addr, &v) ? static_cast<int32_t>(v) : fallback;
  }

  bool ReadF32BE(uint32_t addr, float* out) const
  {
    uint32_t bits = 0;
    if (!ReadU32BE(addr, &bits))
      return false;
    float f = 0.0f;
    std::memcpy(&f, &bits, sizeof(float));
    *out = f;
    return true;
  }

  float ReadF32BEOr(uint32_t addr, float fallback = 0.0f) const
  {
    float f = fallback;
    return (ReadF32BE(addr, &f) && std::isfinite(f)) ? f : fallback;
  }

  bool WriteU8(uint32_t addr, uint8_t val) const
  {
    if (!write || !IsValidGuestAddr(addr))
      return false;
    return write(addr, &val, 1, ctx);
  }

  bool WriteU32BE(uint32_t addr, uint32_t val) const
  {
    if (!write || !IsValidGuestAddr(addr))
      return false;
    const uint32_t be = __builtin_bswap32(val);
    return write(addr, &be, 4, ctx);
  }
};

struct LayoutRect
{
  float minX = 0.0f;
  float maxX = 0.0f;
  float minY = 0.0f;
  float maxY = 0.0f;
};

struct DrawContext
{
  float canvasW = 608.0f;
  float canvasH = 456.0f;
  bool isWidescreen = false;
  float locAdjScaleX = 1.0f;
};

DrawContext ReadDrawContext(const GuestMem& mem, uint32_t layout, uint32_t drawInfo)
{
  DrawContext dc{};
  const uint32_t lyt = mem.ReadU32BEOr(layout + 4u);
  if (IsValidGuestAddr(lyt))
  {
    const float w = mem.ReadF32BEOr(lyt + 24u, 608.0f);
    const float h = mem.ReadF32BEOr(lyt + 28u, 456.0f);
    if (w > 1.0f && w < 4096.0f)
      dc.canvasW = w;
    if (h > 1.0f && h < 4096.0f)
      dc.canvasH = h;
  }
  if (IsValidGuestAddr(drawInfo))
  {
    const uint8_t flags = mem.ReadU8Or(drawInfo + 80u, 0u);
    dc.isWidescreen = (((flags >> 5) & 1u) != 0u);
    if (dc.isWidescreen)
    {
      const float sx = mem.ReadF32BEOr(drawInfo + 68u, 1.0f);
      if (std::isfinite(sx) && sx > 0.1f && sx < 4.0f)
        dc.locAdjScaleX = sx;
    }
  }
  return dc;
}

bool IsPaneTreeVisible(const GuestMem& mem, uint32_t pane)
{
  uint32_t cur = pane;
  for (int depth = 0; depth < kMaxPaneDepth && IsValidGuestAddr(cur); ++depth)
  {
    if ((mem.ReadU8Or(cur + 187u, 0u) & 0x01u) == 0u)
      return false;
    cur = mem.ReadU32BEOr(cur + 12u, 0u);
  }
  return true;
}

// Matches CBtnPane::HitTest local box check at 0x801DAD04..0x801DADD0:
// returns true if pane or any ancestor has locationAdjust flag (bit 2 = 0x04).
bool HasSelfOrAncestorLocationAdjust(const GuestMem& mem, uint32_t pane, bool isWidescreen)
{
  if (!isWidescreen)
    return false;
  uint32_t cur = pane;
  for (int depth = 0; depth < kMaxPaneDepth && IsValidGuestAddr(cur); ++depth)
  {
    if ((mem.ReadU8Or(cur + 187u, 0u) & 0x04u) != 0u)
      return true;
    cur = mem.ReadU32BEOr(cur + 12u, 0u);
  }
  return false;
}

// Matches CBtnPane::HitTest translation loop at 0x801DAE04..0x801DAF00:
// returns true if any strict ancestor (mpParent and above) has locationAdjust flag (0x04).
bool HasStrictAncestorLocationAdjust(const GuestMem& mem, uint32_t pane, bool isWidescreen)
{
  if (!isWidescreen || !IsValidGuestAddr(pane))
    return false;
  const uint32_t parent = mem.ReadU32BEOr(pane + 12u, 0u);
  return HasSelfOrAncestorLocationAdjust(mem, parent, true);
}

// Computes exact nw4r::lyt::Pane bounding rect matching 0x8019DCA0 + 0x801DAC60.
bool ComputePaneWorldRect(const GuestMem& mem, uint32_t pane, const DrawContext& dc,
                          LayoutRect* outRect)
{
  if (!IsValidGuestAddr(pane) || !IsPaneTreeVisible(mem, pane))
    return false;

  const float w = mem.ReadF32BEOr(pane + 76u, 0.0f);
  const float h = mem.ReadF32BEOr(pane + 80u, 0.0f);
  if (!std::isfinite(w) || !std::isfinite(h) || w <= 0.0f || h <= 0.0f)
    return false;

  const uint8_t origin = mem.ReadU8Or(pane + 186u, 4u);
  const uint8_t horiz = origin % 3u;
  const uint8_t vert = origin / 3u;

  float left = (horiz == 1u) ? (-0.5f * w) : ((horiz == 2u) ? -w : 0.0f);
  float right = left + w;
  const float top = (vert == 1u) ? (0.5f * h) : ((vert == 2u) ? h : 0.0f);
  const float bottom = top - h;

  if (HasSelfOrAncestorLocationAdjust(mem, pane, dc.isWidescreen))
  {
    left *= dc.locAdjScaleX;
    right *= dc.locAdjScaleX;
  }

  float worldX = 0.0f;
  float worldY = 0.0f;
  uint32_t cur = pane;
  for (int depth = 0; depth < kMaxPaneDepth && IsValidGuestAddr(cur); ++depth)
  {
    const float tx = mem.ReadF32BEOr(cur + 44u, 0.0f);
    const float ty = mem.ReadF32BEOr(cur + 48u, 0.0f);
    worldX += HasStrictAncestorLocationAdjust(mem, cur, dc.isWidescreen)
                  ? (tx * dc.locAdjScaleX)
                  : tx;
    worldY += ty;
    cur = mem.ReadU32BEOr(cur + 12u, 0u);
  }

  outRect->minX = std::min(left, right) + worldX;
  outRect->maxX = std::max(left, right) + worldX;
  outRect->minY = std::min(bottom, top) + worldY;
  outRect->maxY = std::max(bottom, top) + worldY;
  return true;
}

bool IsLayoutActive(const GuestMem& mem, uint32_t layout)
{
  return IsValidGuestAddr(layout) && mem.ReadU8Or(layout + 16u, 1u) != 0u &&
         mem.ReadU8Or(layout + 17u, 1u) != 0u;
}

// Verified in SOMJ01 main.dol (0x8008EEB4, 0x8008F2F0, 0x80090088, 0x801DAC74):
// CBtnPane+36 is u8 mEnabled (non-zero = enabled, 0 = disabled).
bool IsBtnPaneEnabled(const GuestMem& mem, uint32_t btn)
{
  return IsValidGuestAddr(btn) && mem.ReadU8Or(btn + 36u, 0u) != 0u;
}

void ClearHoverAnimIfIdle(const GuestMem& mem, uint32_t targetBtn)
{
  if (!IsValidGuestAddr(targetBtn) || mem.ReadU32BEOr(targetBtn + 8u, 0u) != 0u)
    return;
  const uint32_t hoverAnim = mem.ReadU32BEOr(targetBtn + 16u, 0u);
  if (IsValidGuestAddr(hoverAnim) && mem.ReadU8Or(hoverAnim + 24u, 0u) != 0u)
    mem.WriteU8(hoverAnim + 24u, 0u);
}

bool PointInRect(float px, float py, const LayoutRect& r, float pad)
{
  return px >= (r.minX - pad) && px <= (r.maxX + pad) && py >= (r.minY - pad) &&
         py <= (r.maxY + pad);
}

int HitTestButtonRange(const GuestMem& mem, uint32_t mgr, const DrawContext& dc, float ptX,
                       float ptY, int startIdx, int endExclusive, float pad)
{
  if (!IsValidGuestAddr(mgr))
    return -1;
  const uint8_t count = mem.ReadU8Or(mgr + 20u, 0u);
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (count == 0 || !IsValidGuestAddr(btnsArr))
    return -1;

  const int lo = std::max(0, startIdx);
  const int hi = std::min<int>(count, endExclusive);

  int bestIdx = -1;
  bool bestExact = false;
  float bestDistSq = std::numeric_limits<float>::max();

  const float clipHalfW = dc.canvasW * 0.55f;
  const float clipHalfH = dc.canvasH * 0.55f;

  for (int i = lo; i < hi; ++i)
  {
    const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(i) * 4u, 0u);
    if (!IsBtnPaneEnabled(mem, btn))
      continue;

    const uint32_t pane = mem.ReadU32BEOr(btn + 4u, 0u);
    LayoutRect r{};
    if (!ComputePaneWorldRect(mem, pane, dc, &r))
      continue;

    if (r.maxX < -clipHalfW || r.minX > clipHalfW || r.maxY < -clipHalfH || r.minY > clipHalfH)
      continue;

    const bool exact = PointInRect(ptX, ptY, r, 0.0f);
    if (!exact && !PointInRect(ptX, ptY, r, pad))
      continue;

    const float cx = (r.minX + r.maxX) * 0.5f;
    const float cy = (r.minY + r.maxY) * 0.5f;
    const float dx = ptX - cx;
    const float dy = ptY - cy;
    const float distSq = dx * dx + dy * dy;

    if (bestIdx < 0 || (exact && !bestExact) || (exact == bestExact && distSq < bestDistSq))
    {
      bestIdx = i;
      bestExact = exact;
      bestDistSq = distSq;
    }
  }
  return bestIdx;
}

bool IsButtonEnabled(const GuestMem& mem, uint32_t mgr, int index)
{
  if (!IsValidGuestAddr(mgr) || index < 0)
    return false;
  const uint8_t count = mem.ReadU8Or(mgr + 20u, 0u);
  if (index >= static_cast<int>(count))
    return false;
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (!IsValidGuestAddr(btnsArr))
    return false;
  const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(index) * 4u, 0u);
  return IsBtnPaneEnabled(mem, btn);
}

bool IsGameplaySceneId(int32_t sid)
{
  return (sid >= 1 && sid <= 42) || (sid >= 44 && sid <= 49) || sid == 65;
}

bool IsInherent2PSceneId(int32_t sid)
{
  return sid == 33 || sid == 34 || sid == 35 || sid == 36 || sid == 44;
}

unsigned StageKeysForSceneId(int32_t sid)
{
  switch (sid)
  {
  // Pure A-only stages
  case 1:   // badminton
  case 2:   // baseball
  case 3:   // batting
  case 6:   // concons
  case 7:   // date
  case 8:   // fishing
  case 9:   // flea
  case 10:  // fork
  case 14:  // muscle
  case 16:  // rap
  case 17:  // receive
  case 19:  // rocket
  case 20:  // rotation
  case 23:  // seesaw
  case 27:  // tap
  case 28:  // watch
  case 29:  // alarm
  case 33:  // boat (2P)
  case 35:  // omochi (2P)
  case 36:  // sword (2P)
  case 37:  // torchRelay
  case 41:  // choro
  case 45:  // agbClap
  case 46:  // agbGhost
  case 47:  // agbKanji
  case 48:  // agbTap
    return kKeyA;

  // Hi-Hat Rhythm Toy: independent B pedal + A stick + toy controls
  case 42:
    return kKeyA | kKeyBIndep | kExtraToyControls;

  // Stages using A + A+B chord (squeeze)
  case 4:   // birds
  case 5:   // bun
  case 11:  // goma
  case 12:  // interview
  case 13:  // karateman
  case 15:  // panel
  case 18:  // robot
  case 21:  // samurai
  case 22:  // seal
  case 24:  // shrimp
  case 25:  // sort
  case 26:  // tambourine
  case 30:  // eatmen
  case 31:  // manzai
  case 32:  // shooting
  case 34:  // kungfu (2P)
  case 38:  // basket
  case 39:  // tutorial
  case 40:  // frog
  case 44:  // rhythmFighterVS (2P)
  case 49:  // nightWalk
  case 65:  // credit
  default:
    return kKeyA | kKeyAB;
  }
}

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
  if (stage == "baseball" || stage == "seesaw" || stage == "date" || stage == "fork" ||
      stage == "rotation" || stage == "watch" || stage == "badminton" || stage == "muscle" ||
      stage == "flea" || stage == "fishing" || stage == "batting" || stage == "rocket" ||
      stage == "concons" || stage == "receive" || stage == "rap" || stage == "tap" ||
      stage == "metronome" || stage == "agbClap" || stage == "agbGhost" ||
      stage == "agbKanji" || stage == "agbTap" || stage == "alarm" || stage == "torchRelay" ||
      stage == "boat" || stage == "sword" || stage == "omochi" || stage == "choro")
  {
    return kKeyA;
  }

  if (stage == "robot" || stage == "tambourine" || stage == "bun" || stage == "seal" ||
      stage == "interview" || stage == "sort" || stage == "samurai" || stage == "goma" ||
      stage == "birds" || stage == "shrimp" || stage == "panel" || stage == "karateman" ||
      stage == "nightWalk" || stage == "credit" || stage == "tutorial" || stage == "frog" ||
      stage == "eatmen" || stage == "shooting" || stage == "manzai" || stage == "basket" ||
      stage == "kungfu" || stage == "rhythmFighterVS")
  {
    return kKeyA | kKeyAB;
  }

  if (stage == "hihat")
    return kKeyA | kKeyBIndep | kExtraToyControls;

  if (stage == "remix")
    return 0u;

  return kKeyA | kKeyAB;
}

bool ClassifyMenuLayoutPath(std::string_view rel, RHFSceneTouchMode* outMode,
                            bool* outShowsBack, bool* outPageOrToy)
{
  *outShowsBack = false;
  *outPageOrToy = false;
  if (rel == "layout/layout_title.szs")
  {
    *outMode = RHFSceneTouchModeTitleAB;
    return true;
  }
  if (rel == "layout/layout_grading.szs" || rel == "layout/layout_grading2P.szs" ||
      rel == "layout/layout_epilogue.szs" || rel == "layout/layout_perfect.szs" ||
      rel == "layout/layout_error.szs")
  {
    *outMode = RHFSceneTouchModeTapAdvanceA;
    return true;
  }
  if (rel == "layout/layout_mail.szs")
  {
    *outMode = RHFSceneTouchModeTapAdvanceA;
    *outShowsBack = true;
    return true;
  }
  if (rel == "layout/layout_reading.szs")
  {
    *outMode = RHFSceneTouchModeDirectMenu;
    *outShowsBack = true;
    *outPageOrToy = true;
    return true;
  }
  if (rel == "layout/layout_fileSelect.szs" || rel == "layout/layout_gameSelect.szs" ||
      rel == "layout/layout_bonusSelect.szs" || rel == "layout/layout_cafe.szs" ||
      rel == "layout/layout_cafeMenu.szs" || rel == "layout/layout_cafeTest.szs" ||
      rel == "layout/layout_menuTest.szs")
  {
    *outMode = RHFSceneTouchModeDirectMenu;
    *outShowsBack = true;
    return true;
  }
  return false;
}

bool ClassifyMenuCellanimDir(std::string_view dir, RHFSceneTouchMode* outMode,
                             bool* outShowsBack, bool* outPageOrToy)
{
  *outShowsBack = false;
  *outPageOrToy = false;
  if (dir == "title")
  {
    *outMode = RHFSceneTouchModeTitleAB;
    return true;
  }
  if (dir == "strap" || dir == "logo" || dir == "grading" || dir == "grading2P")
  {
    *outMode = RHFSceneTouchModeTapAdvanceA;
    return true;
  }
  if (dir == "mail")
  {
    *outMode = RHFSceneTouchModeTapAdvanceA;
    *outShowsBack = true;
    return true;
  }
  if (dir == "reading")
  {
    *outMode = RHFSceneTouchModeDirectMenu;
    *outShowsBack = true;
    *outPageOrToy = true;
    return true;
  }
  if (dir == "bonusSelect" || dir == "cafe" || dir == "cafeMenu")
  {
    *outMode = RHFSceneTouchModeDirectMenu;
    *outShowsBack = true;
    return true;
  }
  return false;
}

struct PendingTap
{
  bool valid = false;
  double nx = 0.0;
  double ny = 0.0;
};

struct PendingPan
{
  bool hasDelta = false;
  double dx = 0.0;
  double dy = 0.0;
  bool ended = false;
};

struct ActiveLayouts
{
  uint32_t drawInfo = 0;
  uint32_t pauseLayout = 0;
  uint32_t commonDialog = 0;
  uint32_t iconSelect = 0;
  uint32_t fileSelect = 0;
  uint32_t gameSelect1P = 0;
  uint32_t gameSelect2P = 0;
  uint32_t bonusSelect = 0;
  uint32_t cafeLayout = 0;
  uint32_t cafeMenu = 0;
  uint32_t readingLayout = 0;
};

ActiveLayouts ScanActiveLayouts(const GuestMem& mem)
{
  ActiveLayouts out{};
  const uint32_t layoutMgr = mem.ReadU32BEOr(kAddrLayoutManagerPtr, 0u);
  if (!IsValidGuestAddr(layoutMgr))
    return out;

  out.drawInfo = mem.ReadU32BEOr(layoutMgr + 76u, 0u);
  const uint8_t count = std::min<uint8_t>(mem.ReadU8Or(layoutMgr + 81u, 0u), kMaxLayoutCount);
  const uint32_t arr = mem.ReadU32BEOr(layoutMgr + 84u, 0u);
  if (count == 0 || !IsValidGuestAddr(arr))
    return out;

  for (uint8_t i = 0; i < count; ++i)
  {
    const uint32_t layout = mem.ReadU32BEOr(arr + static_cast<uint32_t>(i) * 4u, 0u);
    if (!IsValidGuestAddr(layout))
      continue;
    const uint32_t vt = mem.ReadU32BEOr(layout, 0u);
    if (vt == kVtablePauseLayout)
    {
      if (out.pauseLayout == 0 || mem.ReadU8Or(layout + 28u, 0u) != 0u)
        out.pauseLayout = layout;
      continue;
    }
    if (!IsLayoutActive(mem, layout))
      continue;
    switch (vt)
    {
    case kVtableCommonDialogLayout:
      out.commonDialog = layout;
      break;
    case kVtableIconSelectLayout:
      out.iconSelect = layout;
      break;
    case kVtableFileSelectLayout:
      out.fileSelect = layout;
      break;
    case kVtableGameSelect1PLayout:
      out.gameSelect1P = layout;
      break;
    case kVtableGameSelect2PLayout:
      out.gameSelect2P = layout;
      break;
    case kVtableBonusSelectLayout:
      out.bonusSelect = layout;
      break;
    case kVtableCafeLayout:
      out.cafeLayout = layout;
      break;
    case kVtableCafeMenuLayout:
      out.cafeMenu = layout;
      break;
    case kVtableReadingLayout:
      out.readingLayout = layout;
      break;
    default:
      break;
    }
  }
  return out;
}

uint32_t ActiveFileSelectMgrOffset(uint32_t st)
{
  switch (st)
  {
  case 1:
    return 44u;  // 4 file slots
  case 6:
    return 48u;  // 4 file action buttons (Start / Change / Delete / Back)
  case 9:
    return 52u;  // 17 name entry buttons
  case 12:
    return 56u;  // 13 Mii select buttons
  case 14:
    return 60u;  // 1 OK dialog button
  case 17:
    return 64u;  // 2 Yes/No dialog buttons
  case 20:
    return 68u;  // 1 NG dialog button
  default:
    return 0u;
  }
}

uint32_t ActiveIconSelectMgrOffset(uint32_t st)
{
  switch (st)
  {
  case 3:
    return 36u;  // 16 icons
  case 6:
    return 40u;  // 13 Mii/nav buttons
  case 8:
    return 44u;  // 2 Yes/No buttons
  case 12:
    return 48u;  // 1 OK button
  default:
    return 0u;
  }
}

enum class SeqKind
{
  Idle,
  Pulse,
  ExBtnMgrClick,
  GameSelect1PClick,
};

enum class SeqPhase
{
  Idle,
  FocusWait,
  ReleaseNav,
  ConfirmA,
  ReleaseA,
};

void ClearHoverAnimIfPlaying(const GuestMem& mem, uint32_t btn)
{
  if (!IsValidGuestAddr(btn))
    return;
  const uint32_t hoverAnim = mem.ReadU32BEOr(btn + 16u, 0u);
  if (IsValidGuestAddr(hoverAnim) && mem.ReadU8Or(hoverAnim + 24u, 0u) != 0u)
    mem.WriteU8(hoverAnim + 24u, 0u);
}

uint32_t ResolveGameSelect1PButton(const GuestMem& mem, uint32_t layout, uint32_t mgr, int index)
{
  if (index < 0 || index >= 57)
    return 0u;
  const uint8_t count = mem.ReadU8Or(mgr + 20u, 0u);
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (index < static_cast<int>(count) && IsValidGuestAddr(btnsArr))
  {
    const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(index) * 4u, 0u);
    if (IsValidGuestAddr(btn))
      return btn;
  }
  if (index == 55)
    return layout + 4860u;
  if (index == 56)
    return layout + 4916u;
  return 0u;
}

bool IsGameSelect1PButtonExclusivelyFocused(const GuestMem& mem, uint32_t layout, uint32_t mgr,
                                            int targetIdx, uint32_t targetBtn)
{
  if (!IsValidGuestAddr(targetBtn) || mem.ReadU32BEOr(targetBtn + 8u, 0u) != 1u)
    return false;
  if (targetIdx < 55)
  {
    if (mem.ReadS8Or(layout + 5429u, -1) != targetIdx ||
        mem.ReadU32BEOr(layout + 4868u, 0u) != 0u || mem.ReadU32BEOr(layout + 4924u, 0u) != 0u)
      return false;
  }
  else if (targetIdx == 55)
  {
    if (mem.ReadU32BEOr(layout + 4868u, 0u) != 1u || mem.ReadU32BEOr(layout + 4924u, 0u) != 0u)
      return false;
  }
  else if (targetIdx == 56)
  {
    if (mem.ReadU32BEOr(layout + 4868u, 0u) != 0u || mem.ReadU32BEOr(layout + 4924u, 0u) != 1u)
      return false;
  }

  const uint8_t count = std::min<uint8_t>(mem.ReadU8Or(mgr + 20u, 0u), 57u);
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (!IsValidGuestAddr(btnsArr))
    return true;

  for (int i = 0; i < static_cast<int>(count); ++i)
  {
    if (i == targetIdx)
      continue;
    const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(i) * 4u, 0u);
    if (IsValidGuestAddr(btn) && mem.ReadU32BEOr(btn + 8u, 0u) != 0u)
      return false;
  }
  return true;
}

void ClearOtherGameSelect1PHoverAnims(const GuestMem& mem, uint32_t mgr, int targetIdx)
{
  const uint8_t count = std::min<uint8_t>(mem.ReadU8Or(mgr + 20u, 0u), 57u);
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (!IsValidGuestAddr(btnsArr))
    return;
  for (int i = 0; i < static_cast<int>(count); ++i)
  {
    if (i == targetIdx)
      continue;
    const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(i) * 4u, 0u);
    if (IsValidGuestAddr(btn) && mem.ReadU32BEOr(btn + 8u, 0u) == 1u)
      ClearHoverAnimIfPlaying(mem, btn);
  }
}

struct MenuBridgeSequencer
{
  SeqKind kind = SeqKind::Idle;
  SeqPhase phase = SeqPhase::Idle;
  int phaseFrames = 0;

  RHFWiiButtonMask pulseMask = RHFWiiButtonNone;
  int pulseFrames = 0;

  uint32_t layout = 0;
  uint32_t mgr = 0;
  uint32_t targetBtn = 0;
  int targetIdx = -1;
  uint32_t stateAddr = 0;
  uint32_t expectedState = 0;

  bool patchActive = false;
  uint32_t patchAddr = 0;
  uint8_t patchOrigByte = 0;

  bool IsBusy() const { return kind != SeqKind::Idle; }

  void RestorePatch(const GuestMem& mem)
  {
    if (patchActive)
    {
      mem.WriteU8(patchAddr, patchOrigByte);
      patchActive = false;
      patchAddr = 0;
      patchOrigByte = 0;
    }
  }

  void Clear(const GuestMem* mem)
  {
    if (mem)
      RestorePatch(*mem);
    else
    {
      patchActive = false;
      patchAddr = 0;
      patchOrigByte = 0;
    }
    kind = SeqKind::Idle;
    phase = SeqPhase::Idle;
    phaseFrames = 0;
    pulseMask = RHFWiiButtonNone;
    pulseFrames = 0;
    layout = 0;
    mgr = 0;
    targetBtn = 0;
    targetIdx = -1;
    stateAddr = 0;
    expectedState = 0;
  }

  void StartPulse(RHFWiiButtonMask mask, int frames = 3)
  {
    kind = SeqKind::Pulse;
    phase = SeqPhase::ConfirmA;
    phaseFrames = 0;
    pulseMask = mask;
    pulseFrames = std::clamp(frames, 1, 8);
  }

  void StartExBtnMgrClick(uint32_t inMgr, uint32_t inTargetBtn, int inTargetIdx,
                          bool alreadyFocused, bool hasPatch, uint32_t inPatchAddr,
                          uint8_t inOrigByte, uint32_t inStateAddr, uint32_t inExpectedState)
  {
    kind = SeqKind::ExBtnMgrClick;
    phase = alreadyFocused ? SeqPhase::ConfirmA : SeqPhase::FocusWait;
    phaseFrames = 0;
    layout = 0;
    mgr = inMgr;
    targetBtn = inTargetBtn;
    targetIdx = inTargetIdx;
    stateAddr = inStateAddr;
    expectedState = inExpectedState;
    patchActive = hasPatch;
    patchAddr = hasPatch ? inPatchAddr : 0u;
    patchOrigByte = hasPatch ? inOrigByte : 0u;
  }

  void StartGameSelect1PClick(uint32_t inLayout, uint32_t inMgr, uint32_t inTargetBtn,
                              int inTargetIdx, bool alreadyFocused)
  {
    kind = SeqKind::GameSelect1PClick;
    phase = alreadyFocused ? SeqPhase::ConfirmA : SeqPhase::FocusWait;
    phaseFrames = 0;
    layout = inLayout;
    mgr = inMgr;
    targetBtn = inTargetBtn;
    targetIdx = inTargetIdx;
    stateAddr = inLayout + 5420u;
    expectedState = 0u;
    patchActive = false;
    patchAddr = 0u;
    patchOrigByte = 0u;
  }

  RHFWiiButtonMask Step(const GuestMem& mem)
  {
    if (kind == SeqKind::Idle)
      return RHFWiiButtonNone;

    if (kind == SeqKind::Pulse)
    {
      if (phase == SeqPhase::ConfirmA)
      {
        if (phaseFrames < pulseFrames)
        {
          ++phaseFrames;
          return pulseMask;
        }
        phase = SeqPhase::ReleaseA;
        phaseFrames = 0;
      }
      if (phase == SeqPhase::ReleaseA)
      {
        if (phaseFrames < 2)
        {
          ++phaseFrames;
          return RHFWiiButtonNone;
        }
      }
      Clear(&mem);
      return RHFWiiButtonNone;
    }

    const bool stateChanged =
        (stateAddr != 0u) && (mem.ReadU32BEOr(stateAddr, expectedState ^ 1u) != expectedState);

    if (kind == SeqKind::ExBtnMgrClick)
    {
      if (stateChanged || !IsValidGuestAddr(mgr) || !IsValidGuestAddr(targetBtn))
      {
        RestorePatch(mem);
        if (phase == SeqPhase::ConfirmA)
        {
          phase = SeqPhase::ReleaseA;
          phaseFrames = 0;
          return RHFWiiButtonNone;
        }
        Clear(&mem);
        return RHFWiiButtonNone;
      }

      if (phase == SeqPhase::FocusWait)
      {
        const bool focused = (mem.ReadU8Or(mgr + 12u, 1u) == 0u) &&
                             (mem.ReadS8Or(mgr + 28u, -1) == targetIdx) &&
                             (mem.ReadU32BEOr(targetBtn + 8u, 0u) == 1u) &&
                             (mem.ReadU8Or(targetBtn + 52u, 0u) != 0u);
        if (focused)
        {
          // Immediately restore the navTable byte as soon as RAM confirms focus!
          RestorePatch(mem);
          phase = SeqPhase::ReleaseNav;
          phaseFrames = 0;
          return RHFWiiButtonNone;
        }
        if (!IsBtnPaneEnabled(mem, targetBtn) || phaseFrames >= 20)
        {
          Clear(&mem);
          return RHFWiiButtonNone;
        }
        // Hold DPadLeft (with brief periodic release to re-arm rising edge if blocked by anim).
        const bool sendLeft = ((phaseFrames % 7) < 5);
        ++phaseFrames;
        return sendLeft ? RHFWiiButtonDPadLeft : RHFWiiButtonNone;
      }

      if (phase == SeqPhase::ReleaseNav)
      {
        RestorePatch(mem);
        if (phaseFrames < 2)
        {
          ++phaseFrames;
          return RHFWiiButtonNone;
        }
        phase = SeqPhase::ConfirmA;
        phaseFrames = 1;
        return RHFWiiButtonA;
      }

      if (phase == SeqPhase::ConfirmA)
      {
        const uint32_t btnState = mem.ReadU32BEOr(targetBtn + 8u, 0u);
        const bool accepted = (btnState != 1u) || (mem.ReadU8Or(targetBtn + 38u, 0u) != 0u) ||
                              (mem.ReadU8Or(targetBtn + 39u, 0u) != 0u) ||
                              !IsBtnPaneEnabled(mem, targetBtn);
        if ((accepted && phaseFrames >= 1) || phaseFrames >= 12)
        {
          phase = SeqPhase::ReleaseA;
          phaseFrames = 0;
          return RHFWiiButtonNone;
        }
        ++phaseFrames;
        return RHFWiiButtonA;
      }

      if (phase == SeqPhase::ReleaseA)
      {
        if (phaseFrames < 2)
        {
          ++phaseFrames;
          return RHFWiiButtonNone;
        }
      }
      Clear(&mem);
      return RHFWiiButtonNone;
    }

    if (kind == SeqKind::GameSelect1PClick)
    {
      if (stateChanged || !IsValidGuestAddr(layout) || !IsValidGuestAddr(mgr) ||
          !IsValidGuestAddr(targetBtn))
      {
        if (phase == SeqPhase::ConfirmA)
        {
          phase = SeqPhase::ReleaseA;
          phaseFrames = 0;
          return RHFWiiButtonNone;
        }
        Clear(&mem);
        return RHFWiiButtonNone;
      }

      if (phase == SeqPhase::FocusWait)
      {
        mem.WriteU8(kAddrGameSelectPointerMode, 0u);
        if (IsGameSelect1PButtonExclusivelyFocused(mem, layout, mgr, targetIdx, targetBtn))
        {
          phase = SeqPhase::ConfirmA;
          phaseFrames = 1;
          return RHFWiiButtonA;
        }
        if (mem.ReadU8Or(layout + 5428u, 0u) != 0u || !IsBtnPaneEnabled(mem, targetBtn) ||
            phaseFrames >= 14)
        {
          Clear(&mem);
          return RHFWiiButtonNone;
        }
        // Keep target selected and clear any blocking hoverAnim on the previously hovered button.
        ClearOtherGameSelect1PHoverAnims(mem, mgr, targetIdx);
        if (targetIdx < 55)
        {
          ClearHoverAnimIfIdle(mem, targetBtn);
          mem.WriteU32BE(layout + 4868u, 0u);
          mem.WriteU32BE(layout + 4924u, 0u);
          mem.WriteU8(layout + 5429u, static_cast<uint8_t>(targetIdx));
        }
        else if (targetIdx == 55)
        {
          mem.WriteU32BE(layout + 4868u, 1u);
          mem.WriteU32BE(layout + 4924u, 0u);
        }
        else if (targetIdx == 56)
        {
          mem.WriteU32BE(layout + 4868u, 0u);
          mem.WriteU32BE(layout + 4924u, 1u);
        }
        ++phaseFrames;
        return RHFWiiButtonNone;
      }

      if (phase == SeqPhase::ConfirmA)
      {
        const uint32_t btnState = mem.ReadU32BEOr(targetBtn + 8u, 0u);
        const bool accepted = (btnState != 1u) || (mem.ReadU8Or(targetBtn + 38u, 0u) != 0u) ||
                              (mem.ReadU8Or(targetBtn + 39u, 0u) != 0u) ||
                              (mem.ReadU8Or(layout + 5428u, 0u) != 0u);
        if ((accepted && phaseFrames >= 1) || phaseFrames >= 12)
        {
          phase = SeqPhase::ReleaseA;
          phaseFrames = 0;
          return RHFWiiButtonNone;
        }
        ++phaseFrames;
        return RHFWiiButtonA;
      }

      if (phase == SeqPhase::ReleaseA)
      {
        if (phaseFrames < 2)
        {
          ++phaseFrames;
          return RHFWiiButtonNone;
        }
      }
      Clear(&mem);
      return RHFWiiButtonNone;
    }

    Clear(&mem);
    return RHFWiiButtonNone;
  }
};

bool TriggerExBtnManagerButton(const GuestMem& mem, MenuBridgeSequencer& seq, uint32_t mgr,
                               int target, uint32_t stateAddr = 0u, uint32_t expectedState = 0u)
{
  if (!IsValidGuestAddr(mgr) || target < 0)
    return false;
  const uint8_t count = mem.ReadU8Or(mgr + 20u, 0u);
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  if (target >= static_cast<int>(count) || !IsValidGuestAddr(btnsArr))
    return false;

  const uint32_t targetBtn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(target) * 4u, 0u);
  if (!IsBtnPaneEnabled(mem, targetBtn))
    return false;

  const uint8_t directMode = mem.ReadU8Or(mgr + 12u, 1u);
  const int8_t selectedIdx = mem.ReadS8Or(mgr + 28u, -1);
  const int8_t curTarget = mem.ReadS8Or(mgr + 29u, -1);
  const uint32_t btnState = mem.ReadU32BEOr(targetBtn + 8u, 0u);
  const uint8_t selectedByDPad = mem.ReadU8Or(targetBtn + 52u, 0u);

  const bool alreadySelected =
      (directMode == 0u) && (selectedIdx == target) && (btnState == 1u) && (selectedByDPad != 0u);
  if (alreadySelected)
  {
    seq.StartExBtnMgrClick(mgr, targetBtn, target, true, false, 0u, 0u, stateAddr, expectedState);
    return true;
  }

  ClearHoverAnimIfIdle(mem, targetBtn);

  // Verified in CExBtnPaneManager::Update (0x8008F23C) & NavigateDPad (0x8008FFEC):
  // WPAD_BUTTON_LEFT (bit 31 = 0x0001) reads navTable + 4 (leftTable).
  const uint32_t navTable = mem.ReadU32BEOr(mgr + 24u, 0u);
  const uint32_t leftTable = IsValidGuestAddr(navTable) ? mem.ReadU32BEOr(navTable + 4u, 0u) : 0u;
  if (!IsValidGuestAddr(leftTable))
  {
    if (count == 1u)
    {
      seq.StartPulse(RHFWiiButtonA, 3);
      return true;
    }
    return false;
  }

  int cur = static_cast<int>(curTarget);
  if (cur < 0 || cur >= static_cast<int>(count))
    cur = 0;
  if (cur == target && count > 1u)
    cur = (target == 0) ? 1 : 0;
  if (cur != static_cast<int>(curTarget))
    mem.WriteU8(mgr + 29u, static_cast<uint8_t>(cur));
  if (selectedIdx == target)
    mem.WriteU8(mgr + 28u, 0xFFu);

  const uint32_t patchAddr = leftTable + static_cast<uint32_t>(cur);
  uint8_t orig = 0;
  if (!mem.ReadU8(patchAddr, &orig))
    return false;
  if (!mem.WriteU8(patchAddr, static_cast<uint8_t>(target)))
    return false;

  seq.StartExBtnMgrClick(mgr, targetBtn, target, false, true, patchAddr, orig, stateAddr,
                         expectedState);
  return true;
}

bool TriggerGameSelect1PButton(const GuestMem& mem, MenuBridgeSequencer& seq, uint32_t layout,
                               uint32_t mgr, int target)
{
  if (!IsValidGuestAddr(layout) || !IsValidGuestAddr(mgr) || target < 0 || target >= 57)
    return false;
  if (mem.ReadU8Or(layout + 5428u, 0u) != 0u)
    return false;

  // Keep GameSelect in cursorless mode (no floating Wii P1 hand).
  mem.WriteU8(kAddrGameSelectPointerMode, 0u);

  const uint32_t targetBtn = ResolveGameSelect1PButton(mem, layout, mgr, target);
  if (!IsBtnPaneEnabled(mem, targetBtn))
    return false;

  if (IsGameSelect1PButtonExclusivelyFocused(mem, layout, mgr, target, targetBtn))
  {
    seq.StartGameSelect1PClick(layout, mgr, targetBtn, target, true);
    return true;
  }

  ClearHoverAnimIfIdle(mem, targetBtn);
  ClearOtherGameSelect1PHoverAnims(mem, mgr, target);

  // Verified in CGameSelectLayout::CalcCursorPos (0x8007C998..0x8007CC1C):
  // - layout+4868 == 1 (btn55 Back) directly returns btn55 pane center (4864(layout)).
  // - layout+4924 == 1 (btn56 2P) directly returns btn56 pane center (4920(layout)).
  // - Otherwise layout+5429 selects grid icon 0..54.
  if (target < 55)
  {
    mem.WriteU32BE(layout + 4868u, 0u);
    mem.WriteU32BE(layout + 4924u, 0u);
    mem.WriteU8(layout + 5429u, static_cast<uint8_t>(target));
  }
  else if (target == 55)
  {
    mem.WriteU32BE(layout + 4868u, 1u);
    mem.WriteU32BE(layout + 4924u, 0u);
  }
  else if (target == 56)
  {
    mem.WriteU32BE(layout + 4868u, 0u);
    mem.WriteU32BE(layout + 4924u, 1u);
  }

  seq.StartGameSelect1PClick(layout, mgr, targetBtn, target, false);
  return true;
}

int HighestUnlockedGameSelect1PColumn(const GuestMem& mem, uint32_t mgr)
{
  const uint32_t btnsArr = mem.ReadU32BEOr(mgr + 16u, 0u);
  const uint8_t count = mem.ReadU8Or(mgr + 20u, 0u);
  if (!IsValidGuestAddr(btnsArr) || count == 0)
    return 0;

  int maxCol = 0;
  const int limit = std::min<int>(count, 55);
  for (int i = 0; i < limit; ++i)
  {
    const uint32_t btn = mem.ReadU32BEOr(btnsArr + static_cast<uint32_t>(i) * 4u, 0u);
    if (IsBtnPaneEnabled(mem, btn))
      maxCol = std::max(maxCol, i / 5);
  }
  return maxCol;
}

int FirstEnabledRowInColumn(const GuestMem& mem, uint32_t mgr, int col, int preferredRow)
{
  const int clampedCol = std::clamp(col, 0, 10);
  const int prefIdx = clampedCol * 5 + std::clamp(preferredRow, 0, 4);
  if (IsButtonEnabled(mem, mgr, prefIdx))
    return prefIdx;
  for (int r = 0; r < 5; ++r)
  {
    const int idx = clampedCol * 5 + r;
    if (IsButtonEnabled(mem, mgr, idx))
      return idx;
  }
  return prefIdx;
}

struct PrimaryLayoutInfo
{
  const char* label = "None";
  uint32_t layout = 0;
  int32_t state = -1;
};

PrimaryLayoutInfo DescribePrimaryLayout(int32_t sceneId, bool isPaused,
                                        const ActiveLayouts& layouts, const GuestMem& mem)
{
  if (isPaused && layouts.pauseLayout != 0)
    return {"Pause", layouts.pauseLayout, mem.ReadS32BEOr(layouts.pauseLayout + 32u, -1)};
  if (layouts.commonDialog != 0)
  {
    const uint32_t st = mem.ReadU32BEOr(layouts.commonDialog + 28u, 6u);
    if (st != 6u)
      return {"Dialog", layouts.commonDialog, static_cast<int32_t>(st)};
  }
  if (layouts.iconSelect != 0)
  {
    const uint32_t st = mem.ReadU32BEOr(layouts.iconSelect + 28u, 0u);
    if (st != 0u)
      return {"IconSel", layouts.iconSelect, static_cast<int32_t>(st)};
  }
  if ((sceneId == 53 || sceneId == 0) && layouts.fileSelect != 0)
    return {"FileSel", layouts.fileSelect, mem.ReadS32BEOr(layouts.fileSelect + 28u, -1)};
  if (sceneId == 54 && layouts.gameSelect1P != 0)
    return {"GameSel1P", layouts.gameSelect1P, mem.ReadS32BEOr(layouts.gameSelect1P + 5420u, -1)};
  if (sceneId == 54 && layouts.gameSelect2P != 0)
    return {"GameSel2P", layouts.gameSelect2P, mem.ReadS32BEOr(layouts.gameSelect2P + 924u, -1)};
  if (sceneId == 55 && layouts.bonusSelect != 0)
    return {"BonusSel", layouts.bonusSelect, mem.ReadS32BEOr(layouts.bonusSelect + 28u, -1)};
  if (sceneId == 62 && layouts.cafeLayout != 0)
    return {"Cafe", layouts.cafeLayout, mem.ReadS32BEOr(layouts.cafeLayout + 28u, -1)};
  if (sceneId == 63 && layouts.cafeMenu != 0)
    return {"CafeMenu", layouts.cafeMenu, mem.ReadS32BEOr(layouts.cafeMenu + 28u, -1)};
  if (sceneId == 64 && layouts.readingLayout != 0)
    return {"Reading", layouts.readingLayout, mem.ReadS32BEOr(layouts.readingLayout + 28u, -1)};
  return {};
}

struct DiagnosticSnapshot
{
  bool hasLive = false;
  int32_t sceneId = -1;
  bool isWidescreen = false;
  float canvasW = 608.0f;
  float canvasH = 456.0f;
  float locAdjScaleX = 1.0f;
  const char* layoutLabel = "None";
  int32_t layoutState = -1;
  bool hasTap = false;
  double tapNx = 0.0;
  double tapNy = 0.0;
  float tapPtX = 0.0f;
  float tapPtY = 0.0f;
  std::string tapResult;
};

}  // namespace

@implementation RHFSceneTouchClassifier
{
  std::mutex _mutex;
  bool _hasLiveScene;
  int32_t _lastSceneId;
  bool _active;
  bool _is2P;
  bool _isRemix;
  bool _menuPageOrToy;
  bool _menuShowsBack;
  RHFSceneTouchMode _fallbackMenuMode;
  bool _loading;
  unsigned _keyFlags;
  std::string _activeStage;
  RHFSceneTouchDescriptor _descriptor;

  // Queued UIKit gestures consumed on the 60 Hz CPU thread.
  PendingTap _pendingTap;
  PendingPan _pendingPan;

  // CPU-thread-only native menu bridge state.
  double _panAccumX;
  double _panAccumY;
  MenuBridgeSequencer _seq;
  RHFWiiButtonMask _lastBridgeMask;

  // Protected by _mutex.
  DiagnosticSnapshot _diag;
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
  _hasLiveScene = false;
  _lastSceneId = -1;
  _active = false;
  _is2P = false;
  _isRemix = false;
  _menuPageOrToy = false;
  _menuShowsBack = false;
  _fallbackMenuMode = RHFSceneTouchModeTapAdvanceA;
  _loading = false;
  _keyFlags = 0u;
  _activeStage.clear();
  _descriptor = RHFDefaultMenuSceneDescriptor();
  _pendingTap = {};
  _pendingPan = {};
  _panAccumX = 0.0;
  _panAccumY = 0.0;
  _seq.Clear(nullptr);
  _lastBridgeMask = RHFWiiButtonNone;
  _diag = {};
}

- (RHFSceneTouchDescriptor)buildFallbackDescriptorLocked
{
  RHFSceneTouchDescriptor desc{};
  desc.isTransitionLoading = _loading ? YES : NO;
  desc.isPauseOverlay = NO;
  if (!_active)
  {
    desc.mode = _fallbackMenuMode;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.twoPlayerUsesABChord = NO;
    desc.showsPageOrToyControls = _menuPageOrToy ? YES : NO;
    desc.showsBackButton = _menuShowsBack ? YES : NO;
    return desc;
  }

  desc.showsPageOrToyControls = ((_keyFlags & kExtraToyControls) != 0u) ? YES : NO;
  desc.showsBackButton = NO;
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

- (RHFSceneTouchDescriptor)buildLiveDescriptorForSceneId:(int32_t)sceneId
                                             isTwoPlayer:(bool)isTwoPlayer
                                                isPaused:(bool)isPaused
                                         hasModalOverlay:(bool)hasModalOverlay
                                           hasFileSelect:(bool)hasFileSelect
                                         isTransitioning:(bool)isTransitioning
{
  RHFSceneTouchDescriptor desc{};
  if (isPaused)
  {
    desc.mode = RHFSceneTouchModeDirectMenu;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.twoPlayerUsesABChord = NO;
    desc.showsPageOrToyControls = NO;
    // CPauseLayout (0x8003A7C8..0x8003A854) accepts A/+ to continue and Minus (-) to quit;
    // B is ignored on the pause overlay, so show Minus/Plus instead of Back (B).
    desc.showsBackButton = NO;
    desc.isPauseOverlay = YES;
    desc.isTransitionLoading = NO;
    return desc;
  }

  desc.isPauseOverlay = NO;
  desc.isTransitionLoading = isTransitioning ? YES : NO;

  if (hasModalOverlay)
  {
    desc.mode = RHFSceneTouchModeDirectMenu;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.showsBackButton = YES;
    return desc;
  }

  // Verified in CSceneTitle::Init (0x800949E0): sceneId stays 53 for BOTH
  // Title::CMyLayoutT ("Press A+B") and Title::CMyLayoutF (File Select).
  if (sceneId == 53 && !hasFileSelect)
  {
    desc.mode = RHFSceneTouchModeTitleAB;
    desc.leftZoneKind = RHFLeftZoneABChord;
    desc.showsBackButton = NO;
    return desc;
  }

  if ((sceneId == 53 && hasFileSelect) || sceneId == 0 || sceneId == 54 || sceneId == 55 ||
      sceneId == 62 || sceneId == 63 || sceneId == 64)
  {
    desc.mode = RHFSceneTouchModeDirectMenu;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.showsBackButton = YES;
    desc.showsPageOrToyControls = (sceneId == 64) ? YES : NO;
    return desc;
  }

  if (sceneId == 43)
  {
    desc.mode = RHFSceneTouchModeTapAdvanceA;
    desc.leftZoneKind = RHFLeftZoneA;
    desc.showsBackButton = YES;
    return desc;
  }

  if (IsGameplaySceneId(sceneId))
  {
    unsigned keys = StageKeysForSceneId(sceneId);
    if (_isRemix)
      keys |= _keyFlags;

    const bool twoP = isTwoPlayer || IsInherent2PSceneId(sceneId);
    desc.showsPageOrToyControls = ((keys & kExtraToyControls) != 0u) ? YES : NO;
    desc.showsBackButton = NO;
    if (twoP)
    {
      desc.mode = RHFSceneTouchModeGameplay2P;
      desc.twoPlayerUsesABChord = ((keys & kKeyAB) != 0u) ? YES : NO;
      desc.leftZoneKind = desc.twoPlayerUsesABChord ? RHFLeftZoneABChord : RHFLeftZoneA;
      return desc;
    }

    desc.mode = RHFSceneTouchModeGameplay1P;
    desc.twoPlayerUsesABChord = NO;
    if ((keys & kKeyAB) != 0u)
      desc.leftZoneKind = RHFLeftZoneABChord;
    else if ((keys & kKeyBIndep) != 0u)
      desc.leftZoneKind = RHFLeftZoneB;
    else
      desc.leftZoneKind = RHFLeftZoneA;
    return desc;
  }

  // Scenes 50(Error), 51(Strap), 52(Logo), 56(Prologue), 57(Epilogue),
  // 58(Grading), 59(Grading2P), 60(Perfect), 61(Navi).
  desc.mode = RHFSceneTouchModeTapAdvanceA;
  desc.leftZoneKind = RHFLeftZoneA;
  desc.showsBackButton = NO;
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

- (NSString*)diagnosticSummary
{
  std::lock_guard lock(_mutex);
  if (!_diag.hasLive)
    return @"等待游戏帧";

  NSString* base = [NSString
      stringWithFormat:@"S%d %s(st=%d) %s %.0fx%.0f sx=%.2f", _diag.sceneId, _diag.layoutLabel,
                       _diag.layoutState, _diag.isWidescreen ? "16:9" : "4:3", _diag.canvasW,
                       _diag.canvasH, _diag.locAdjScaleX];
  if (!_diag.hasTap)
    return base;

  return [NSString stringWithFormat:@"%@ | (%.2f,%.2f)->(%.0f,%.0f) %s", base, _diag.tapNx,
                                    _diag.tapNy, _diag.tapPtX, _diag.tapPtY,
                                    _diag.tapResult.c_str()];
}

- (void)recordTapDiagnosticNx:(double)nx
                           ny:(double)ny
                          ptX:(float)ptX
                          ptY:(float)ptY
                       result:(std::string)result
{
  std::lock_guard lock(_mutex);
  _diag.hasTap = true;
  _diag.tapNx = nx;
  _diag.tapNy = ny;
  _diag.tapPtX = ptX;
  _diag.tapPtY = ptY;
  _diag.tapResult = std::move(result);
}

- (BOOL)clearTransitionLoadingOutDescriptor:(RHFSceneTouchDescriptor*)outDescriptor
{
  std::lock_guard lock(_mutex);
  if (_hasLiveScene)
  {
    if (outDescriptor)
      *outDescriptor = _descriptor;
    return NO;
  }
  if (!_loading)
  {
    if (outDescriptor)
      *outDescriptor = _descriptor;
    return NO;
  }
  _loading = false;
  _descriptor = [self buildFallbackDescriptorLocked];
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

  std::string_view rel(anchor + 9);
  if (rel.empty() || IsIgnoredContentPath(rel))
    return NO;

  std::lock_guard lock(_mutex);
  const RHFSceneTouchDescriptor before = _descriptor;
  bool triggeredLoadingPulse = false;
  bool handled = false;

  if (EndsWith(rel, "/cellanim_epilogue.szs"))
  {
    _active = false;
    _is2P = false;
    _isRemix = false;
    _menuPageOrToy = false;
    _menuShowsBack = false;
    _fallbackMenuMode = RHFSceneTouchModeTapAdvanceA;
    _keyFlags = 0u;
    _activeStage.clear();
    handled = true;
  }
  else if (StartsWith(rel, "layout/layout_prologue_") && EndsWith(rel, ".szs"))
  {
    constexpr std::string_view kPrefix = "layout/layout_prologue_";
    constexpr std::string_view kSuffix = ".szs";
    std::string_view stem =
        rel.substr(kPrefix.size(), rel.size() - kPrefix.size() - kSuffix.size());
    const size_t sep = stem.rfind('_');
    if (sep != std::string_view::npos && sep > 0 && sep + 1 < stem.size())
    {
      std::string_view stage = stem.substr(0, sep);
      std::string_view variant = stem.substr(sep + 1);
      _active = true;
      _menuPageOrToy = false;
      _menuShowsBack = false;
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
        _keyFlags = 0u;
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
    RHFSceneTouchMode menuMode = RHFSceneTouchModeTapAdvanceA;
    bool showsBack = false;
    bool pageOrToy = false;
    if (ClassifyMenuLayoutPath(rel, &menuMode, &showsBack, &pageOrToy))
    {
      _active = false;
      _is2P = false;
      _isRemix = false;
      _fallbackMenuMode = menuMode;
      _menuShowsBack = showsBack;
      _menuPageOrToy = pageOrToy;
      _keyFlags = 0u;
      _activeStage.clear();
      _loading = true;
      triggeredLoadingPulse = true;
      handled = true;
    }
    else if (StartsWith(rel, "layout/layout_") && EndsWith(rel, ".szs"))
    {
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
        _menuShowsBack = false;
        _keyFlags |= StageKeysForName(stage);
        handled = true;
      }
    }
  }
  else if (StartsWith(rel, "cellanim/"))
  {
    std::string_view rest = rel.substr(9);
    const size_t slash1 = rest.find('/');
    if (slash1 != std::string_view::npos && slash1 > 0)
    {
      std::string_view stage = rest.substr(0, slash1);
      std::string_view afterStage = rest.substr(slash1 + 1);
      const size_t slash2 = afterStage.find('/');
      std::string_view variant =
          (slash2 != std::string_view::npos) ? afterStage.substr(0, slash2) : std::string_view{};

      RHFSceneTouchMode menuMode = RHFSceneTouchModeTapAdvanceA;
      bool showsBack = false;
      bool pageOrToy = false;
      if (ClassifyMenuCellanimDir(stage, &menuMode, &showsBack, &pageOrToy))
      {
        _active = false;
        _is2P = false;
        _isRemix = false;
        _fallbackMenuMode = menuMode;
        _menuShowsBack = showsBack;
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
          _is2P = false;
          _keyFlags = 0u;
          _activeStage.assign(stage);
        }
        if (isRemixSubscene)
          _isRemix = true;

        if (variant == "2play" || IsInherent2PStage(stage))
          _is2P = true;

        _menuPageOrToy = false;
        _menuShowsBack = false;
        _keyFlags |= StageKeysForName(stage);
        handled = true;
      }
    }
  }

  if (!handled)
    return NO;

  // Once live RAM scene reading is active, do not override mode from async disc loads;
  // live RAM hook consumes _isRemix / _keyFlags on the very next 60 Hz frame.
  if (_hasLiveScene)
  {
    if (outDescriptor)
      *outDescriptor = _descriptor;
    return NO;
  }

  _descriptor = [self buildFallbackDescriptorLocked];
  if (outDescriptor)
    *outDescriptor = _descriptor;

  return (!RHFSceneTouchDescriptorsEqual(before, _descriptor) || triggeredLoadingPulse) ? YES : NO;
}

- (void)enqueueDirectMenuTapNormalizedX:(double)normX normalizedY:(double)normY
{
  std::lock_guard lock(_mutex);
  _pendingTap.valid = true;
  _pendingTap.nx = std::clamp(normX, -1.0, 1.0);
  _pendingTap.ny = std::clamp(normY, -1.0, 1.0);
}

- (void)enqueueDirectMenuPanDeltaX:(double)deltaNormX deltaY:(double)deltaNormY ended:(BOOL)ended
{
  std::lock_guard lock(_mutex);
  if (deltaNormX != 0.0 || deltaNormY != 0.0)
  {
    _pendingPan.hasDelta = true;
    _pendingPan.dx += deltaNormX;
    _pendingPan.dy += deltaNormY;
  }
  if (ended)
    _pendingPan.ended = true;
}

- (void)handleDirectTapNormalizedX:(double)nx
                       normalizedY:(double)ny
                           sceneId:(int32_t)sceneId
                           layouts:(const ActiveLayouts&)layouts
                               mem:(const GuestMem&)mem
{
  auto recordHit = [&](const char* tag, float ptX, float ptY, int hit, bool triggered) {
    char buf[64];
    if (hit >= 0)
      std::snprintf(buf, sizeof(buf), "%s#%d%s", tag, hit, triggered ? "" : "!");
    else
      std::snprintf(buf, sizeof(buf), "%s:miss", tag);
    [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:buf];
  };

  // Priority 1: CPauseLayout (in-game pause screen balloons).
  // Verified in CPauseLayout::Update (0x8003A7C8..0x8003A854) and pause_00.brlyt:
  // right balloon (P_msg_bln_00) = Continue (A / +), left balloon (P_msg_bln_01) = Quit (Minus).
  if (layouts.pauseLayout != 0 && mem.ReadU8Or(layouts.pauseLayout + 28u, 0u) != 0u)
  {
    const DrawContext dc = ReadDrawContext(mem, layouts.pauseLayout, layouts.drawInfo);
    const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
    const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
    if (mem.ReadU32BEOr(layouts.pauseLayout + 32u, 0u) == 1u)
    {
      const float cx = 138.0f * dc.locAdjScaleX;
      const float halfW = 105.0f * dc.locAdjScaleX;
      const float cy = -122.0f;
      const float halfH = 55.0f;

      const LayoutRect rightContinue{cx - halfW, cx + halfW, cy - halfH, cy + halfH};
      const LayoutRect leftQuit{-cx - halfW, -cx + halfW, cy - halfH, cy + halfH};
      if (PointInRect(ptX, ptY, rightContinue, 0.0f))
      {
        _seq.StartPulse(RHFWiiButtonA, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Pause:A"];
      }
      else if (PointInRect(ptX, ptY, leftQuit, 0.0f))
      {
        _seq.StartPulse(RHFWiiButtonMinus, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Pause:-"];
      }
      else
      {
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Pause:miss"];
      }
    }
    return;
  }

  // Priority 2: Error::CMyLayout common modal dialog (state 6 = closed/idle).
  if (layouts.commonDialog != 0)
  {
    const uint32_t st = mem.ReadU32BEOr(layouts.commonDialog + 28u, 6u);
    if (st != 6u)
    {
      const uint32_t animBase = mem.ReadU32BEOr(layouts.commonDialog + 8u, 0u);
      uint32_t mgr = 0u;
      if (st == 0u && (!IsValidGuestAddr(animBase) || mem.ReadU8Or(animBase + 56u, 0u) == 0u))
        mgr = mem.ReadU32BEOr(layouts.commonDialog + 56u, 0u);
      else if (st == 2u && (!IsValidGuestAddr(animBase) || mem.ReadU8Or(animBase + 88u, 0u) == 0u))
        mgr = mem.ReadU32BEOr(layouts.commonDialog + 60u, 0u);

      const DrawContext dc = ReadDrawContext(mem, layouts.commonDialog, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      if (IsValidGuestAddr(mgr))
      {
        const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
        const bool ok = (hit >= 0) &&
                        TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.commonDialog + 28u, st);
        recordHit("Dlg", ptX, ptY, hit, ok);
      }
      else
      {
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Dlg:busy"];
      }
      return;  // Always consume while modal is open.
    }
  }

  // Priority 3: CIconSelectLayout modal (state 0 = closed/idle).
  if (layouts.iconSelect != 0)
  {
    const uint32_t st = mem.ReadU32BEOr(layouts.iconSelect + 28u, 0u);
    if (st != 0u)
    {
      const DrawContext dc = ReadDrawContext(mem, layouts.iconSelect, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      const uint32_t mgrOff = ActiveIconSelectMgrOffset(st);
      if (mgrOff != 0u)
      {
        const uint32_t mgr = mem.ReadU32BEOr(layouts.iconSelect + mgrOff, 0u);
        const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
        const bool ok = (hit >= 0) &&
                        TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.iconSelect + 28u, st);
        recordHit("Icon", ptX, ptY, hit, ok);
      }
      else
      {
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Icon:wait"];
      }
      return;  // Always consume while modal is open.
    }
  }

  // Priority 4: Scene-specific main interactive layouts.
  if ((sceneId == 53 || sceneId == 0) && layouts.fileSelect != 0)
  {
    const DrawContext dc = ReadDrawContext(mem, layouts.fileSelect, layouts.drawInfo);
    const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
    const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
    const uint32_t st = mem.ReadU32BEOr(layouts.fileSelect + 28u, 0u);
    const uint32_t mgrOff = ActiveFileSelectMgrOffset(st);
    if (mgrOff != 0u)
    {
      const uint32_t mgr = mem.ReadU32BEOr(layouts.fileSelect + mgrOff, 0u);
      const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
      const bool ok = (hit >= 0) &&
                      TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.fileSelect + 28u, st);
      recordHit("FS", ptX, ptY, hit, ok);
    }
    else
    {
      [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"FS:wait"];
    }
    return;
  }

  if (sceneId == 54)
  {
    if (layouts.gameSelect1P != 0)
    {
      const DrawContext dc = ReadDrawContext(mem, layouts.gameSelect1P, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      const uint32_t st = mem.ReadU32BEOr(layouts.gameSelect1P + 5420u, 26u);
      if (st == 0u)
      {
        const uint32_t mgr = mem.ReadU32BEOr(layouts.gameSelect1P + 456u, 0u);
        // Check corner buttons (55 = Back, 56 = 2P) before grid icons (0..54).
        int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 55, 57, kCornerTouchPad);
        if (hit < 0)
          hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 55, kButtonTouchPad);
        bool ok = false;
        if (hit >= 0)
        {
          const uint32_t vt = mem.ReadU32BEOr(mgr, 0u);
          if (vt == kVtableExBtnPaneManager)
            ok = TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.gameSelect1P + 5420u, 0u);
          else if (vt == kVtableGameSelectBtnMgr || vt != 0u)
            ok = TriggerGameSelect1PButton(mem, _seq, layouts.gameSelect1P, mgr, hit);
        }
        recordHit("GS1", ptX, ptY, hit, ok);
      }
      else if (st == 2u)
      {
        const bool confirm = (std::fabs(nx) <= 0.72 && std::fabs(ny) <= 0.76);
        _seq.StartPulse(confirm ? RHFWiiButtonA : RHFWiiButtonB, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:(confirm ? "GS1:A" : "GS1:B")];
      }
      else if ((st >= 9u && st <= 11u &&
                mem.ReadS32BEOr(layouts.gameSelect1P + 5424u, 0) >= 120) ||
               st == 19u)
      {
        _seq.StartPulse(RHFWiiButtonA, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"GS1:popA"];
      }
      else
      {
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"GS1:wait"];
      }
      return;
    }

    if (layouts.gameSelect2P != 0)
    {
      const DrawContext dc = ReadDrawContext(mem, layouts.gameSelect2P, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      const uint32_t st = mem.ReadU32BEOr(layouts.gameSelect2P + 924u, 16u);
      if (st == 0u)
      {
        const uint32_t mgr = mem.ReadU32BEOr(layouts.gameSelect2P + 112u, 0u);
        const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
        const bool ok = (hit >= 0) &&
                        TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.gameSelect2P + 924u, 0u);
        recordHit("GS2", ptX, ptY, hit, ok);
      }
      else if (st == 4u)
      {
        _seq.StartPulse(RHFWiiButtonA, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"GS2:A"];
      }
      else if (st == 7u)
      {
        const bool confirm = (std::fabs(nx) <= 0.72 && std::fabs(ny) <= 0.76);
        _seq.StartPulse(confirm ? RHFWiiButtonA : RHFWiiButtonB, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:(confirm ? "GS2:A" : "GS2:B")];
      }
      else
      {
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"GS2:wait"];
      }
      return;
    }
  }

  if (sceneId == 55 && layouts.bonusSelect != 0)
  {
    const DrawContext dc = ReadDrawContext(mem, layouts.bonusSelect, layouts.drawInfo);
    const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
    const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
    const uint32_t st = mem.ReadU32BEOr(layouts.bonusSelect + 28u, 9u);
    if (st == 0u)
    {
      const uint32_t mgr = mem.ReadU32BEOr(layouts.bonusSelect + 32u, 0u);
      const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
      const bool ok = (hit >= 0) &&
                      TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.bonusSelect + 28u, 0u);
      recordHit("Bonus", ptX, ptY, hit, ok);
    }
    else if (st == 3u || st == 6u)
    {
      const bool confirm = (std::fabs(nx) <= 0.72 && std::fabs(ny) <= 0.76);
      _seq.StartPulse(confirm ? RHFWiiButtonA : RHFWiiButtonB, 3);
      [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:(confirm ? "Bonus:A" : "Bonus:B")];
    }
    return;
  }

  if (sceneId == 62 && layouts.cafeLayout != 0)
  {
    const DrawContext dc = ReadDrawContext(mem, layouts.cafeLayout, layouts.drawInfo);
    const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
    const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
    const uint32_t st = mem.ReadU32BEOr(layouts.cafeLayout + 28u, 9u);
    if (st == 0u)
    {
      const uint32_t animBase = mem.ReadU32BEOr(layouts.cafeLayout + 8u, 0u);
      if (!IsValidGuestAddr(animBase) ||
          (mem.ReadU8Or(animBase + 728u, 0u) == 0u && mem.ReadU8Or(animBase + 792u, 0u) == 0u))
      {
        const uint32_t mgr = mem.ReadU32BEOr(layouts.cafeLayout + 36u, 0u);
        const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
        const bool ok = (hit >= 0) &&
                        TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.cafeLayout + 28u, 0u);
        recordHit("Cafe", ptX, ptY, hit, ok);
      }
    }
    else if (st == 2u)
    {
      if (mem.ReadU8Or(layouts.cafeLayout + 650u, 0u) != 0u)
      {
        const uint8_t choiceCount = mem.ReadU8Or(layouts.cafeLayout + 649u, 2u);
        const uint32_t mgr = mem.ReadU32BEOr(layouts.cafeLayout + (choiceCount == 2u ? 40u : 44u), 0u);
        const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
        const bool ok = (hit >= 0) &&
                        TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.cafeLayout + 28u, 2u);
        recordHit("CafeQ", ptX, ptY, hit, ok);
      }
      else
      {
        _seq.StartPulse(RHFWiiButtonA, 3);
        [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Cafe:A"];
      }
    }
    else if (st >= 1u && st <= 8u)
    {
      _seq.StartPulse(RHFWiiButtonA, 3);
      [self recordTapDiagnosticNx:nx ny:ny ptX:ptX ptY:ptY result:"Cafe:A"];
    }
    return;
  }

  if (sceneId == 63 && layouts.cafeMenu != 0)
  {
    if (mem.ReadU32BEOr(layouts.cafeMenu + 28u, 9u) == 0u)
    {
      const uint32_t mgr = mem.ReadU32BEOr(layouts.cafeMenu + 32u, 0u);
      const DrawContext dc = ReadDrawContext(mem, layouts.cafeMenu, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
      const bool ok = (hit >= 0) &&
                      TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.cafeMenu + 28u, 0u);
      recordHit("CafeM", ptX, ptY, hit, ok);
    }
    return;
  }

  if (sceneId == 64 && layouts.readingLayout != 0)
  {
    if (mem.ReadU32BEOr(layouts.readingLayout + 28u, 9u) == 0u)
    {
      const uint32_t mgr = mem.ReadU32BEOr(layouts.readingLayout + 32u, 0u);
      const DrawContext dc = ReadDrawContext(mem, layouts.readingLayout, layouts.drawInfo);
      const float ptX = static_cast<float>(nx) * (dc.canvasW * 0.5f);
      const float ptY = -static_cast<float>(ny) * (dc.canvasH * 0.5f);
      const int hit = HitTestButtonRange(mem, mgr, dc, ptX, ptY, 0, 255, kButtonTouchPad);
      const bool ok = (hit >= 0) &&
                      TriggerExBtnManagerButton(mem, _seq, mgr, hit, layouts.readingLayout + 28u, 0u);
      recordHit("Read", ptX, ptY, hit, ok);
    }
    return;
  }

  [self recordTapDiagnosticNx:nx ny:ny ptX:0.0f ptY:0.0f result:"NoLayout"];
}

- (void)handleDirectPan:(const PendingPan&)pan
                sceneId:(int32_t)sceneId
                layouts:(const ActiveLayouts&)layouts
                    mem:(const GuestMem&)mem
{
  const bool modalBlocking =
      (layouts.pauseLayout != 0 && mem.ReadU8Or(layouts.pauseLayout + 28u, 0u) != 0u) ||
      (layouts.commonDialog != 0 && mem.ReadU32BEOr(layouts.commonDialog + 28u, 6u) != 6u) ||
      (layouts.iconSelect != 0 && mem.ReadU32BEOr(layouts.iconSelect + 28u, 0u) != 0u);

  if (!modalBlocking && pan.hasDelta)
  {
    _panAccumX += pan.dx;
    _panAccumY += pan.dy;

    // 1P GameSelect horizontal column pan.
    if (sceneId == 54 && layouts.gameSelect1P != 0 &&
        mem.ReadU32BEOr(layouts.gameSelect1P + 5420u, 26u) == 0u)
    {
      constexpr double kColStep = 0.15;
      int stepCols = 0;
      while (_panAccumX <= -kColStep)
      {
        _panAccumX += kColStep;
        ++stepCols;
      }
      while (_panAccumX >= kColStep)
      {
        _panAccumX -= kColStep;
        --stepCols;
      }

      if (stepCols != 0)
      {
        const uint32_t mgr = mem.ReadU32BEOr(layouts.gameSelect1P + 456u, 0u);
        const int maxCol = HighestUnlockedGameSelect1PColumn(mem, mgr);
        const int curScroll = mem.ReadS32BEOr(layouts.gameSelect1P + 5416u, 0);
        const int newScroll = std::clamp(curScroll + stepCols, 0, maxCol);
        mem.WriteU8(kAddrGameSelectPointerMode, 0u);
        mem.WriteU32BE(layouts.gameSelect1P + 5416u, static_cast<uint32_t>(newScroll));

        const int curSel = std::clamp<int>(mem.ReadS8Or(layouts.gameSelect1P + 5429u, 0), 0, 54);
        const int curSelCol = curSel / 5;
        const int curSelRow = curSel % 5;
        const int minVisCol = std::max(0, newScroll - 1);
        const int maxVisCol = std::min(maxCol, newScroll + 3);
        if (curSelCol < minVisCol || curSelCol > maxVisCol)
        {
          const int clampedCol = std::clamp(curSelCol, minVisCol, maxVisCol);
          const int nextSel = FirstEnabledRowInColumn(mem, mgr, clampedCol, curSelRow);
          mem.WriteU32BE(layouts.gameSelect1P + 4868u, 0u);
          mem.WriteU32BE(layouts.gameSelect1P + 4924u, 0u);
          mem.WriteU8(layouts.gameSelect1P + 5429u, static_cast<uint8_t>(nextSel));
        }
      }
    }
    // BonusSelect vertical list pan (buttons 6 = Up, 7 = Down).
    else if (sceneId == 55 && layouts.bonusSelect != 0 && !_seq.IsBusy() &&
             mem.ReadU32BEOr(layouts.bonusSelect + 28u, 9u) == 0u)
    {
      constexpr double kRowStep = 0.14;
      const uint32_t mgr = mem.ReadU32BEOr(layouts.bonusSelect + 32u, 0u);
      if (_panAccumY <= -kRowStep)
      {
        _panAccumY += kRowStep;
        if (IsButtonEnabled(mem, mgr, 7))
          TriggerExBtnManagerButton(mem, _seq, mgr, 7, layouts.bonusSelect + 28u, 0u);
      }
      else if (_panAccumY >= kRowStep)
      {
        _panAccumY -= kRowStep;
        if (IsButtonEnabled(mem, mgr, 6))
          TriggerExBtnManagerButton(mem, _seq, mgr, 6, layouts.bonusSelect + 28u, 0u);
      }
    }
    // CafeMenu horizontal page swipe (buttons 8 = Left, 9 = Right).
    else if (sceneId == 63 && layouts.cafeMenu != 0 && !_seq.IsBusy() &&
             mem.ReadU32BEOr(layouts.cafeMenu + 28u, 9u) == 0u)
    {
      constexpr double kPageStep = 0.22;
      const uint32_t mgr = mem.ReadU32BEOr(layouts.cafeMenu + 32u, 0u);
      if (_panAccumX <= -kPageStep)
      {
        _panAccumX += kPageStep;
        if (IsButtonEnabled(mem, mgr, 9))
          TriggerExBtnManagerButton(mem, _seq, mgr, 9, layouts.cafeMenu + 28u, 0u);
      }
      else if (_panAccumX >= kPageStep)
      {
        _panAccumX -= kPageStep;
        if (IsButtonEnabled(mem, mgr, 8))
          TriggerExBtnManagerButton(mem, _seq, mgr, 8, layouts.cafeMenu + 28u, 0u);
      }
    }
    // Reading horizontal page swipe (buttons 0 = Prev, 1 = Next).
    else if (sceneId == 64 && layouts.readingLayout != 0 && !_seq.IsBusy() &&
             mem.ReadU32BEOr(layouts.readingLayout + 28u, 9u) == 0u)
    {
      constexpr double kPageStep = 0.20;
      const uint32_t mgr = mem.ReadU32BEOr(layouts.readingLayout + 32u, 0u);
      if (_panAccumX <= -kPageStep)
      {
        _panAccumX += kPageStep;
        if (IsButtonEnabled(mem, mgr, 1))
          TriggerExBtnManagerButton(mem, _seq, mgr, 1, layouts.readingLayout + 28u, 0u);
      }
      else if (_panAccumX >= kPageStep)
      {
        _panAccumX -= kPageStep;
        if (IsButtonEnabled(mem, mgr, 0))
          TriggerExBtnManagerButton(mem, _seq, mgr, 0, layouts.readingLayout + 28u, 0u);
      }
    }
  }

  if (pan.ended)
  {
    _panAccumX = 0.0;
    _panAccumY = 0.0;
  }
}

- (BOOL)processCpuFrameWithRead:(RHFGuestMemoryReadFn)readFn
                          write:(RHFGuestMemoryWriteFn)writeFn
                  memoryContext:(void*)memoryCtx
                     inputMixer:(RHFRhythmInputMixer*)inputMixer
                  outDescriptor:(RHFSceneTouchDescriptor*)outDescriptor
{
  if (!readFn || !writeFn)
    return NO;

  const GuestMem mem{readFn, writeFn, memoryCtx};

  const uint32_t sceneMgr = mem.ReadU32BEOr(kAddrSceneManagerPtr, 0u);
  if (!IsValidGuestAddr(sceneMgr) || mem.ReadU32BEOr(sceneMgr, 0u) != kVtableSceneManager)
  {
    _seq.Clear(&mem);
    if (_lastBridgeMask != RHFWiiButtonNone)
    {
      _lastBridgeMask = RHFWiiButtonNone;
      [inputMixer setMenuBridgeMask:RHFWiiButtonNone forPort:0];
    }
    return NO;
  }

  const int32_t sceneId = mem.ReadS32BEOr(sceneMgr + 4u, -1);
  if (sceneId < 0 || sceneId > 65)
  {
    _seq.Clear(&mem);
    return NO;
  }

  const bool isTwoPlayer = (mem.ReadU8Or(kAddrIsTwoPlayer, 0u) != 0u);
  const ActiveLayouts layouts = ScanActiveLayouts(mem);
  const bool isPaused =
      layouts.pauseLayout != 0 && mem.ReadU8Or(layouts.pauseLayout + 28u, 0u) != 0u;
  const bool hasModalOverlay =
      (layouts.commonDialog != 0 && mem.ReadU32BEOr(layouts.commonDialog + 28u, 6u) != 6u) ||
      (layouts.iconSelect != 0 && mem.ReadU32BEOr(layouts.iconSelect + 28u, 0u) != 0u);
  const bool hasFileSelect = (layouts.fileSelect != 0);
  const PrimaryLayoutInfo primary = DescribePrimaryLayout(sceneId, isPaused, layouts, mem);
  const DrawContext diagDc = ReadDrawContext(mem, primary.layout, layouts.drawInfo);

  if (sceneId != _lastSceneId)
  {
    _lastSceneId = sceneId;
    _panAccumX = 0.0;
    _panAccumY = 0.0;
    _seq.Clear(&mem);
  }

  PendingTap tap{};
  PendingPan pan{};
  BOOL descriptorChanged = NO;
  RHFSceneTouchDescriptor latestDesc{};

  {
    std::lock_guard lock(_mutex);
    _hasLiveScene = true;
    _diag.hasLive = true;
    _diag.sceneId = sceneId;
    _diag.isWidescreen = diagDc.isWidescreen;
    _diag.canvasW = diagDc.canvasW;
    _diag.canvasH = diagDc.canvasH;
    _diag.locAdjScaleX = diagDc.locAdjScaleX;
    _diag.layoutLabel = primary.label;
    _diag.layoutState = primary.state;
    if (!IsGameplaySceneId(sceneId))
    {
      _isRemix = false;
      _keyFlags = 0u;
    }

    const RHFSceneTouchDescriptor updated =
        [self buildLiveDescriptorForSceneId:sceneId
                                isTwoPlayer:isTwoPlayer
                                   isPaused:isPaused
                            hasModalOverlay:hasModalOverlay
                              hasFileSelect:hasFileSelect
                            isTransitioning:false];
    if (!RHFSceneTouchDescriptorsEqual(_descriptor, updated))
    {
      _descriptor = updated;
      descriptorChanged = YES;
    }
    latestDesc = _descriptor;

    tap = _pendingTap;
    _pendingTap.valid = false;
    pan = _pendingPan;
    _pendingPan = {};
  }

  if (outDescriptor)
    *outDescriptor = latestDesc;

  if (latestDesc.mode == RHFSceneTouchModeDirectMenu)
  {
    if (pan.hasDelta || pan.ended)
      [self handleDirectPan:pan sceneId:sceneId layouts:layouts mem:mem];

    if (tap.valid && !_seq.IsBusy())
      [self handleDirectTapNormalizedX:tap.nx normalizedY:tap.ny sceneId:sceneId layouts:layouts mem:mem];
  }
  else
  {
    _panAccumX = 0.0;
    _panAccumY = 0.0;
    if (_seq.IsBusy())
      _seq.Clear(&mem);
  }

  const RHFWiiButtonMask frameMask = _seq.Step(mem);
  if (frameMask != _lastBridgeMask)
  {
    _lastBridgeMask = frameMask;
    [inputMixer setMenuBridgeMask:frameMask forPort:0];
  }

  return descriptorChanged;
}

@end
