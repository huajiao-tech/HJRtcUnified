#pragma once

#include "IAgoraRtcEngine.h"
#include "AgoraMediaBase.h"
#include "ThreadSafeFunctionWrapper.h"
#include <functional>
#include <string>
#include <napi/native_api.h>
//#include "JFLogs.h"

class AgoraObserverBridge;

class AgoraObserver final : public agora::media::IAudioFrameObserver {
public:
    using Call = std::function<void(AudioFrame &audioFrame)>;

    AgoraObserver() = default;

    ~AgoraObserver() override = default;

    void setAudioParams(const AudioParams &i_params) {
        m_params = i_params;
    }

    int getObservedAudioFramePosition() override {
        return AUDIO_FRAME_POSITION_RECORD;
    }

    AudioParams getRecordAudioParams() override {
        return m_params;
    }

    AudioParams getPlaybackAudioParams() override {
        return {};
    }

    AudioParams getMixedAudioParams() override {
        return {};
    }

    AudioParams getEarMonitoringAudioParams() override {
        return {};
    }

    bool onRecordAudioFrame(const char *channelId, AudioFrame &audioFrame) override;

    bool onPlaybackAudioFrame(const char *channelId, AudioFrame &audioFrame) override {
        return false;
    }

    bool onMixedAudioFrame(const char *channelId, AudioFrame &audioFrame) override {
        return false;
    }

    bool onEarMonitoringAudioFrame(AudioFrame &audioFrame) override {
        return false;
    }

    bool onPlaybackAudioFrameBeforeMixing(const char *channelId, agora::rtc::uid_t uid, AudioFrame &audioFrame) override {
        return false;
    }

    void setCall(Call i_call);

private:
    AudioParams m_params{};
    Call m_call = nullptr;
};

class AgoraObserverBridge {
public:
    typedef struct AudioFrameInfo {
        std::string channelId;
        int sampleRate;
        int channels;
        int samplesPerCall;
    } AudioFrameInfo;

    AgoraObserverBridge(agora::rtc::IRtcEngine *m_agoraRtcEngine, AudioFrameInfo i_info);

    ~AgoraObserverBridge();

    void setThreadSafeFunction(std::unique_ptr<ThreadSafeFunctionWrapper> i_tsf);

    void run();

private:
    void Call(void *data);

    agora::rtc::IRtcEngine *m_agoraRtcEngine = nullptr;
    agora::media::IMediaEngine *m_mediaEngine = nullptr;
    AudioFrameInfo m_info;
    std::unique_ptr<ThreadSafeFunctionWrapper> m_tsf = nullptr;

    AgoraObserver m_audioFrameObserver{};
};
