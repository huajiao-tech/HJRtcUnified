#include "napi/native_api.h"
#include "RtcVideoFrameBridge.h"

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    RtcVideoFrameBridge::Init(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module rtcVideoBridgeModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "rtc_video_bridge",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterRtcVideoBridge() {
    napi_module_register(&rtcVideoBridgeModule);
}
