#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <future>
#include <limits>
#include <mutex>
#include <string>
#include <thread>

#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <napi/native_api.h>
#include <native_image/native_image.h>
#include <native_window/external_window.h>

namespace {
// CameraKit 写入 NativeImage 的输入 Surface；GL 在 RTC 指定的输出 Surface 上绘制变换后的帧。
constexpr char VERTEX_SHADER[] =
    "attribute vec2 aPosition; varying vec2 vUv;"
    "void main() { vUv = (aPosition + 1.0) * 0.5; gl_Position = vec4(aPosition, 0.0, 1.0); }";
constexpr char FRAGMENT_SHADER[] =
    "#extension GL_OES_EGL_image_external : require\n"
    "precision mediump float; varying vec2 vUv; uniform samplerExternalOES uImage;"
    "uniform mat4 uTransform;"
    // 双机正写 F 实测需要翻转采样 x 坐标；它与 NativeImage 矩阵组合后得到已验证的画面方向。
    "void main() { vec4 uv = uTransform * vec4(1.0 - vUv.x, vUv.y, 0.0, 1.0);"
    "gl_FragColor = texture2D(uImage, uv.xy); }";
constexpr GLfloat QUAD[] = {-1.f, -1.f, 1.f, -1.f, -1.f, 1.f, 1.f, 1.f};

// 此桥一次只服务一个本地视频输入；Open/Close 串行管理同一个渲染线程。
std::mutex lifecycleMutex;
std::mutex frameMutex;
std::condition_variable frameReady;
std::thread renderThread;
std::atomic<bool> running{false};
bool pendingFrame = false;
napi_threadsafe_function runtimeErrorCallback = nullptr;

void RuntimeErrorToJs(napi_env env, napi_value callback, void *, void *) {
    // 渲染线程不能直接调用 ArkTS；由线程安全函数把错误交回 JS 线程。
    if (!env) return;
    napi_value receiver;
    napi_get_undefined(env, &receiver);
    napi_call_function(env, receiver, callback, 0, nullptr, nullptr);
}

void ReleaseRuntimeErrorCallback() {
    if (!runtimeErrorCallback) return;
    napi_release_threadsafe_function(runtimeErrorCallback, napi_tsfn_abort);
    runtimeErrorCallback = nullptr;
}

GLuint Compile(GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint valid = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &valid);
    if (valid == GL_TRUE) return shader;
    glDeleteShader(shader);
    return 0;
}

GLuint CreateProgram() {
    GLuint vertex = Compile(GL_VERTEX_SHADER, VERTEX_SHADER);
    GLuint fragment = Compile(GL_FRAGMENT_SHADER, FRAGMENT_SHADER);
    if (!vertex || !fragment) {
        if (vertex) glDeleteShader(vertex);
        if (fragment) glDeleteShader(fragment);
        return 0;
    }
    GLuint program = glCreateProgram();
    glAttachShader(program, vertex);
    glAttachShader(program, fragment);
    glLinkProgram(program);
    glDeleteShader(vertex);
    glDeleteShader(fragment);
    GLint valid = GL_FALSE;
    glGetProgramiv(program, GL_LINK_STATUS, &valid);
    if (valid == GL_TRUE) return program;
    glDeleteProgram(program);
    return 0;
}

void OnFrameAvailable(void *) {
    if (!running.load()) return;
    {
        std::lock_guard<std::mutex> lock(frameMutex);
        // 只保留“有新帧”的信号；渲染线程每次读取 NativeImage 中最新的画面。
        pendingFrame = true;
    }
    frameReady.notify_one();
}

void Render(uint64_t outputSurfaceId, int width, int height, std::promise<std::string> ready) {
    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLContext context = EGL_NO_CONTEXT;
    EGLSurface surface = EGL_NO_SURFACE;
    EGLConfig config = nullptr;
    OHNativeWindow *outputWindow = nullptr;
    OH_NativeImage *inputImage = nullptr;
    GLuint inputTexture = 0;
    GLuint program = 0;
    bool listenerSet = false;
    bool initialized = false;
    bool runtimeFailed = false;

    do {
        if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) break;
        const EGLint attributes[] = {EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE};
        EGLint count = 0;
        if (!eglChooseConfig(display, attributes, &config, 1, &count) || count == 0) break;
        if (OH_NativeWindow_CreateNativeWindowFromSurfaceId(outputSurfaceId, &outputWindow) != 0 ||
            !outputWindow) break;
        if (OH_NativeWindow_NativeWindowHandleOpt(outputWindow, SET_BUFFER_GEOMETRY, width, height) != 0) break;
        const EGLint contextAttributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, contextAttributes);
        surface = eglCreateWindowSurface(display, config,
            reinterpret_cast<EGLNativeWindowType>(outputWindow), nullptr);
        if (context == EGL_NO_CONTEXT || surface == EGL_NO_SURFACE ||
            !eglMakeCurrent(display, surface, surface, context)) break;

        glGenTextures(1, &inputTexture);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, inputTexture);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        inputImage = OH_NativeImage_Create(inputTexture, GL_TEXTURE_EXTERNAL_OES);
        if (!inputImage) break;
        OH_OnFrameAvailableListener listener{nullptr, OnFrameAvailable};
        if (OH_NativeImage_SetOnFrameAvailableListener(inputImage, listener) != 0) break;
        listenerSet = true;
        uint64_t inputSurfaceId = 0;
        if (OH_NativeImage_GetSurfaceId(inputImage, &inputSurfaceId) != 0) break;
        program = CreateProgram();
        if (!program) break;
        const GLint transformLocation = glGetUniformLocation(program, "uTransform");
        const GLint imageLocation = glGetUniformLocation(program, "uImage");
        const GLint positionLocation = glGetAttribLocation(program, "aPosition");
        if (transformLocation < 0 || imageLocation < 0 || positionLocation < 0) break;

        initialized = true;
        // 返回输入 Surface ID 给 ArkTS，CameraKit 随后才能把预览帧写进来。
        ready.set_value(std::to_string(inputSurfaceId));
        while (running.load()) {
            {
                std::unique_lock<std::mutex> lock(frameMutex);
                frameReady.wait(lock, [] { return !running.load() || pendingFrame; });
                if (!running.load()) break;
                pendingFrame = false;
            }
            if (OH_NativeImage_UpdateSurfaceImage(inputImage) != 0) continue;
            float matrix[16] = {};
            // NativeImage 的矩阵包含相机缓冲区的采样变换；着色器把它应用到目标尺寸的纹理。
            if (OH_NativeImage_GetTransformMatrixV2(inputImage, matrix) != 0) continue;
            glViewport(0, 0, width, height);
            glUseProgram(program);
            glUniformMatrix4fv(transformLocation, 1, GL_FALSE, matrix);
            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_EXTERNAL_OES, inputTexture);
            glUniform1i(imageLocation, 0);
            glEnableVertexAttribArray(positionLocation);
            glVertexAttribPointer(positionLocation, 2, GL_FLOAT, GL_FALSE, 0, QUAD);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            glDisableVertexAttribArray(positionLocation);
            if (glGetError() != GL_NO_ERROR || !eglSwapBuffers(display, surface)) {
                runtimeFailed = true;
                break;
            }
        }
    } while (false);

    // 初始化失败也必须唤醒等待 Open() 的 ArkTS 线程。
    if (!initialized) ready.set_value("");
    running.store(false);
    if (inputImage && listenerSet) OH_NativeImage_UnsetOnFrameAvailableListener(inputImage);
    if (inputImage) OH_NativeImage_Destroy(&inputImage);
    if (program) glDeleteProgram(program);
    if (inputTexture) glDeleteTextures(1, &inputTexture);
    if (display != EGL_NO_DISPLAY) {
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        eglTerminate(display);
    }
    if (outputWindow) OH_NativeWindow_DestroyNativeWindow(outputWindow);
    if (runtimeFailed && runtimeErrorCallback) {
        napi_call_threadsafe_function(runtimeErrorCallback, nullptr, napi_tsfn_nonblocking);
    }
}

napi_value Open(napi_env env, napi_callback_info info) {
    napi_value args[4];
    size_t count = 4;
    if (napi_get_cb_info(env, info, &count, args, nullptr, nullptr) != napi_ok) {
        napi_throw_type_error(env, nullptr, "Invalid RTC camera output arguments");
        return nullptr;
    }
    char surfaceId[64] = {};
    size_t length = 0;
    int32_t width = 0;
    int32_t height = 0;
    napi_valuetype callbackType = napi_undefined;
    if (count != 4 || napi_get_value_string_utf8(env, args[0], surfaceId,
        sizeof(surfaceId), &length) != napi_ok ||
        napi_get_value_int32(env, args[1], &width) != napi_ok ||
        napi_get_value_int32(env, args[2], &height) != napi_ok ||
        napi_typeof(env, args[3], &callbackType) != napi_ok || callbackType != napi_function ||
        length == 0 || length >= sizeof(surfaceId) || width <= 0 || height <= 0) {
        napi_throw_type_error(env, nullptr, "Invalid RTC camera output Surface");
        return nullptr;
    }
    // Surface ID 来自 ArkTS 字符串，逐位校验并检查溢出后才交给 NativeWindow。
    uint64_t id = 0;
    for (size_t index = 0; index < length; ++index) {
        if (surfaceId[index] < '0' || surfaceId[index] > '9') {
            napi_throw_type_error(env, nullptr, "Invalid RTC camera output Surface ID");
            return nullptr;
        }
        const uint64_t digit = static_cast<uint64_t>(surfaceId[index] - '0');
        if (id > (std::numeric_limits<uint64_t>::max() - digit) / 10) {
            napi_throw_type_error(env, nullptr, "RTC camera output Surface ID is too large");
            return nullptr;
        }
        id = id * 10 + digit;
    }

    std::lock_guard<std::mutex> lock(lifecycleMutex);
    if (renderThread.joinable()) {
        napi_throw_error(env, nullptr, "RTC camera output is already open");
        return nullptr;
    }
    napi_value callbackName;
    napi_create_string_utf8(env, "RtcCameraOutputError", NAPI_AUTO_LENGTH, &callbackName);
    if (napi_create_threadsafe_function(env, args[3], nullptr, callbackName, 1, 1,
        nullptr, nullptr, nullptr, RuntimeErrorToJs, &runtimeErrorCallback) != napi_ok) {
        napi_throw_error(env, nullptr, "RTC camera output error callback creation failed");
        return nullptr;
    }
    pendingFrame = false;
    running.store(true);
    std::promise<std::string> ready;
    auto inputId = ready.get_future();
    try {
        renderThread = std::thread(Render, id, width, height, std::move(ready));
    } catch (...) {
        running.store(false);
        ReleaseRuntimeErrorCallback();
        napi_throw_error(env, nullptr, "RTC camera output thread creation failed");
        return nullptr;
    }
    // 等 EGL 和 NativeImage 初始化完成，避免把尚不可写的输入 Surface 交给 CameraKit。
    const std::string result = inputId.get();
    if (result.empty()) {
        running.store(false);
        frameReady.notify_one();
        renderThread.join();
        ReleaseRuntimeErrorCallback();
        napi_throw_error(env, nullptr, "RTC camera output initialization failed");
        return nullptr;
    }
    napi_value value;
    napi_create_string_utf8(env, result.c_str(), result.length(), &value);
    return value;
}

napi_value Close(napi_env env, napi_callback_info) {
    std::lock_guard<std::mutex> lock(lifecycleMutex);
    running.store(false);
    frameReady.notify_one();
    // 等渲染线程释放 NativeImage/EGL 后，调用方才能解绑 RTC 输出 Surface。
    if (renderThread.joinable()) renderThread.join();
    ReleaseRuntimeErrorCallback();
    napi_value value;
    napi_get_undefined(env, &value);
    return value;
}

napi_value IsRunning(napi_env env, napi_callback_info) {
    napi_value value;
    napi_get_boolean(env, running.load(), &value);
    return value;
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor properties[] = {
        {"open", nullptr, Open, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"close", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isRunning", nullptr, IsRunning, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, 3, properties);
    return exports;
}
}

static napi_module cameraSurfaceProducerModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "hj_rtc_camera_input",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterCameraSurfaceProducer() {
    napi_module_register(&cameraSurfaceProducerModule);
}
