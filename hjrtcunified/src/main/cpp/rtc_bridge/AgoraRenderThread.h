#pragma once

#include "JFLogs.h"
#include "OGEGLCore.h"
#include "SLThreadPool.h"
#include "IAgoraRtcEngine.h"
#include <napi/native_api.h>
#include <native_image/native_image.h>
#include "GLES3/gl3.h"
#include "EGL/egl.h"
#include "GLES2/gl2ext.h"

struct AgoraRenderThreadCallbackData {
    std::string surfaceId;
};

class AgoraRenderThread {
public:
//    using AgoraRenderVideoCall = std::function<void(const std::string& i_surfaceId)>;
    AgoraRenderThread();

    ~AgoraRenderThread();
    int init(agora::rtc::IRtcEngine* m_agoraRtcEngine, int i_renderFps, int i_width, int i_height);
    int startPushVideo();
    int stopPushVideo();
    void done();
    void setSafeFunc(napi_threadsafe_function i_tsfn);
    napi_threadsafe_function getSafeFunc();
    OH_NativeImage *getNativeImage();
    static void CallJs(napi_env env, napi_value jsCb, void *context, void *data);

    void onFrameAvailable();
private:
    int priCoreInit();
    void priCoreDone();
    void priVideoFrameTask();
    int priPushVideoFrame();
    int priDrawVideoFrame(int textureId, int width, int height, EGLContext i_eglContext);
    int priCreatNativeImage();

    bool m_bRead = false;

    static int s_asyncTaskClearId;
    std::shared_ptr<JOpenGL::OGEGLCore> m_eglCore = nullptr;
    std::string m_insName{"agoraRtc"};
    std::shared_ptr<SL::SLThreadPool> m_threadPool = nullptr;
    std::shared_ptr<SL::SLThreadTimer> m_timer = nullptr;
    int m_renderFps = 30;

    agora::rtc::IRtcEngine* m_agoraRtcEngine = nullptr;
    agora::media::IMediaEngine* m_mediaEngine = nullptr;

    float m_matrix[16]{1.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, 1.f};
    GLuint m_texture = 0;
    OH_NativeImage *m_nativeImage = nullptr;
    OHNativeWindow *m_nativeWindow = nullptr;
    uint64_t m_surfaceId{};
    bool m_bCreateTexture = false;
    int m_width{720};
    int m_height{1280};

    napi_threadsafe_function m_tsfn = nullptr;

};
