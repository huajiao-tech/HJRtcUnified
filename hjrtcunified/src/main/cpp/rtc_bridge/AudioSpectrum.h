#pragma once
#include "IAgoraRtcEngine.h"
#include "napi/native_api.h"
#include "AudioSpectrumMath.h"
#include <memory>
#include <mutex>


class AudioSpectrum final : public agora::media::IAudioSpectrumObserver {
public:
    static napi_value Init(napi_env env, napi_value exports);
    explicit AudioSpectrum(agora::rtc::IRtcEngine* engine) : engine_(engine) {}
    ~AudioSpectrum() override;
    bool onLocalAudioSpectrum(const agora::media::AudioSpectrumData& data) override;
    bool onRemoteAudioSpectrum(const agora::media::UserAudioSpectrumInfo* data, unsigned int count) override;
private:
    struct Frame {
        uint32_t uid = 0;
        double timestamp = 0;
        std::array<double, hjwave::BandCount> bands{};
    };
    struct State {
        std::mutex mutex;
        bool alive = true;
        bool pending = false;
        uint32_t localUid = 0;
        uint32_t targetUid = 0;
        double lastTimestamp = 0;
        Frame latest;
        napi_threadsafe_function tsfn = nullptr;
    };
    agora::rtc::IRtcEngine* engine_;
    std::shared_ptr<State> state_;
    std::mutex stateMutex_;
    bool registered_ = false;
    void deliver(uint32_t uid, const agora::media::AudioSpectrumData& data, bool local);
    void stop();
    static napi_value New(napi_env, napi_callback_info);
    static napi_value Start(napi_env, napi_callback_info);
    static napi_value Stop(napi_env, napi_callback_info);
    static napi_value Close(napi_env, napi_callback_info);
    static napi_value Now(napi_env, napi_callback_info);
    static void CallJS(napi_env, napi_value, void*, void*);
};
