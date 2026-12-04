//
// Created on 2024/6/16.
//
// Node APIs are not fully supported. To solve the compilation error of the interface cannot be found,
// please include "napi/native_api.h".

#include "HJFLog.h"
#include "napi/native_api.h"
#include "media_metadata.h"
#include "PusherNapi.h"
#include "AudioSpectrum.h"


EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    HJLog::Instance().init(true, "", 0, HJLMode_CONSOLE, true,
                         1024 * 1024 * 10, 5);
    PusherNapi::Init(env, exports);
    AudioSpectrum::Init(env, exports);
    MediaMetadata::Init(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module rtcAgoraBridgeModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "rawdataprocessing",
    .nm_priv = ((void *)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterEntryModule(void) { napi_module_register(&rtcAgoraBridgeModule); }
