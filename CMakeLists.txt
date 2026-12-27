cmake_minimum_required(VERSION 3.21)
project(fullfinder LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

# libvterm (brew install libvterm)
set(LIBVTERM_PREFIX "/usr/local/opt/libvterm" CACHE PATH "libvterm install prefix")

# App icon: point FF_ICON at any square PNG and the build converts it.
set(FF_ICON "${CMAKE_SOURCE_DIR}/assets/icon.png" CACHE FILEPATH "App icon source PNG")
set(FF_ICNS "${CMAKE_BINARY_DIR}/fullfinder.icns")
add_custom_command(
    OUTPUT "${FF_ICNS}"
    COMMAND sips -s format icns "${FF_ICON}" --out "${FF_ICNS}"
    DEPENDS "${FF_ICON}"
    COMMENT "Converting ${FF_ICON} → fullfinder.icns")

add_executable(fullfinder MACOSX_BUNDLE
    "${FF_ICNS}"
    src/main.mm
    src/core/TerminalSession.cpp
    src/core/FileSystemModel.cpp
    src/core/FolderSizeCache.cpp
    src/core/MarkdownToHtml.cpp
    src/ui/AppDelegate.mm
    src/ui/MainWindowController.mm
    src/ui/FFColumnView.mm
    src/ui/FFVTermView.mm
    src/ui/FFTerminalArea.mm
    src/ui/FFPreviewView.mm
    src/ui/FFTagging.mm
    src/ui/FFGit.mm
)

set_source_files_properties("${FF_ICNS}" PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
set_target_properties(fullfinder PROPERTIES
    MACOSX_BUNDLE_BUNDLE_NAME "fullfinder"
    MACOSX_BUNDLE_GUI_IDENTIFIER "com.owdt.fullfinder"
    MACOSX_BUNDLE_BUNDLE_VERSION "0.1"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "0.1"
    MACOSX_BUNDLE_ICON_FILE "fullfinder.icns"
)

target_include_directories(fullfinder PRIVATE src "${LIBVTERM_PREFIX}/include")
target_compile_options(fullfinder PRIVATE
    "$<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>"
    -Wall -Wextra
)
target_link_libraries(fullfinder PRIVATE
    "${LIBVTERM_PREFIX}/lib/libvterm.a"
    "-framework Cocoa"
    "-framework Quartz"
    "-framework WebKit"
    "-framework AVKit"
    "-framework AVFoundation"
    "-framework QuickLookThumbnailing"
    "-framework UniformTypeIdentifiers"
    "-framework ImageIO"
    "-framework CoreServices"
)
