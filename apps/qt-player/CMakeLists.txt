cmake_minimum_required(VERSION 3.21)
project(MusicPlayer VERSION 0.1.0 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 REQUIRED COMPONENTS
    Core
    Gui
    Qml
    Quick
    QuickControls2
    QuickDialogs2
    QuickEffects
    QuickLayouts
    QuickShapes
    QuickTemplates2
    LabsPlatform
    ShaderTools
    Svg
)

qt_standard_project_setup(REQUIRES 6.5)

set(RUST_STATIC_LIB "" CACHE FILEPATH "Path to libmusic_qt_player.a built for iOS")
set(IOS_BUNDLE_ID "org.musicplayer.app" CACHE STRING "iOS Bundle Identifier")
set(IOS_DEVELOPMENT_TEAM "" CACHE STRING "Apple Development Team ID (optional)")

if(NOT RUST_STATIC_LIB OR NOT EXISTS "${RUST_STATIC_LIB}")
    message(FATAL_ERROR
        "RUST_STATIC_LIB must point to an existing libmusic_qt_player.a.\n"
        "Run apps/qt-player/platform/ios/build-ios.sh to build it automatically."
    )
endif()

qt_add_executable(MusicPlayer
    MANUAL_FINALIZATION
    platform/ios/main.cpp
)

# Because this CMakeLists.txt lives in apps/qt-player, qmlimportscanner scans
# apps/qt-player/qml and automatically links all required static QML plugins.
qt_import_qml_plugins(MusicPlayer)

target_link_libraries(MusicPlayer PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::QuickDialogs2
    Qt6::QuickEffects
    Qt6::QuickLayouts
    Qt6::QuickShapes
    Qt6::QuickTemplates2
    Qt6::LabsPlatform
    Qt6::ShaderTools
    Qt6::Svg
    "-Wl,-force_load,${RUST_STATIC_LIB}"
    "-framework Foundation"
    "-framework UIKit"
    "-framework AVFoundation"
    "-framework AudioToolbox"
    "-framework CoreAudio"
    "-framework CoreFoundation"
    "-framework MediaPlayer"
    "-framework Security"
    "-framework UniformTypeIdentifiers"
)

set_target_properties(MusicPlayer PROPERTIES
    MACOSX_BUNDLE TRUE
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/platform/ios/Info.plist"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "${IOS_BUNDLE_ID}"
    XCODE_ATTRIBUTE_CODE_SIGN_STYLE "Automatic"
    XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "18.0"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2"
)

if(IOS_DEVELOPMENT_TEAM)
    set_target_properties(MusicPlayer PROPERTIES
        XCODE_ATTRIBUTE_DEVELOPMENT_TEAM "${IOS_DEVELOPMENT_TEAM}"
    )
endif()

qt_finalize_executable(MusicPlayer)
