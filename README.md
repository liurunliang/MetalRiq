# RhythmHeavenWiiPort

Zero-JIT native Apple Silicon static recompilation port of **みんなのリズム天国 / Rhythm Heaven Fever** (Wii Japanese release, Disc ID `SOMJ01`) for **macOS**, **iOS / iPadOS**, and **tvOS (Apple TV)**.

> **Copyright & BYOD Notice (重要版权声明)**  
> This repository contains **only original host/UI wrapper code, build scripts, and patches to open-source runtime dependencies**.  
> It contains **NO** copyrighted Nintendo / Wii game assets, ROMs, ISOs, RVZ images, decryption keys, save files, or statically recompiled C++ code lifted from `main.dol`.  
> You must provide your own legally dumped Japanese Wii disc image (`SOMJ01`) to generate the static module and supply game assets locally.

## Features

- **Strict Zero-JIT Single Binary**: Statically links the recompiled `SOMJ01` module (`libgSOMJ01_recomp.a`) with all hardware JITs, `CachedInterpreter`, `dlopen` dynamic modules, and executable/RWX memory disabled (`MODERNGEKKO_NO_JIT=ON`).
- **Native Metal Rendering**: Runs via Dolphin/RecompCore's Metal backend on macOS, iOS, and tvOS.
- **Low-Latency Audio**:
  - macOS: Cubeb backend.
  - iOS / tvOS: Custom `CoreAudioIOSStream` (RemoteIO AudioUnit) with low-latency `AVAudioSession` management and Bluetooth latency warning banner.
- **Multi-Platform Native Hosts**:
  - **macOS (`src/`, `macos/`)**: Standalone binary & `.app` bundle with BYOD disc importer UI, keyboard + native `GameController` support.
  - **iOS / iPadOS (`ios/`)**: Fullscreen landscape Metal view, low-latency touch controls with haptics & customizable opacity, auto-hiding overlay when a physical Bluetooth controller connects, in-app BYOD `.rvz`/`.iso`/`.wbfs` importer, and built-in save unlocker.
  - **tvOS (`tvos/`)**: Apple TV host with Siri Remote / GameController navigation, `NSUserDefaults` persistent save backup (`RHFTVSaveSync`) against `Library/Caches` eviction, and built-in save unlocker.
- **Compliance Audit Scripts**: `tools/audit_zero_jit.sh` and `tools/audit_ios_app.sh` verify zero JIT/RWX symbols, system-only frameworks, and BYOD hygiene.

## Repository Layout

```text
.
├── CMakeLists.txt           # Unified macOS / iOS / tvOS zero-JIT CMake build
├── src/                     # macOS host entrypoint, Cocoa BYOD bridge, controller host
├── macos/                   # macOS Info.plist
├── ios/                     # iOS/iPadOS UIKit host, touch overlay, audio, disc importer, save unlocker
├── tvos/                    # tvOS host, persistent save sync, brand assets, full-screen TopShelfExtension
├── patches/                 # Patches against pinned ModernGekko, RecompCore (Dolphin), and curl
├── tools/
│   ├── setup_deps.sh        # Clone pinned upstream dependencies into refs/ and apply patches
│   ├── extract_rvz.py       # Pure-Python Wii DATA partition extractor for .rvz images
│   ├── extract_logo.py      # Build-time logo, tvOS 3D parallax icon & Top Shelf extractor from local dump
│   ├── unlock_save.py       # CLI save editor/unlocker for Riq.dat (with automatic backup)
│   ├── build_macos_app.sh   # Build & package macOS RhythmHeavenWiiPort.app
│   ├── build_ios.sh         # Build & package iOS RhythmHeavenWiiPort.app / .ipa
│   ├── build_tvos.sh        # Build & package tvOS RhythmHeavenWiiPort.app / .ipa
│   ├── audit_zero_jit.sh    # Mach-O zero-JIT & system-dylib audit (macOS)
│   └── audit_ios_app.sh     # Mach-O / bundle compliance & BYOD audit (iOS / tvOS)
├── run_macos_metal.sh       # Dev runner using dynamic ModernGekko module
└── run_standalone_macos.sh  # Runner for standalone zero-JIT macOS binary
```

## Prerequisites

- macOS on Apple Silicon (`arm64`)
- Full Xcode (for iOS / tvOS SDKs) & Xcode Command Line Tools
- `cmake` (>= 3.24), `ninja`, `git`, `python3` (with `zstandard` for `tools/extract_rvz.py`)
- Your own legally dumped Japanese *Rhythm Heaven Fever* (`SOMJ01`) Wii disc image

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

When `extracted/SOMJ01` is present locally, all three build scripts automatically extract and compose the official game logo, macOS `.icns`, iOS `AppIcon`, tvOS 3-layer parallax icons, static `@1x`/`@2x` Top Shelf banners, and 16:9 full-screen `TVTopShelfExtension` hero artwork into gitignored `build/` directories. Pass `--placeholder-logo` to force clean-room placeholder icons for public BYOD distribution.

- **macOS `.app` bundle** (BYOD by default; pass `--bundle-game-data` for personal self-contained use):
  ```bash
  ./tools/build_macos_app.sh
  ```
- **iOS `.app` / `.ipa`** (BYOD by default; pass `--team <TEAM_ID>` to sign, `--simulator` for simulator):
  ```bash
  ./tools/build_ios.sh
  ./tools/audit_ios_app.sh build/ios-device/Release-iphoneos/RhythmHeavenWiiPort.app device
  ```
- **tvOS `.app` / `.ipa`** (includes 16:9 full-screen `RHFTopShelfExtension.appex` by default; pass `--no-topshelf-ext` to omit the extension for single-bundle-ID sideloading, `--no-bundle-game-data` for a clean BYOD bundle, `--team <TEAM_ID>` to sign):
  ```bash
  ./tools/build_tvos.sh
  ./tools/audit_ios_app.sh build/tvos-device/Release-appletvos/RhythmHeavenWiiPort.app tvos --allow-bundled-game-data
  ```

### Optional: Save File Unlocker

After launching the game once to create `Riq.dat`:

```bash
python3 tools/unlock_save.py --status
python3 tools/unlock_save.py --mode stages   # stages | medals | perfect
python3 tools/unlock_save.py --restore       # restore automatic Riq.dat.orig.bak backup
```

## Credits & Upstream Projects

- [ModernGekko](https://github.com/ExpansionPak/ModernGekko) (GPL-3.0)
- [RecompCore](https://github.com/ExpansionPak/RecompCore) & [Dolphin Emulator](https://dolphin-emu.org/) (GPL-2.0-or-later)
- [DolRecomp](https://github.com/ExpansionPak/DolRecomp)
