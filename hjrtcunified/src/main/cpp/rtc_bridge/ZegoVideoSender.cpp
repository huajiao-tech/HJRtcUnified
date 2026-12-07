#include <napi/native_api.h>
#include <dlfcn.h>
#include <atomic>
#include <condition_variable>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>
#include "zego-express-custom-video-io.h"

namespace {
class Sender;
// ZEGO 只允许当前单例持有一套原生采集回调；ownerMutex 同时保护实例指针和回调轮次。
std::mutex ownerMutex;
Sender *owner = nullptr;
uintptr_t ownerEpoch = 0;

// ZEGO Express SDK 3.25.x（OHOS）C 接口使用单例，保留参数 handle 传 nullptr。
// 函数指针直接引用随 SDK 提供的头文件类型，避免旧示例的参数布局与当前 ABI 不一致。
class Sender {
public:
    ~Sender() { Stop(); }
    static napi_value Init(napi_env env, napi_value exports);

private:
    struct Frame {
        std::vector<uint8_t> data;
        int width = 0, height = 0, generation = 0;
        uint64_t timestamp = 0;
    };
    struct Result { int code, generation; };
    // mutex 保护发送状态和 latest；最多保留一帧待发数据，另有一帧可由工作线程正在发送。
    // 需要同时持有两把锁时，顺序固定为 ownerMutex -> mutex，避免采集回调与退出相互等待。
    std::mutex mutex;
    std::condition_variable changed;
    std::thread worker;
    bool running = false, enabled = false, capturing = false, pending = false, sending = false;
    bool acknowledged = false;
    // generation 隔离 ArkTS 视频启停轮次，epoch 隔离原生实例的 SDK 回调注册轮次。
    int generation = 0;
    uintptr_t epoch = 0;
    Frame latest;
    void *library = nullptr;
    decltype(&zego_express_send_custom_video_capture_raw_data) send = nullptr;
    decltype(&zego_register_custom_video_capture_start_callback) registerStart = nullptr;
    decltype(&zego_register_custom_video_capture_stop_callback) registerStop = nullptr;
    napi_threadsafe_function callback = nullptr;

    static void Capture(zego_handle, zego_publish_channel channel, void *context, bool active) {
        if (channel != zego_publish_channel_main) return;
        std::lock_guard<std::mutex> lock(ownerMutex);
        // context 仅携带轮次，不携带可悬空的 Sender*；旧回调不能访问已释放或替换的实例。
        if (!owner || owner->epoch != reinterpret_cast<uintptr_t>(context)) return;
        std::lock_guard<std::mutex> state(owner->mutex);
        owner->capturing = active;
        if (!active) owner->pending = false;
        owner->changed.notify_one();
    }
    static void StartCapture(zego_handle handle, zego_publish_channel channel, void *context) {
        Capture(handle, channel, context, true);
    }
    static void StopCapture(zego_handle handle, zego_publish_channel channel, void *context) {
        Capture(handle, channel, context, false);
    }
    static void CallJS(napi_env env, napi_value function, void *, void *data) {
        // TSFN 被终止时 env/function 可能为空，但队列里已分配的通知数据仍须回收。
        std::unique_ptr<Result> result(static_cast<Result *>(data));
        if (!env || !function) return;
        napi_value args[2], receiver;
        napi_create_int32(env, result->code, &args[0]);
        napi_create_int32(env, result->generation, &args[1]);
        napi_get_undefined(env, &receiver);
        napi_call_function(env, receiver, function, 2, args, nullptr);
    }
    void Notify(int code, int current) {
        auto *result = new Result{code, current};
        if (napi_call_threadsafe_function(callback, result, napi_tsfn_nonblocking) != napi_ok) delete result;
    }
    void Run() {
        std::unique_lock<std::mutex> lock(mutex);
        while (running) {
            // 同时满足宿主允许发送、SDK 已通知开始采集、存在待发帧，才调用 SDK。
            changed.wait(lock, [this] { return !running || (enabled && capturing && pending); });
            if (!running) break;
            Frame frame = std::move(latest);
            pending = false;
            sending = true;
            // SDK 调用期间不持状态锁，采集启停回调可正常进入；局部 Frame 持有本次像素数据。
            lock.unlock();
            zego_video_frame_param params{};
            params.format = zego_video_frame_format_i420;
            params.width = frame.width;
            params.height = frame.height;
            params.strides[0] = frame.width;
            params.strides[1] = params.strides[2] = frame.width / 2;
            params.rotation = 0;
            // 时间戳已由适配器换算为 UNIX 毫秒，保持 1000 的时间刻度传入 SDK。
            const int code = send(nullptr, frame.data.data(), static_cast<unsigned>(frame.data.size()),
                params, frame.timestamp, 1000, zego_publish_channel_main);
            lock.lock();
            sending = false;
            changed.notify_all();
            if (!running || generation != frame.generation || !enabled) continue;
            if (code != 0) { enabled = false; pending = false; }
            if (code != 0 || !acknowledged) {
                // 仅报告本轮首帧提交结果及错误，不把每一帧都排入 ArkTS 回调队列。
                acknowledged = true;
                Notify(code, frame.generation);
            }
        }
    }
    void Stop() {
        // 先取消回调的实例归属，再等待在途 SDK 调用完成；整个过程须早于引擎销毁。
        {
            std::lock_guard<std::mutex> lock(ownerMutex);
            if (owner == this) owner = nullptr;
        }
        {
            std::lock_guard<std::mutex> lock(mutex);
            running = false;
            enabled = false;
            pending = false;
            latest = Frame{};
        }
        changed.notify_one();
        if (worker.joinable()) worker.join();
        if (library && epoch) {
            registerStart(nullptr, nullptr, nullptr);
            registerStop(nullptr, nullptr, nullptr);
        }
        epoch = 0;
        if (callback) { napi_release_threadsafe_function(callback, napi_tsfn_abort); callback = nullptr; }
        if (library) { dlclose(library); library = nullptr; }
        send = nullptr; registerStart = nullptr; registerStop = nullptr;
    }
    static Sender *Self(napi_env env, napi_callback_info info, size_t *count, napi_value *args) {
        napi_value self;
        napi_get_cb_info(env, info, count, args, &self, nullptr);
        Sender *sender = nullptr;
        napi_unwrap(env, self, reinterpret_cast<void **>(&sender));
        return sender;
    }
    static napi_value New(napi_env env, napi_callback_info info) {
        napi_value self;
        napi_get_cb_info(env, info, nullptr, nullptr, &self, nullptr);
        napi_wrap(env, self, new Sender(), [](napi_env, void *p, void *) { delete static_cast<Sender *>(p); }, nullptr, nullptr);
        return self;
    }
    static napi_value Open(napi_env env, napi_callback_info info) {
        size_t count = 1;
        napi_value args[1];
        auto *s = Self(env, info, &count, args);
        napi_valuetype type;
        if (!s || s->library || count != 1 || napi_typeof(env, args[0], &type) != napi_ok || type != napi_function) {
            napi_throw_error(env, nullptr, "Invalid or already open ZEGO video sender"); return nullptr;
        }
        {
            std::lock_guard<std::mutex> lock(ownerMutex);
            if (owner) { napi_throw_error(env, nullptr, "ZEGO video sender is busy"); return nullptr; }
        }
        // 调用方已创建 ZEGO 引擎；这里只解析 C 接口，不创建/销毁 SDK 单例。
        // 动态加载使本桥没有 ZEGO 的直接链接依赖，未选择 ZEGO 的会话不需要装载它。
        s->library = dlopen("libZegoExpressEngine.so", RTLD_NOW | RTLD_LOCAL);
        if (s->library) {
            s->send = reinterpret_cast<decltype(s->send)>(dlsym(s->library, "zego_express_send_custom_video_capture_raw_data"));
            s->registerStart = reinterpret_cast<decltype(s->registerStart)>(dlsym(s->library, "zego_register_custom_video_capture_start_callback"));
            s->registerStop = reinterpret_cast<decltype(s->registerStop)>(dlsym(s->library, "zego_register_custom_video_capture_stop_callback"));
        }
        napi_value name;
        napi_create_string_utf8(env, "ZegoVideoSenderResult", NAPI_AUTO_LENGTH, &name);
        if (!s->send || !s->registerStart || !s->registerStop ||
            napi_create_threadsafe_function(env, args[0], nullptr, name, 0, 1,
                nullptr, nullptr, nullptr, CallJS, &s->callback) != napi_ok) {
            s->Stop(); napi_throw_error(env, nullptr, "ZEGO native video API is unavailable"); return nullptr;
        }
        {
            std::lock_guard<std::mutex> lock(ownerMutex);
            s->epoch = ++ownerEpoch;
            owner = s;
        }
        s->running = true;
        s->registerStart(nullptr, StartCapture, reinterpret_cast<void *>(s->epoch));
        s->registerStop(nullptr, StopCapture, reinterpret_cast<void *>(s->epoch));
        try { s->worker = std::thread([s] { s->Run(); }); }
        catch (...) { s->Stop(); napi_throw_error(env, nullptr, "ZEGO sender thread creation failed"); }
        return nullptr;
    }
    static napi_value SetEnabled(napi_env env, napi_callback_info info) {
        size_t count = 2;
        napi_value args[2]; bool enabled = false; int generation = 0;
        auto *s = Self(env, info, &count, args);
        if (!s || count != 2 || napi_get_value_bool(env, args[0], &enabled) != napi_ok ||
            napi_get_value_int32(env, args[1], &generation) != napi_ok || !s->library) {
            napi_throw_error(env, nullptr, "ZEGO video sender is not open"); return nullptr;
        }
        std::unique_lock<std::mutex> lock(s->mutex);
        s->enabled = enabled; s->generation = generation; s->acknowledged = false;
        s->pending = false; s->latest = Frame{};
        // 关闭发送时等待已取出的帧退出 SDK，避免返回后旧轮次仍在提交视频。
        if (!enabled) s->changed.wait(lock, [s] { return !s->sending; });
        return nullptr;
    }
    static napi_value Send(napi_env env, napi_callback_info info) {
        size_t count = 4;
        napi_value args[4]; void *data = nullptr; size_t length = 0;
        int width = 0, height = 0; double timestamp = 0;
        auto *s = Self(env, info, &count, args);
        if (!s || count != 4 || napi_get_arraybuffer_info(env, args[0], &data, &length) != napi_ok ||
            napi_get_value_int32(env, args[1], &width) != napi_ok ||
            napi_get_value_int32(env, args[2], &height) != napi_ok ||
            napi_get_value_double(env, args[3], &timestamp) != napi_ok ||
            width < 2 || height < 2 || width > 1920 || height > 1920 || (width & 1) || (height & 1) ||
            !std::isfinite(timestamp) || timestamp < 0 || timestamp > 9007199254740991.0 ||
            length != static_cast<size_t>(width) * height * 3 / 2) {
            napi_throw_type_error(env, nullptr, "Invalid ZEGO I420 frame"); return nullptr;
        }
        std::lock_guard<std::mutex> lock(s->mutex);
        if (!s->running || !s->enabled || !s->capturing) return nullptr;
        // ArkTS 回调返回后 ArrayBuffer 生命周期不受工作线程控制，必须先复制再跨线程发送。
        // 新帧覆盖尚未取走的 latest，慢发送时丢旧帧，防止内存和延迟持续增长。
        s->latest.data.assign(static_cast<uint8_t *>(data), static_cast<uint8_t *>(data) + length);
        s->latest.width = width; s->latest.height = height;
        s->latest.timestamp = static_cast<uint64_t>(timestamp); s->latest.generation = s->generation;
        s->pending = true; s->changed.notify_one();
        return nullptr;
    }
    static napi_value Close(napi_env env, napi_callback_info info) {
        size_t count = 0;
        auto *s = Self(env, info, &count, nullptr);
        if (s) s->Stop();
        return nullptr;
    }
};

napi_value Sender::Init(napi_env env, napi_value exports) {
    // 对应 types/libhj_rtc_zego_bridge/index.d.ts：左侧为 ArkTS 方法名，右侧为原生回调。
    // sendI420 映射到 Send，因此无需存在同名的 C++ sendI420 函数。
    napi_property_descriptor methods[] = {
        {"open", nullptr, Open, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setEnabled", nullptr, SetEnabled, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendI420", nullptr, Send, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"close", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_value constructor;
    // 将实例方法绑定到 ZegoVideoSender，再将构造函数导出到 ArkTS 模块。
    napi_define_class(env, "ZegoVideoSender", NAPI_AUTO_LENGTH, New, nullptr, 4, methods, &constructor);
    napi_set_named_property(env, exports, "ZegoVideoSender", constructor);
    return exports;
}
// 模块入口只注册发送器类；SDK 引擎的生命周期仍由 ZEGO 适配器管理。
napi_value Init(napi_env env, napi_value exports) { return Sender::Init(env, exports); }
napi_module module = {1, 0, nullptr, Init, "hj_rtc_zego_bridge", nullptr, {0}};
}
extern "C" __attribute__((constructor)) void RegisterZegoVideoSender() { napi_module_register(&module); }
