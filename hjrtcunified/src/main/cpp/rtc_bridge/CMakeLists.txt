cmake_minimum_required(VERSION 3.4.1)
project(RtcNativeBridge)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MODULE_PATH ${CMAKE_CURRENT_SOURCE_DIR}/cmake ${CMAKE_CURRENT_SOURCE_DIR}/cmake/Modules/)
include(BuildSets)

add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/Dependencies/spdlog)

set(AGORA_PACKAGE ${CMAKE_CURRENT_SOURCE_DIR}/../../../../oh_modules/@shengwang/rtc-full)

# Loaded only on the Agora path. The bridge calls the supplied engine through
# its C++ interface and has no direct link to the Agora SDK shared library.
add_library(rawdataprocessing SHARED
    AgoraObserver.cpp
    AgoraRenderThread.cpp
    AudioSpectrum.cpp
    AudioSpectrumMath.cpp
    HJLog.cc
    HJLogPrintf.cc
    HJTime.cc
    media_metadata.cpp
    napi_init.cpp
    OGEGLCore.cpp
    PusherNapi.cpp
    SLThreadPool.cpp
    SLUtils.cpp)
target_include_directories(rawdataprocessing PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${AGORA_PACKAGE}/include)
target_link_libraries(rawdataprocessing PRIVATE
    spdlog::spdlog
    libace_napi.z.so libEGL.so libGLESv3.so libace_ndk.z.so libuv.so libhilog_ndk.z.so
    libnative_media_codecbase.so libnative_media_core.so libnative_media_vdec.so
    libnative_window.so libnative_media_venc.so libnative_media_acodec.so
    libnative_media_avdemuxer.so libnative_media_avsource.so libnative_media_avmuxer.so
    libohaudio.so libnative_image.so libnative_buffer.so)

# Surface-to-I420 is vendor neutral and must load without the Agora SDK.
add_library(rtc_video_bridge SHARED
    RtcVideoFrameBridge.cpp
    rtc_video_init.cpp)
add_library(rtc_libyuv STATIC IMPORTED)
set_target_properties(rtc_libyuv PROPERTIES IMPORTED_LOCATION
    ${CMAKE_CURRENT_SOURCE_DIR}/Dependencies/harmony/libyuv/lib/${CMAKE_OHOS_ARCH_ABI}/libyuv.a)
target_include_directories(rtc_video_bridge PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/Dependencies/harmony/libyuv/include)
target_link_libraries(rtc_video_bridge PRIVATE
    rtc_libyuv libace_napi.z.so libEGL.so libGLESv3.so libnative_image.so)

# CameraKit input helper is optional to use; it is built as part of this HAR.
add_library(hj_rtc_camera_input SHARED hj_rtc_camera_input.cpp)
target_link_libraries(hj_rtc_camera_input PRIVATE
    libace_napi.z.so libEGL.so libGLESv3.so libnative_image.so libnative_window.so)

# ZEGO 送帧单独建库，通用帧桥不包含厂商 API，保留原有声网/腾讯的视频输入路径。
# 编译时只使用 SDK 头文件检查 ABI；运行时在引擎创建后通过 dlopen/dlsym 解析入口。
# 不直接链接 ZEGO so，避免为其他厂商的运行路径引入其 DT_NEEDED 依赖。
set(ZEGO_PACKAGE ${CMAKE_CURRENT_SOURCE_DIR}/../../../../oh_modules/@zego/zego-express-engine)
add_library(hj_rtc_zego_bridge SHARED ZegoVideoSender.cpp)
target_include_directories(hj_rtc_zego_bridge PRIVATE
    ${ZEGO_PACKAGE}/src/main/resources/rawfile/include)
target_compile_definitions(hj_rtc_zego_bridge PRIVATE _OS_OHOS_)
target_link_libraries(hj_rtc_zego_bridge PRIVATE libace_napi.z.so libdl.so)
