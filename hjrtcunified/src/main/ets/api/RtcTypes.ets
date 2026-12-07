// 厂商协议值保持不变；宿主可用可读的名称构造请求。
export const RTC_AGORA: 'a' = 'a'
export const RTC_TRTC: 't' = 't'
export const RTC_ZEGO: 'z' = 'z'

// RTC 收发角色，不代表房主、管理员等业务权限；上下麦权限由宿主判断。
export type RtcRole = 'audience' | 'broadcaster'
export type RtcMediaMode = 'audio' | 'video'
// 正常入房：idle → preparing → ready → joining → joined；ready 仅表示引擎准备完成。
// 清理成功回到 idle 或 released；清理失败停留 failed，需重试退出/释放。
export type RtcSessionState = 'idle' | 'preparing' | 'ready' | 'joining' | 'joined' | 'failed' | 'leaving' | 'released'
export type RtcConnectionState = 'disconnected' | 'connecting' | 'connected' | 'reconnecting' | 'failed' | 'unknown'
export type RtcCapability = 'audio' | 'video-send' | 'local-video' | 'remote-video' |
  'remote-audio-mute' | 'remote-audio-subscription' | 'audio-levels' |
  'data-message' | 'spectrum' | 'pcm-frames' | 'remote-stream-mapping'

// 业务主流映射（例如服务端下发的 sn）：userId 用于统一 API，streamId 用于 ZEGO 拉流。
// 二者分别保存，HAR 不从用户 ID 推导流名，也不解析业务流名规则。
export interface RtcRemoteStream { userId: string; streamId: string }

// 音量范围统一为 0..100；采样只属于当前会话和频道，不携带宿主房间业务身份。
export interface RtcAudioLevel { userId: string; level: number }
export interface RtcAudioLevelSample {
  channelId: string
  sampledAtEpochMs: number
  levels: RtcAudioLevel[]
}
export type RtcErrorCode = 'invalid-request' | 'unsupported-provider' | 'sdk-not-installed' |
  'provider-load-failed' | 'unsupported-capability' |
  'busy' | 'init-failed' | 'join-failed' | 'connection-failed' | 'audio-input-failed' | 'video-input-failed' |
  'render-failed' | 'release-failed' | 'operation-failed' | 'role-change-failed'

export interface RtcError {
  code: RtcErrorCode
  // 重试提示，不会自动重试；宿主仍需先完成资源清理，并按业务需要刷新凭据。
  retryable: boolean
}

export interface RtcResult {
  ok: boolean
  error?: RtcError
}

export interface RtcSubmitResult {
  // 仅表示入房请求已被接受；入房成功以 joined 事件为准。
  submitted: boolean
  sessionId?: string
  error?: RtcError
}

export interface RtcVideoProfile {
  width: number
  height: number
  frameRate: number
  bitrate: number
}

// 宿主负责采集、美颜，并把处理后的画面写入 HAR 提供的 RTC 输入 Surface。
export interface RtcVideoInputHost {
  // 会话离房、入房失败或 release 时，在 HAR 解绑 Surface 前等待异步采集停止。
  // 直接调用 setLocalVideoEnabled(false) 的宿主仍需先自行停止异步采集。
  prepareForSurfaceDetach?(): Promise<void>
  // create=false 时解除 Surface 绑定；操作失败应抛出 Error，让 HAR 感知输入或清理失败。
  updateInputSurface(surfaceId: string, width: number, height: number, create: boolean): void
}

export interface RtcLogSink {
  isDebug: boolean
  d(tag: string, message: string): void
  i(tag: string, message: string): void
  w(tag: string, message: string): void
  e(tag: string, message: string): void
  errorSummary(error: ESObject): string
  valueSummary(value: ESObject): string
}

// Existing host integrations may supply these legacy hooks.
export interface RtcLegacyHost extends RtcVideoInputHost {
  decodeSei(data: Uint8Array): string | undefined
  logSink: RtcLogSink
}

export interface RtcLegacyAudioSink {
  onStart(): void
  onFrame(data: ArrayBuffer): void
}

export interface RtcAudioFrameSink {
  // 可选 PCM 消费接口；三家均请求 16000 Hz、单声道，实际格式随每帧参数传入。
  // 初始化时判断是否需要 PCM；返回 false 时不向 SDK 注册回调。会话中改变此值需重新入房。
  shouldCapture?(): boolean
  onStart?(): void
  onFrame(data: ArrayBuffer, sampleRate: number, channels: number): void
}

export interface RtcSessionOptions {
  context: Context
  // 默认 session 使用独立服务对象；shared 复用内部 Agora 服务，仍不允许多个会话同时占用引擎。
  engineScope?: 'session' | 'shared'
  // 仅发送本地视频时必需；纯语音及接收远端视频不需要提供采集宿主。
  videoInputHost?: RtcVideoInputHost
  // 只镜像本地预览，不改变送给远端的帧；默认 false，已有采集宿主保持原显示方式。
  localPreviewMirrored?: boolean
  // 用于观众入房后开启本地视频时的默认采集尺寸和编码参数。
  defaultVideoProfile?: RtcVideoProfile
  audioFrameSink?: RtcAudioFrameSink
}

export interface RtcAgoraCredential {
  provider: 'a'
  appId: string
  // 安全模式由宿主服务端签发，须匹配频道和 UID；仅允许 App ID 加入的调试项目可传空字符串。
  // 生产 Token 属于敏感凭据，不应写入日志或提交至源码仓库。
  token: string
}

// TRTC 使用字符串房间号 strRoomId；channelId 即服务端签名所对应的字符串房间号。
// scene 由业务服务端确定，须与同房间客户端保持一致。
export const TRTC_LIVE: 'live' = 'live'
export const TRTC_VOICE_CHAT_ROOM: 'voice-chat-room' = 'voice-chat-room'
export interface RtcTrtcCredential {
  provider: 't'
  sdkAppId: number
  userSig: string
  scene: 'live' | 'voice-chat-room'
  privateMapKey?: string
}

export interface RtcZegoCredential {
  provider: 'z'
  appId: number
  // 由业务服务端签发，须匹配本次 AppID、用户身份及所需权限；创建引擎时不使用 AppSign。
  token: string
}

export type RtcCredential = RtcAgoraCredential | RtcTrtcCredential | RtcZegoCredential

interface RtcJoinRequestBase {
  // 厂商侧频道标识，不一定等于宿主展示的房间号。
  channelId: string
  // 公共接口用字符串表达；Agora 要求数值 UID，TRTC 和 ZEGO 使用字符串 UID。
  userId: string
  role: RtcRole
  mediaMode: RtcMediaMode
  // 本地麦克风采集开关；观众接收声音不需要开启本地采集。
  localAudioEnabled: boolean
  // 发送本地视频需同时选择 video 模式，并在 options 中提供 videoInputHost。
  localVideoEnabled: boolean
  // 在入房时应用远端静音，避免先出声、再由 joined 回调补静音。
  remoteAudioPlaybackMuted?: boolean
  videoProfile?: RtcVideoProfile
}

// 厂商与凭据在编译期配对；运行时仍校验来自服务端或动态数据的请求。
export interface RtcAgoraJoinRequest extends RtcJoinRequestBase {
  provider: 'a'
  credential: RtcAgoraCredential
}

export interface RtcTrtcJoinRequest extends RtcJoinRequestBase {
  provider: 't'
  credential: RtcTrtcCredential
}

export interface RtcZegoJoinRequest extends RtcJoinRequestBase {
  provider: 'z'
  credential: RtcZegoCredential
  // 主播必填，使用服务端分配的主流 ID；观众若稍后切主播，也须在 prepare 前提供。
  // prepare 后该值绑定当前引擎准备结果，不能通过更换请求对象临时切换发布身份。
  publishStreamId?: string
}

export type RtcJoinRequest = RtcAgoraJoinRequest | RtcTrtcJoinRequest | RtcZegoJoinRequest

export interface RtcEvent {
  type: 'joined' | 'join-failed' | 'left' | 'remote-user-joined' | 'remote-user-left' |
    'remote-video-available' | 'data-message' | 'connection-state' | 'role-changed' | 'error'
  // 标识一次 prepare/submitJoin 周期，不是业务房间号；同一会话对象重新入房会生成新值。
  sessionId: string
  userId?: string
  // 仅 remote-video-available 使用；false 表示远端已停止发布主路视频。
  available?: boolean
  // data-message 原始数据；SEI、歌词等业务协议由宿主解码。
  payload?: Uint8Array
  // connection-state 的统一连接状态；不是会话状态，也不代表已入房或已离房。
  state?: RtcConnectionState
  // role-changed 是已确认角色；role-change-failed 的 error 事件中是本次失败的目标角色。
  role?: RtcRole
  error?: RtcError
}

export interface RtcSubscription {
  // 只取消此订阅，可重复调用；不会退出频道或释放会话。
  dispose(): void
}

export interface RtcEventListener {
  onEvent(event: RtcEvent): void
}

// 将普通回调包装为明确的 ArkTS 接口实现，便于页面订阅统一事件。
export class RtcEventCallbackListener implements RtcEventListener {
  private callback: (event: RtcEvent) => void

  constructor(callback: (event: RtcEvent) => void) {
    this.callback = callback
  }

  onEvent(event: RtcEvent): void {
    this.callback(event)
  }
}
