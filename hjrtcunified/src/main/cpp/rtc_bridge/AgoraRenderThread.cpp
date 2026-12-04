#include "AgoraRenderThread.h"

int AgoraRenderThread::s_asyncTaskClearId = 100;

AgoraRenderThread::AgoraRenderThread() {
}

AgoraRenderThread::~AgoraRenderThread() {
    done();
    OH_NativeImage_Destroy(&m_nativeImage);
    if (m_tsfn) {
        napi_release_threadsafe_function(m_tsfn, napi_tsfn_release);
        m_tsfn = nullptr;
    }
}

int AgoraRenderThread::init(agora::rtc::IRtcEngine* i_agoraRtcEngine, int i_renderFps, int i_width, int i_height) {
    int i_err = 0;
    do {
        m_agoraRtcEngine = i_agoraRtcEngine;
        m_agoraRtcEngine->queryInterface(agora::rtc::AGORA_IID_MEDIA_ENGINE, reinterpret_cast<void **>(&m_mediaEngine));
        m_renderFps = i_renderFps;
        m_width = i_width;
        m_height = i_height;
        JFLogi("{} render fps:{}", m_insName, i_renderFps);
        if (m_renderFps <= 0) {
            i_err = -1;
            JFLoge("{}t, invalid render fps:{}", m_insName, m_renderFps);
            break;
        }
        m_threadPool = SL::SLThreadPool::Create();
        i_err = m_threadPool->start();
        JFLogi("agoraRtc m_threadPool->start");
        if (i_err) {
            JFLoge("{}, start thread pool failed, err:{}", m_insName, i_err);
            break;
        }

        i_err = m_threadPool->sync([this]() {
            int ret = priCoreInit();
            if (ret < 0) {
                JFLoge("{}, priEglCoreCreate ret:{}", m_insName, ret);
            }
            auto callbackData = new AgoraRenderThreadCallbackData();
            callbackData->surfaceId = std::to_string(m_surfaceId);
            if (getSafeFunc()) {
                napi_call_threadsafe_function(m_tsfn, callbackData, napi_tsfn_nonblocking);
            }
            return ret;
        });
    } while (false);
    return i_err;
}

int AgoraRenderThread::startPushVideo() {
    JFLogi("{}, startPushVideo enter", m_insName);
    int i_err = m_threadPool->sync([this]() {
        if (!m_timer) {
            m_timer = SL::SLThreadTimer::Create();
            m_timer->startSchedule(1000 / m_renderFps, [this]() {
                priVideoFrameTask();
                return 0;
            });
        }

        return 0;
    });
    return i_err;
}

int AgoraRenderThread::stopPushVideo() {
    JFLogi("{}, stopPushVideo enter", m_insName);
    int i_err = m_threadPool->sync([this]() {
        if (m_timer) {
            m_timer->done();
            m_timer = nullptr;
        }
        return 0;
    });
    return i_err;
}

void AgoraRenderThread::done() {
    JFLogi("{}, done enter", m_insName);
    int i_err = m_threadPool->sync([this]() {
        priCoreDone();
        return 0;
    });

    JFLogi("thread pool done enter");
    if (m_threadPool) {
        m_threadPool->clearAllMsg();
        m_threadPool->done();
        m_threadPool = nullptr;
    }

    JFLogi("{}, done end", m_insName);
}

void AgoraRenderThread::setSafeFunc(napi_threadsafe_function i_tsfn) {
    m_tsfn = i_tsfn;
}

napi_threadsafe_function AgoraRenderThread::getSafeFunc() {
    return m_tsfn;
}

OH_NativeImage *AgoraRenderThread::getNativeImage() { return m_nativeImage; }

void AgoraRenderThread::CallJs(napi_env env, napi_value jsCb, void *context, void *data) {
    if (env == nullptr) {
        return;
    }

    auto *callbackData = static_cast<AgoraRenderThreadCallbackData *>(data);

    napi_value argv[1] = {nullptr};

    napi_create_string_utf8(env, callbackData->surfaceId.c_str(), callbackData->surfaceId.length(), &argv[0]);

    delete callbackData;

    napi_value undefined;
    napi_value promise;
    napi_get_undefined(env, &undefined);
    napi_call_function(env, undefined, jsCb, 1, argv, &promise);
}


int AgoraRenderThread::priCoreInit() {
    int i_err = 0;
    do
    {
        JFLogi("{} rtcThread core init enter", m_insName);
        m_eglCore = std::make_shared<JOpenGL::OGEGLCore>();
        if (!m_eglCore)
        {
            i_err = -1;
            JFLoge("{}, rtcThread create egl core failed", m_insName);
            break;
        }
        m_eglCore->setInsName(m_insName + "_eglCore_");
        i_err = m_eglCore->init();
        if (i_err < 0)
        {
            JFLoge("{}, rtcThread egl core init failed, err:{}", m_insName, i_err);
            break;
        }
        JFLogi("{} rtcThread core init end i_err:{}", m_insName, i_err);
        i_err = m_eglCore->EGLOffScreenSurfaceCreate(1, 1);
        if (i_err < 0)
        {
            JFLoge("{}, create off screen surface failed, err:{}", m_insName, i_err);
            break;
        }
        JFLogi("{} rtcThread EGLOffScreenSurfaceCreate end", m_insName);
        i_err = m_eglCore->makeCurrent(m_eglCore->EGLGetOffScreenSurface());
        if (i_err < 0)
        {
            JFLoge("{}, rtcThread make current failed, err:{}", m_insName, i_err);
            break;
        }

        priCreatNativeImage();

        m_timer = SL::SLThreadTimer::Create();
        m_timer->startSchedule(1000 / m_renderFps, [this]()
        {
            priVideoFrameTask();
            return 0;
        });
        JFLogi("{} rtcThread timer start", m_insName);
    } while (false);
    return i_err;
}

void AgoraRenderThread::priCoreDone() {
    JFLogi("{}, AgoraRenderThread timer done", m_insName);
    if (m_timer) {
        m_timer->done();
        m_timer = nullptr;
    }

    JFLogi("{}, AgoraRenderThread m_eglCore done", m_insName);
    if (m_eglCore) {
        m_eglCore->done();
        JFLogi("{}, AgoraRenderThread m_eglCore done end", m_insName);
        m_eglCore = nullptr;
    }
}

void AgoraRenderThread::priVideoFrameTask() {
    m_threadPool->asyncClear([this]() {
        priPushVideoFrame();
        return 0;
    }, s_asyncTaskClearId);
}

int AgoraRenderThread::priPushVideoFrame() {
    int i_err = 0;
    do {
        if (!m_eglCore) {
            JFLogi("eglCore is null, not proc");
            break;
        }
        if (m_bRead) {
            i_err = priDrawVideoFrame(m_texture, m_width, m_height, m_eglCore->getEglContext());
        }
    } while (false);
    return i_err;
}

int AgoraRenderThread::priDrawVideoFrame(int textureId, int width, int height, EGLContext i_eglContext) {
    int i_err = 0;
    agora::media::base::ExternalVideoFrame video_frame;
    video_frame.format = agora::media::base::VIDEO_PIXEL_FORMAT::VIDEO_TEXTURE_OES;
    video_frame.type = agora::media::base::ExternalVideoFrame::VIDEO_BUFFER_TYPE::VIDEO_BUFFER_TEXTURE;
    video_frame.height = height;
    video_frame.stride = width;
    video_frame.textureId = textureId;
    video_frame.eglType = agora::media::base::ExternalVideoFrame::EGL_CONTEXT_TYPE::EGL_CONTEXT14;
    video_frame.eglContext = i_eglContext;
    memcpy(video_frame.matrix, m_matrix, sizeof(m_matrix));
    video_frame.timestamp = m_agoraRtcEngine->getCurrentMonotonicTimeInMs();
    i_err = m_mediaEngine->pushVideoFrame(&video_frame);
    JFLogi("agoraRtc pushVideoFrame ret:{} h:{} w:{} textureId:{} eglContext:{}", i_err, video_frame.height, video_frame.stride, video_frame.textureId, video_frame.eglContext);
    return i_err;
}

void static pri_OH_OnFrameAvailable(void *context) {
    auto *the = static_cast<AgoraRenderThread *>(context);
    the->onFrameAvailable();
}

void AgoraRenderThread::onFrameAvailable() {
    if (m_threadPool) {
        m_threadPool->asyncClear(
            [this]() {
                OH_NativeImage_UpdateSurfaceImage(getNativeImage());
                return 0;
            },
            9999);
    }
    m_bRead = true;
}

int AgoraRenderThread::priCreatNativeImage() {
    int i_err = 0;
    do {
        glGenTextures(1, &m_texture);
        JFLogi("{} bridge create texutreId:{}", m_insName, m_texture);
        m_bCreateTexture = true;
        uint32_t target = GL_TEXTURE_EXTERNAL_OES;

        glTexParameterf(target, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameterf(target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

        m_nativeImage = OH_NativeImage_Create(m_texture, target);

        OH_OnFrameAvailableListener listener;
        listener.context = this;
        listener.onFrameAvailable = pri_OH_OnFrameAvailable;
        i_err = OH_NativeImage_SetOnFrameAvailableListener(m_nativeImage, listener);
        if (i_err < 0) {
            JFLoge("{}, OH_NativeImage_SetOnFrameAvailableListener failed, err:{}", m_insName, i_err);
            break;
        }
        m_nativeWindow = OH_NativeImage_AcquireNativeWindow(m_nativeImage);
        i_err = OH_NativeImage_GetSurfaceId(m_nativeImage, &m_surfaceId);
    } while (false);
    return i_err;
}
