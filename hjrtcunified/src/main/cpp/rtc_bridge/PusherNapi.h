//
// Created on 2025/6/7.
//
// Node APIs are not fully supported. To solve the compilation error of the interface cannot be found,
// please include "napi/native_api.h".

#ifndef MYAPPLICATION_HJOHPUSHER_NAPI_H
#define MYAPPLICATION_HJOHPUSHER_NAPI_H

#include <napi/native_api.h>
//#include "../utils/napi_utils.h"
#include "native_common.h"
#include "AgoraRenderThread.h"
#include "AgoraObserver.h"

struct PusherCallbackData
{
    int type;
    int ret;
    std::string msg;
};

struct PusherNotifyCallbackData
{
    std::string name;
    int nType;
    std::string info;
};

class PusherNapi {

  public:
    PusherNapi(uintptr_t rtcEngineHandler);
    static napi_value Init(napi_env env, napi_value exports);
    static void Destructor(napi_env env, void *nativeObject, void *finalize_hint);

private:
    explicit PusherNapi();
    ~PusherNapi();

    static napi_value New(napi_env env, napi_callback_info info);
//    static napi_value contextInit(napi_env env, napi_callback_info info);
    static napi_value openRtc(napi_env env, napi_callback_info info);
    static napi_value closeRtc(napi_env env, napi_callback_info info);
    static napi_value openAudioFrameCall(napi_env env, napi_callback_info info);
    static napi_value closeAudioFrameCall(napi_env env, napi_callback_info info);

    agora::rtc::IRtcEngine *rtcEngine_ = nullptr;
    AgoraRenderThread *nAgoraRenderThreadPtr = nullptr;
    AgoraObserverBridge *nAgoraObserverBridgePtr = nullptr;
    napi_env env_;
    napi_ref wrapper_;
};


#endif //MYAPPLICATION_HJOHPUSHER_NAPI_H
