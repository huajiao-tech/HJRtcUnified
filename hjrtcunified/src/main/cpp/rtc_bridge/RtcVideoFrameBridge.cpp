#include "RtcVideoFrameBridge.h"

#include <chrono>
#include <cstring>
#include <memory>

#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <native_image/native_image.h>
#include <libyuv/convert.h>

namespace {
constexpr char VERTEX_SHADER[] =
    "attribute vec2 aPosition; varying vec2 vUv;"
    "void main() { vUv = (aPosition + 1.0) * 0.5; gl_Position = vec4(aPosition, 0.0, 1.0); }";
constexpr char FRAGMENT_SHADER[] =
    "#extension GL_OES_EGL_image_external : require\n"
    "precision mediump float; varying vec2 vUv; uniform samplerExternalOES uImage;"
    "uniform mat4 uTransform;"
    "void main() { vec4 uv = uTransform * vec4(vUv, 0.0, 1.0);"
    "gl_FragColor = texture2D(uImage, uv.xy); }";
constexpr GLfloat QUAD[] = {-1.f, -1.f, 1.f, -1.f, -1.f, 1.f, 1.f, 1.f};

GLuint Compile(GLenum type, const char *source)
{
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint compiled = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (compiled != GL_TRUE) {
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint Program()
{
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
    GLint linked = GL_FALSE;
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    if (linked != GL_TRUE) {
        glDeleteProgram(program);
        return 0;
    }
    return program;
}

int64_t MonotonicMilliseconds()
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}
}

RtcVideoFrameBridge::~RtcVideoFrameBridge() { Stop(); }

void RtcVideoFrameBridge::FrameAvailable()
{
    std::lock_guard<std::mutex> lock(mutex_);
    frameAvailable_ = true;
    condition_.notify_one();
}

void RtcVideoFrameBridge::OnFrameAvailable(void *context)
{
    if (context) static_cast<RtcVideoFrameBridge *>(context)->FrameAvailable();
}

void RtcVideoFrameBridge::SurfaceToJs(napi_env env, napi_value callback, void *, void *data)
{
    std::unique_ptr<std::string> surface(static_cast<std::string *>(data));
    if (!env) return;
    napi_value value;
    napi_create_string_utf8(env, surface->c_str(), surface->length(), &value);
    napi_value receiver;
    napi_get_undefined(env, &receiver);
    napi_call_function(env, receiver, callback, 1, &value, nullptr);
}

void RtcVideoFrameBridge::FrameToJs(napi_env env, napi_value callback, void *, void *data)
{
    std::unique_ptr<Frame> frame(static_cast<Frame *>(data));
    if (!env) return;
    napi_value args[4];
    void *destination = nullptr;
    napi_create_arraybuffer(env, frame->pixels.size(), &destination, &args[0]);
    if (!destination) return;
    std::memcpy(destination, frame->pixels.data(), frame->pixels.size());
    napi_create_int32(env, frame->width, &args[1]);
    napi_create_int32(env, frame->height, &args[2]);
    napi_create_int64(env, frame->timestamp, &args[3]);
    napi_value receiver;
    napi_get_undefined(env, &receiver);
    napi_call_function(env, receiver, callback, 4, args, nullptr);
}

void RtcVideoFrameBridge::Stop()
{
    running_ = false;
    condition_.notify_one();
    if (thread_.joinable()) thread_.join();
    if (surfaceCallback_) {
        napi_release_threadsafe_function(surfaceCallback_, napi_tsfn_abort);
        surfaceCallback_ = nullptr;
    }
    if (frameCallback_) {
        napi_release_threadsafe_function(frameCallback_, napi_tsfn_abort);
        frameCallback_ = nullptr;
    }
}

void RtcVideoFrameBridge::Run()
{
    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLContext context = EGL_NO_CONTEXT;
    EGLSurface surface = EGL_NO_SURFACE;
    EGLConfig config = nullptr;
    OH_NativeImage *image = nullptr;
    GLuint externalTexture = 0, outputTexture = 0, framebuffer = 0, program = 0;
    bool listenerSet = false;
    bool ready = false;
    do {
        if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) break;
        const EGLint attributes[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
            EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8, EGL_NONE};
        EGLint count = 0;
        if (!eglChooseConfig(display, attributes, &config, 1, &count) || count == 0) break;
        const EGLint contextAttributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
        const EGLint surfaceAttributes[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, contextAttributes);
        surface = eglCreatePbufferSurface(display, config, surfaceAttributes);
        if (context == EGL_NO_CONTEXT || surface == EGL_NO_SURFACE ||
            !eglMakeCurrent(display, surface, surface, context)) break;
        glGenTextures(1, &externalTexture);
        glBindTexture(GL_TEXTURE_EXTERNAL_OES, externalTexture);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        image = OH_NativeImage_Create(externalTexture, GL_TEXTURE_EXTERNAL_OES);
        if (!image) break;
        OH_OnFrameAvailableListener listener{this, OnFrameAvailable};
        if (OH_NativeImage_SetOnFrameAvailableListener(image, listener) != 0) break;
        listenerSet = true;
        uint64_t surfaceId = 0;
        if (OH_NativeImage_GetSurfaceId(image, &surfaceId) != 0) break;
        program = Program();
        if (!program) break;
        glGenTextures(1, &outputTexture);
        glBindTexture(GL_TEXTURE_2D, outputTexture);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width_, height_, 0, GL_RGBA,
            GL_UNSIGNED_BYTE, nullptr);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glGenFramebuffers(1, &framebuffer);
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
            outputTexture, 0);
        if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) break;
        ready = true;
        auto *id = new std::string(std::to_string(surfaceId));
        if (napi_call_threadsafe_function(surfaceCallback_, id, napi_tsfn_nonblocking) != napi_ok) delete id;
        std::vector<uint8_t> rgba(static_cast<size_t>(width_) * height_ * 4);
        auto nextFrame = std::chrono::steady_clock::now();
        const auto frameInterval = std::chrono::milliseconds(1000 / fps_);
        while (running_) {
            {
                std::unique_lock<std::mutex> lock(mutex_);
                condition_.wait(lock, [this] { return !running_ || frameAvailable_; });
                if (!running_) break;
                frameAvailable_ = false;
            }
            const auto now = std::chrono::steady_clock::now();
            // Always drain the producer queue, even when this frame is dropped
            // to respect the configured FPS. Otherwise the host producer can stall.
            if (OH_NativeImage_UpdateSurfaceImage(image) != 0) continue;
            if (now < nextFrame) continue;
            nextFrame = now + frameInterval;
            float matrix[16] = {};
            if (OH_NativeImage_GetTransformMatrixV2(image, matrix) != 0) continue;
            glViewport(0, 0, width_, height_);
            glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
            glUseProgram(program);
            glUniformMatrix4fv(glGetUniformLocation(program, "uTransform"), 1, GL_FALSE, matrix);
            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_EXTERNAL_OES, externalTexture);
            glUniform1i(glGetUniformLocation(program, "uImage"), 0);
            const GLint position = glGetAttribLocation(program, "aPosition");
            glEnableVertexAttribArray(position);
            glVertexAttribPointer(position, 2, GL_FLOAT, GL_FALSE, 0, QUAD);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            glDisableVertexAttribArray(position);
            glPixelStorei(GL_PACK_ALIGNMENT, 1);
            glReadPixels(0, 0, width_, height_, GL_RGBA, GL_UNSIGNED_BYTE, rgba.data());
            if (glGetError() != GL_NO_ERROR) continue;
            auto *frame = new Frame();
            frame->width = width_;
            frame->height = height_;
            frame->timestamp = MonotonicMilliseconds();
            frame->pixels.resize(static_cast<size_t>(width_) * height_ * 3 / 2);
            const size_t ySize = static_cast<size_t>(width_) * height_;
            const size_t uvSize = ySize / 4;
            // glReadPixels begins at the bottom row; libyuv's negative source stride
            // delivers a top-first I420 buffer without altering the source image.
            const int converted = libyuv::ABGRToI420(
                rgba.data() + static_cast<size_t>(height_ - 1) * width_ * 4, -width_ * 4,
                frame->pixels.data(), width_, frame->pixels.data() + ySize, width_ / 2,
                frame->pixels.data() + ySize + uvSize, width_ / 2, width_, height_);
            if (converted != 0 || napi_call_threadsafe_function(frameCallback_, frame,
                napi_tsfn_nonblocking) != napi_ok) delete frame;
        }
    } while (false);
    if (!ready && surfaceCallback_) {
        auto *error = new std::string();
        if (napi_call_threadsafe_function(surfaceCallback_, error, napi_tsfn_nonblocking) != napi_ok) delete error;
    }
    if (image && listenerSet) OH_NativeImage_UnsetOnFrameAvailableListener(image);
    if (image) OH_NativeImage_Destroy(&image);
    if (framebuffer) glDeleteFramebuffers(1, &framebuffer);
    if (outputTexture) glDeleteTextures(1, &outputTexture);
    if (externalTexture) glDeleteTextures(1, &externalTexture);
    if (program) glDeleteProgram(program);
    if (display != EGL_NO_DISPLAY) {
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        eglTerminate(display);
    }
}

void RtcVideoFrameBridge::Finalize(napi_env, void *data, void *)
{
    delete static_cast<RtcVideoFrameBridge *>(data);
}

napi_value RtcVideoFrameBridge::New(napi_env env, napi_callback_info info)
{
    napi_value self;
    napi_get_cb_info(env, info, nullptr, nullptr, &self, nullptr);
    napi_wrap(env, self, new RtcVideoFrameBridge(), Finalize, nullptr, nullptr);
    return self;
}

napi_value RtcVideoFrameBridge::Open(napi_env env, napi_callback_info info)
{
    napi_value args[5], self;
    size_t count = 5;
    napi_get_cb_info(env, info, &count, args, &self, nullptr);
    RtcVideoFrameBridge *bridge = nullptr;
    napi_unwrap(env, self, reinterpret_cast<void **>(&bridge));
    if (!bridge || count != 5 || bridge->running_) {
        napi_throw_error(env, nullptr, "RTC frame bridge is already open or has invalid arguments");
        return nullptr;
    }
    napi_get_value_int32(env, args[0], &bridge->fps_);
    napi_get_value_int32(env, args[1], &bridge->width_);
    napi_get_value_int32(env, args[2], &bridge->height_);
    napi_valuetype surfaceType, frameType;
    napi_typeof(env, args[3], &surfaceType);
    napi_typeof(env, args[4], &frameType);
    if (bridge->fps_ < 1 || bridge->fps_ > 60 || bridge->width_ < 2 || bridge->height_ < 2 ||
        bridge->width_ > 1920 || bridge->height_ > 1920 ||
        (bridge->width_ & 1) || (bridge->height_ & 1) || surfaceType != napi_function ||
        frameType != napi_function) {
        napi_throw_type_error(env, nullptr, "RTC frame bridge requires even dimensions and two callbacks");
        return nullptr;
    }
    napi_value surfaceName, frameName;
    napi_create_string_utf8(env, "RtcVideoSurface", NAPI_AUTO_LENGTH, &surfaceName);
    napi_create_string_utf8(env, "RtcVideoI420", NAPI_AUTO_LENGTH, &frameName);
    if (napi_create_threadsafe_function(env, args[3], nullptr, surfaceName, 1, 1,
        nullptr, nullptr, nullptr, SurfaceToJs, &bridge->surfaceCallback_) != napi_ok ||
        napi_create_threadsafe_function(env, args[4], nullptr, frameName, 1, 1,
        nullptr, nullptr, nullptr, FrameToJs, &bridge->frameCallback_) != napi_ok) {
        bridge->Stop();
        napi_throw_error(env, nullptr, "RTC frame bridge callback creation failed");
        return nullptr;
    }
    bridge->running_ = true;
    try {
        bridge->thread_ = std::thread([bridge] { bridge->Run(); });
    } catch (...) {
        bridge->Stop();
        napi_throw_error(env, nullptr, "RTC frame bridge thread creation failed");
    }
    return nullptr;
}

napi_value RtcVideoFrameBridge::Close(napi_env env, napi_callback_info info)
{
    napi_value self;
    napi_get_cb_info(env, info, nullptr, nullptr, &self, nullptr);
    RtcVideoFrameBridge *bridge = nullptr;
    napi_unwrap(env, self, reinterpret_cast<void **>(&bridge));
    if (bridge) bridge->Stop();
    return nullptr;
}

napi_value RtcVideoFrameBridge::Init(napi_env env, napi_value exports)
{
    const napi_property_descriptor methods[] = {
        {"open", nullptr, Open, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"close", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_value constructor;
    napi_define_class(env, "RtcVideoFrameBridge", NAPI_AUTO_LENGTH, New, nullptr,
        sizeof(methods) / sizeof(methods[0]), methods, &constructor);
    napi_set_named_property(env, exports, "RtcVideoFrameBridge", constructor);
    return exports;
}
