# MetalRiq

Zero-JIT native Apple Silicon static recompilation runtime & host port for **macOS**, **iOS / iPadOS**, and **tvOS (Apple TV)**, targeting the Japanese Wii release Disc ID `SOMJ01` (*Rhythm Heaven Fever* / みんなのリズム天国).

> **Copyright, BYOD & Trademark Notice (版权与商标声明)**  
> This repository contains **only original host/UI wrapper code, build scripts, and patches to open-source runtime dependencies**.  
> It contains **NO** copyrighted game assets, ROMs, ISOs, RVZ images, decryption keys, save files, or statically recompiled C++ code lifted from `main.dol`.  
> You must provide your own legally dumped Japanese `SOMJ01` disc image to generate the static module and supply game assets locally. Do **not** distribute compiled binaries linked with recompiled game code or bundled game assets.  
>
> *"Rhythm Heaven", "Rhythm Heaven Fever", "みんなのリズム天国", "Wii", and "Nintendo" are trademarks of Nintendo Co., Ltd. MetalRiq is an independent, unofficial open-source project and is not affiliated with, endorsed by, or sponsored by Nintendo.*

## Features

- **Strict Zero-JIT Single Binary**: Statically links the locally recompiled `SOMJ01` module (`libgSOMJ01_recomp.a`) with all hardware JITs, `CachedInterpreter`, `dlopen` dynamic modules, and executable/RWX memory disabled (`MODERNGEKKO_NO_JIT=ON`).
- **Native Metal Rendering**: Runs via Dolphin/RecompCore's Metal backend on macOS, iOS, and tvOS.
- **Low-Latency Audio**:
  - macOS: Cubeb backend.
  - iOS / tvOS: Custom `CoreAudioIOSStream` (RemoteIO AudioUnit) with low-latency `AVAudioSession` management and Bluetooth latency warning banner.
- **Multi-Platform Native Hosts**:
  - **macOS (`src/`, `macos/`)**: Standalone binary & `.app` bundle with BYOD disc importer UI, keyboard + native `GameController` support.
  - **iOS / iPadOS (`ios/`)**: Fullscreen landscape Metal view with real-time ambient letterbox border glow, Touchable-style per-stage adaptive full-screen split touch with finger glow (`A` / `A+B` / `B` + automatic Remix accumulation, plus optional Classic corner pad mode), native Wii IR (`DPD`) direct menu touch (tap/drag menus, 50-stage grid, pause dialog, and *Police Call* keypad), iOS 26 Liquid Glass (`UIGlassEffect`) controls with iPad top-letterbox bar placement, loading-transition auto-hide, 2P shared-screen & dual-controller multiplayer support, optional hardware echo-cancelled Voice Play (`VoiceProcessingIO`), haptics, in-app BYOD `.rvz`/`.iso`/`.wbfs` importer, and built-in save unlocker.
  - **tvOS (`tvos/`)**: Apple TV host with Siri Remote / GameController navigation, `NSUserDefaults` persistent save backup (`RHFTVSaveSync`) against `Library/Caches` eviction, Settings.bundle tools, and full-screen `TVTopShelfExtension`.
- **Compliance Audit Scripts**: `tools/audit_zero_jit.sh` and `tools/audit_ios_app.sh` verify zero JIT/RWX symbols, system-only frameworks, and BYOD hygiene.

## Repository Layout

```text
.
├── LICENSE                  # GNU General Public License v3.0
├── CMakeLists.txt           # Unified macOS / iOS / tvOS zero-JIT CMake build
├── src/                     # macOS host entrypoint, Cocoa BYOD bridge, controller host
├── macos/                   # macOS Info.plist
├── ios/                     # iOS/iPadOS UIKit host, touch overlay, audio, disc importer, save unlocker
├── tvos/                    # tvOS host, persistent save sync, brand assets, full-screen TopShelfExtension
├── patches/                 # Patches against pinned ModernGekko, RecompCore (Dolphin), and curl
├── tools/
│   ├── setup_deps.sh        # Clone pinned upstream dependencies into refs/ and apply patches
│   ├── extract_rvz.py       # Pure-Python Wii DATA partition extractor for .rvz images
│   ├── extract_logo.py      # Build-time icon, disc title, tvOS 3D parallax & Top Shelf extractor from local dump
│   ├── unlock_save.py       # CLI save editor/unlocker for Riq.dat (with automatic backup)
│   ├── build_macos_app.sh   # Build & package macOS MetalRiq.app
│   ├── build_ios.sh         # Build & package iOS MetalRiq.app / .ipa
│   ├── build_tvos.sh        # Build & package tvOS MetalRiq.app / .ipa
│   ├── audit_zero_jit.sh    # Mach-O zero-JIT & system-dylib audit (macOS)
│   └── audit_ios_app.sh     # Mach-O / bundle compliance & BYOD audit (iOS / tvOS)
├── run_macos_metal.sh       # Dev runner using dynamic ModernGekko module
└── run_standalone_macos.sh  # Runner for standalone zero-JIT macOS binary
```

## Prerequisites

- macOS on Apple Silicon (`arm64`)
- Full Xcode (for iOS / tvOS SDKs) & Xcode Command Line Tools
- `cmake` (>= 3.24), `ninja`, `git`, `python3` (with `zstandard` for `tools/extract_rvz.py`)
- Your own legally dumped Japanese `SOMJ01` Wii disc image

## Quick Start

### 1. Fetch & Patch Upstream Dependencies

```bash
./tools/setup_deps.sh
```

This clones the pinned commits of `ExpansionPak/ModernGekko` (including `RecompCore` / Dolphin submodules) and `ExpansionPak/DolRecomp` into `refs/`, and applies all patches in `patches/`.

### 2. Extract Your `SOMJ01` Disc Image

```bash
python3 tools/extract_rvz.py /path/to/SOMJ01.rvz extracted/SOMJ01
```

### 3. Statically Recompile `SOMJ01` Locally

Build `moderngekko-port` once and run it on your extracted `SOMJ01` directory to produce the local `dolrecomp-output/generated` folder under `build/modules/SOMJ01/`:

```bash
cmake -S refs/ModernGekko -B build/moderngekko -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build/moderngekko --target moderngekko-port
./build/moderngekko/moderngekko-port build extracted/SOMJ01 --output build/modules
```

### 4. Build for macOS, iOS, or tvOS

All three build scripts produce **BYOD** bundles without bundled game assets by default. When `extracted/SOMJ01` is present locally, they automatically extract the disc's localized display name (`opening.bnr` / `boot.bin`) and compose local app icons and Top Shelf artwork into gitignored `build/` directories; pass `--placeholder-logo` to force clean-room `MetalRiq` display names and geometric placeholder icons.

- **macOS `.app` bundle** (BYOD by default; pass `--bundle-game-data` for personal self-contained use):
  ```bash
  ./tools/build_macos_app.sh
  ```
- **iOS `.app` / `.ipa`** (BYOD by default; pass `--team <TEAM_ID>` to sign, `--simulator` for simulator):
  ```bash
  ./tools/build_ios.sh
  ./tools/audit_ios_app.sh build/ios-device/Release-iphoneos/MetalRiq.app device
  ```
- **tvOS `.app` / `.ipa`** (BYOD by default; because tvOS has no user-accessible file picker, pass `--bundle-game-data` when packaging for personal sideloading on your own Apple TV; pass `--no-topshelf-ext` for single-bundle-ID sideloading, `--team <TEAM_ID>` to sign):
  ```bash
  ./tools/build_tvos.sh
  ./tools/audit_ios_app.sh build/tvos-device/Release-appletvos/MetalRiq.app tvos
  # Personal self-contained Apple TV sideload build:
  ./tools/build_tvos.sh --bundle-game-data --team <TEAM_ID>
  ```

### Optional: Save File Unlocker

After launching the game once to create `Riq.dat`:

```bash
python3 tools/unlock_save.py --status
python3 tools/unlock_save.py --mode stages   # stages | medals | perfect
python3 tools/unlock_save.py --restore       # restore automatic Riq.dat.orig.bak backup
```

## License & Credits

MetalRiq is licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** — see [LICENSE](LICENSE) for the full text.

New files added inside `patches/recompcore-dolphin.patch` are licensed under **`GPL-2.0-or-later`** to remain compatible with both upstream Dolphin and GPLv3 builds.

### Upstream Projects

- [ModernGekko](https://github.com/ExpansionPak/ModernGekko) (`GPL-3.0-or-later`)
- [RecompCore](https://github.com/ExpansionPak/RecompCore) & [Dolphin Emulator](https://dolphin-emu.org/) (`GPL-2.0-or-later`, GPLv3-compatible)
- [DolRecomp](https://github.com/ExpansionPak/DolRecomp) (`GPL-3.0`)
- [curl](https://curl.se/) (MIT-like curl license; `patches/curl-apple-pipe2.patch`)

### Touch Design Attribution

The iOS / iPadOS touch interaction design — including Liquid Glass (`UIGlassEffect`) auxiliary controls, per-stage adaptive split-screen touch areas with finger glow, direct menu touching, ambient letterbox border glow, 2P shared-screen touch, and echo-cancelled Voice Play — is inspired by and adapted from **[Touchable](https://github.com/MZhao-ouo/Touchable)** by **mzhao** (`MIT License`).
