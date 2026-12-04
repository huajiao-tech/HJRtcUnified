#include "AgoraObserver.h"

#include <utility>

void AgoraObserver::setCall(Call i_call) {
    m_call = i_call;
}

bool AgoraObserver::onRecordAudioFrame(const char *channelId, AudioFrame &audioFrame) {
    if (m_call) {
        m_call(audioFrame);
    }
    return false;
}

AgoraObserverBridge::AgoraObserverBridge(agora::rtc::IRtcEngine *i_agoraRtcEngine,
                                         AudioFrameInfo i_info) : m_agoraRtcEngine(i_agoraRtcEngine),
                                                                  m_info(std::move(i_info)) {
    m_agoraRtcEngine->queryInterface(agora::rtc::AGORA_IID_MEDIA_ENGINE, reinterpret_cast<void **>(&m_mediaEngine));
}

AgoraObserverBridge::~AgoraObserverBridge() {
    if (m_mediaEngine) {
        m_mediaEngine->registerAudioFrameObserver(nullptr);
    }
}

void AgoraObserverBridge::setThreadSafeFunction(std::unique_ptr<ThreadSafeFunctionWrapper> i_tsf) {
    m_tsf = std::move(i_tsf);
}

void AgoraObserverBridge::run() {
    m_audioFrameObserver.setAudioParams({
        m_info.sampleRate, m_info.channels, agora::rtc::RAW_AUDIO_FRAME_OP_MODE_READ_ONLY, m_info.samplesPerCall
    });
    m_audioFrameObserver.setCall([this](AgoraObserver::AudioFrame &audioFrame) {
        uint8_t *data = static_cast<uint8_t *>(audioFrame.buffer);
        int data_size = audioFrame.samplesPerChannel * audioFrame.bytesPerSample * audioFrame.channels;
        auto data1 = std::make_unique<uint8_t[]>(data_size);
        memcpy(data1.get(), data, data_size);
        auto *data2 = new std::pair<std::unique_ptr<uint8_t[]>, int>(std::move(data1), data_size);
        this->Call(data2);
    });
    m_mediaEngine->registerAudioFrameObserver(&m_audioFrameObserver);
}

void AgoraObserverBridge::Call(void *data) {
    if (m_tsf) {
        m_tsf->Call(data);
    }
}
