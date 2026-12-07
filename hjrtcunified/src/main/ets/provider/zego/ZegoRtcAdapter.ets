import { common } from '@kit.AbilityKit'
import ZegoExpressEngine, {
  ZegoAudioChannel, ZegoAudioFrameParam, ZegoAudioSampleRate, ZegoCustomVideoCaptureConfig,
  ZegoDeviceExceptionType, ZegoDeviceType, ZegoEngineProfile, ZegoPlayerConfig, ZegoPlayerMediaEvent, ZegoPlayerState, ZegoPublishChannel, ZegoPublisherConfig,
  ZegoPublisherState, ZegoRemoteDeviceState, ZegoRoomConfig, ZegoRoomLoginResult, ZegoRoomLogoutResult, ZegoRoomStateChangedReason,
  ZegoScenario, ZegoSEIConfig, ZegoSEIType, ZegoSoundLevelConfig, ZegoStream, ZegoStreamResourceMode,
  ZegoUpdateType, ZegoUser, ZegoVideoBufferType, ZegoVideoConfig, ZegoVideoSourceType, ZegoView, ZegoViewMode
} from '@zego/zego-express-engine'
import { RtcVideoFrameBridge } from 'librtc_video_bridge.so'
import { ZegoVideoSender } from 'libhj_rtc_zego_bridge.so'
import {
  RTC_ZEGO, RtcAudioFrameSink, RtcAudioLevel, RtcAudioLevelSample, RtcCapability, RtcError,
  RtcErrorCode, RtcJoinRequest, RtcRemoteStream, RtcResult, RtcRole, RtcSessionOptions,
  RtcVideoInputHost, RtcVideoProfile
} from '../../api/RtcTypes'
import { RtcProviderAdapter, RtcProviderEvents } from '../RtcProviderAdapter'

function result(code?: RtcErrorCode): RtcResult {
  return code ? { ok: false, error: { code: code, retryable: code === 'operation-failed' } } : { ok: true }
}

/**
 * 将 ZEGO 的房间、推拉流及采集回调转换为统一会话事件。
 * 此处持有 SDK 单例和媒体资源，RtcSession 负责全局会话占用及清理失败后的重试。
 * 业务身份和流 ID 由宿主提供；SEI 载荷保持原始字节格式，由宿主解析。
 */
export class ZegoRtcAdapter implements RtcProviderAdapter {
  private events: RtcProviderEvents
  private engine?: ZegoExpressEngine
  private initializing?: Promise<boolean>
  private exiting: boolean = false
  private loginSubmitted: boolean = false
  // 房间登录和媒体推流是两个阶段；主播必须等推流确认后才能向统一层报告 joined。
  private roomReady: boolean = false
  private joined: boolean = false
  // 终止离房或登录失败后忽略旧回调；暂时重连保持该标记为 false，以允许原会话恢复。
  private terminal: boolean = false
  private appId: number = 0
  private channelId: string = ''
  private userId: string = ''
  private publishStreamId: string = ''
  private currentRole: RtcRole = 'audience'
  // 目标角色与已确认角色分开保存，SDK 回调确认前不能把控制请求当成切换完成。
  private pendingRole?: RtcRole
  private roleFailed: boolean = false
  private roleTimer?: number
  private publishing: boolean = false
  // 请求已提交与推流成功分开记录，退出时尚未确认成功的推流请求也需要停止。
  private publisherSubmitted: boolean = false
  private publicationTask?: Promise<void>
  // off 使用注册时的同一回调引用，统一在销毁前解绑，避免遗留闭包继续持有旧会话。
  private eventStops: Array<() => void> = []
  private audioWanted: boolean = false
  private audioFrameSink?: RtcAudioFrameSink
  private observingAudio: boolean = false
  private videoHost?: RtcVideoInputHost
  private videoProfile?: RtcVideoProfile
  private videoWanted: boolean = false
  private videoActive: boolean = false
  // 每次重建/关闭视频输入都换代，迟到的 Surface、帧和发送结果不能影响新一轮采集。
  private videoGeneration: number = 0
  private videoTask?: Promise<void>
  private frameBridge?: RtcVideoFrameBridge
  private sender?: ZegoVideoSender
  // 创建对象后即保留 close 责任；只有 open 成功才能控制发送，避免部分初始化阻塞整个会话释放。
  private senderOpened: boolean = false
  private surfaceId: string = ''
  private surfaceAttached: boolean = false
  private cancelVideoOpen?: () => void
  private firstFrameTimer?: number
  private firstFrameConfirmed: boolean = false
  private localView: string = ''
  private discovered: Map<string, string> = new Map() // 同房间发现结果：流 ID -> SDK 用户 ID。
  // undefined 使用房间发现；显式数组使用业务主流快照，空数组表示不接收任何主流。
  private explicitStreams?: RtcRemoteStream[]
  private selected: Map<string, string> = new Map() // 最终身份映射：统一用户 ID -> 唯一主流 ID。
  // 记录本适配器尚未停止的拉流请求；SDK 实际是否有视频由首帧、媒体事件和播放状态判断。
  private playing: Set<string> = new Set()
  private views: Map<string, string> = new Map()
  // 画面卸载和暂时停推仍保留视频需求，否则重推时会因不收视频而无法发现恢复。
  // 用户离房或业务快照撤销该用户时清除，后台监测的播放优先级低于音频订阅。
  private videoRequestedUsers: Set<string> = new Set()
  private remoteVideoStates: Map<string, boolean> = new Map()
  private allMuted: boolean = false
  private mutedUsers: Set<string> = new Set()
  private allowedUsers?: Set<string>
  private audioObservers: Map<string, (sample: RtcAudioLevelSample) => void> = new Map()
  private levels: Map<string, number> = new Map()
  private spectrumCallback?: (bands: number[], timestamp: number) => void
  private spectrumUserId: string = ''
  private spectrumOwner: string = ''

  constructor(events: RtcProviderEvents) { this.events = events }

  isValidUserId(userId: string): boolean { return /^[A-Za-z0-9_]{1,64}$/.test(userId) }
  private validStream(streamId: string): boolean { return /^[A-Za-z0-9_-]{1,256}$/.test(streamId) }
  private validProfile(profile: RtcVideoProfile): boolean {
    // 输入固定为 I420，尺寸与原生帧桥的限制保持一致，避免进入采集后才发现格式不兼容。
    return Number.isInteger(profile.width) && Number.isInteger(profile.height) &&
      profile.width >= 2 && profile.height >= 2 && profile.width <= 1920 && profile.height <= 1920 &&
      profile.width % 2 === 0 && profile.height % 2 === 0 && Number.isInteger(profile.frameRate) &&
      profile.frameRate >= 1 && profile.frameRate <= 60 && Number.isFinite(profile.bitrate) && profile.bitrate > 0
  }
  validate(request: RtcJoinRequest, options: RtcSessionOptions): RtcError | undefined {
    if (request.provider !== RTC_ZEGO || request.credential.provider !== RTC_ZEGO ||
      !Number.isInteger(request.credential.appId) || request.credential.appId <= 0 ||
      request.credential.appId > 0xffffffff || !request.credential.token.trim() ||
      !this.isValidUserId(request.userId) || !/^[A-Za-z0-9~!@#$%^&*()_+=`;',.<>-]{1,127}$/.test(request.channelId) ||
      (request.publishStreamId !== undefined && !this.validStream(request.publishStreamId)) ||
      (request.role === 'broadcaster' && !request.publishStreamId) ||
      (request.role === 'audience' && (request.localAudioEnabled || request.localVideoEnabled))) {
      return { code: 'invalid-request', retryable: false }
    }
    const profile = request.videoProfile ?? options.defaultVideoProfile
    if ((profile && !this.validProfile(profile)) ||
      (request.localVideoEnabled && (!options.videoInputHost || !profile))) {
      return { code: 'unsupported-capability', retryable: false }
    }
    return undefined
  }
  matchesPrepared(request: RtcJoinRequest): boolean {
    return request.provider === RTC_ZEGO && request.credential.appId === this.appId &&
      (request.publishStreamId ?? '') === this.publishStreamId &&
      request.localVideoEnabled === this.videoWanted &&
      (!request.videoProfile || (!!this.videoProfile && request.videoProfile.width === this.videoProfile.width &&
        request.videoProfile.height === this.videoProfile.height && request.videoProfile.frameRate === this.videoProfile.frameRate &&
        request.videoProfile.bitrate === this.videoProfile.bitrate))
  }
  init(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean> {
    // 初始化可能与退出并发；保留任务，让 release 等待部分引擎创建结束后再释放。
    this.initializing = this.initCore(options, request)
    return this.initializing
  }
  private async initCore(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean> {
    if (request.provider !== RTC_ZEGO) return false
    this.appId = request.credential.appId
    this.channelId = request.channelId
    this.userId = request.userId
    this.publishStreamId = request.publishStreamId ?? ''
    this.videoWanted = request.localVideoEnabled
    this.videoHost = options.videoInputHost
    this.videoProfile = request.videoProfile ?? options.defaultVideoProfile
    this.audioFrameSink = options.audioFrameSink?.shouldCapture?.() === false ? undefined : options.audioFrameSink
    const context = options.context as common.Context
    let engine: ZegoExpressEngine | null = null
    try {
      // 鉴权使用 loginRoom 的用户 Token；这里不下发 AppSign，回调依赖应用级 Context。
      engine = await ZegoExpressEngine.createEngine(
        new ZegoEngineProfile(this.appId, '', ZegoScenario.General, context.getApplicationContext()))
    } catch (_error) {
      // 创建失败也可能留下部分单例，仍记录资源归属，交给 release 统一清理。
      this.engine = ZegoExpressEngine.getInstance() ?? undefined
      throw new Error('ZEGO engine creation failed')
    }
    if (!engine) return false
    this.engine = engine
    this.registerEvents(engine)
    // SDK 的默认采集开关是开启的，先关闭硬件，观众/闭麦入房不占用麦克风与摄像头。
    engine.enableAudioCaptureDevice(false)
    engine.enableCamera(false)
    engine.mutePublishStreamVideo(true, ZegoPublishChannel.Main)
    const sei = new ZegoSEIConfig()
    sei.type = ZegoSEIType.UserUnregister
    engine.setSEIConfig(sei)
    if (this.videoHost && this.videoProfile) {
      const sender = new ZegoVideoSender()
      this.sender = sender
      sender.open((code: number, generation: number): void => {
        if (generation !== this.videoGeneration || !this.videoActive || this.exiting) return
        this.clearFirstFrameTimer()
        if (code === 0) this.firstFrameConfirmed = true
        else {
          this.videoActive = false
          this.events.failure('video-input-failed')
        }
      })
      this.senderOpened = true
      const capture = new ZegoCustomVideoCaptureConfig()
      capture.bufferType = ZegoVideoBufferType.RawData
      // 自定义采集类型须在推拉流前确定；提前配置后，音频入房也能在原会话中再开视频。
      engine.enableCustomVideoCapture(true, capture, ZegoPublishChannel.Main)
      if (engine.setVideoSource(ZegoVideoSourceType.Custom, ZegoPublishChannel.Main) !== 0) {
        throw new Error('ZEGO custom video source rejected')
      }
    } else {
      if (engine.setVideoSource(ZegoVideoSourceType.None, ZegoPublishChannel.Main) !== 0) {
        throw new Error('ZEGO video source rejected')
      }
    }
    const levels = new ZegoSoundLevelConfig()
    levels.millisecond = 200
    engine.startSoundLevelMonitor(levels)
    return true
  }

  private registerEvents(engine: ZegoExpressEngine): void {
    // 退出或收到终止状态后，SDK 的迟到通知只属于旧引擎，不能再次触发入房或媒体恢复。
    const current = (): boolean => this.engine === engine && !this.exiting && !this.terminal
    const room = (roomId: string, reason: ZegoRoomStateChangedReason, errorCode: number, _extra: string): void => {
      if (!current() || roomId !== this.channelId) return
      if (reason === ZegoRoomStateChangedReason.Logined) this.loginSucceeded()
      else if (reason === ZegoRoomStateChangedReason.Reconnected) {
        // SDK 会自行重连；这里只恢复连接状态和订阅，不重发 joined 或重新创建引擎。
        this.events.connectionState('connected')
        try { this.reconcileStreams() } catch (_error) { this.events.failure('operation-failed') }
      } else if (reason === ZegoRoomStateChangedReason.Logining) this.events.connectionState('connecting')
      else if (reason === ZegoRoomStateChangedReason.Reconnecting) this.events.connectionState('reconnecting')
      else if (reason === ZegoRoomStateChangedReason.LoginFailed) {
        this.terminal = true
        this.events.failure('join-failed')
      }
      else if (reason === ZegoRoomStateChangedReason.ReconnectFailed || reason === ZegoRoomStateChangedReason.KickOut ||
        reason === ZegoRoomStateChangedReason.Logout) {
        this.terminal = true
        this.roomReady = false
        if (reason === ZegoRoomStateChangedReason.KickOut || reason === ZegoRoomStateChangedReason.Logout) {
          this.loginSubmitted = false
        }
        this.events.connectionState('disconnected')
        this.events.failure('connection-failed')
        if (this.joined) this.events.left()
      }
    }
    engine.on('onRoomStateChanged', room)
    this.eventStops.push((): void => engine.off('onRoomStateChanged', room))
    const publisher = (streamId: string, state: ZegoPublisherState, code: number, _extra: string): void => {
      if (!current() || streamId !== this.publishStreamId) return
      if (this.roleFailed) {
        if (state === ZegoPublisherState.Publishing) engine.stopPublishingStream(ZegoPublishChannel.Main)
        return
      }
      if (state === ZegoPublisherState.Publishing) {
        this.publishing = true
        if (this.videoActive) this.startFirstFrameTimer(this.videoGeneration)
        if (this.pendingRole === 'broadcaster') this.finishRole('broadcaster')
        else if (this.currentRole === 'broadcaster') this.notifyJoined()
      } else if (state === ZegoPublisherState.NoPublish) {
        const wasSubmitted = this.publisherSubmitted
        this.publishing = false
        this.publisherSubmitted = false
        if (this.pendingRole === 'audience' && code === 0) this.finishRole('audience')
        else if (code !== 0 || (wasSubmitted && this.currentRole === 'broadcaster')) {
          if (this.pendingRole) this.failRole()
          else this.events.failure(this.joined ? 'connection-failed' : 'join-failed')
        }
      }
    }
    engine.on('onPublisherStateUpdate', publisher)
    this.eventStops.push((): void => engine.off('onPublisherStateUpdate', publisher))
    // 房间成员事件使用 SDK 用户 ID；流相关事件则按 selected 关联到宿主提供的统一用户 ID。
    const users = (roomId: string, update: ZegoUpdateType, list: ZegoUser[]): void => {
      if (!current() || roomId !== this.channelId) return
      list.forEach((user: ZegoUser): void => {
        if (user.userID === this.userId) return
        if (update === ZegoUpdateType.Add) this.events.remoteUserJoined(user.userID)
        else {
          // 房间通知只撤销自动发现模式的监测；业务映射可跨房间，须由业务快照撤销。
          if (this.explicitStreams === undefined) this.videoRequestedUsers.delete(user.userID)
          this.events.remoteUserLeft(user.userID)
        }
      })
    }
    engine.on('onRoomUserUpdate', users)
    this.eventStops.push((): void => engine.off('onRoomUserUpdate', users))
    const streams = (roomId: string, update: ZegoUpdateType, list: ZegoStream[], _extra: string): void => {
      if (!current() || roomId !== this.channelId) return
      list.forEach((stream: ZegoStream): void => {
        if (stream.user.userID === this.userId) return
        if (update === ZegoUpdateType.Add) this.discovered.set(stream.streamID, stream.user.userID)
        else this.discovered.delete(stream.streamID)
      })
      try { this.reconcileStreams() } catch (_error) { this.events.failure('operation-failed') }
    }
    engine.on('onRoomStreamUpdate', streams)
    this.eventStops.push((): void => engine.off('onRoomStreamUpdate', streams))
    const camera = (streamId: string, state: ZegoRemoteDeviceState): void => {
      if (current() && state !== ZegoRemoteDeviceState.NotSupport) {
        this.updateRemoteVideo(streamId, state === ZegoRemoteDeviceState.Open)
      }
    }
    engine.on('onRemoteCameraStateUpdate', camera)
    this.eventStops.push((): void => engine.off('onRemoteCameraStateUpdate', camera))
    // 自定义采集没有远端摄像头状态通知，需结合视频首帧及中断/恢复事件维护画面状态。
    const videoFirstFrame = (streamId: string): void => {
      if (current()) this.updateRemoteVideo(streamId, true)
    }
    engine.on('onPlayerRecvVideoFirstFrame', videoFirstFrame)
    this.eventStops.push((): void => engine.off('onPlayerRecvVideoFirstFrame', videoFirstFrame))
    const media = (streamId: string, event: ZegoPlayerMediaEvent): void => {
      if (!current()) return
      if (event === ZegoPlayerMediaEvent.VideoBreakOccur) this.updateRemoteVideo(streamId, false)
      else if (event === ZegoPlayerMediaEvent.VideoBreakResume) this.updateRemoteVideo(streamId, true)
    }
    engine.on('onPlayerMediaEvent', media)
    this.eventStops.push((): void => engine.off('onPlayerMediaEvent', media))
    const player = (streamId: string, state: ZegoPlayerState, code: number, _extra: string): void => {
      if (!current() || !this.playing.has(streamId)) return
      if (state === ZegoPlayerState.NoPlay) {
        // 停止拉流不一定先通知视频中断/流删除，须撤销旧画面状态，恢复仍由实际视频事件确认。
        this.updateRemoteVideo(streamId, false)
        if (code !== 0) this.events.failure('operation-failed')
      }
    }
    engine.on('onPlayerStateUpdate', player)
    this.eventStops.push((): void => engine.off('onPlayerStateUpdate', player))
    // SEI 依赖 SDK 的视频收流路径；未请求视频的纯音频订阅不保证收到视频 SEI。
    const sei = (streamId: string, data: ArrayBuffer): void => {
      if (!current() || !this.playing.has(streamId)) return
      const user = this.userForStream(streamId)
      // 仅交付当前选中且已提交播放的主流；复制 SDK 缓冲区，载荷由宿主解析。
      if (user) this.events.dataMessage(user, new Uint8Array(data).slice())
    }
    engine.on('onPlayerRecvSEI', sei)
    this.eventStops.push((): void => engine.off('onPlayerRecvSEI', sei))
    const localLevel = (level: number): void => {
      if (!current() || !this.joined) return
      this.levels.set(this.userId, this.audioWanted && this.currentRole === 'broadcaster' ? this.normalLevel(level) : 0)
      this.emitLevels()
    }
    engine.on('onCapturedSoundLevelUpdate', localLevel)
    this.eventStops.push((): void => engine.off('onCapturedSoundLevelUpdate', localLevel))
    const remoteLevels = (data: Object): void => {
      if (!current() || !this.joined) return
      const values = data as Record<string, number>
      // 清除本次回调中缺失的远端音量，避免停声或断流后继续显示过期样本。
      this.selected.forEach((_stream: string, user: string): void => { this.levels.delete(user) })
      Object.keys(values).forEach((stream: string): void => {
        const user = this.userForStream(stream)
        if (user && this.playing.has(stream) && !this.shouldMute(user)) this.levels.set(user, this.normalLevel(values[stream]))
      })
      this.emitLevels()
    }
    engine.on('onRemoteSoundLevelUpdate', remoteLevels)
    this.eventStops.push((): void => engine.off('onRemoteSoundLevelUpdate', remoteLevels))
    const localSpectrum = (bands: number[]): void => {
      if (current() && this.spectrumUserId === this.userId && this.audioWanted &&
        this.currentRole === 'broadcaster') this.emitSpectrum(bands)
    }
    engine.on('onCapturedAudioSpectrumUpdate', localSpectrum)
    this.eventStops.push((): void => engine.off('onCapturedAudioSpectrumUpdate', localSpectrum))
    const remoteSpectrum = (data: Object): void => {
      if (!current()) return
      const stream = this.selected.get(this.spectrumUserId)
      const values = data as Record<string, number[]>
      if (stream && this.playing.has(stream) && !this.shouldMute(this.spectrumUserId) && values[stream]) {
        this.emitSpectrum(values[stream])
      }
    }
    engine.on('onRemoteAudioSpectrumUpdate', remoteSpectrum)
    this.eventStops.push((): void => engine.off('onRemoteAudioSpectrumUpdate', remoteSpectrum))
    const pcm = (data: ArrayBuffer, param: ZegoAudioFrameParam): void => {
      if (current() && this.joined && this.observingAudio && this.audioWanted && this.currentRole === 'broadcaster') {
        // 复制 SDK 可复用的采集缓冲区，按实际回调格式交付，宿主可在回调结束后继续消费。
        try { this.audioFrameSink?.onFrame(data.slice(0), param.sampleRate, param.channel) } catch (_error) {}
      }
    }
    engine.on('onCapturedAudioData', pcm)
    this.eventStops.push((): void => engine.off('onCapturedAudioData', pcm))
    const deviceError = (_exception: ZegoDeviceExceptionType, device: ZegoDeviceType, _id: string): void => {
      if (!current()) return
      if (device === ZegoDeviceType.Microphone || device === ZegoDeviceType.AudioDevice ||
        device === ZegoDeviceType.AudioSession) {
        if (!this.audioWanted) return
        this.audioWanted = false
        try { this.applyAudio() } catch (_error) {}
        this.events.failure('audio-input-failed')
      } else if (device === ZegoDeviceType.Camera && this.videoWanted) {
        this.videoActive = false
        try { if (this.senderOpened) this.sender?.setEnabled(false, this.videoGeneration) } catch (_error) {}
        this.events.failure('video-input-failed')
      } else if (device === ZegoDeviceType.Speaker) this.events.failure('operation-failed')
    }
    engine.on('onLocalDeviceExceptionOccurred', deviceError)
    this.eventStops.push((): void => engine.off('onLocalDeviceExceptionOccurred', deviceError))
    const debugError = (code: number, method: string, _info: string): void => {
      if (!current() || code === 0) return
      // SDK 诊断可能包含凭据或业务身份，只上报统一错误码，不输出原始 info。
      const name = method.toLowerCase()
      if (name.indexOf('publishing') >= 0 && this.pendingRole) this.failRole()
      else if (name.indexOf('audio') >= 0 || name.indexOf('microphone') >= 0) this.events.failure('audio-input-failed')
      else if (name.indexOf('video') >= 0 || name.indexOf('camera') >= 0) this.events.failure('video-input-failed')
      else this.events.failure(this.joined ? 'operation-failed' : 'join-failed')
    }
    engine.on('onDebugError', debugError)
    this.eventStops.push((): void => engine.off('onDebugError', debugError))
  }

  join(request: RtcJoinRequest): boolean {
    const engine = this.engine
    if (!engine || request.provider !== RTC_ZEGO) return false
    this.currentRole = request.role
    this.audioWanted = request.localAudioEnabled
    this.allMuted = request.remoteAudioPlaybackMuted === true
    // SDK 全局静音会覆盖单流开关；保持全局开关关闭，由统一策略逐流合并静音与订阅名单。
    engine.muteAllPlayStreamAudio(false)
    const user = new ZegoUser()
    user.userID = this.userId
    user.userName = this.userId
    const config = new ZegoRoomConfig()
    config.token = request.credential.token
    config.isUserStatusNotify = true
    this.loginSubmitted = true
    engine.loginRoom(this.channelId, user, config).then((login: ZegoRoomLoginResult): void => {
      if (this.exiting || this.terminal || this.engine !== engine) return
      if (login.errorCode !== 0) this.events.failure('join-failed')
      else this.loginSucceeded()
    }).catch((): void => { if (!this.exiting && this.engine === engine) this.events.failure('join-failed') })
    return true
  }
  private loginSucceeded(): void {
    // loginRoom 的 Promise 和房间登录事件都可能到达，只启动一次订阅和推流流程。
    if (this.roomReady || this.exiting || this.terminal) return
    this.roomReady = true
    this.events.connectionState('connected')
    try { this.reconcileStreams() } catch (_error) { this.events.failure('join-failed'); return }
    // 观众在登录成功后确认入房；主播需完成采集准备，并等待 Publishing 状态确认。
    if (this.currentRole === 'audience') this.notifyJoined()
    else this.beginPublishing()
  }
  private notifyJoined(): void {
    if (this.joined || !this.roomReady || this.exiting) return
    this.joined = true
    this.events.joined()
  }
  private beginPublishing(): void {
    const engine = this.engine
    if (!engine || this.exiting) return
    const task = this.preparePublish(engine)
    // 保存可能等待视频 Surface 的任务，退出时须等它结束，防止销毁后又开始推流。
    this.publicationTask = task
    task.catch((): void => {
      if (this.exiting || this.engine !== engine) return
      if (this.pendingRole) this.failRole()
      else this.events.failure(this.joined ? 'operation-failed' : 'join-failed')
    })
  }
  private async preparePublish(engine: ZegoExpressEngine): Promise<void> {
    if (this.roleFailed || this.exiting) return
    this.applyAudio()
    if (this.videoWanted) await this.enableVideo()
    if (this.exiting || this.roleFailed || this.engine !== engine) return
    const config = new ZegoPublisherConfig()
    config.roomID = this.channelId
    this.publisherSubmitted = true
    engine.startPublishingStream(this.publishStreamId, config, ZegoPublishChannel.Main)
  }
  private applyAudio(): void {
    const engine = this.engine
    if (!engine) return
    const enabled = this.audioWanted && this.pendingRole !== 'audience' &&
      (this.currentRole === 'broadcaster' || this.pendingRole === 'broadcaster')
    // 发布静音与硬件采集分别控制，闭麦/观众还要停采集，不能只向远端发送静音。
    engine.mutePublishStreamAudio(!enabled, ZegoPublishChannel.Main)
    if (!enabled && this.observingAudio) { engine.stopAudioDataObserver(); this.observingAudio = false }
    engine.enableAudioCaptureDevice(enabled)
    if (enabled && this.audioFrameSink && !this.observingAudio) {
      const format = new ZegoAudioFrameParam()
      format.sampleRate = ZegoAudioSampleRate.SampleRate16K
      format.channel = ZegoAudioChannel.Mono
      // PCM 观察者本身也可能启动音频模块，只有本地麦克风开启时才订阅采集帧。
      engine.startAudioDataObserver(1, format) // 仅本地采集，不包含远端或混音 PCM。
      this.observingAudio = true
      this.audioFrameSink.onStart?.()
    }
  }
  setLocalAudioEnabled(enabled: boolean): RtcResult {
    // 降为观众期间拒绝重新开采集，避免停麦后在角色确认前又被并发操作打开。
    if (this.roleFailed || (enabled && this.pendingRole === 'audience')) return result('busy')
    if (!this.engine || (enabled && this.currentRole !== 'broadcaster' && this.pendingRole !== 'broadcaster')) {
      return result('unsupported-capability')
    }
    const previous = this.audioWanted
    this.audioWanted = enabled
    try { this.applyAudio() } catch (_error) {
      this.audioWanted = previous
      try { this.applyAudio() } catch (_rollbackError) { this.events.failure('audio-input-failed') }
      return result('audio-input-failed')
    }
    return result()
  }
  setRole(role: RtcRole): RtcResult {
    if (!this.engine || !this.roomReady) return result('busy')
    if (this.pendingRole || this.roleFailed) return result('busy')
    if (role === this.currentRole) return result()
    if (role === 'broadcaster' && !this.publishStreamId) return result('unsupported-capability')
    this.pendingRole = role
    this.roleTimer = setTimeout((): void => { if (!this.exiting && this.pendingRole) this.failRole() }, 10000)
    if (role === 'broadcaster') this.beginPublishing()
    else {
      const engine = this.engine
      const task = this.demote(engine)
      this.publicationTask = task
      task.catch((): void => { if (!this.exiting && this.engine === engine) this.failRole() })
    }
    return result()
  }
  private async demote(engine: ZegoExpressEngine): Promise<void> {
    // 宿主停帧是异步操作；先等待在途开视频结束及采集停止，再解绑 Surface 和停止推流。
    if (this.videoTask) await this.videoTask
    await this.videoHost?.prepareForSurfaceDetach?.()
    if (this.exiting) return
    this.stopVideo()
    engine.mutePublishStreamAudio(true, ZegoPublishChannel.Main)
    if (this.observingAudio) { engine.stopAudioDataObserver(); this.observingAudio = false }
    engine.enableAudioCaptureDevice(false)
    engine.stopPublishingStream(ZegoPublishChannel.Main)
    if (!this.publisherSubmitted && this.pendingRole === 'audience') this.finishRole('audience')
  }
  private finishRole(role: RtcRole): void {
    this.clearRoleTimer()
    this.pendingRole = undefined
    this.currentRole = role
    this.events.roleChanged?.(role)
  }
  private failRole(): void {
    const role = this.pendingRole
    this.roleFailed = true
    this.pendingRole = undefined
    this.clearRoleTimer()
    // 角色切换失败后使本轮发布和视频回调失效，忽略迟到的推流成功通知。
    this.videoWanted = false
    ++this.videoGeneration
    this.cancelVideoOpen?.()
    this.clearFirstFrameTimer()
    try {
      if (this.senderOpened) this.sender?.setEnabled(false, this.videoGeneration)
      this.engine?.mutePublishStreamAudio(true, ZegoPublishChannel.Main)
      this.engine?.mutePublishStreamVideo(true, ZegoPublishChannel.Main)
      if (this.observingAudio) { this.engine?.stopAudioDataObserver(); this.observingAudio = false }
      this.engine?.enableAudioCaptureDevice(false)
      this.engine?.stopPublishingStream(ZegoPublishChannel.Main)
    } catch (_error) {}
    const videoTask = this.videoTask
    const stopping = async (): Promise<void> => {
      if (videoTask) { try { await videoTask } catch (_error) {} }
      await this.videoHost?.prepareForSurfaceDetach?.()
      this.stopVideo()
    }
    this.publicationTask = stopping()
    this.publicationTask.catch((): void => {
      if (!this.exiting) this.events.failure('video-input-failed')
    })
    // 无法再确认本轮角色状态，需退出/释放后重新入房，不在原引擎内连续重试切角色。
    this.events.failure('role-change-failed', role)
  }
  private clearRoleTimer(): void {
    if (this.roleTimer !== undefined) clearTimeout(this.roleTimer)
    this.roleTimer = undefined
  }

  private enableVideo(): Promise<void> {
    if (this.videoActive) return Promise.resolve()
    if (this.videoTask) return this.videoTask // 共用在途任务，避免给同一宿主创建两个 Surface。
    const task = this.openVideo()
    this.videoTask = task
    task.then((): void => { if (this.videoTask === task) this.videoTask = undefined })
      .catch((): void => { if (this.videoTask === task) this.videoTask = undefined })
    return task
  }
  private async openVideo(): Promise<void> {
    const engine = this.engine
    const host = this.videoHost
    const profile = this.videoProfile
    const sender = this.sender
    if (!engine || !host || !profile || !sender || !this.senderOpened) throw new Error('ZEGO video input is not configured')
    if (this.surfaceAttached) throw new Error('Stop the previous ZEGO input before retrying video')
    if (this.frameBridge) this.frameBridge.close()
    const generation = ++this.videoGeneration
    const bridge = new RtcVideoFrameBridge()
    this.frameBridge = bridge
    // 通用帧桥给出单调时钟时间，ZEGO 送帧要求 UNIX 毫秒；仅在本适配器中转换。
    // 每轮采集只建立一次基准，保留原始帧间隔，避免系统校时造成帧时间跳变。
    let captureClockOrigin: number | undefined = undefined
    let epochClockOrigin: number = 0
    const surfaceId = await new Promise<string>((resolve, reject): void => {
      let settled = false
      const finish = (id: string): void => {
        if (settled) return
        settled = true
        clearTimeout(timer)
        this.cancelVideoOpen = undefined
        if (id) resolve(id)
        else reject(new Error('ZEGO video Surface unavailable'))
      }
      const timer = setTimeout((): void => finish(''), 5000)
      // 退出可主动结束 Surface 等待；原生层随后到达的结果由 settled/轮次检查拦截。
      this.cancelVideoOpen = (): void => finish('')
      try {
        bridge.open(profile.frameRate, profile.width, profile.height, (id: string): void => finish(id),
          (data: ArrayBuffer, width: number, height: number, timestamp: number): void => {
            if (generation !== this.videoGeneration || !this.videoActive || !this.roomReady || this.exiting) return
            try {
              if (captureClockOrigin === undefined) {
                captureClockOrigin = timestamp
                epochClockOrigin = Date.now()
              }
              sender.sendI420(data, width, height, epochClockOrigin + (timestamp - captureClockOrigin))
              // 原生发送器已复制待发数据，本地预览可复用此帧，避免再启动一套摄像头采集。
              if (this.localView) this.events.localVideoFrame(data, width, height)
            } catch (_error) { this.videoActive = false; this.events.failure('video-input-failed') }
          })
      } catch (_error) { finish('') }
    })
    if (this.exiting || !this.videoWanted || generation !== this.videoGeneration) return
    this.surfaceId = surfaceId
    const encoder = new ZegoVideoConfig()
    encoder.captureWidth = encoder.encodeWidth = profile.width
    encoder.captureHeight = encoder.encodeHeight = profile.height
    encoder.fps = profile.frameRate
    encoder.bitrate = profile.bitrate
    engine.setVideoConfig(encoder, ZegoPublishChannel.Main)
    // RawData 自定义采集模式在 init 时固定；此时 Camera 开关控制自定义源编码，
    // 实际摄像头仍由宿主管理，在房间内开关视频不切回 SDK 的默认采集源。
    engine.enableCamera(true, ZegoPublishChannel.Main)
    engine.mutePublishStreamVideo(false, ZegoPublishChannel.Main)
    // 宿主可能在部分绑定后抛出异常，调用前记录解绑责任，确保解绑完成后再关闭帧桥。
    this.surfaceAttached = true
    host.updateInputSurface(surfaceId, profile.width, profile.height, true)
    sender.setEnabled(true, generation)
    this.videoActive = true
    this.firstFrameConfirmed = false
    if (this.publishing) this.startFirstFrameTimer(generation)
  }
  private startFirstFrameTimer(generation: number): void {
    // 只在推流确认后计时，等待一次原生送帧成功；这不代表远端已经解码或显示画面。
    if (this.firstFrameConfirmed || this.firstFrameTimer !== undefined) return
    this.clearFirstFrameTimer()
    this.firstFrameTimer = setTimeout((): void => {
      this.firstFrameTimer = undefined
      if (!this.exiting && generation === this.videoGeneration && this.videoActive) {
        this.videoActive = false
        this.events.failure('video-input-failed')
      }
    }, 5000)
  }
  private clearFirstFrameTimer(): void {
    if (this.firstFrameTimer !== undefined) clearTimeout(this.firstFrameTimer)
    this.firstFrameTimer = undefined
  }
  private stopVideo(): void {
    // 调用方已等待宿主停采集；解绑失败时保留标记和帧桥，供下一次清理重试。
    if (this.surfaceAttached && this.videoProfile) {
      this.videoHost?.updateInputSurface(this.surfaceId, this.videoProfile.width, this.videoProfile.height, false)
      this.surfaceAttached = false
    }
    this.videoActive = false
    this.videoWanted = false
    ++this.videoGeneration
    this.cancelVideoOpen?.()
    this.clearFirstFrameTimer()
    if (this.senderOpened) this.sender?.setEnabled(false, this.videoGeneration)
    this.engine?.mutePublishStreamVideo(true, ZegoPublishChannel.Main)
    this.engine?.enableCamera(false, ZegoPublishChannel.Main)
    this.frameBridge?.close()
    this.frameBridge = undefined
    this.surfaceId = ''
  }
  setLocalVideoEnabled(enabled: boolean): RtcResult {
    if (!enabled) {
      try { this.stopVideo(); return result() } catch (_error) { return result('operation-failed') }
    }
    if (this.roleFailed || this.pendingRole === 'audience') return result('busy')
    if (this.videoTask) return result('busy')
    if (!this.senderOpened || !this.sender || !this.videoHost || !this.videoProfile ||
      (this.currentRole !== 'broadcaster' && this.pendingRole !== 'broadcaster')) return result('unsupported-capability')
    this.videoWanted = true
    this.enableVideo().catch((): void => {
      if (!this.exiting && this.videoWanted) this.events.failure('video-input-failed')
    })
    return result()
  }

  private userForStream(stream: string): string | undefined {
    let user: string | undefined = undefined
    this.selected.forEach((selected: string, id: string): void => { if (selected === stream) user = id })
    return user
  }
  private updateRemoteVideo(stream: string, available: boolean): void {
    if (!this.playing.has(stream) || this.remoteVideoStates.get(stream) === available) return
    const user = this.userForStream(stream)
    if (!user) return
    this.remoteVideoStates.set(stream, available)
    this.events.remoteVideoAvailable(user, available)
  }
  private shouldMute(userId: string): boolean {
    return this.allMuted || this.mutedUsers.has(userId) ||
      (this.allowedUsers !== undefined && !this.allowedUsers.has(userId))
  }
  private wantsRemoteVideo(userId: string): boolean {
    return this.views.has(userId) || this.videoRequestedUsers.has(userId)
  }
  private view(viewId: string): ZegoView {
    const view = new ZegoView()
    view.view = viewId
    view.viewMode = ZegoViewMode.AspectFill
    return view
  }
  private reconcileStreams(): void {
    const engine = this.engine
    if (!engine) return
    const next = new Map<string, string>()
    if (this.explicitStreams !== undefined) {
      this.explicitStreams.forEach((stream: RtcRemoteStream): void => { next.set(stream.userId, stream.streamId) })
    } else {
      // 同一用户发布多路流时保留已选主流，新增辅助流不替换当前画面。
      this.selected.forEach((stream: string, user: string): void => {
        if (this.discovered.get(stream) === user) next.set(user, stream)
      })
      this.discovered.forEach((user: string, stream: string): void => { if (!next.has(user)) next.set(user, stream) })
    }
    // 20 路限制针对实际播放，不限制房间发现数量。先分配可见画面，再分配允许收听的音频，
    // 剩余容量用于后台视频恢复监测；同优先级保留旧流，减少播放重启。
    const desired = new Set<string>()
    const add = (stream: string, user: string): void => {
      if (desired.size < 20 && (!this.shouldMute(user) || this.wantsRemoteVideo(user))) desired.add(stream)
    }
    next.forEach((stream: string, user: string): void => { if (this.views.has(user)) add(stream, user) })
    next.forEach((stream: string, user: string): void => {
      if (this.playing.has(stream) && !this.shouldMute(user)) add(stream, user)
    })
    next.forEach((stream: string, user: string): void => { if (!this.shouldMute(user)) add(stream, user) })
    next.forEach((stream: string, user: string): void => { if (this.playing.has(stream)) add(stream, user) })
    next.forEach((stream: string, user: string): void => add(stream, user))
    // 先停旧流并落实收听限制，再开替代流，避免身份/订阅变化时短暂听到已撤销的声音。
    this.selected.forEach((stream: string, user: string): void => {
      if (next.get(user) === stream) return
      if (this.playing.has(stream)) { engine.stopPlayingStream(stream); this.playing.delete(stream) }
      this.levels.delete(user)
      this.events.remoteVideoAvailable(user, false)
      this.remoteVideoStates.delete(stream)
    })
    this.selected = next
    // prepare 阶段只保存映射与策略，确认登录后才拉流，保证入房前设置的订阅限制先于媒体生效。
    if (!this.roomReady || this.exiting) return
    next.forEach((stream: string, user: string): void => {
      if (!this.playing.has(stream)) return
      if (!desired.has(stream)) {
        engine.stopPlayingStream(stream)
        this.playing.delete(stream)
        this.remoteVideoStates.delete(stream)
        this.levels.delete(user)
      } else if (this.shouldMute(user)) engine.mutePlayStreamAudio(stream, true)
    })
    next.forEach((stream: string, user: string): void => {
      if (!desired.has(stream)) return
      const muted = this.shouldMute(user)
      const viewId = this.views.get(user)
      if (!this.playing.has(stream)) {
        // stopPlayingStream 会清除 SDK 的单流设置，必须在再次拉流前重设，防止先出声后静音。
        engine.mutePlayStreamAudio(stream, muted)
        engine.mutePlayStreamVideo(stream, !this.wantsRemoteVideo(user))
        const config = new ZegoPlayerConfig()
        config.roomID = this.channelId
        // 明确使用 RTC 拉流，保持与业务 RTC 客户端互通，避免 SDK 自动选择 CDN 资源。
        config.resourceMode = ZegoStreamResourceMode.OnlyRTC
        engine.startPlayingStream(stream, viewId ? this.view(viewId) : null, config)
        this.playing.add(stream)
      } else {
        engine.mutePlayStreamAudio(stream, muted)
        engine.mutePlayStreamVideo(stream, !this.wantsRemoteVideo(user))
      }
    })
  }
  setRemoteStreams(streams?: RtcRemoteStream[]): RtcResult {
    if (streams !== undefined) {
      const users = new Set<string>(), ids = new Set<string>()
      if (streams.length > 20 || streams.some((stream: RtcRemoteStream): boolean => {
        if (!this.isValidUserId(stream.userId) || stream.userId === this.userId || !this.validStream(stream.streamId) ||
          stream.streamId === this.publishStreamId || users.has(stream.userId) || ids.has(stream.streamId)) return true
        users.add(stream.userId); ids.add(stream.streamId); return false
      })) return result('invalid-request')
      // 完整业务快照明确撤销未列出的用户；单纯停推不撤销，用户可能仍在房间并重新推流。
      this.videoRequestedUsers.forEach((user: string): void => {
        if (!users.has(user)) this.videoRequestedUsers.delete(user)
      })
    }
    // 复制并保存已校验的快照，避免宿主后续修改原数组影响当前订阅映射。
    this.explicitStreams = streams?.map((stream: RtcRemoteStream): RtcRemoteStream =>
      ({ userId: stream.userId, streamId: stream.streamId }))
    this.reconcileStreams()
    return result()
  }
  setRemoteAudioSubscription(userIds?: string[]): RtcResult {
    if (userIds?.some((id: string): boolean => !this.isValidUserId(id))) return result('invalid-request')
    this.allowedUsers = userIds === undefined ? undefined : new Set<string>(userIds)
    this.reconcileStreams()
    return result()
  }
  setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult {
    if (userId !== undefined) {
      if (muted) this.mutedUsers.add(userId)
      else this.mutedUsers.delete(userId)
    } else {
      this.allMuted = muted
    }
    this.reconcileStreams()
    return result()
  }
  bindRemoteVideo(viewId: string, userId: string): boolean {
    const previous = this.views.get(userId)
    const requested = this.videoRequestedUsers.has(userId)
    this.views.set(userId, viewId)
    this.videoRequestedUsers.add(userId)
    try {
      this.reconcileStreams()
      const stream = this.selected.get(userId)
      if (stream && this.roomReady && !this.playing.has(stream)) throw new Error('ZEGO player capacity exhausted')
      if (stream && this.playing.has(stream) && this.engine) {
        this.engine.mutePlayStreamVideo(stream, false)
        if (this.engine.updatePlayingCanvas(stream, this.view(viewId)) !== 0) throw new Error('ZEGO canvas rejected')
      }
      return true // 允许先绑定用户窗口，再等待推流出现或业务映射到达。
    } catch (_error) {
      // 新窗口绑定失败仍保留旧窗口归属，避免旧组件销毁时误解绑当前成功的画面。
      if (previous) this.views.set(userId, previous)
      else this.views.delete(userId)
      if (!requested) this.videoRequestedUsers.delete(userId)
      try { this.reconcileStreams() } catch (_restoreError) {}
      const stream = this.selected.get(userId)
      if (stream && this.playing.has(stream) && this.engine) {
        try {
          this.engine.mutePlayStreamVideo(stream, !this.wantsRemoteVideo(userId))
          this.engine.updatePlayingCanvas(stream, previous ? this.view(previous) : null)
        } catch (_restoreError) {}
      }
      return false
    }
  }
  unbindRemoteVideo(viewId: string, userId: string): boolean {
    // 按窗口 ID 校验绑定归属，旧组件的销毁回调不解除同一用户的新窗口绑定。
    if (this.views.get(userId) !== viewId) return true
    const stream = this.selected.get(userId)
    if (stream && this.playing.has(stream) && this.engine) {
      if (this.engine.updatePlayingCanvas(stream, null) !== 0) return false
    }
    this.views.delete(userId)
    if (this.explicitStreams !== undefined &&
      !this.explicitStreams.some((stream: RtcRemoteStream): boolean => stream.userId === userId)) {
      this.videoRequestedUsers.delete(userId)
    }
    this.reconcileStreams()
    return true
  }
  bindLocalVideo(viewId: string): boolean {
    if (!this.senderOpened) return false
    this.localView = viewId
    return true
  }
  unbindLocalVideo(viewId: string): boolean { if (this.localView === viewId) this.localView = ''; return true }
  // 远端交给 SDK XComponent；本地用同一输入帧预览，画面绑定本身不启动第二套采集。
  videoLibraryName(): string { return 'ZegoExpressEngine' }
  localVideoRenderMode(): 'sdk' | 'frame' { return 'frame' }
  private normalLevel(level: number): number { return Number.isFinite(level) ? Math.max(0, Math.min(100, Math.round(level))) : 0 }
  private emitLevels(): void {
    const levels: RtcAudioLevel[] = []
    this.levels.forEach((level: number, user: string): void => {
      if (user !== this.userId && (this.shouldMute(user) || !this.selected.has(user))) return
      levels.push({ userId: user, level: level })
    })
    const sample: RtcAudioLevelSample = { channelId: this.channelId, sampledAtEpochMs: Date.now(), levels: levels }
    const observers = new Map<string, (value: RtcAudioLevelSample) => void>(this.audioObservers)
    observers.forEach((observer: (value: RtcAudioLevelSample) => void, owner: string): void => {
      if (this.audioObservers.get(owner) !== observer) return
      try { observer(sample) } catch (_error) {}
    })
  }
  subscribeAudioLevels(owner: string, callback: (sample: RtcAudioLevelSample) => void): () => void {
    this.audioObservers.set(owner, callback)
    return (): void => { if (this.audioObservers.get(owner) === callback) this.audioObservers.delete(owner) }
  }
  private emitSpectrum(bands: number[]): void {
    if (!this.joined || !this.spectrumCallback) return
    try { this.spectrumCallback(bands.slice(), this.spectrumNow()) } catch (_error) {}
  }
  subscribeSpectrum(owner: string, userId: string,
    callback: (bands: number[], timestamp: number) => void): () => void {
    // 每个适配器保留一项频谱订阅，通过 owner 校验取消操作的归属。
    this.engine?.startAudioSpectrumMonitor(100)
    this.spectrumOwner = owner; this.spectrumUserId = userId; this.spectrumCallback = callback
    return (): void => {
      if (this.spectrumOwner !== owner) return
      this.engine?.stopAudioSpectrumMonitor()
      this.spectrumCallback = undefined; this.spectrumOwner = ''; this.spectrumUserId = ''
    }
  }
  // 返回秒级时间戳，与 emitSpectrum 一致；音量样本使用毫秒时间戳。
  spectrumNow(): number { return Date.now() / 1000 }
  supports(capability: RtcCapability): boolean {
    // 能力反映 prepare 阶段已准备的资源，不表示麦克风或摄像头当前正在采集。
    if (capability === 'video-send' || capability === 'local-video') return this.senderOpened
    if (capability === 'pcm-frames') return !!this.audioFrameSink
    return capability === 'audio' || capability === 'remote-video' || capability === 'remote-audio-mute' ||
      capability === 'remote-audio-subscription' || capability === 'audio-levels' ||
      capability === 'data-message' || capability === 'spectrum' || capability === 'remote-stream-mapping'
  }
  async release(): Promise<void> {
    // RtcSession 已等待宿主停止采集；释放前使回调失效，并等待在途初始化、视频和发布任务结束。
    this.exiting = true
    this.clearRoleTimer()
    this.cancelVideoOpen?.()
    try { await this.initializing } catch (_error) {}
    if (this.publicationTask) { try { await this.publicationTask } catch (_error) {} }
    if (this.videoTask) { try { await this.videoTask } catch (_error) {} }
    const engine = this.engine
    if (!engine) return
    this.stopVideo()
    this.sender?.close() // 先停止原生发送线程并注销其回调，再销毁它依赖的 SDK 单例。
    this.senderOpened = false
    this.sender = undefined
    if (this.observingAudio) { engine.stopAudioDataObserver(); this.observingAudio = false }
    engine.enableAudioCaptureDevice(false)
    engine.stopSoundLevelMonitor()
    engine.stopAudioSpectrumMonitor()
    this.playing.forEach((stream: string): void => { engine.stopPlayingStream(stream); this.playing.delete(stream) })
    if (this.publisherSubmitted) { engine.stopPublishingStream(ZegoPublishChannel.Main); this.publisherSubmitted = false }
    if (this.loginSubmitted) {
      await new Promise<void>((resolve, reject): void => {
        const timer = setTimeout((): void => reject(new Error('ZEGO logout timeout')), 10000)
        engine.logoutRoom(this.channelId).then((logout: ZegoRoomLogoutResult): void => {
          clearTimeout(timer)
          // 房间不存在也表示无需继续退房（如登录已被拒绝）；其他错误仍保留引擎供清理重试，
          // 由 RtcSession 继续持有全局占用，避免未释放资源与下一家厂商引擎同时使用设备。
          if (logout.errorCode === 0 || logout.errorCode === 1002002) { this.loginSubmitted = false; resolve() }
          else reject(new Error('ZEGO logout failed'))
        }).catch((): void => { clearTimeout(timer); reject(new Error('ZEGO logout failed')) })
      })
    }
    // ZEGO ArkTS SDK 3.25.x 的销毁接口返回 void，不提供异步完成通知；调用成功后清除引擎引用。
    this.eventStops.forEach((stop: () => void): void => stop())
    this.eventStops = []
    ZegoExpressEngine.destroyEngine()
    this.engine = undefined
    this.roomReady = false; this.joined = false; this.publishing = false
    this.selected.clear(); this.discovered.clear(); this.views.clear(); this.levels.clear(); this.audioObservers.clear()
    this.videoRequestedUsers.clear(); this.remoteVideoStates.clear()
    this.spectrumCallback = undefined; this.localView = ''
  }
}
