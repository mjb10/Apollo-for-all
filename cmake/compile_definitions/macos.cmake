# macos specific compile definitions

add_compile_definitions(SUNSHINE_PLATFORM="macos")

# The shared code has warnings that only clang emits. They stay visible but do not stop the build,
# so the shared files (also built for Linux and Windows) stay unchanged.
list(APPEND SUNSHINE_COMPILE_OPTIONS -Wno-error=unused-lambda-capture -Wno-error=unused-variable)

# Can be overridden (e.g. -DMACOS_LINK_DIRECTORIES=/path/to/env/lib) to avoid picking up Homebrew/MacPorts libraries.
if(NOT DEFINED MACOS_LINK_DIRECTORIES)
    set(MACOS_LINK_DIRECTORIES
            /opt/homebrew/lib
            /opt/local/lib
            /usr/local/lib)
endif()

foreach(dir ${MACOS_LINK_DIRECTORIES})
    if(EXISTS ${dir})
        link_directories(${dir})
    endif()
endforeach()

if(NOT BOOST_USE_STATIC AND NOT FETCH_CONTENT_BOOST_USED)
    ADD_DEFINITIONS(-DBOOST_LOG_DYN_LINK)
endif()

list(APPEND SUNSHINE_EXTERNAL_LIBRARIES
        ${APP_KIT_LIBRARY}
        ${APP_SERVICES_LIBRARY}
        ${AUDIO_TOOLBOX_LIBRARY}
        ${AV_FOUNDATION_LIBRARY}
        ${CORE_AUDIO_LIBRARY}
        ${CORE_MEDIA_LIBRARY}
        ${CORE_VIDEO_LIBRARY}
        ${FOUNDATION_LIBRARY}
        ${IOKIT_LIBRARY}
        ${SCREEN_CAPTURE_KIT_LIBRARY}
        ${SECURITY_LIBRARY}
        ${VIDEO_TOOLBOX_LIBRARY})

set(APPLE_PLIST_FILE "${SUNSHINE_SOURCE_ASSETS_DIR}/macos/assets/Info.plist")

set(PLATFORM_TARGET_FILES
        "${CMAKE_SOURCE_DIR}/src/platform/macos/av_audio.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/av_audio.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/av_img_t.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/sc_capture.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/sc_capture.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/hdr.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/hdr.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/capture_retry.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/control_errors.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/coreaudio_helpers.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/display.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/encode_wait.cpp"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/encode_wait.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/input.cpp"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/key_event.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/lid_permission.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/lid_permission.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/microphone.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/misc.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/misc.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/nv12_zero_device.cpp"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/nv12_zero_device.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/permissions.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/permissions.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/power.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/power.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/standby.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/standby.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/ui_events.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/ui_events.mm"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/publish.cpp"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/virtual_display/virtual_display.h"
        "${CMAKE_SOURCE_DIR}/src/platform/macos/virtual_display/virtual_display.mm"
        "${CMAKE_SOURCE_DIR}/third-party/TPCircularBuffer/TPCircularBuffer.c"
        "${CMAKE_SOURCE_DIR}/third-party/TPCircularBuffer/TPCircularBuffer.h"
        ${APPLE_PLIST_FILE})

if(SUNSHINE_ENABLE_TRAY)
    list(APPEND SUNSHINE_EXTERNAL_LIBRARIES
            ${COCOA})
    list(APPEND PLATFORM_TARGET_FILES
            "${CMAKE_SOURCE_DIR}/third-party/tray/src/tray_darwin.m")
endif()
