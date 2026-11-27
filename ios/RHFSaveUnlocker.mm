#import "RHFSaveUnlocker.h"

#include <array>
#include <cstdint>
#include <cstring>

namespace
{
constexpr NSUInteger kSaveSize = 0xA20;     // 2592 bytes
constexpr NSUInteger kDataSize = 0xA00;     // 2560 bytes (4 * 640)
constexpr NSUInteger kSlotSize = 0x280;     // 640 bytes
constexpr NSUInteger kNumSlots = 4;
constexpr NSUInteger kNum1PStages = 50;
constexpr NSUInteger kNum2PStages = 8;

constexpr NSUInteger kOffSlotStatus = 0;
constexpr NSUInteger kOffClearColumns = 9;
constexpr NSUInteger kOffCursor = 10;
constexpr NSUInteger kOff1PStages = 11;
constexpr NSUInteger kOffBottomMenu = 61;
constexpr NSUInteger kOffPendingResult = 162;
constexpr NSUInteger kOffPerfectActive = 166;
constexpr NSUInteger kOffPerfectCur = 167;
constexpr NSUInteger kOffPerfectNext = 168;
constexpr NSUInteger kOffPerfectTries = 169;
constexpr NSUInteger kOffPerfectCountdown = 170;
constexpr NSUInteger kOffPerfectOrder = 171;
constexpr NSUInteger kOff2PStages = 224;
constexpr NSUInteger kOffIntroFlag = 592;

NSString* const kErrorDomain = @"dev.rhythmheavenwiiport.saveunlocker";

uint32_t ComputeCRC32(const uint8_t* data, size_t len)
{
  static const std::array<uint32_t, 256> kTable = []() {
    std::array<uint32_t, 256> t{};
    for (uint32_t i = 0; i < 256; ++i)
    {
      uint32_t c = i;
      for (int bit = 0; bit < 8; ++bit)
        c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
      t[i] = c;
    }
    return t;
  }();

  uint32_t crc = 0xFFFFFFFFu;
  for (size_t i = 0; i < len; ++i)
    crc = kTable[(crc ^ data[i]) & 0xFFu] ^ (crc >> 8);
  return crc ^ 0xFFFFFFFFu;
}

void WriteBE32(uint8_t* dst, uint32_t val)
{
  dst[0] = static_cast<uint8_t>((val >> 24) & 0xFFu);
  dst[1] = static_cast<uint8_t>((val >> 16) & 0xFFu);
  dst[2] = static_cast<uint8_t>((val >> 8) & 0xFFu);
  dst[3] = static_cast<uint8_t>(val & 0xFFu);
}

bool IsValidPerfectOrder(const uint8_t* order)
{
  bool seen[kNum1PStages] = {};
  for (NSUInteger i = 0; i < kNum1PStages; ++i)
  {
    const uint8_t v = order[i];
    if (v >= kNum1PStages || seen[v])
      return false;
    seen[v] = true;
  }
  return true;
}

void UnlockSlotInPlace(uint8_t* raw, NSUInteger slotIdx, RHFUnlockMode mode)
{
  uint8_t target1P = 3;
  uint8_t target2P = 3;
  switch (mode)
  {
  case RHFUnlockModeStagesOnly:
    target1P = 3;
    target2P = 3;
    break;
  case RHFUnlockModeAllMedals:
    target1P = 4;
    target2P = 4;
    break;
  case RHFUnlockModeAllPerfect:
    target1P = 5;
    target2P = 4;
    break;
  }

  uint8_t* slot = raw + slotIdx * kSlotSize;
  if (slot[kOffSlotStatus] == 0xFF)
  {
    // Activate empty slot as built-in Guest A (works with no Wii Mii database).
    slot[kOffSlotStatus] = 0;
    std::memset(slot + 1, 0, 8);
    slot[kOffCursor] = 5;
    std::memset(slot + kOffPendingResult, 0, 4);
    slot[kOffIntroFlag] = 1;
    if (!IsValidPerfectOrder(slot + kOffPerfectOrder))
    {
      for (NSUInteger i = 0; i < kNum1PStages; ++i)
        slot[kOffPerfectOrder + i] = static_cast<uint8_t>(i);
    }
  }

  if (slot[kOffClearColumns] < 10)
    slot[kOffClearColumns] = 10;

  if (slot[kOffCursor] < 5 || slot[kOffCursor] >= 55)
    slot[kOffCursor] = 5;

  for (NSUInteger i = 0; i < kNum1PStages; ++i)
  {
    if (slot[kOff1PStages + i] < target1P)
      slot[kOff1PStages + i] = target1P;
  }

  slot[kOffBottomMenu] = 1;

  for (NSUInteger i = 0; i < kNum2PStages; ++i)
  {
    if (slot[kOff2PStages + i] < target2P)
      slot[kOff2PStages + i] = target2P;
  }

  if (target1P >= 5)
  {
    slot[kOffPerfectActive] = 0;
    slot[kOffPerfectCur] = 0xFF;
    slot[kOffPerfectNext] = 0xFF;
    slot[kOffPerfectTries] = 0;
    slot[kOffPerfectCountdown] = 0;
  }
}

NSError* MakeError(NSInteger code, NSString* message)
{
  return [NSError errorWithDomain:kErrorDomain
                             code:code
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}
}  // namespace

@implementation RHFSaveUnlocker

+ (NSString*)saveDataDirectoryForUserDir:(NSString*)userDir
{
  return [userDir stringByAppendingPathComponent:@"Wii/title/00010000/534f4d4a/data"];
}

+ (NSString*)saveFilePathForUserDir:(NSString*)userDir
{
  return [[self saveDataDirectoryForUserDir:userDir] stringByAppendingPathComponent:@"Riq.dat"];
}

+ (NSString*)bannerFilePathForUserDir:(NSString*)userDir
{
  return [[self saveDataDirectoryForUserDir:userDir] stringByAppendingPathComponent:@"banner.bin"];
}

+ (NSString*)backupFilePathForUserDir:(NSString*)userDir
{
  return [[self saveDataDirectoryForUserDir:userDir]
      stringByAppendingPathComponent:@"Riq.dat.orig.bak"];
}

+ (BOOL)hasSaveFileInUserDir:(NSString*)userDir
{
  NSString* path = [self saveFilePathForUserDir:userDir];
  NSDictionary<NSFileAttributeKey, id>* attrs =
      [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
  return attrs != nil && [attrs fileSize] == kSaveSize;
}

+ (BOOL)hasOriginalBackupInUserDir:(NSString*)userDir
{
  NSString* path = [self backupFilePathForUserDir:userDir];
  NSDictionary<NSFileAttributeKey, id>* attrs =
      [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
  return attrs != nil && [attrs fileSize] == kSaveSize;
}

+ (NSString*)statusSummaryForUserDir:(NSString*)userDir
{
  NSString* savePath = [self saveFilePathForUserDir:userDir];
  NSData* data = [NSData dataWithContentsOfFile:savePath];
  if (!data || data.length != kSaveSize)
    return @"尚未检测到游戏存档（请先进入标题画面自动创建存档）";

  const uint8_t* raw = static_cast<const uint8_t*>(data.bytes);
  NSMutableArray<NSString*>* lines = [NSMutableArray array];
  for (NSUInteger i = 0; i < kNumSlots; ++i)
  {
    const uint8_t* slot = raw + i * kSlotSize;
    if (slot[kOffSlotStatus] == 0xFF)
      continue;
    NSUInteger playable1P = 0, medals1P = 0, perfects1P = 0;
    for (NSUInteger s = 0; s < kNum1PStages; ++s)
    {
      const uint8_t v = slot[kOff1PStages + s];
      if (v >= 2)
        ++playable1P;
      if (v >= 4)
        ++medals1P;
      if (v >= 5)
        ++perfects1P;
    }
    NSUInteger playable2P = 0, medals2P = 0;
    for (NSUInteger s = 0; s < kNum2PStages; ++s)
    {
      const uint8_t v = slot[kOff2PStages + s];
      if (v >= 2)
        ++playable2P;
      if (v >= 4)
        ++medals2P;
    }
    [lines addObject:[NSString stringWithFormat:@"槽位 %lu：1P %lu/50 关（奖牌 %lu · Perfect %lu）· 2P %lu/8",
                                                (unsigned long)(i + 1), (unsigned long)playable1P,
                                                (unsigned long)medals1P, (unsigned long)perfects1P,
                                                (unsigned long)playable2P]];
  }

  if (lines.count == 0)
    return @"已找到存档文件，当前 4 个槽位均为空（解锁时将自动启用槽位 1）";

  return [lines componentsJoinedByString:@"\n"];
}

+ (BOOL)unlockSaveInUserDir:(NSString*)userDir
                       mode:(RHFUnlockMode)mode
                      error:(NSError* _Nullable* _Nullable)error
{
  NSString* savePath = [self saveFilePathForUserDir:userDir];
  NSString* bannerPath = [self bannerFilePathForUserDir:userDir];
  NSString* backupPath = [self backupFilePathForUserDir:userDir];

  NSMutableData* data = [NSMutableData dataWithContentsOfFile:savePath];
  if (!data || data.length != kSaveSize)
  {
    if (error)
      *error = MakeError(1, @"尚未检测到有效存档（Riq.dat）。请先进入游戏标题画面自动创建存档后再操作。");
    return NO;
  }

  NSFileManager* fm = [NSFileManager defaultManager];
  if (![fm fileExistsAtPath:backupPath])
  {
    NSError* backupErr = nil;
    if (![data writeToFile:backupPath options:NSDataWritingAtomic error:&backupErr])
    {
      if (error)
        *error = MakeError(2, [NSString stringWithFormat:@"创建原存档备份失败：%@",
                                                         backupErr.localizedDescription]);
      return NO;
    }
  }

  uint8_t* raw = static_cast<uint8_t*>(data.mutableBytes);
  BOOL foundActiveSlot = NO;
  for (NSUInteger i = 0; i < kNumSlots; ++i)
  {
    if (raw[i * kSlotSize + kOffSlotStatus] != 0xFF)
    {
      UnlockSlotInPlace(raw, i, mode);
      foundActiveSlot = YES;
    }
  }
  if (!foundActiveSlot)
    UnlockSlotInPlace(raw, 0, mode);

  NSData* bannerData = [NSData dataWithContentsOfFile:bannerPath];
  if (bannerData && bannerData.length > 0)
  {
    const uint32_t bannerCRC =
        ComputeCRC32(static_cast<const uint8_t*>(bannerData.bytes), bannerData.length);
    WriteBE32(raw + kDataSize + 4, bannerCRC);
  }

  const uint32_t saveCRC = ComputeCRC32(raw, kDataSize);
  WriteBE32(raw + kDataSize, saveCRC);

  NSError* writeErr = nil;
  if (![data writeToFile:savePath options:NSDataWritingAtomic error:&writeErr])
  {
    if (error)
      *error = MakeError(3, [NSString stringWithFormat:@"写入解锁存档失败：%@",
                                                       writeErr.localizedDescription]);
    return NO;
  }
  return YES;
}

+ (BOOL)restoreBackupInUserDir:(NSString*)userDir
                         error:(NSError* _Nullable* _Nullable)error
{
  NSString* savePath = [self saveFilePathForUserDir:userDir];
  NSString* bannerPath = [self bannerFilePathForUserDir:userDir];
  NSString* backupPath = [self backupFilePathForUserDir:userDir];

  NSMutableData* data = [NSMutableData dataWithContentsOfFile:backupPath];
  if (!data || data.length != kSaveSize)
  {
    if (error)
      *error = MakeError(4, @"未找到有效的原存档备份文件。");
    return NO;
  }

  uint8_t* raw = static_cast<uint8_t*>(data.mutableBytes);
  NSData* bannerData = [NSData dataWithContentsOfFile:bannerPath];
  if (bannerData && bannerData.length > 0)
  {
    const uint32_t bannerCRC =
        ComputeCRC32(static_cast<const uint8_t*>(bannerData.bytes), bannerData.length);
    WriteBE32(raw + kDataSize + 4, bannerCRC);
  }
  const uint32_t saveCRC = ComputeCRC32(raw, kDataSize);
  WriteBE32(raw + kDataSize, saveCRC);

  NSError* writeErr = nil;
  if (![data writeToFile:savePath options:NSDataWritingAtomic error:&writeErr])
  {
    if (error)
      *error = MakeError(5, [NSString stringWithFormat:@"恢复原存档失败：%@",
                                                       writeErr.localizedDescription]);
    return NO;
  }
  return YES;
}

@end
