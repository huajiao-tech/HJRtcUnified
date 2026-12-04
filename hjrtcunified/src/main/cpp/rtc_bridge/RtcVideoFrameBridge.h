#pragma once

#include <atomic>
#include <cstdint>
#include <condition_variable>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <napi/native_api.h>

// Consumes the Surface written by a host video producer after processing and emits
// owned I420 frames. The class has no Agora or TRTC SDK dependency.
class RtcVideoFrameBridge {
public:
    static napi_value Init(napi_env env, napi_value exports);

private:
    struct Frame {
        std::vector<uint8_t> pixels;
        int width = 0;
        int height = 0;
        int64_t timestamp = 0;
    };

    ~RtcVideoFrameBridge();
    void Stop();
    void Run();
    void FrameAvailable();
    static void OnFrameAvailable(void *context);
    static void SurfaceToJs(napi_env env, napi_value callback, void *context, void *data);
    static void FrameToJs(napi_env env, napi_value callback, void *context, void *data);
    static void Finalize(napi_env env, void *data, void *hint);
    static napi_value New(napi_env env, napi_callback_info info);
    static napi_value Open(napi_env env, napi_callback_info info);
    static napi_value Close(napi_env env, napi_callback_info info);

    std::atomic<bool> running_{false};
    bool frameAvailable_ = false;
    std::mutex mutex_;
    std::condition_variable condition_;
    std::thread thread_;
    int width_ = 0;
    int height_ = 0;
    int fps_ = 0;
    napi_threadsafe_function surfaceCallback_ = nullptr;
    napi_threadsafe_function frameCallback_ = nullptr;
};
