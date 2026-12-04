# 更新记录

## 1.0.0

首个公开版本，提供 HJRtcUnified HAR 和配套的 RTCDemo 示例源码。

### 主要能力

- 通过 `RtcClient` / `RtcSession` 统一管理 Agora、TRTC 会话的准备、入房、角色切换、事件订阅与退出释放。
- 控制本地音频采集、远端音频播放和订阅，按需获取音量、频谱及本地 PCM 回调。
- 提供 `RtcVideoInputHost` 视频输入接口和可选 CameraKit 实现，支持本地视频发送。
- 通过 `RtcLocalVideo`、`RtcRemoteVideo` 绑定和显示画面。
- 提供会话状态、厂商适配、采集和渲染相关测试，以及双厂商示例应用。

### 接入范围

- 原生桥面向 `arm64-v8a`，同一时间支持一个活跃 RTC 会话。
- 鉴权凭据和系统权限由宿主应用提供；模块不自动刷新凭据、重试入房或切换厂商。
- SDK 依赖、HAR 接入方式及公开 API 见 [README](README.md)。
