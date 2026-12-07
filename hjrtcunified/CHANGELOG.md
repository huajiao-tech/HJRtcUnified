# 更新日志

记录 HJRtcUnified 各版本的功能、修复与兼容性变化。接入方法与 SDK 依赖见 [README](README.md)。

## 1.1.0

### 新增

- 支持即构 ZEGO HarmonyOS Express SDK `3.25.2`，可通过统一会话接口使用音视频通话、角色控制和画面显示。
- 新增 `RTC_ZEGO`、`RtcZegoCredential` 和 `RtcZegoJoinRequest`，用于配置 ZEGO 会话及鉴权参数。
- 新增 `RtcRemoteStream` 和 `RtcSession.setRemoteStreams()`，支持远端主流映射及同房间流发现。
- 支持 ZEGO 音量、频谱、本地采集 PCM 和原始 SEI 接收。
- RTCDemo 新增 ZEGO 配置，支持两个测试用户分别设置 Token 和推流 ID，以及可选的远端主流映射。

### 修复

- 修复 ZEGO 初始化或退出失败时的资源清理问题，支持重试释放。
- 修复角色切换期间的采集控制及设备异常通知。
- 修复远端视频中断、拉流停止和重新推流后的画面可用状态。
- 修复多路收流时后台视频监测影响音频订阅的问题。
- 修复自定义视频时间戳转换，保持采集帧间隔，避免系统校时影响视频送帧时间。

### 兼容性

- 保持现有 Agora、TRTC 的接入方式和 SDK 版本。
- 远端主流映射为可选能力；Agora、TRTC 调用 `setRemoteStreams()` 返回 `unsupported-capability`。
- 厂商由 `provider` 显式指定，所选厂商不可用时返回错误，不自动切换。

## 1.0.0

首个公开版本，提供 HJRtcUnified HAR 和配套的 RTCDemo 示例源码。

### 主要能力

- 通过 `RtcClient` / `RtcSession` 管理 Agora、TRTC 会话的准备、入房、角色控制、事件订阅与退出释放。
- 控制本地音频采集、远端音频播放和订阅，按需获取音量、频谱及本地 PCM 回调。
- 提供 `RtcVideoInputHost` 视频输入接口和可选 CameraKit 实现，支持本地视频发送。
- 通过 `RtcLocalVideo`、`RtcRemoteVideo` 绑定和显示画面。
- 提供 Agora、TRTC 示例应用，演示音视频会话和资源释放。

### 接入范围

- 原生桥面向 `arm64-v8a`，同一时间支持一个活跃 RTC 会话。
- 鉴权凭据和系统权限由宿主应用提供；模块不自动刷新凭据、重试入房或切换厂商。
- SDK 依赖、HAR 接入方式及公开 API 见 [README](README.md)。
