#include "AudioSpectrum.h"

AudioSpectrum::~AudioSpectrum() { stop(); }

void AudioSpectrum::stop() {
    std::shared_ptr<State> old;
    { std::lock_guard<std::mutex> lock(stateMutex_); old = std::move(state_); }
    if (old) {
        std::lock_guard<std::mutex> lock(old->mutex);
        old->alive = false;
        old->pending = false;
        if (old->tsfn) {
            napi_release_threadsafe_function(old->tsfn, napi_tsfn_abort);
            old->tsfn = nullptr;
        }
    }
    if (registered_ && engine_) {
        engine_->disableAudioSpectrumMonitor();
        engine_->unregisterAudioSpectrumObserver(this);
        registered_ = false;
    }
}

void AudioSpectrum::deliver(uint32_t uid, const agora::media::AudioSpectrumData& data, bool local) {
    std::shared_ptr<State> state;
    { std::lock_guard<std::mutex> lock(stateMutex_); state = state_; }
    if (!state) return;
    std::lock_guard<std::mutex> lock(state->mutex);
    if (local) uid = state->localUid;
    if (!state->alive || !uid || uid != state->targetUid || !state->tsfn) return;
    const double timestamp = hjwave::now();
    if (timestamp - state->lastTimestamp < 0.1) return;
    Frame frame;
    frame.uid = uid;
    frame.timestamp = timestamp;
    // SDK data is copied/normalized inside the callback; no borrowed pointer escapes.
    if (data.dataLength <= 0 || !hjwave::normalize(data.audioSpectrumData, size_t(data.dataLength), frame.bands)) return;
    state->lastTimestamp = timestamp;
    state->latest = frame;
    // One queued wake-up and one latest host frame; a slow UI cannot build a backlog.
    if (!state->pending) {
        state->pending = true;
        auto queued = new std::shared_ptr<State>(state);
        if (napi_call_threadsafe_function(state->tsfn, queued, napi_tsfn_nonblocking) != napi_ok) {
            state->pending = false;
            delete queued;
        }
    }
}

bool AudioSpectrum::onLocalAudioSpectrum(const agora::media::AudioSpectrumData& data) {
    deliver(0, data, true);
    return true;
}
bool AudioSpectrum::onRemoteAudioSpectrum(const agora::media::UserAudioSpectrumInfo* data, unsigned int count) {
    if (data) for (unsigned int i = 0; i < count; ++i) deliver(data[i].uid, data[i].spectrumData, false);
    return true;
}

void AudioSpectrum::CallJS(napi_env env, napi_value callback, void*, void* data) {
    std::unique_ptr<std::shared_ptr<State>> queued(static_cast<std::shared_ptr<State>*>(data));
    if (!queued || !env || !callback) return;
    auto state = *queued;
    Frame frame;
    {
        std::lock_guard<std::mutex> lock(state->mutex);
        state->pending = false;
        if (!state->alive) return;
        frame = state->latest;
    }
    if (hjwave::now() - frame.timestamp > 0.3) return;
    napi_value args[3], receiver, unused;
    napi_create_uint32(env, frame.uid, &args[0]);
    napi_create_array_with_length(env, hjwave::BandCount, &args[1]);
    for (size_t i = 0; i < hjwave::BandCount; ++i) {
        napi_value band;
        napi_create_double(env, frame.bands[i], &band);
        napi_set_element(env, args[1], i, band);
    }
    napi_create_double(env, frame.timestamp, &args[2]);
    napi_get_undefined(env, &receiver);
    napi_call_function(env, receiver, callback, 3, args, &unused);
}

napi_value AudioSpectrum::New(napi_env env, napi_callback_info info) {
    size_t argc = 1; napi_value args[1], self;
    napi_get_cb_info(env, info, &argc, args, &self, nullptr);
    uint64_t handle = 0; bool lossless = false;
    if (argc != 1 || napi_get_value_bigint_uint64(env, args[0], &handle, &lossless) != napi_ok || !lossless || !handle) {
        napi_throw_type_error(env, nullptr, "AudioSpectrum requires a live RTC handle"); return nullptr;
    }
    auto instance = new AudioSpectrum(reinterpret_cast<agora::rtc::IRtcEngine*>(handle));
    napi_wrap(env, self, instance, [](napi_env, void* p, void*) { delete static_cast<AudioSpectrum*>(p); }, nullptr, nullptr);
    return self;
}

napi_value AudioSpectrum::Start(napi_env env, napi_callback_info info) {
    size_t argc = 3; napi_value args[3], self, result, name;
    napi_get_cb_info(env, info, &argc, args, &self, nullptr);
    AudioSpectrum* instance = nullptr;
    napi_unwrap(env, self, reinterpret_cast<void**>(&instance));
    uint32_t local = 0, target = 0; napi_valuetype type;
    if (argc != 3 || !instance || !instance->engine_ ||
        napi_get_value_uint32(env, args[0], &local) != napi_ok ||
        napi_get_value_uint32(env, args[1], &target) != napi_ok ||
        napi_typeof(env, args[2], &type) != napi_ok || type != napi_function) {
        napi_throw_type_error(env, nullptr, "Invalid audio spectrum subscription"); return nullptr;
    }
    instance->stop();
    auto state = std::make_shared<State>();
    state->localUid = local; state->targetUid = target;
    napi_create_string_utf8(env, "hostAudioSpectrum", NAPI_AUTO_LENGTH, &name);
    if (napi_create_threadsafe_function(env, args[2], nullptr, name, 1, 1, nullptr, nullptr, nullptr, CallJS, &state->tsfn) != napi_ok) {
        napi_create_int32(env, -1, &result); return result;
    }
    { std::lock_guard<std::mutex> lock(instance->stateMutex_); instance->state_ = state; }
    int code = instance->engine_->registerAudioSpectrumObserver(instance);
    if (code == 0) {
        instance->registered_ = true;
        code = instance->engine_->enableAudioSpectrumMonitor(100);
    }
    if (code != 0) instance->stop();
    napi_create_int32(env, code, &result);
    return result;
}

napi_value AudioSpectrum::Stop(napi_env env, napi_callback_info info) {
    napi_value self, result; size_t argc = 0; AudioSpectrum* instance = nullptr;
    napi_get_cb_info(env, info, &argc, nullptr, &self, nullptr);
    napi_unwrap(env, self, reinterpret_cast<void**>(&instance));
    if (instance) instance->stop();
    napi_get_undefined(env, &result); return result;
}
napi_value AudioSpectrum::Close(napi_env env, napi_callback_info info) {
    napi_value self, result; size_t argc = 0; AudioSpectrum* instance = nullptr;
    napi_get_cb_info(env, info, &argc, nullptr, &self, nullptr);
    napi_unwrap(env, self, reinterpret_cast<void**>(&instance));
    if (instance) { instance->stop(); instance->engine_ = nullptr; }
    napi_get_undefined(env, &result); return result;
}
napi_value AudioSpectrum::Now(napi_env env, napi_callback_info) {
    napi_value result; napi_create_double(env, hjwave::now(), &result); return result;
}
napi_value AudioSpectrum::Init(napi_env env, napi_value exports) {
    napi_property_descriptor methods[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"close", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_value constructor, clock;
    napi_define_class(env, "AudioSpectrum", NAPI_AUTO_LENGTH, New, nullptr, 3, methods, &constructor);
    napi_set_named_property(env, exports, "AudioSpectrum", constructor);
    napi_create_function(env, "audioWaveNow", NAPI_AUTO_LENGTH, Now, nullptr, &clock);
    napi_set_named_property(env, exports, "audioWaveNow", clock);
    return exports;
}
