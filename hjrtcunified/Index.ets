// HAR 公共入口：宿主通过会话和画面组件使用 RTC，厂商适配器与 SDK 服务留在模块内部。
/**
 * 源码阅读顺序：
 * 1. api/RtcTypes：看宿主需要提供什么、操作会返回什么。
 * 2. api/RtcSession：看 prepare → submitJoin/joinConfirmed → 事件 → leave/release 的生命周期。
 * 3. provider/RtcProviderAdapter 与两个厂商目录：看统一接口如何映射到 SDK。
 * 4. provider/agora/AgoraService：排查声网原生 Surface 和音频帧；TRTC 逻辑在 provider/trtc。
 * 接入示例、生命周期和采集宿主约束见本模块 README.md；示例应用的构建与运行见仓库根 README.md。
 */
export {
  RTC_AGORA, RTC_TRTC, RTC_ZEGO, TRTC_LIVE, TRTC_VOICE_CHAT_ROOM,
  RtcRole, RtcMediaMode, RtcSessionState, RtcConnectionState, RtcCapability, RtcErrorCode, RtcError, RtcResult,
  RtcAudioLevel, RtcAudioLevelSample,
  RtcSubmitResult, RtcVideoProfile, RtcVideoInputHost, RtcAudioFrameSink,
  RtcSessionOptions, RtcAgoraCredential, RtcTrtcCredential, RtcZegoCredential, RtcCredential, RtcRemoteStream,
  RtcAgoraJoinRequest, RtcTrtcJoinRequest, RtcZegoJoinRequest, RtcJoinRequest,
  RtcEvent, RtcSubscription, RtcEventListener, RtcEventCallbackListener
} from './src/main/ets/api/RtcTypes'
export { RtcClient } from './src/main/ets/api/RtcClient'
export { RtcSession } from './src/main/ets/api/RtcSession'
export * from './src/main/ets/api/RtcVideoComponents'
export { RtcVideoBinding } from './src/main/ets/api/RtcVideoBinding'
export { CameraKitVideoInputHost, CameraKitVideoInputErrorCode } from './src/main/ets/input/CameraKitVideoInputHost'
