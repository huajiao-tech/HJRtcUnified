import { Constants, VideoCanvas } from '@shengwang/rtc-full'
import { AgoraAudioLevelSample, AgoraService, agoraService } from './AgoraService'
import { RTC_AGORA, RtcAudioLevel, RtcAudioLevelSample, RtcCapability, RtcConnectionState,
  RtcError, RtcJoinRequest, RtcRole, RtcResult, RtcSessionOptions, RtcVideoProfile } from '../../api/RtcTypes'
import { RtcProviderAdapter, RtcProviderEvents } from '../RtcProviderAdapter'

// 将统一角色、用户标识和事件映射到 Agora；具体 SDK/原生资源操作集中在 AgoraService。
export class AgoraRtcAdapter implements RtcProviderAdapter {
  private service: AgoraService
  private initToken: number = 0
  private initPromise?: Promise<boolean>
  private events: RtcProviderEvents
  private options?: RtcSessionOptions
  private videoProfile?: RtcVideoProfile
  private preparedAppId: string = ''
  private preparedChannel: string = ''
  private remoteViews: Map<string, string> = new Map()
  private localView: string = ''

  isValidUserId(userId: string): boolean {
    const uid = Number(userId)
    return !!userId.trim() && Number.isInteger(uid) && uid > 0 && uid <= 0xffffffff
  }

  validate(request: RtcJoinRequest, options: RtcSessionOptions): RtcError | undefined {
    // 调试项目可仅用 App ID 鉴权；安全模式的非空 Token 由声网服务端校验。
    if (request.credential.provider !== RTC_AGORA || !request.credential.appId.trim() ||
      !this.isValidUserId(request.userId)) {
      return { code: 'invalid-request', retryable: false }
    }
    if (request.localVideoEnabled && !options.videoInputHost) {
      return { code: 'unsupported-capability', retryable: false }
    }
    return undefined
  }

  matchesPrepared(request: RtcJoinRequest): boolean {
    // 已初始化引擎绑定 appId，不能在同一次 prepare 后换应用身份入房。
    return request.credential.provider === RTC_AGORA && request.credential.appId === this.preparedAppId
  }

  private operationResult(ok: boolean): RtcResult {
    return ok ? { ok: true } : { ok: false, error: { code: 'operation-failed', retryable: false } }
  }

  constructor(events: RtcProviderEvents, useSharedService: boolean = false) {
    this.events = events
    this.service = useSharedService ? agoraService : new AgoraService()
  }

  async init(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean> {
    const credential = request.credential
    if (credential.provider !== RTC_AGORA) return false
    // 先安装事件转发再初始化，确保初始化过程中的错误也能回到统一会话。
    this.options = options
    this.preparedAppId = credential.appId
    this.preparedChannel = request.channelId
    this.service.onLeaveChannel = undefined
    this.service.onSongLyricProgress = undefined
    this.service.onJoinChannelSuccess = (): void => this.events.joined()
    this.service.onUserJoined = (uid: number): void => this.events.remoteUserJoined(uid.toString())
    this.service.onUserOffline = (uid: number): void => this.events.remoteUserLeft(uid.toString())
    this.service.onRemoteVideoAvailable = (uid: number, available: boolean): void =>
      this.events.remoteVideoAvailable(uid.toString(), available)
    this.service.onStreamMessage = (uid: number, data: Uint8Array): void =>
      this.events.dataMessage(uid.toString(), data)
    // 元数据回调没有发送者 UID，空字符串表示未知；业务可自行从 payload 中解析。
    this.service.onMetadataReceived = (data: Uint8Array): void =>
      this.events.dataMessage('', data)
    this.service.onConnectionStateChanged = (state: number, reason: number): void => {
      let connectionState: RtcConnectionState = 'unknown'
      if (state === Constants.ConnectionState.DISCONNECTED) connectionState = 'disconnected'
      else if (state === Constants.ConnectionState.CONNECTING) connectionState = 'connecting'
      else if (state === Constants.ConnectionState.CONNECTED) connectionState = 'connected'
      else if (state === Constants.ConnectionState.RECONNECTING) connectionState = 'reconnecting'
      else if (state === Constants.ConnectionState.FAILED) connectionState = 'failed'
      this.events.connectionState(connectionState)
      if (reason === Constants.ConnectionChangedReason.JOIN_FAILED) {
        this.events.failure('join-failed')
      } else if (state === Constants.ConnectionState.FAILED ||
        reason === Constants.ConnectionChangedReason.INVALID_APP_ID ||
        reason === Constants.ConnectionChangedReason.INVALID_TOKEN ||
        reason === Constants.ConnectionChangedReason.TOKEN_EXPIRED ||
        reason === Constants.ConnectionChangedReason.BANNED_BY_SERVER ||
        reason === Constants.ConnectionChangedReason.REJECTED_BY_SERVER) {
        this.events.failure('connection-failed')
      }
    }
    this.service.onSdkError = (): void => this.events.failure('connection-failed')
    this.service.onVideoWindowError = (): void => this.events.failure('video-input-failed')
    this.initPromise = this.service.initWithHost(options.context, credential.appId,
      options.videoInputHost, options.audioFrameSink)
    // init 返回前就记录资源归属；即使初始化中途失败，也要按此 token 销毁已创建的部分。
    this.initToken = this.service.currentInitToken
    return await this.initPromise
  }

  join(request: RtcJoinRequest): boolean {
    const credential = request.credential
    if (credential.provider !== RTC_AGORA) return false
    this.videoProfile = request.videoProfile
    if (request.remoteAudioPlaybackMuted !== undefined) {
      if (!this.service.muteRemoteAudioPlayback(request.remoteAudioPlaybackMuted)) return false
    }
    const videoSending = request.mediaMode === 'video' && request.localVideoEnabled
    if (videoSending && request.videoProfile) {
      const profile = request.videoProfile
      this.service.videoConfigEngineEx(profile.width, profile.height, profile.frameRate, profile.bitrate, '')
    } else {
      this.service.AudioConfigEngineEx()
    }
    if (!this.service.setRtcRole(request.role === 'broadcaster')) return false
    if (videoSending) {
      const accepted = this.service.joinChannelWithVideo(credential.token, request.channelId, Number(request.userId))
      const audioAccepted = this.service.enableLocalAudio(request.localAudioEnabled)
      return accepted && audioAccepted
    }
    const role = request.role === 'broadcaster' ? Constants.ClientRole.BROADCASTER : Constants.ClientRole.AUDIENCE
    return this.service.joinChannelWithAudio(credential.token, request.channelId, Number(request.userId), role,
      !request.localAudioEnabled)
  }

  async release(): Promise<void> {
    // 初始化可能仍在创建原生资源，必须等其结束后再按本次 initToken 清理。
    try { await this.initPromise } catch (_error) {
      // 初始化失败不代表没有分配资源，仍继续释放本适配器持有的引擎。
    }
    if (this.initToken > 0) await this.service.destroy(this.initToken)
    this.initToken = 0
    this.remoteViews.clear()
    this.localView = ''
    this.videoProfile = undefined
  }

  supports(capability: RtcCapability): boolean {
    if (capability === 'remote-stream-mapping') return false
    if (capability === 'video-send' || capability === 'local-video') {
      return this.options?.videoInputHost !== undefined
    }
    if (capability === 'pcm-frames') return this.service.hasAudioFrameSink()
    return capability === 'audio' || capability === 'remote-video' || capability === 'remote-audio-mute' ||
      capability === 'remote-audio-subscription' || capability === 'audio-levels' ||
      capability === 'data-message' || capability === 'spectrum'
  }

  setRole(role: RtcRole): RtcResult {
    return this.operationResult(this.service.setRtcRole(role === 'broadcaster'))
  }

  setLocalAudioEnabled(enabled: boolean): RtcResult {
    return this.operationResult(this.service.enableLocalAudio(enabled))
  }

  setLocalVideoEnabled(enabled: boolean): RtcResult {
    if (enabled && !this.options?.videoInputHost) {
      return { ok: false, error: { code: 'unsupported-capability', retryable: false } }
    }
    return this.operationResult(enabled ?
      this.service.startLocalVideo(this.videoProfile ?? this.options?.defaultVideoProfile) :
      this.service.stopLocalVideo())
  }

  setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult {
    return this.operationResult(userId === undefined ? this.service.muteRemoteAudioPlayback(muted) :
      this.service.muteRemoteAudioPlaybackByUid(userId, muted))
  }

  setRemoteAudioSubscription(userIds?: string[]): RtcResult {
    // Agora UID 仅支持 uint32；跨厂商的订阅列表可能含 TRTC 可识别的其他字符串 UID。
    const uids = userIds?.filter((userId: string): boolean => this.isValidUserId(userId))
      .map((userId: string): number => Number(userId))
    return this.operationResult(this.service.setRoomAudioPolicy(this.initToken, this.preparedChannel, uids))
  }

  subscribeAudioLevels(owner: string, callback: (sample: RtcAudioLevelSample) => void): () => void {
    return this.service.subscribeAudioLevels(owner, (sample: AgoraAudioLevelSample): void => {
      const levels: RtcAudioLevel[] = sample.levels.map((level): RtcAudioLevel => ({
        userId: level.uid.toString(), level: Math.round(level.volume * 100 / 255)
      }))
      callback({ channelId: sample.channel, sampledAtEpochMs: sample.sampledAtEpochMs, levels: levels })
    })
  }

  subscribeSpectrum(owner: string, userId: string,
    callback: (bands: number[], timestamp: number) => void): () => void {
    return this.service.subscribeAudioWave(owner, userId, callback)
  }

  spectrumNow(): number {
    return this.service.audioWaveNow()
  }

  bindRemoteVideo(viewId: string, userId: string): boolean {
    const canvas = new VideoCanvas(viewId)
    canvas.uid = Number(userId)
    canvas.renderMode = VideoCanvas.RENDER_MODE_HIDDEN
    const ok = this.service.setupRemoteVideo(canvas)
    if (ok) this.remoteViews.set(Number(userId).toString(), viewId)
    return ok
  }

  bindLocalVideo(viewId: string): boolean {
    // 本地画面来自宿主的自定义视频输入，不使用 Agora 内置摄像头采集。
    if (!this.options?.videoInputHost) return false
    const canvas = new VideoCanvas(viewId)
    canvas.sourceType = Constants.VideoSourceType.CUSTOM
    // 仅镜像本地预览；发布给远端的帧保持正向。
    canvas.mirrorMode = this.options?.localPreviewMirrored ?
      VideoCanvas.VIDEO_MIRROR_MODE_ENABLED : VideoCanvas.VIDEO_MIRROR_MODE_DISABLED
    const ok = this.service.setupLocalVideo(canvas)
    if (ok) this.localView = viewId
    return ok
  }

  unbindRemoteVideo(viewId: string, userId: string): boolean {
    const key = Number(userId).toString()
    // 同一用户的旧组件可能晚于新组件销毁；只有仍持有当前绑定的窗口才能解绑。
    if (this.remoteViews.get(key) !== viewId) return true
    const canvas = new VideoCanvas('')
    canvas.uid = Number(userId)
    const ok = this.service.setupRemoteVideo(canvas)
    if (ok) this.remoteViews.delete(key)
    return ok
  }

  unbindLocalVideo(viewId: string): boolean {
    if (this.localView !== viewId) return true
    const canvas = new VideoCanvas('')
    canvas.sourceType = Constants.VideoSourceType.CUSTOM
    const ok = this.service.setupLocalVideo(canvas)
    if (ok) this.localView = ''
    return ok
  }

  videoLibraryName(): string {
    return Constants.AGORA_LIB_NAME
  }

  localVideoRenderMode(): 'sdk' | 'frame' { return 'sdk' }
}
