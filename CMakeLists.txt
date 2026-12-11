cmake_minimum_required(VERSION 3.24)
project(MetalRiq LANGUAGES C CXX OBJCXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_OBJCXX_STANDARD 23)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_EXTENSIONS OFF)

# Guard against poisoned CMakeCache entries (e.g. after an interrupted compiler-id probe)
# that otherwise leave CMAKE_<LANG>_FLAGS_RELEASE empty and cause Xcode to build at -O0.
if(CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
  foreach(_rhf_lang IN ITEMS C CXX OBJC OBJCXX)
    if(NOT CMAKE_${_rhf_lang}_FLAGS_RELEASE MATCHES "(^| )-O([0-3s]|fast|z)( |$)")
      string(STRIP "-O3 -DNDEBUG ${CMAKE_${_rhf_lang}_FLAGS_RELEASE}" _rhf_rel_flags)
      set(CMAKE_${_rhf_lang}_FLAGS_RELEASE "${_rhf_rel_flags}"
          CACHE STRING "Flags used by the ${_rhf_lang} compiler during RELEASE builds." FORCE)
    endif()
    if(NOT CMAKE_${_rhf_lang}_FLAGS_RELWITHDEBINFO MATCHES "(^| )-O([0-3s]|fast|z)( |$)")
      string(STRIP "-O2 -g -DNDEBUG ${CMAKE_${_rhf_lang}_FLAGS_RELWITHDEBINFO}" _rhf_rwdi_flags)
      set(CMAKE_${_rhf_lang}_FLAGS_RELWITHDEBINFO "${_rhf_rwdi_flags}"
          CACHE STRING "Flags used by the ${_rhf_lang} compiler during RELWITHDEBINFO builds." FORCE)
    endif()
    if(NOT CMAKE_${_rhf_lang}_FLAGS_MINSIZEREL MATCHES "(^| )-O([0-3s]|fast|z)( |$)")
      string(STRIP "-Os -DNDEBUG ${CMAKE_${_rhf_lang}_FLAGS_MINSIZEREL}" _rhf_msr_flags)
      set(CMAKE_${_rhf_lang}_FLAGS_MINSIZEREL "${_rhf_msr_flags}"
          CACHE STRING "Flags used by the ${_rhf_lang} compiler during MINSIZEREL builds." FORCE)
    endif()
  endforeach()
endif()

# Force strict zero-JIT, single-binary static linking, system-only dylibs.
set(MODERNGEKKO_NO_JIT ON CACHE BOOL "" FORCE)
set(MODERNGEKKO_ENABLE_DYNAMIC_MODULES OFF CACHE BOOL "" FORCE)
set(MODERNGEKKO_BUILD_DESKTOP_TOOLS OFF CACHE BOOL "" FORCE)
set(BUILD_TESTING OFF CACHE BOOL "" FORCE)

if(CMAKE_SYSTEM_NAME STREQUAL "tvOS")
  set(RHF_TVOS ON)
else()
  set(RHF_TVOS OFF)
endif()

if(IOS OR RHF_TVOS)
  # Scrub absolute host workspace paths from debug/macro strings in iOS/tvOS binaries.
  add_compile_options(
    "-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=."
    "-fmacro-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=."
  )
endif()

set(RHF_GAME_ID "SOMJ01" CACHE STRING "Target Wii Disc ID")
set(RHF_GENERATED_DIR "" CACHE PATH "DolRecomp generated/ directory (generated.h, generated_smc.txt, main.dol, chunks/)")
set(RHF_DUMP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/extracted/${RHF_GAME_ID}" CACHE PATH "Extracted SOMJ01 Wii dump directory for build-time logo extraction")
option(RHF_USE_DUMP_LOGO "Extract official logo & Top Shelf artwork from local SOMJ01 dump into build/" ON)
set(RHF_IOS_BUNDLE_ID "dev.metalriq.app" CACHE STRING "iOS CFBundleIdentifier")
set(RHF_IOS_DEPLOYMENT_TARGET "16.0" CACHE STRING "Minimum iOS deployment target")
set(RHF_TVOS_BUNDLE_ID "dev.metalriq.tvos" CACHE STRING "tvOS CFBundleIdentifier")
set(RHF_TVOS_DEPLOYMENT_TARGET "16.0" CACHE STRING "Minimum tvOS deployment target")
option(RHF_TVOS_ENABLE_TOPSHELF_EXTENSION "Build and embed tvOS full-screen TVTopShelfExtension (.appex)" ON)

if(NOT RHF_GENERATED_DIR)
  file(GLOB _rhf_gen_candidates LIST_DIRECTORIES true
    "${CMAKE_CURRENT_SOURCE_DIR}/build/modules/${RHF_GAME_ID}/*/dolrecomp-output/generated")
  if(_rhf_gen_candidates)
    list(GET _rhf_gen_candidates 0 RHF_GENERATED_DIR)
  endif()
endif()

if(NOT RHF_GENERATED_DIR OR NOT EXISTS "${RHF_GENERATED_DIR}/generated.h")
  message(FATAL_ERROR
    "Could not locate DolRecomp generated/ output for ${RHF_GAME_ID}. "
    "Pass -DRHF_GENERATED_DIR=/path/to/generated (containing generated.h, generated_smc.txt, main.dol, chunks/).")
endif()
message(STATUS "Using static recompilation generated dir: ${RHF_GENERATED_DIR}")

add_subdirectory(refs/ModernGekko EXCLUDE_FROM_ALL)

# Build the statically recompiled SOMJ01 module as a static archive (libgSOMJ01_recomp.a).
set(GAME_ID "${RHF_GAME_ID}" CACHE STRING "" FORCE)
set(GENERATED_DIR "${RHF_GENERATED_DIR}" CACHE PATH "" FORCE)
set(GXRUNTIME_DIR "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/GXRuntime" CACHE PATH "" FORCE)
set(CHASSIS_ABI_DIR "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Source/Core/Core/PowerPC/StaticRecomp" CACHE PATH "" FORCE)
set(RECOMPCORE_MODULE_STATIC ON CACHE BOOL "" FORCE)
if(IOS OR RHF_TVOS)
  set(RECOMPCORE_MODULE_ENABLE_IPO OFF CACHE BOOL "" FORCE)
else()
  set(RECOMPCORE_MODULE_ENABLE_IPO ON CACHE BOOL "" FORCE)
endif()

add_subdirectory(refs/ModernGekko/vendor/dolphin/module-template "${CMAKE_CURRENT_BINARY_DIR}/somj01-module")

if(IOS)
  set(RHF_IOS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/ios")
  set(RHF_IOS_ASSETS "${CMAKE_CURRENT_BINARY_DIR}/Assets.xcassets")
  set(RHF_IOS_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/Info.plist")
  set(RHF_IOS_PRIVACY "${RHF_IOS_DIR}/PrivacyInfo.xcprivacy")

  set(_rhf_ios_logo_args
    "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_logo.py"
    --platform ios
    --dump-dir "${RHF_DUMP_DIR}"
    --ios-assets "${RHF_IOS_ASSETS}"
    --info-plist-in "${RHF_IOS_DIR}/Info.plist"
    --info-plist-out "${RHF_IOS_INFO_PLIST}"
    --stamp "${CMAKE_CURRENT_BINARY_DIR}/.rhf-logo-stamp.json"
  )
  if(NOT RHF_USE_DUMP_LOGO)
    list(APPEND _rhf_ios_logo_args --placeholder)
  endif()
  execute_process(
    COMMAND python3 ${_rhf_ios_logo_args}
    RESULT_VARIABLE _rhf_ios_logo_rc
  )
  if(NOT _rhf_ios_logo_rc EQUAL 0)
    message(FATAL_ERROR "tools/extract_logo.py failed for iOS (exit ${_rhf_ios_logo_rc})")
  endif()

  add_executable(MetalRiq MACOSX_BUNDLE
    "${RHF_IOS_DIR}/main.mm"
    "${RHF_IOS_DIR}/RHFAppDelegate.h"
    "${RHF_IOS_DIR}/RHFAppDelegate.mm"
    "${RHF_IOS_DIR}/RHFSceneDelegate.h"
    "${RHF_IOS_DIR}/RHFSceneDelegate.mm"
    "${RHF_IOS_DIR}/RHFAudioSessionManager.h"
    "${RHF_IOS_DIR}/RHFAudioSessionManager.mm"
    "${RHF_IOS_DIR}/RHFMetalView.h"
    "${RHF_IOS_DIR}/RHFMetalView.mm"
    "${RHF_IOS_DIR}/RHFAmbientGlowView.h"
    "${RHF_IOS_DIR}/RHFAmbientGlowView.mm"
    "${RHF_IOS_DIR}/RHFSceneTouchClassifier.h"
    "${RHF_IOS_DIR}/RHFSceneTouchClassifier.mm"
    "${RHF_IOS_DIR}/RHFRhythmInputMixer.h"
    "${RHF_IOS_DIR}/RHFRhythmInputMixer.mm"
    "${RHF_IOS_DIR}/RHFRhythmTouchView.h"
    "${RHF_IOS_DIR}/RHFRhythmTouchView.mm"
    "${RHF_IOS_DIR}/RHFGameControllerBridge.h"
    "${RHF_IOS_DIR}/RHFGameControllerBridge.mm"
    "${RHF_IOS_DIR}/RHFDiscImporter.h"
    "${RHF_IOS_DIR}/RHFDiscImporter.mm"
    "${RHF_IOS_DIR}/RHFSaveUnlocker.h"
    "${RHF_IOS_DIR}/RHFSaveUnlocker.mm"
    "${RHF_IOS_DIR}/RHFOnboardingViewController.h"
    "${RHF_IOS_DIR}/RHFOnboardingViewController.mm"
    "${RHF_IOS_DIR}/RHFGameViewController.h"
    "${RHF_IOS_DIR}/RHFGameViewController.mm"
    "${RHF_IOS_ASSETS}"
    "${RHF_IOS_PRIVACY}"
  )

  target_include_directories(MetalRiq PRIVATE
    "${RHF_IOS_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Source/Core"
  )

  target_compile_definitions(MetalRiq PRIVATE
    FMT_EXCEPTIONS=0
  )

  target_compile_options(MetalRiq PRIVATE
    -fobjc-arc
  )

  target_link_libraries(MetalRiq PRIVATE
    ModernGekko::Runtime
    "g${RHF_GAME_ID}_recomp"
    discio
    "-framework Foundation"
    "-framework UIKit"
    "-framework CoreGraphics"
    "-framework QuartzCore"
    "-framework Metal"
    "-framework AudioToolbox"
    "-framework CoreAudio"
    "-framework AVFoundation"
    "-framework GameController"
    "-framework UniformTypeIdentifiers"
  )

  set_source_files_properties(
    "${RHF_IOS_ASSETS}"
    "${RHF_IOS_PRIVACY}"
    PROPERTIES MACOSX_PACKAGE_LOCATION Resources
  )

  set_target_properties(MetalRiq PROPERTIES
    MACOSX_BUNDLE_INFO_PLIST "${RHF_IOS_INFO_PLIST}"
    XCODE_ATTRIBUTE_ARCHS "arm64"
    XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH "NO"
    XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "AppIcon"
    XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++23"
    XCODE_ATTRIBUTE_CURRENT_PROJECT_VERSION "1"
    XCODE_ATTRIBUTE_MARKETING_VERSION "0.3.0"
    XCODE_ATTRIBUTE_GENERATE_INFOPLIST_FILE "NO"
    XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "${RHF_IOS_DEPLOYMENT_TARGET}"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "${RHF_IOS_BUNDLE_ID}"
    XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS "iphoneos iphonesimulator"
    XCODE_ATTRIBUTE_SUPPORTS_MACCATALYST "NO"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2"
    XCODE_ATTRIBUTE_GCC_STRICT_ALIASING "NO"
    XCODE_ATTRIBUTE_ENABLE_BITCODE "NO"
  )

  # Bundle Dolphin Data/Sys at <App>.app/Sys (matches FileUtil.cpp SYSDATA_DIR="Sys" on iOS).
  add_custom_command(TARGET MetalRiq POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Data/Sys"
            "$<TARGET_BUNDLE_CONTENT_DIR:MetalRiq>/Sys"
    COMMENT "Copying Dolphin Sys data into iOS app bundle"
  )
elseif(RHF_TVOS)
  set(RHF_TVOS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/tvos")
  set(RHF_SHARED_APPLE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/ios")
  set(RHF_TVOS_ASSETS "${CMAKE_CURRENT_BINARY_DIR}/Assets.xcassets")
  set(RHF_TVOS_TOPSHELF_DIR "${CMAKE_CURRENT_BINARY_DIR}/TopShelfAssets")
  set(RHF_TVOS_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/Info.plist")
  set(RHF_TVOS_TOPSHELF_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/TopShelfInfo.plist")
  set(RHF_TVOS_SETTINGS_BUNDLE "${RHF_TVOS_DIR}/Settings.bundle")
  set(RHF_TVOS_PRIVACY "${RHF_SHARED_APPLE_DIR}/PrivacyInfo.xcprivacy")

  set(_rhf_tvos_logo_args
    "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_logo.py"
    --platform tvos
    --dump-dir "${RHF_DUMP_DIR}"
    --tvos-assets "${RHF_TVOS_ASSETS}"
    --tvos-topshelf-dir "${RHF_TVOS_TOPSHELF_DIR}"
    --info-plist-in "${RHF_TVOS_DIR}/Info.plist"
    --info-plist-out "${RHF_TVOS_INFO_PLIST}"
    --topshelf-plist-in "${RHF_TVOS_DIR}/TopShelfExtension/Info.plist"
    --topshelf-plist-out "${RHF_TVOS_TOPSHELF_INFO_PLIST}"
    --stamp "${CMAKE_CURRENT_BINARY_DIR}/.rhf-logo-stamp.json"
  )
  if(NOT RHF_USE_DUMP_LOGO)
    list(APPEND _rhf_tvos_logo_args --placeholder)
  endif()
  execute_process(
    COMMAND python3 ${_rhf_tvos_logo_args}
    RESULT_VARIABLE _rhf_tvos_logo_rc
  )
  if(NOT _rhf_tvos_logo_rc EQUAL 0)
    message(FATAL_ERROR "tools/extract_logo.py failed for tvOS (exit ${_rhf_tvos_logo_rc})")
  endif()

  add_executable(MetalRiq MACOSX_BUNDLE
    "${RHF_TVOS_DIR}/main.mm"
    "${RHF_TVOS_DIR}/RHFTVAppDelegate.h"
    "${RHF_TVOS_DIR}/RHFTVAppDelegate.mm"
    "${RHF_TVOS_DIR}/RHFTVSceneDelegate.h"
    "${RHF_TVOS_DIR}/RHFTVSceneDelegate.mm"
    "${RHF_TVOS_DIR}/RHFTVSaveSync.h"
    "${RHF_TVOS_DIR}/RHFTVSaveSync.mm"
    "${RHF_TVOS_DIR}/RHFTVGameViewController.h"
    "${RHF_TVOS_DIR}/RHFTVGameViewController.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFAudioSessionManager.h"
    "${RHF_SHARED_APPLE_DIR}/RHFAudioSessionManager.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFMetalView.h"
    "${RHF_SHARED_APPLE_DIR}/RHFMetalView.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFRhythmInputMixer.h"
    "${RHF_SHARED_APPLE_DIR}/RHFRhythmInputMixer.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFGameControllerBridge.h"
    "${RHF_SHARED_APPLE_DIR}/RHFGameControllerBridge.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFSaveUnlocker.h"
    "${RHF_SHARED_APPLE_DIR}/RHFSaveUnlocker.mm"
    "${RHF_TVOS_ASSETS}"
    "${RHF_TVOS_SETTINGS_BUNDLE}"
    "${RHF_TVOS_PRIVACY}"
  )

  target_include_directories(MetalRiq PRIVATE
    "${RHF_TVOS_DIR}"
    "${RHF_SHARED_APPLE_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Source/Core"
  )

  target_compile_definitions(MetalRiq PRIVATE
    FMT_EXCEPTIONS=0
  )

  target_compile_options(MetalRiq PRIVATE
    -fobjc-arc
  )

  target_link_libraries(MetalRiq PRIVATE
    ModernGekko::Runtime
    "g${RHF_GAME_ID}_recomp"
    ZLIB::ZLIB
    "-framework Foundation"
    "-framework UIKit"
    "-framework CoreGraphics"
    "-framework QuartzCore"
    "-framework Metal"
    "-framework AudioToolbox"
    "-framework CoreAudio"
    "-framework AVFoundation"
    "-framework GameController"
  )

  set_source_files_properties(
    "${RHF_TVOS_ASSETS}"
    "${RHF_TVOS_SETTINGS_BUNDLE}"
    "${RHF_TVOS_PRIVACY}"
    PROPERTIES MACOSX_PACKAGE_LOCATION Resources
  )

  set_target_properties(MetalRiq PROPERTIES
    MACOSX_BUNDLE_INFO_PLIST "${RHF_TVOS_INFO_PLIST}"
    XCODE_ATTRIBUTE_ARCHS "arm64"
    XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH "NO"
    XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "App Icon & Top Shelf Image"
    XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++23"
    XCODE_ATTRIBUTE_CURRENT_PROJECT_VERSION "1"
    XCODE_ATTRIBUTE_MARKETING_VERSION "0.3.0"
    XCODE_ATTRIBUTE_GENERATE_INFOPLIST_FILE "NO"
    XCODE_ATTRIBUTE_TVOS_DEPLOYMENT_TARGET "${RHF_TVOS_DEPLOYMENT_TARGET}"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "${RHF_TVOS_BUNDLE_ID}"
    XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS "appletvos appletvsimulator"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "3"
    XCODE_ATTRIBUTE_GCC_STRICT_ALIASING "NO"
    XCODE_ATTRIBUTE_ENABLE_BITCODE "NO"
  )

  # Bundle Dolphin Data/Sys at <App>.app/Sys (matches FileUtil.cpp SYSDATA_DIR="Sys" on tvOS).
  add_custom_command(TARGET MetalRiq POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Data/Sys"
            "$<TARGET_BUNDLE_CONTENT_DIR:MetalRiq>/Sys"
    COMMENT "Copying Dolphin Sys data into tvOS app bundle"
  )

  if(RHF_TVOS_ENABLE_TOPSHELF_EXTENSION)
    set(RHF_TVOS_TOPSHELF_SRC_DIR "${RHF_TVOS_DIR}/TopShelfExtension")
    set(RHF_TVOS_TOPSHELF_HERO_1X "${RHF_TVOS_TOPSHELF_DIR}/TopShelfHero-1x.png")
    set(RHF_TVOS_TOPSHELF_HERO_2X "${RHF_TVOS_TOPSHELF_DIR}/TopShelfHero-2x.png")
    set(RHF_TVOS_TOPSHELF_PRIVACY "${RHF_TVOS_TOPSHELF_SRC_DIR}/PrivacyInfo.xcprivacy")

    add_executable(RHFTopShelfExtension MACOSX_BUNDLE
      "${RHF_TVOS_TOPSHELF_SRC_DIR}/RHFTopShelfContentProvider.h"
      "${RHF_TVOS_TOPSHELF_SRC_DIR}/RHFTopShelfContentProvider.mm"
      "${RHF_TVOS_TOPSHELF_HERO_1X}"
      "${RHF_TVOS_TOPSHELF_HERO_2X}"
      "${RHF_TVOS_TOPSHELF_PRIVACY}"
    )

    target_compile_options(RHFTopShelfExtension PRIVATE
      -fobjc-arc
      -fapplication-extension
    )

    target_link_options(RHFTopShelfExtension PRIVATE
      -fapplication-extension
      -Wl,-e,_NSExtensionMain
    )

    target_link_libraries(RHFTopShelfExtension PRIVATE
      "-framework Foundation"
      "-framework TVServices"
    )

    set_source_files_properties(
      "${RHF_TVOS_TOPSHELF_HERO_1X}"
      "${RHF_TVOS_TOPSHELF_HERO_2X}"
      "${RHF_TVOS_TOPSHELF_PRIVACY}"
      PROPERTIES MACOSX_PACKAGE_LOCATION Resources
    )

    set_target_properties(RHFTopShelfExtension PROPERTIES
      XCODE_PRODUCT_TYPE "com.apple.product-type.app-extension"
      MACOSX_BUNDLE_INFO_PLIST "${RHF_TVOS_TOPSHELF_INFO_PLIST}"
      XCODE_ATTRIBUTE_WRAPPER_EXTENSION "appex"
      XCODE_ATTRIBUTE_ARCHS "arm64"
      XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH "NO"
      XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++23"
      XCODE_ATTRIBUTE_CURRENT_PROJECT_VERSION "1"
      XCODE_ATTRIBUTE_MARKETING_VERSION "0.3.0"
      XCODE_ATTRIBUTE_GENERATE_INFOPLIST_FILE "NO"
      XCODE_ATTRIBUTE_TVOS_DEPLOYMENT_TARGET "${RHF_TVOS_DEPLOYMENT_TARGET}"
      XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "${RHF_TVOS_BUNDLE_ID}.TopShelf"
      XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS "appletvos appletvsimulator"
      XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "3"
      XCODE_ATTRIBUTE_APPLICATION_EXTENSION_API_ONLY "YES"
      XCODE_ATTRIBUTE_SKIP_INSTALL "YES"
      XCODE_ATTRIBUTE_GCC_STRICT_ALIASING "NO"
      XCODE_ATTRIBUTE_ENABLE_BITCODE "NO"
      XCODE_ATTRIBUTE_LD_RUNPATH_SEARCH_PATHS "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"
    )

    add_dependencies(MetalRiq RHFTopShelfExtension)
    set_target_properties(MetalRiq PROPERTIES
      XCODE_EMBED_APP_EXTENSIONS RHFTopShelfExtension
      XCODE_EMBED_APP_EXTENSIONS_CODE_SIGN_ON_COPY ON
      XCODE_EMBED_APP_EXTENSIONS_REMOVE_HEADERS_ON_COPY ON
    )
  endif()
else()
  set(RHF_SHARED_APPLE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/ios")

  add_executable(MetalRiq
    src/main_macos.cpp
    src/macos_host_bridge.h
    src/macos_host_bridge.mm
    src/RHFMacControllerHost.h
    src/RHFMacControllerHost.mm
    src/RHFMacKeyConfigWindow.h
    src/RHFMacKeyConfigWindow.mm
    "${RHF_SHARED_APPLE_DIR}/RHFRhythmInputMixer.h"
    "${RHF_SHARED_APPLE_DIR}/RHFRhythmInputMixer.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFGameControllerBridge.h"
    "${RHF_SHARED_APPLE_DIR}/RHFGameControllerBridge.mm"
  )

  set_source_files_properties(
    src/macos_host_bridge.mm
    src/RHFMacKeyConfigWindow.mm
    PROPERTIES
      COMPILE_OPTIONS "-fobjc-arc"
      COMPILE_DEFINITIONS "FMT_EXCEPTIONS=0"
  )

  set_source_files_properties(
    src/RHFMacControllerHost.mm
    "${RHF_SHARED_APPLE_DIR}/RHFRhythmInputMixer.mm"
    "${RHF_SHARED_APPLE_DIR}/RHFGameControllerBridge.mm"
    PROPERTIES COMPILE_OPTIONS "-fobjc-arc"
  )

  target_include_directories(MetalRiq PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${RHF_SHARED_APPLE_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Source/Core"
  )

  target_link_libraries(MetalRiq PRIVATE
    ModernGekko::Runtime
    "g${RHF_GAME_ID}_recomp"
    core
    discio
    inputcommon
    "-framework AppKit"
    "-framework Carbon"
    "-framework Foundation"
    "-framework GameController"
    "-framework UniformTypeIdentifiers"
  )

  # Copy Dolphin Data/Sys beside the standalone binary so it runs self-contained.
  add_custom_command(TARGET MetalRiq POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/refs/ModernGekko/vendor/dolphin/Data/Sys"
            "$<TARGET_FILE_DIR:MetalRiq>/Sys"
    COMMENT "Copying Dolphin Sys data beside MetalRiq"
  )
endif()
