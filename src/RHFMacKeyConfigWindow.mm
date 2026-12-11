#import "RHFMacKeyConfigWindow.h"

#include "macos_host_bridge.h"
#include "moderngekko/runtime.hpp"

#include "Core/Core.h"
#include "Core/HW/Wiimote.h"
#include "Core/System.h"
#include "InputCommon/ControllerInterface/Quartz/QuartzKeyboardAndMouse.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <array>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace
{
enum ActionRow : NSInteger
{
  kRowA = 0,
  kRowB,
  kRowABChord,
  kRowDPadUp,
  kRowDPadDown,
  kRowDPadLeft,
  kRowDPadRight,
  kRowPlus,
  kRowMinus,
  kRowHome,
  kRowOne,
  kRowTwo,
  kRowCount,
};

struct ActionSpec
{
  ActionRow row;
  const char* label;
  const char* ini_key;  // nullptr for virtual A+B chord row
  bool emphasized;
  bool separator_after;
};

constexpr std::array<ActionSpec, kRowCount> kActionSpecs = {{
    {kRowA, "A 键（主按键）", "Buttons/A", true, false},
    {kRowB, "B 键（副按键）", "Buttons/B", true, false},
    {kRowABChord, "A+B 一键组合", nullptr, true, true},
    {kRowDPadUp, "十字键 ↑（上）", "D-Pad/Up", false, false},
    {kRowDPadDown, "十字键 ↓（下）", "D-Pad/Down", false, false},
    {kRowDPadLeft, "十字键 ←（左）", "D-Pad/Left", false, false},
    {kRowDPadRight, "十字键 →（右）", "D-Pad/Right", false, true},
    {kRowPlus, "+ 键（暂停/确认）", "Buttons/+", false, false},
    {kRowMinus, "- 键（返回/辅助）", "Buttons/-", false, false},
    {kRowHome, "Home 键", "Buttons/Home", false, false},
    {kRowOne, "1 键", "Buttons/1", false, false},
    {kRowTwo, "2 键", "Buttons/2", false, false},
}};

using BindingTable = std::array<std::vector<std::string>, kRowCount>;

BindingTable DefaultBindings()
{
  BindingTable t;
  t[kRowA] = {"Z", "J", "Space"};
  t[kRowB] = {"X", "K", "Left Shift"};
  t[kRowABChord] = {};
  t[kRowDPadUp] = {"Up Arrow", "W"};
  t[kRowDPadDown] = {"Down Arrow", "S"};
  t[kRowDPadLeft] = {"Left Arrow", "A"};
  t[kRowDPadRight] = {"Right Arrow", "D"};
  t[kRowPlus] = {"Return"};
  t[kRowMinus] = {"Backspace"};
  t[kRowHome] = {"Escape"};
  t[kRowOne] = {"1"};
  t[kRowTwo] = {"2"};
  return t;
}

std::string Trim(std::string s)
{
  const auto not_space = [](unsigned char c) { return !std::isspace(c); };
  s.erase(s.begin(), std::find_if(s.begin(), s.end(), not_space));
  s.erase(std::find_if(s.rbegin(), s.rend(), not_space).base(), s.end());
  return s;
}

void AppendUnique(std::vector<std::string>& list, const std::string& token)
{
  if (token.empty())
    return;
  if (std::find(list.begin(), list.end(), token) == list.end())
    list.push_back(token);
}

std::vector<std::string> ParseExpressionTokens(const std::string& expr)
{
  std::vector<std::string> tokens;
  std::string current;
  bool in_backtick = false;

  auto flush = [&]() {
    std::string t = Trim(current);
    current.clear();
    if (t.size() >= 2 && t.front() == '`' && t.back() == '`')
      t = t.substr(1, t.size() - 2);
    t = Trim(t);
    AppendUnique(tokens, t);
  };

  for (char c : expr)
  {
    if (c == '`')
    {
      in_backtick = !in_backtick;
      current.push_back(c);
    }
    else if (c == '|' && !in_backtick)
    {
      flush();
    }
    else
    {
      current.push_back(c);
    }
  }
  flush();
  return tokens;
}

std::string FormatExpressionTokens(const std::vector<std::string>& tokens)
{
  std::string out;
  for (size_t i = 0; i < tokens.size(); ++i)
  {
    if (i > 0)
      out += " | ";
    out.push_back('`');
    out += tokens[i];
    out.push_back('`');
  }
  return out;
}

NSString* FriendlyTokenName(const std::string& token)
{
  static const std::map<std::string, const char*> kFriendly = {
      {"Space", "空格"},
      {"Return", "回车"},
      {"Backspace", "退格"},
      {"Escape", "Esc"},
      {"Tab", "Tab"},
      {"Up Arrow", "↑"},
      {"Down Arrow", "↓"},
      {"Left Arrow", "←"},
      {"Right Arrow", "→"},
      {"Left Shift", "左 Shift"},
      {"Right Shift", "右 Shift"},
      {"Shift", "Shift"},
      {"Left Control", "左 Ctrl"},
      {"Right Control", "右 Ctrl"},
      {"Ctrl", "Ctrl"},
      {"Left Alt", "左 Option"},
      {"Right Alt", "右 Option"},
      {"Alt", "Option"},
      {"Caps Lock", "Caps Lock"},
      {"Delete", "Delete"},
      {"Left Click", "鼠标左键"},
      {"Right Click", "鼠标右键"},
      {"Middle Click", "鼠标中键"},
      {"Keypad Enter", "小键盘回车"},
  };
  if (auto it = kFriendly.find(token); it != kFriendly.end())
    return [NSString stringWithUTF8String:it->second] ?: @"";
  return [NSString stringWithUTF8String:token.c_str()] ?: @"";
}

NSString* FormatTokensForDisplay(const std::vector<std::string>& tokens)
{
  if (tokens.empty())
    return @"（未绑定）";
  NSMutableArray<NSString*>* parts = [NSMutableArray arrayWithCapacity:tokens.size()];
  for (const std::string& tok : tokens)
    [parts addObject:FriendlyTokenName(tok)];
  return [parts componentsJoinedByString:@"  /  "];
}

fs::path WiimoteIniPath(const std::string& user_dir)
{
  return fs::path(user_dir) / "Config" / "WiimoteNew.ini";
}

BindingTable LoadBindingsFromIni(const std::string& user_dir)
{
  rhf::macos::EnsureDefaultConfig(user_dir);
  const fs::path ini_path = WiimoteIniPath(user_dir);

  std::ifstream in(ini_path);
  if (!in)
    return DefaultBindings();

  std::map<std::string, std::string> wiimote1;
  bool in_wiimote1 = false;
  std::string line;
  while (std::getline(in, line))
  {
    const std::string trimmed = Trim(line);
    if (trimmed.empty() || trimmed[0] == '#' || trimmed[0] == ';')
      continue;
    if (trimmed.front() == '[' && trimmed.back() == ']')
    {
      in_wiimote1 = (trimmed == "[Wiimote1]");
      continue;
    }
    if (!in_wiimote1)
      continue;
    const size_t eq = trimmed.find('=');
    if (eq == std::string::npos)
      continue;
    const std::string key = Trim(trimmed.substr(0, eq));
    const std::string val = Trim(trimmed.substr(eq + 1));
    wiimote1[key] = val;
  }

  BindingTable table = DefaultBindings();
  for (const auto& spec : kActionSpecs)
  {
    if (!spec.ini_key)
      continue;
    if (auto it = wiimote1.find(spec.ini_key); it != wiimote1.end())
      table[spec.row] = ParseExpressionTokens(it->second);
  }

  // Any key bound in both Buttons/A and Buttons/B represents a one-key A+B chord.
  std::vector<std::string> rawA = table[kRowA];
  std::vector<std::string> rawB = table[kRowB];
  std::vector<std::string> chord;
  std::vector<std::string> onlyA;
  std::vector<std::string> onlyB;
  for (const auto& tok : rawA)
  {
    if (std::find(rawB.begin(), rawB.end(), tok) != rawB.end())
      AppendUnique(chord, tok);
    else
      AppendUnique(onlyA, tok);
  }
  for (const auto& tok : rawB)
  {
    if (std::find(chord.begin(), chord.end(), tok) == chord.end())
      AppendUnique(onlyB, tok);
  }
  table[kRowA] = std::move(onlyA);
  table[kRowB] = std::move(onlyB);
  table[kRowABChord] = std::move(chord);
  return table;
}

bool SaveBindingsToIni(const std::string& user_dir, const BindingTable& table)
{
  rhf::macos::EnsureDefaultConfig(user_dir);
  const fs::path ini_path = WiimoteIniPath(user_dir);

  // Compose final Buttons/A and Buttons/B by merging A+B chord tokens into both.
  std::vector<std::string> finalA = table[kRowA];
  std::vector<std::string> finalB = table[kRowB];
  for (const auto& tok : table[kRowABChord])
  {
    AppendUnique(finalA, tok);
    AppendUnique(finalB, tok);
  }

  std::map<std::string, std::string> updates;
  for (const auto& spec : kActionSpecs)
  {
    if (!spec.ini_key)
      continue;
    if (spec.row == kRowA)
      updates[spec.ini_key] = FormatExpressionTokens(finalA);
    else if (spec.row == kRowB)
      updates[spec.ini_key] = FormatExpressionTokens(finalB);
    else
      updates[spec.ini_key] = FormatExpressionTokens(table[spec.row]);
  }

  std::vector<std::string> orig_lines;
  {
    std::ifstream in(ini_path);
    std::string line;
    while (std::getline(in, line))
    {
      if (!line.empty() && line.back() == '\r')
        line.pop_back();
      orig_lines.push_back(std::move(line));
    }
  }

  std::vector<std::string> out_lines;
  std::set<std::string> written_keys;
  bool seen_wiimote1 = false;
  bool in_wiimote1 = false;

  auto flush_missing_wiimote1_keys = [&]() {
    for (const auto& spec : kActionSpecs)
    {
      if (!spec.ini_key || written_keys.contains(spec.ini_key))
        continue;
      const std::string& val = updates[spec.ini_key];
      out_lines.push_back(val.empty() ? (std::string(spec.ini_key) + " =")
                                      : (std::string(spec.ini_key) + " = " + val));
      written_keys.insert(spec.ini_key);
    }
  };

  for (const std::string& line : orig_lines)
  {
    const std::string trimmed = Trim(line);
    if (!trimmed.empty() && trimmed.front() == '[' && trimmed.back() == ']')
    {
      if (in_wiimote1)
        flush_missing_wiimote1_keys();
      in_wiimote1 = (trimmed == "[Wiimote1]");
      if (in_wiimote1)
        seen_wiimote1 = true;
      out_lines.push_back(line);
      continue;
    }

    if (in_wiimote1)
    {
      const size_t eq = trimmed.find('=');
      if (eq != std::string::npos)
      {
        const std::string key = Trim(trimmed.substr(0, eq));
        if (auto it = updates.find(key); it != updates.end())
        {
          if (!written_keys.contains(key))
          {
            const std::string& val = it->second;
            out_lines.push_back(val.empty() ? (key + " =") : (key + " = " + val));
            written_keys.insert(key);
          }
          continue;
        }
      }
    }
    out_lines.push_back(line);
  }

  if (in_wiimote1)
  {
    flush_missing_wiimote1_keys();
  }
  else if (!seen_wiimote1)
  {
    out_lines.push_back("[Wiimote1]");
    out_lines.push_back("Device = Quartz/0/Keyboard & Mouse");
    out_lines.push_back("Source = 1");
    flush_missing_wiimote1_keys();
  }

  std::error_code ec;
  fs::create_directories(ini_path.parent_path(), ec);
  const fs::path tmp_path = ini_path.string() + ".tmp";
  {
    std::ofstream out(tmp_path, std::ios::binary | std::ios::trunc);
    if (!out)
      return false;
    for (const std::string& line : out_lines)
      out << line << '\n';
    out.flush();
    if (!out)
      return false;
  }

  fs::rename(tmp_path, ini_path, ec);
  if (ec)
  {
    fs::remove(tmp_path, ec);
    return false;
  }
  return true;
}

std::string ModifierKeyTokenIfPressed(NSEvent* event)
{
  const unsigned short kc = [event keyCode];
  const NSEventModifierFlags flags = [event modifierFlags];
  bool pressed = false;
  if (kc == kVK_Shift || kc == kVK_RightShift)
    pressed = (flags & NSEventModifierFlagShift) != 0;
  else if (kc == kVK_Control || kc == kVK_RightControl)
    pressed = (flags & NSEventModifierFlagControl) != 0;
  else if (kc == kVK_Option || kc == kVK_RightOption)
    pressed = (flags & NSEventModifierFlagOption) != 0;
  else if (kc == kVK_CapsLock)
    pressed = (flags & NSEventModifierFlagCapsLock) != 0;
  else
    return {};

  if (!pressed)
    return {};
  return ciface::Quartz::KeycodeToName(static_cast<CGKeyCode>(kc));
}
}  // namespace

@interface RHFKeyBindingButton : NSButton
@property(nonatomic, assign) NSInteger actionRow;
@property(nonatomic, copy, nullable) void (^onQuickBind)(NSInteger row, NSString* token, BOOL append);
@property(nonatomic, copy, nullable) void (^onClearRow)(NSInteger row);
@end

@implementation RHFKeyBindingButton

- (nullable NSMenu*)menuForEvent:(NSEvent*)event
{
  (void)event;
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"快速绑定"];

  NSArray<NSDictionary*>* items = @[
    @{@"title" : @"替换为：鼠标左键 (Left Click)", @"token" : @"Left Click", @"append" : @NO},
    @{@"title" : @"替换为：鼠标右键 (Right Click)", @"token" : @"Right Click", @"append" : @NO},
    @{@"title" : @"替换为：鼠标中键 (Middle Click)", @"token" : @"Middle Click", @"append" : @NO},
    @{@"title" : @"替换为：Esc 键 (Escape)", @"token" : @"Escape", @"append" : @NO},
    @{@"sep" : @YES},
    @{@"title" : @"追加：鼠标左键 (Left Click)", @"token" : @"Left Click", @"append" : @YES},
    @{@"title" : @"追加：鼠标右键 (Right Click)", @"token" : @"Right Click", @"append" : @YES},
    @{@"title" : @"追加：Esc 键 (Escape)", @"token" : @"Escape", @"append" : @YES},
  ];

  for (NSDictionary* spec in items)
  {
    if ([spec[@"sep"] boolValue])
    {
      [menu addItem:[NSMenuItem separatorItem]];
      continue;
    }
    NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:spec[@"title"]
                                                action:@selector(handleQuickBind:)
                                         keyEquivalent:@""];
    mi.target = self;
    mi.representedObject = spec;
    [menu addItem:mi];
  }

  [menu addItem:[NSMenuItem separatorItem]];
  NSMenuItem* clearItem = [[NSMenuItem alloc] initWithTitle:@"清空此项键位"
                                                     action:@selector(handleClear:)
                                              keyEquivalent:@""];
  clearItem.target = self;
  [menu addItem:clearItem];
  return menu;
}

- (void)handleQuickBind:(NSMenuItem*)sender
{
  NSDictionary* spec = sender.representedObject;
  if (!spec || !self.onQuickBind)
    return;
  self.onQuickBind(self.actionRow, spec[@"token"], [spec[@"append"] boolValue]);
}

- (void)handleClear:(id)sender
{
  (void)sender;
  if (self.onClearRow)
    self.onClearRow(self.actionRow);
}

@end

@interface RHFKeyConfigWindow : NSWindow
@property(nonatomic, copy, nullable) BOOL (^isRecordingProvider)(void);
@end

@implementation RHFKeyConfigWindow

- (BOOL)performKeyEquivalent:(NSEvent*)event
{
  const NSEventModifierFlags mods = [event modifierFlags] & NSEventModifierFlagDeviceIndependentFlagsMask;
  if (mods == NSEventModifierFlagCommand && event.keyCode == kVK_ANSI_W)
  {
    [self close];
    return YES;
  }
  return [super performKeyEquivalent:event];
}

- (void)cancelOperation:(id)sender
{
  (void)sender;
  if (self.isRecordingProvider && self.isRecordingProvider())
    return;
  [self close];
}

@end

@interface RHFMacKeyConfigController : NSObject <NSWindowDelegate>
- (void)configureWithUserDir:(const std::string&)userDir runtime:(moderngekko::Runtime*)runtime;
- (void)installMenuItems;
- (void)showWindow:(id)sender;
- (void)shutdown;
@end

@implementation RHFMacKeyConfigController
{
  std::string _userDir;
  moderngekko::Runtime* _runtime;
  NSWindow* _window;
  NSMutableArray<RHFKeyBindingButton*>* _bindButtons;
  NSTextField* _statusBanner;
  BindingTable _bindings;
  NSInteger _recordingRow;
  BOOL _recordingAppend;
  id _eventMonitor;
  BOOL _pausedByPanel;
}

- (instancetype)init
{
  self = [super init];
  if (self)
  {
    _runtime = nullptr;
    _recordingRow = -1;
    _recordingAppend = NO;
    _pausedByPanel = NO;
    _bindings = DefaultBindings();
  }
  return self;
}

- (void)dealloc
{
  [self stopRecording];
}

- (void)configureWithUserDir:(const std::string&)userDir runtime:(moderngekko::Runtime*)runtime
{
  _userDir = userDir;
  _runtime = runtime;
}

- (void)installMenuItems
{
  NSMenu* mainMenu = [NSApp mainMenu];
  if (!mainMenu || mainMenu.numberOfItems == 0)
    return;

  const std::string displayName = rhf::macos::GetAppDisplayName();
  NSString* nsDisplayName = [NSString stringWithUTF8String:displayName.c_str()] ?: @"MetalRiq";

  // Polish App menu: add "键位设置…" (Cmd+,) at top and update the generic Quit title.
  NSMenu* appMenu = [mainMenu itemAtIndex:0].submenu;
  if (appMenu)
  {
    for (NSMenuItem* item in appMenu.itemArray)
    {
      if (item.action == @selector(shutdown))
        item.title = [NSString stringWithFormat:@"退出 %@", nsDisplayName];
    }

    BOOL alreadyInstalled = NO;
    for (NSMenuItem* item in appMenu.itemArray)
    {
      if (item.action == @selector(showWindow:) && item.target == self)
      {
        alreadyInstalled = YES;
        break;
      }
    }
    if (!alreadyInstalled)
    {
      NSMenuItem* settingsItem = [[NSMenuItem alloc] initWithTitle:@"键位设置…"
                                                            action:@selector(showWindow:)
                                                     keyEquivalent:@","];
      settingsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
      settingsItem.target = self;
      [appMenu insertItem:[NSMenuItem separatorItem] atIndex:0];
      [appMenu insertItem:settingsItem atIndex:0];
    }
  }

  // Also add a discoverable entry under the Misc menu (if present) without stealing Cmd+,.
  for (NSInteger i = 1; i < mainMenu.numberOfItems; ++i)
  {
    NSMenu* sub = [mainMenu itemAtIndex:i].submenu;
    if (!sub || ![sub.title isEqualToString:@"Misc"])
      continue;
    BOOL hasEntry = NO;
    for (NSMenuItem* item in sub.itemArray)
    {
      if (item.action == @selector(showWindow:) && item.target == self)
      {
        hasEntry = YES;
        break;
      }
    }
    if (!hasEntry)
    {
      [sub addItem:[NSMenuItem separatorItem]];
      NSMenuItem* miscSettings = [[NSMenuItem alloc] initWithTitle:@"键位设置…"
                                                            action:@selector(showWindow:)
                                                     keyEquivalent:@""];
      miscSettings.target = self;
      [sub addItem:miscSettings];
    }
  }
}

- (void)buildWindowIfNeeded
{
  if (_window)
    return;

  constexpr CGFloat kWinWidth = 600.0;
  constexpr CGFloat kWinHeight = 592.0;

  RHFKeyConfigWindow* win = [[RHFKeyConfigWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, kWinWidth, kWinHeight)
                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  win.releasedWhenClosed = NO;
  win.delegate = self;
  __weak RHFMacKeyConfigController* weakSelfForWin = self;
  win.isRecordingProvider = ^BOOL {
    RHFMacKeyConfigController* strongSelf = weakSelfForWin;
    return strongSelf != nil && strongSelf->_recordingRow >= 0;
  };
  _window = win;

  const std::string displayName = rhf::macos::GetAppDisplayName();
  NSString* nsDisplayName = [NSString stringWithUTF8String:displayName.c_str()] ?: @"MetalRiq";
  _window.title = [NSString stringWithFormat:@"键位设置 · %@", nsDisplayName];

  NSView* root = _window.contentView;
  CGFloat y = kWinHeight - 36.0;

  NSTextField* heading = [NSTextField labelWithString:@"键盘键位绑定（保存后即时生效，无需重启）"];
  heading.frame = NSMakeRect(20, y, kWinWidth - 40, 22);
  heading.font = [NSFont systemFontOfSize:14.5 weight:NSFontWeightSemibold];
  [root addSubview:heading];
  y -= 24.0;

  _statusBanner = [NSTextField
      labelWithString:@"点击按键框替换键位，点“+”追加多个键；右键按键框可绑定鼠标左/右键或 Esc。"];
  _statusBanner.frame = NSMakeRect(20, y, kWinWidth - 40, 18);
  _statusBanner.font = [NSFont systemFontOfSize:11.5];
  _statusBanner.textColor = [NSColor secondaryLabelColor];
  [root addSubview:_statusBanner];
  y -= 14.0;

  NSBox* topSep = [[NSBox alloc] initWithFrame:NSMakeRect(20, y, kWinWidth - 40, 1)];
  topSep.boxType = NSBoxSeparator;
  [root addSubview:topSep];
  y -= 34.0;

  _bindButtons = [NSMutableArray arrayWithCapacity:kRowCount];
  __weak RHFMacKeyConfigController* weakSelf = self;

  for (NSInteger row = 0; row < kRowCount; ++row)
  {
    const auto& spec = kActionSpecs[row];

    NSTextField* label =
        [NSTextField labelWithString:[NSString stringWithUTF8String:spec.label] ?: @""];
    label.frame = NSMakeRect(20, y + 3, 146, 20);
    label.alignment = NSTextAlignmentRight;
    label.font = [NSFont systemFontOfSize:13.0
                                   weight:(spec.emphasized ? NSFontWeightSemibold
                                                           : NSFontWeightRegular)];
    [root addSubview:label];

    RHFKeyBindingButton* bindBtn =
        [[RHFKeyBindingButton alloc] initWithFrame:NSMakeRect(178, y - 1, 314, 28)];
    bindBtn.bezelStyle = NSBezelStyleRounded;
    bindBtn.buttonType = NSButtonTypeMomentaryPushIn;
    bindBtn.font = [NSFont monospacedSystemFontOfSize:12.5 weight:NSFontWeightMedium];
    bindBtn.actionRow = row;
    bindBtn.target = self;
    bindBtn.action = @selector(handleBindButtonClicked:);
    bindBtn.toolTip = @"左键点击录入新按键（替换）；右键可绑定鼠标按键或 Esc";
    bindBtn.onQuickBind = ^(NSInteger r, NSString* token, BOOL append) {
      RHFMacKeyConfigController* strongSelf = weakSelf;
      if (!strongSelf || token.length == 0)
        return;
      [strongSelf applyCapturedToken:token.UTF8String toRow:r append:append];
    };
    bindBtn.onClearRow = ^(NSInteger r) {
      RHFMacKeyConfigController* strongSelf = weakSelf;
      if (!strongSelf)
        return;
      [strongSelf clearRow:r];
    };
    [root addSubview:bindBtn];
    [_bindButtons addObject:bindBtn];

    NSButton* addBtn = [NSButton buttonWithTitle:@"+" target:self action:@selector(handleAddClicked:)];
    addBtn.frame = NSMakeRect(498, y - 1, 36, 28);
    addBtn.bezelStyle = NSBezelStyleRounded;
    addBtn.tag = row;
    addBtn.toolTip = @"追加绑定一个按键";
    [root addSubview:addBtn];

    NSButton* clearBtn =
        [NSButton buttonWithTitle:@"清空" target:self action:@selector(handleClearClicked:)];
    clearBtn.frame = NSMakeRect(538, y - 1, 44, 28);
    clearBtn.bezelStyle = NSBezelStyleRounded;
    clearBtn.tag = row;
    clearBtn.toolTip = @"清空该行所有绑定";
    [root addSubview:clearBtn];

    if (spec.separator_after)
    {
      y -= 10.0;
      NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(20, y, kWinWidth - 40, 1)];
      sep.boxType = NSBoxSeparator;
      [root addSubview:sep];
      y -= 34.0;
    }
    else
    {
      y -= 33.0;
    }
  }

  NSBox* bottomSep = [[NSBox alloc] initWithFrame:NSMakeRect(20, 74, kWinWidth - 40, 1)];
  bottomSep.boxType = NSBoxSeparator;
  [root addSubview:bottomSep];

  NSTextField* padHint = [NSTextField
      labelWithString:
          @"手柄支持：Xbox / PS / Switch 手柄即插即用（L2/R2 一键 A+B），可在系统设置 → 游戏控制器重映射。"];
  padHint.frame = NSMakeRect(20, 50, kWinWidth - 40, 16);
  padHint.font = [NSFont systemFontOfSize:11.0];
  padHint.textColor = [NSColor secondaryLabelColor];
  [root addSubview:padHint];

  NSButton* resetBtn =
      [NSButton buttonWithTitle:@"恢复默认" target:self action:@selector(handleResetDefaults:)];
  resetBtn.frame = NSMakeRect(20, 14, 96, 30);
  resetBtn.bezelStyle = NSBezelStyleRounded;
  [root addSubview:resetBtn];

  NSButton* cancelBtn =
      [NSButton buttonWithTitle:@"取消" target:self action:@selector(handleCancel:)];
  cancelBtn.frame = NSMakeRect(kWinWidth - 216, 14, 88, 30);
  cancelBtn.bezelStyle = NSBezelStyleRounded;
  [root addSubview:cancelBtn];

  NSButton* saveBtn =
      [NSButton buttonWithTitle:@"保存并应用" target:self action:@selector(handleSaveAndApply:)];
  saveBtn.frame = NSMakeRect(kWinWidth - 122, 14, 102, 30);
  saveBtn.bezelStyle = NSBezelStyleRounded;
  if (@available(macOS 11.0, *))
    saveBtn.hasDestructiveAction = NO;
  saveBtn.bezelColor = [NSColor controlAccentColor];
  [root addSubview:saveBtn];
}

- (void)refreshUI
{
  for (NSInteger row = 0; row < kRowCount; ++row)
  {
    RHFKeyBindingButton* btn = _bindButtons[row];
    if (_recordingRow == row)
    {
      btn.title = _recordingAppend ? @"请按下要追加的键…（Esc 取消）"
                                   : @"请按下新按键…（Esc 取消）";
      btn.contentTintColor = [NSColor systemBlueColor];
    }
    else
    {
      btn.title = FormatTokensForDisplay(_bindings[row]);
      btn.contentTintColor = _bindings[row].empty() ? [NSColor secondaryLabelColor] : nil;
    }
  }

  if (_recordingRow >= 0 && _recordingRow < kRowCount)
  {
    NSString* actionName =
        [NSString stringWithUTF8String:kActionSpecs[_recordingRow].label] ?: @"";
    _statusBanner.stringValue = [NSString
        stringWithFormat:@"正在录入【%@】%@... 请按下任意键盘按键（支持 Shift / Ctrl / Option / 方向键），按 Esc 取消。",
                         actionName, _recordingAppend ? @"（追加）" : @"（替换）"];
    _statusBanner.textColor = [NSColor systemBlueColor];
  }
  else
  {
    _statusBanner.stringValue =
        @"点击按键框替换键位，点“+”追加多个键；右键按键框可绑定鼠标左/右键或 Esc。";
    _statusBanner.textColor = [NSColor secondaryLabelColor];
  }
}

- (void)showWindow:(id)sender
{
  (void)sender;
  [self buildWindowIfNeeded];
  [self stopRecording];

  // Pause emulation while editing bindings so rhythm cues do not advance in the background.
  if (_runtime && !_pausedByPanel)
  {
    auto& system = Core::System::GetInstance();
    if (Core::GetState(system) == Core::State::Running)
    {
      _pausedByPanel = YES;
      _runtime->Pause();
    }
  }

  _bindings = LoadBindingsFromIni(_userDir);
  [self refreshUI];

  if (![_window isVisible])
    [_window center];
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)startRecordingRow:(NSInteger)row append:(BOOL)append
{
  if (row < 0 || row >= kRowCount)
    return;

  if (_recordingRow == row && _recordingAppend == append)
  {
    [self stopRecording];
    return;
  }

  [self stopRecording];
  _recordingRow = row;
  _recordingAppend = append;
  [self refreshUI];

  __weak RHFMacKeyConfigController* weakSelf = self;
  _eventMonitor = [NSEvent
      addLocalMonitorForEventsMatchingMask:(NSEventMaskKeyDown | NSEventMaskFlagsChanged)
                                   handler:^NSEvent*(NSEvent* event) {
                                     RHFMacKeyConfigController* strongSelf = weakSelf;
                                     if (!strongSelf || strongSelf->_recordingRow < 0)
                                       return event;
                                     if (event.window != strongSelf->_window)
                                       return event;

                                     if (event.type == NSEventTypeKeyDown)
                                     {
                                       if (event.isARepeat)
                                         return nil;
                                       const unsigned short kc = event.keyCode;
                                       if (kc == kVK_Escape)
                                       {
                                         [strongSelf stopRecording];
                                         return nil;
                                       }
                                       if ((event.modifierFlags & NSEventModifierFlagCommand) != 0)
                                       {
                                         if (kc == kVK_ANSI_W)
                                         {
                                           [strongSelf stopRecording];
                                           return event;
                                         }
                                         return nil;
                                       }
                                       const std::string token = ciface::Quartz::KeycodeToName(
                                           static_cast<CGKeyCode>(kc));
                                       [strongSelf applyCapturedToken:token
                                                                toRow:strongSelf->_recordingRow
                                                               append:strongSelf->_recordingAppend];
                                       return nil;
                                     }

                                     if (event.type == NSEventTypeFlagsChanged)
                                     {
                                       const std::string token = ModifierKeyTokenIfPressed(event);
                                       if (!token.empty())
                                       {
                                         [strongSelf applyCapturedToken:token
                                                                  toRow:strongSelf->_recordingRow
                                                                 append:strongSelf->_recordingAppend];
                                         return nil;
                                       }
                                     }
                                     return event;
                                   }];
}

- (void)stopRecording
{
  if (_eventMonitor)
  {
    [NSEvent removeMonitor:_eventMonitor];
    _eventMonitor = nil;
  }
  if (_recordingRow >= 0)
  {
    _recordingRow = -1;
    _recordingAppend = NO;
    [self refreshUI];
  }
}

- (void)applyCapturedToken:(const std::string&)token toRow:(NSInteger)row append:(BOOL)append
{
  if (row < 0 || row >= kRowCount || token.empty())
    return;

  if (!append)
    _bindings[row].clear();
  AppendUnique(_bindings[row], token);

  // Keep A, B, and A+B mutually disjoint in the editor so a chord key isn't duplicated.
  if (row == kRowABChord)
  {
    std::erase(_bindings[kRowA], token);
    std::erase(_bindings[kRowB], token);
  }
  else if (row == kRowA || row == kRowB)
  {
    std::erase(_bindings[kRowABChord], token);
  }

  if (_eventMonitor)
  {
    [NSEvent removeMonitor:_eventMonitor];
    _eventMonitor = nil;
  }
  _recordingRow = -1;
  _recordingAppend = NO;
  [self refreshUI];
}

- (void)clearRow:(NSInteger)row
{
  if (row < 0 || row >= kRowCount)
    return;
  [self stopRecording];
  _bindings[row].clear();
  [self refreshUI];
}

- (void)handleBindButtonClicked:(RHFKeyBindingButton*)sender
{
  [self startRecordingRow:sender.actionRow append:NO];
}

- (void)handleAddClicked:(NSButton*)sender
{
  [self startRecordingRow:sender.tag append:YES];
}

- (void)handleClearClicked:(NSButton*)sender
{
  [self clearRow:sender.tag];
}

- (void)handleResetDefaults:(id)sender
{
  (void)sender;
  [self stopRecording];
  _bindings = DefaultBindings();
  [self refreshUI];
  _statusBanner.stringValue = @"已恢复默认键位（点击“保存并应用”后生效）。";
  _statusBanner.textColor = [NSColor secondaryLabelColor];
}

- (void)handleCancel:(id)sender
{
  (void)sender;
  [self stopRecording];
  [_window close];
}

- (void)handleSaveAndApply:(id)sender
{
  (void)sender;
  [self stopRecording];

  if (!SaveBindingsToIni(_userDir, _bindings))
  {
    rhf::macos::ShowErrorAlert("保存失败", "无法写入 WiimoteNew.ini，请检查用户目录写入权限。");
    return;
  }

  // Hot-reload WiimoteNew.ini directly into the active Dolphin Wiimote configuration.
  if (_runtime)
    Wiimote::LoadConfig();

  [_window close];
}

- (void)resumeIfPausedByPanel
{
  if (_pausedByPanel && _runtime)
  {
    _pausedByPanel = NO;
    _runtime->Resume();
  }
}

- (void)windowWillClose:(NSNotification*)notification
{
  (void)notification;
  [self stopRecording];
  [self resumeIfPausedByPanel];
}

- (void)windowDidResignKey:(NSNotification*)notification
{
  (void)notification;
  [self stopRecording];
}

- (void)shutdown
{
  [self stopRecording];
  _pausedByPanel = NO;
  _runtime = nullptr;
  if (_window)
  {
    _window.delegate = nil;
    [_window orderOut:nil];
    [_window close];
    _window = nil;
  }
}

@end

namespace rhf::macos
{
namespace
{
RHFMacKeyConfigController* g_key_config_controller = nil;
}  // namespace

void InstallKeyBindingMenu(const std::string& user_dir, moderngekko::Runtime* runtime)
{
  @autoreleasepool
  {
    if (!g_key_config_controller)
      g_key_config_controller = [[RHFMacKeyConfigController alloc] init];
    [g_key_config_controller configureWithUserDir:user_dir runtime:runtime];
    [g_key_config_controller installMenuItems];
  }
}

void ShutdownKeyBindingMenu()
{
  @autoreleasepool
  {
    if (g_key_config_controller)
    {
      [g_key_config_controller shutdown];
      g_key_config_controller = nil;
    }
  }
}
}  // namespace rhf::macos
