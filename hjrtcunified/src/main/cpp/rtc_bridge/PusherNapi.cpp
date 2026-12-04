#include "PusherNapi.h"
//#include "SLJsonCommon.h"
//#include "JFLogs.h"
//#include "TContext.h"
#include "SLUtils.h"

//#include "JTransferInfo.h"
#include <cstdint>
#include <random>

//#include "MTJson.h"
//#include "ohos_log.h"

#include "SLJNIField.h"
#include "utils.h"
//#include "HONAPILiveStream.h"


//typedef HarmonyLS::HONAPILiveStream NPusher;

void notifyCall(napi_env env, napi_value jsCb, void *context, void *data)
{
    if (env == nullptr) {
        return;
    }

    PusherNotifyCallbackData* callbackData = reinterpret_cast<PusherNotifyCallbackData*>(data);

    napi_value argv[PARAM_COUNT_3] = {nullptr};

    napi_create_string_utf8(env, callbackData->name.c_str(), callbackData->name.length(), &argv[INDEX_0]);
    napi_create_int64(env, callbackData->nType, &argv[INDEX_1]);
    napi_create_string_utf8(env, callbackData->info.c_str(), callbackData->info.length(), &argv[INDEX_2]);

    delete callbackData;

    napi_value undefined;
    napi_value promise;
    napi_get_undefined(env, &undefined);
    napi_call_function(env, undefined, jsCb, 3, argv, &promise);

}

// napi_value PusherNapi::contextInit(napi_env env, napi_callback_info info)
//{
//    LOGI("### current version is 06171445");
//    //bool valid, const std::string& logDir, int logLevel, int logMode, int max_size, int max_files
//    NAPI_PARSE_ARGS(PARAM_COUNT_6)
//
//    bool valid;
//    napi_get_value_bool(env, args[INDEX_0], &valid);
//
//    std::string logDir;
//    NapiUtil::JsValueToString(env, args[INDEX_1], STR_DEFAULT_SIZE, logDir);
//
//    int logLevel;
//    napi_get_value_int32(env, args[INDEX_2], &logLevel);
//
//    int logMode;
//    napi_get_value_int32(env, args[INDEX_3], &logMode);
//
//    int maxSize;
//    napi_get_value_int32(env, args[INDEX_4], &maxSize);
//
//    int maxFiles;
//    napi_get_value_int32(env, args[INDEX_5], &maxFiles);
//
//    int i_err = 0;
//    i_err = HarmonyLS::HONAPILiveStream::contextInit(valid, logDir, logLevel, logMode, maxSize, maxFiles);
//
//    NAPI_INT_RET
//}

void CallJs(napi_env env, napi_value jsCb, void *context, void *data)
{
    if (env == nullptr) {
        return;
    }

    PusherCallbackData* callbackData = reinterpret_cast<PusherCallbackData*>(data);

    napi_value argv[PARAM_COUNT_3] = {nullptr};

    napi_create_int64(env, callbackData->type, &argv[INDEX_0]);
    napi_create_int64(env, callbackData->ret, &argv[INDEX_1]);
    napi_create_string_utf8(env, callbackData->msg.c_str(), callbackData->msg.length(), &argv[INDEX_2]);

    delete callbackData;

    napi_value undefined;
    napi_value promise;
    napi_get_undefined(env, &undefined);
    napi_call_function(env, undefined, jsCb, 3, argv, &promise);

}

PusherNapi::PusherNapi(uintptr_t rtcEngineHandler)
    : rtcEngine_(reinterpret_cast<agora::rtc::IRtcEngine *>(rtcEngineHandler)), env_(nullptr), wrapper_(nullptr) {}

PusherNapi::~PusherNapi() {
    delete this->nAgoraRenderThreadPtr;
    this->nAgoraRenderThreadPtr = nullptr;
    delete this->nAgoraObserverBridgePtr;
    this->nAgoraObserverBridgePtr = nullptr;
    napi_delete_reference(env_, wrapper_);
}

napi_value PusherNapi::Init(napi_env env, napi_value exports) {
    napi_property_descriptor properties[] = {
        {"openRtc", nullptr, openRtc, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeRtc", nullptr, closeRtc, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"openAudioFrameCall", nullptr, openAudioFrameCall, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeAudioFrameCall", nullptr, closeAudioFrameCall, nullptr, nullptr, nullptr, napi_default, nullptr},
    };

    napi_value cons;
    NAPI_CALL(env, napi_define_class(env, "PusherNapi", NAPI_AUTO_LENGTH, New, nullptr,
                                     sizeof(properties) / sizeof(properties[0]), properties, &cons));
    NAPI_CALL(env, napi_set_named_property(env, exports, "PusherNapi", cons));
    return exports;
}

void PusherNapi::Destructor(napi_env env, void *nativeObject, [[maybe_unused]] void *finalize_hint) {
    AG_INFO("PusherNapi::Destructor called");
    delete reinterpret_cast<PusherNapi *>(nativeObject);
}

napi_value PusherNapi::New(napi_env env, napi_callback_info info) {
    AG_INFO("PusherNapi::New called");

    size_t argc = 1;
    napi_value args[1];
    napi_value jsThis;
    NAPI_CALL(env, napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr));
    NAPI_ASSERT(env, argc >= 1, "PusherNapi constructor expects rtc engine handler");

    uintptr_t value = 0.0;
    bool loss;
    napi_valuetype valuetype;
    NAPI_CALL(env, napi_typeof(env, args[0], &valuetype));
    if (valuetype != napi_undefined) {
        NAPI_CALL(env, napi_get_value_bigint_uint64(env, args[0], &value, &loss));
    }

    PusherNapi *obj = new PusherNapi(value);

    obj->env_ = env;
    // 通过napi_wrap将ArkTS对象jsThis与C++对象obj绑定
    NAPI_CALL(env, napi_wrap(env, jsThis, reinterpret_cast<void *>(obj), PusherNapi::Destructor,
                             nullptr, // finalize_hint
                             &obj->wrapper_));

    return jsThis;
}


napi_value PusherNapi::openRtc(napi_env env, napi_callback_info info)
{
    int i_err = 0;
    size_t argc = PARAM_COUNT_5;
    napi_value args[PARAM_COUNT_5];
    napi_value jsThis;
    napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr);

//    int64_t agoraEngineHandle;
//    bool blossless = true;
//    napi_get_value_bigint_int64(env, args[INDEX_0], &agoraEngineHandle, &blossless);
//    auto* agoraRtcEngine = reinterpret_cast<agora::rtc::IRtcEngine *>(agoraEngineHandle);

    PusherNapi *obj;
    // 通过napi_unwrap将jsThis之前绑定的C++对象取出，并对其进行操作
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    int renderFps;
    napi_get_value_int32(env, args[INDEX_1], &renderFps);

    int width;
    napi_get_value_int32(env, args[INDEX_2], &width);

    int height;
    napi_get_value_int32(env, args[INDEX_3], &height);

    napi_valuetype valuetype;
    napi_typeof(env, args[INDEX_4], &valuetype);
    if (valuetype != napi_valuetype::napi_function) {
        napi_throw_type_error(env, nullptr, "napi_function is expected");
    }
    napi_value jsCb = args[INDEX_4];

    // 创建一个线程安全函数
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "AgoraRenderVideoCall", NAPI_AUTO_LENGTH, &resourceName);
    napi_threadsafe_function tsfn;
    napi_create_threadsafe_function(env, jsCb, nullptr, resourceName, 0, 1, nullptr, nullptr,
        nullptr, AgoraRenderThread::CallJs, &tsfn);

    obj->nAgoraRenderThreadPtr = new AgoraRenderThread();
    obj->nAgoraRenderThreadPtr->setSafeFunc(tsfn);
    obj->nAgoraRenderThreadPtr->init(obj->rtcEngine_, renderFps, width, height);

    return nullptr;
}

napi_value PusherNapi::closeRtc(napi_env env, napi_callback_info info)
{
    int i_err = 0;
    size_t argc = 0;
    napi_value args[0];
    napi_value jsThis;
    napi_get_cb_info(env, info, nullptr, nullptr, &jsThis, nullptr);

    PusherNapi *obj;
    // 通过napi_unwrap将jsThis之前绑定的C++对象取出，并对其进行操作
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    delete obj->nAgoraRenderThreadPtr;
    obj->nAgoraRenderThreadPtr = nullptr;

    NAPI_INT_RET
}

napi_value PusherNapi::openAudioFrameCall(napi_env env, napi_callback_info info)
{
    int i_err = 0;
    size_t argc = 3;
    napi_value args[3];
    napi_value jsThis;
    napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr);

    PusherNapi *obj;
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    AgoraObserverBridge::AudioFrameInfo audioFrameInfo;
    {
        napi_value thiz = args[1];
        JNI_OBJ_FIELD_MAP(audioFrameInfo.channelId);
        JNI_OBJ_FIELD_MAP(audioFrameInfo.sampleRate);
        JNI_OBJ_FIELD_MAP(audioFrameInfo.channels);
        JNI_OBJ_FIELD_MAP(audioFrameInfo.samplesPerCall);
    }

    auto tsfn = std::make_unique<ThreadSafeFunctionWrapper>(env, args[INDEX_2]);

    obj->nAgoraObserverBridgePtr = new AgoraObserverBridge(obj->rtcEngine_, audioFrameInfo);
    obj->nAgoraObserverBridgePtr->setThreadSafeFunction(std::move(tsfn));
    obj->nAgoraObserverBridgePtr->run();

    return nullptr;
}

napi_value PusherNapi::closeAudioFrameCall(napi_env env, napi_callback_info info)
{
    int i_err = 0;
    size_t argc = 0;
    napi_value args[0];
    napi_value jsThis;
    napi_get_cb_info(env, info, nullptr, nullptr, &jsThis, nullptr);

    PusherNapi *obj;
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    delete obj->nAgoraObserverBridgePtr;
    obj->nAgoraObserverBridgePtr = nullptr;

    NAPI_INT_RET
}
