//
// Created on 2024/7/24.
//
// Node APIs are not fully supported. To solve the compilation error of the interface cannot be found,
// please include "napi/native_api.h".

#include "media_metadata.h"
#include "native_common.h"
#include "ThreadSafeFunctionWrapper.h"

MediaMetadata::MediaMetadata(uintptr_t rtcEngineHandler)
    : rtcEngine_(reinterpret_cast<agora::rtc::IRtcEngine *>(rtcEngineHandler)), env_(nullptr), wrapper_(nullptr) {}

MediaMetadata::~MediaMetadata() { napi_delete_reference(env_, wrapper_); }

bool MediaMetadata::onReadyToSendMetadata(Metadata &metadata, agora::rtc::VIDEO_SOURCE_TYPE source_type) {
    if(pendingData_){
        memcpy(metadata.buffer, pendingData_, pendingDataSize_);
        metadata.size = pendingDataSize_;
        AG_INFO("MediaMetadata::onReadyToSendMetadata send -- data=%{public}s, size=%{public}d", pendingData_, pendingDataSize_);
        delete [] pendingData_;
        pendingData_ = nullptr;
        pendingDataSize_ = 0;
        return true;
    }
    return false;
}

void MediaMetadata::onMetadataReceived(const Metadata &metadata) {
    AG_INFO("MediaMetadata::onMetadataReceived -- data=%{public}s", metadata.buffer);
    if (m_tsf) {
        auto data1 = std::make_unique<uint8_t[]>(metadata.size);
        memcpy(data1.get(), metadata.buffer, metadata.size);
        auto *data2 = new std::pair<std::unique_ptr<uint8_t[]>, int>(std::move(data1), metadata.size);
        m_tsf->Call(data2);
    }
}

void MediaMetadata::Destructor(napi_env env, void *nativeObject, [[maybe_unused]] void *finalize_hint) {
    AG_INFO("MediaMetadata::Destructor called");
    reinterpret_cast<MediaMetadata *>(nativeObject)->~MediaMetadata();
}

napi_value MediaMetadata::Init(napi_env env, napi_value exports) {
    napi_property_descriptor properties[] = {
        {"enable", nullptr, Enable, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"send", nullptr, Send, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCall", nullptr, SetCall, nullptr, nullptr, nullptr, napi_default, nullptr},
    };

    napi_value cons;
    NAPI_CALL(env, napi_define_class(env, "MediaMetadata", NAPI_AUTO_LENGTH, New, nullptr, 3, properties, &cons));

    NAPI_CALL(env, napi_create_reference(env, cons, 1, &g_media_metadata_ref));
    NAPI_CALL(env, napi_set_named_property(env, exports, "MediaMetadata", cons));
    return exports;
}

napi_value MediaMetadata::New(napi_env env, napi_callback_info info) {
    AG_INFO("MediaMetadata::New called");

    napi_value newTarget;
    NAPI_CALL(env, napi_get_new_target(env, info, &newTarget));
    if (newTarget != nullptr) {
        // 使用`new MyObject(...)`调用方式
        size_t argc = 1;
        napi_value args[1];
        napi_value jsThis;
        NAPI_CALL(env, napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr));
        NAPI_ASSERT(env, argc >= 1, "MediaMetadata constructor expects rtc engine handler");

        uintptr_t value = 0.0;
        bool loss;
        napi_valuetype valuetype;
        NAPI_CALL(env, napi_typeof(env, args[0], &valuetype));
        if (valuetype != napi_undefined) {
            NAPI_CALL(env, napi_get_value_bigint_uint64(env, args[0], &value, &loss));
        }

        MediaMetadata *obj = new MediaMetadata(value);

        obj->env_ = env;
        // 通过napi_wrap将ArkTS对象jsThis与C++对象obj绑定
        NAPI_CALL(env, napi_wrap(env, jsThis, reinterpret_cast<void *>(obj), MediaMetadata::Destructor,
                                 nullptr, // finalize_hint
                                 &obj->wrapper_));

        return jsThis;
    } else {
        // 使用`MyObject(...)`调用方式
        size_t argc = 1;
        napi_value args[1];
        NAPI_CALL(env, napi_get_cb_info(env, info, &argc, args, nullptr, nullptr));
        NAPI_ASSERT(env, argc == 1, "MediaMetadata constructor expects one argument");

        napi_value cons;
        NAPI_CALL(env, napi_get_reference_value(env, g_media_metadata_ref, &cons));
        napi_value instance;
        NAPI_CALL(env, napi_new_instance(env, cons, argc, args, &instance));

        return instance;
    }
}

napi_value MediaMetadata::SetCall(napi_env env, napi_callback_info info) {
    AG_INFO("MediaMetadata::SetCall called");

    size_t argc = 1;
    napi_value args[1];
    napi_value jsThis;
    napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr);
    auto tsfn = std::make_unique<ThreadSafeFunctionWrapper>(env, args[0]);

    MediaMetadata *obj;
    // 通过napi_unwrap将jsThis之前绑定的C++对象取出，并对其进行操作
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    obj->m_tsf = std::move(tsfn);

    return nullptr;
}

napi_value MediaMetadata::Enable(napi_env env, napi_callback_info info) {
    AG_INFO("MediaMetadata::Enable called");

    size_t argc = 1;
    napi_value args[1];
    napi_value jsThis;
    napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr);
    bool enable;
    napi_get_value_bool(env, args[0], &enable);

    MediaMetadata *obj;
    // 通过napi_unwrap将jsThis之前绑定的C++对象取出，并对其进行操作
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    int ret = -1;

    if (enable) {
        ret = obj->rtcEngine_->registerMediaMetadataObserver(obj, IMetadataObserver::METADATA_TYPE::VIDEO_METADATA);
    } else {
        ret = obj->rtcEngine_->unregisterMediaMetadataObserver(obj, IMetadataObserver::METADATA_TYPE::VIDEO_METADATA);
    }

    napi_value num;
    NAPI_CALL(env, napi_create_int32(env, ret, &num));
    return num;
}

napi_value MediaMetadata::Send(napi_env env, napi_callback_info info) {

    size_t argc = 1;
    napi_value args[1];
    napi_value jsThis;
    napi_get_cb_info(env, info, &argc, args, &jsThis, nullptr);
    char buf[DEFAULT_METADATA_SIZE_IN_BYTE] = {0};
    size_t size;
    napi_get_value_string_utf8(env, args[0], buf, DEFAULT_METADATA_SIZE_IN_BYTE, &size);

    MediaMetadata *obj;
    // 通过napi_unwrap将jsThis之前绑定的C++对象取出，并对其进行操作
    NAPI_CALL(env, napi_unwrap(env, jsThis, reinterpret_cast<void **>(&obj)));

    if (!obj->pendingData_) {
        obj->pendingData_ = new unsigned char[DEFAULT_METADATA_SIZE_IN_BYTE]{0};
    }
    memset(obj->pendingData_, 0, DEFAULT_METADATA_SIZE_IN_BYTE);
    memcpy(obj->pendingData_, buf, size);
    obj->pendingDataSize_ = size;


    napi_value num;
    NAPI_CALL(env, napi_create_int32(env, 0, &num));
    return num;
}
