import {
  destroyTRTCShareInstance, getTRTCShareInstance, TRTCAppScene, TRTCAudioFrame,
  TRTCAudioFrameCallbackFormat, TRTCAudioFrameOperationMode, TRTCAudioQuality,
  TRTCAudioVolumeEvaluateParams, TRTCCloud, TRTCCloudCallback, TRTCParams, TRTCRoleType,
  TRTCVideoBufferType, TRTCVideoEncParam, TRTCVideoFrame, TRTCVideoPixelFormat,
  TRTCVideoResolution, TRTCVideoResolutionMode, TRTCVideoRotation, TRTCVideoStreamType,
  TRTCVolumeInfo, TXLiteAVError
} from '@tencentcloud/liteavsdk_professional'
import { RtcVideoFrameBridge } from 'librtc_video_bridge.so'
import { RTC_TRTC, TRTC_LIVE, TRTC_VOICE_CHAT_ROOM,
  RtcAudioFrameSink, RtcAudioLevel, RtcAudioLevelSample, RtcCapability, RtcError, RtcJoinRequest, RtcRole, RtcResult,
  RtcSessionOptions, RtcVideoProfile, RtcVideoInputHost } from '../../api/RtcTypes'
import { RtcProviderAdapter, RtcProviderEvents } from '../RtcProviderAdapter'

/** TRTC 的 SDK 回调、角色和资源归属只在此处转换；宿主仍使用 RtcSession。 */
export class TrtcRtcAdapter implements RtcProviderAdapter, TRTCCloudCallback {
  private events: RtcProviderEvents
  private cloud?: TRTCCloud
  private callbackRegistered: boolean = false
  private preparedAppId: number = 0
  private preparedScene: string = ''
  private enterSubmitted: boolean = false
  private inRoom: boolean = false
  private exiting: boolean = false
  private exitResolve?: () => void
  private exitTimer?: number
  private currentRole: RtcRole = 'audience'
  private pendingRole?: RtcRole
  private privateMapKey?: string
  private pendingPrivateMapKey?: string
  private restoreVideoAfterFailedAudienceSwitch: boolean = false
  private audioWanted: boolean = false
  private remoteViews: Map<string, string> = new Map()
  private localView: string = ''
  private audioFrameSink?: RtcAudioFrameSink
  private spectrumOwner: string = ''
  private spectrumUserId: string = ''
  private spectrumCallback?: (bands: number[], timestamp: number) => void
  private currentUserId: string = ''
  private currentChannelId: string = ''
  private audioLevelObservers: Map<string, (sample: RtcAudioLevelSample) => void> = new Map()
  private allowedRemoteUsers?: Set<string>
  private manualAudioReceive: boolean = false
  private remoteUsers: Set<string> = new Set()
  private appliedRemoteMute: Map<string, boolean> = new Map()
  private remoteUserMuted: Map<string, boolean> = new Map()
  private allRemoteMuted: boolean = false
  private volumeParams?: TRTCAudioVolumeEvaluateParams
  private videoInputHost?: RtcVideoInputHost
  private videoProfile?: RtcVideoProfile
  private frameBridge?: RtcVideoFrameBridge
  private frameBridgeOpening?: Promise<boolean>
  private settleVideoOpen?: (ready: boolean) => void
  private videoSurfaceId: string = ''
  private videoWindowAttached: boolean = false
  private videoWanted: boolean = false
  private videoSending: boolean = false
  private videoGeneration: number = 0
  private firstVideoFrameTimer?: number
  private firstAudioFrameLogged: boolean = false
  private firstVideoFrameSubmittedLogged: boolean = false
  private firstVideoFrameReturnedLogged: boolean = false

  constructor(events: RtcProviderEvents) { this.events = events }

  isValidUserId(userId: string): boolean { return !!userId.trim() && userId === userId.trim() }

  validate(request: RtcJoinRequest, options: RtcSessionOptions): RtcError | undefined {
    const credential = request.credential
    if (credential.provider !== RTC_TRTC || !Number.isInteger(credential.sdkAppId) ||
      credential.sdkAppId <= 0 || credential.sdkAppId > 0xffffffff ||
      !credential.userSig.trim() || !this.isValidUserId(request.userId) || !request.channelId.trim() ||
      (credential.scene !== TRTC_LIVE && credential.scene !== TRTC_VOICE_CHAT_ROOM)) {
      return { code: 'invalid-request', retryable: false }
    }
    if (request.localVideoEnabled && (request.role !== 'broadcaster' ||
      !options.videoInputHost || !request.videoProfile ||
      !Number.isInteger(request.videoProfile.width) || !Number.isInteger(request.videoProfile.height) ||
      request.videoProfile.width % 2 !== 0 || request.videoProfile.height % 2 !== 0 ||
      request.videoProfile.width > 1920 || request.videoProfile.height > 1920 ||
      !Number.isInteger(request.videoProfile.frameRate) || request.videoProfile.frameRate > 60)) {
      return { code: 'unsupported-capability', retryable: false }
    }
    if (request.role === 'audience' && request.localAudioEnabled) {
      return { code: 'invalid-request', retryable: false }
    }
    return undefined
  }

  matchesPrepared(request: RtcJoinRequest): boolean {
    return request.credential.provider === RTC_TRTC && request.credential.sdkAppId === this.preparedAppId &&
      request.credential.scene === this.preparedScene
  }

  async init(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean> {
    if (request.credential.provider !== RTC_TRTC) return false
    console.info('[rtc][trtc][phase] init_begin')
    this.preparedAppId = request.credential.sdkAppId
    this.preparedScene = request.credential.scene
    this.cloud = getTRTCShareInstance(options.context)
    this.cloud.addCallback(this)
    this.callbackRegistered = true
    console.info('[rtc][trtc][phase] cloud_ready')
    this.audioFrameSink = options.audioFrameSink?.shouldCapture?.() === false ? undefined : options.audioFrameSink
    this.videoInputHost = options.videoInputHost
    this.videoProfile = request.videoProfile ?? options.defaultVideoProfile
    this.videoWanted = request.localVideoEnabled
    if (this.videoWanted && !await this.openVideoBridge()) {
      throw new Error('TRTC video frame bridge is unavailable')
    }
    if (this.videoWanted) console.info('[rtc][trtc][phase] video_bridge_ready')
    if (this.audioFrameSink) {
      const format = new TRTCAudioFrameCallbackFormat()
      format.sampleRate = 16000
      format.channel = 1
      format.samplesPerCall = 320
      format.mode = TRTCAudioFrameOperationMode.TRTCAudioFrameOperationModeReadOnly
      if (this.cloud.setLocalProcessedAudioFrameCallbackFormat(format) < 0) {
        throw new Error('TRTC PCM callback format rejected')
      }
      this.cloud.setAudioFrameCallback(this)
      console.info('[rtc][trtc][phase] audio_callback_registered')
      this.audioFrameSink.onStart?.()
    } else {
      console.info('[rtc][trtc][phase] audio_callback_skipped')
    }
    const volumeParams = new TRTCAudioVolumeEvaluateParams()
    volumeParams.interval = 200
    volumeParams.enableSpectrumCalculation = true
    this.cloud.enableAudioVolumeEvaluation(true, volumeParams)
    this.volumeParams = volumeParams
    console.info('[rtc][trtc][phase] init_ready')
    return true
  }

  join(request: RtcJoinRequest): boolean {
    const cloud = this.cloud
    if (!cloud || request.credential.provider !== RTC_TRTC) return false
    const credential = request.credential
    const params = new TRTCParams()
    params.sdkAppId = credential.sdkAppId
    params.userId = request.userId
    params.userSig = credential.userSig
    params.strRoomId = request.channelId
    params.roomId = 0
    params.role = request.role === 'broadcaster' ? TRTCRoleType.TRTCRoleAnchor : TRTCRoleType.TRTCRoleAudience
    if (credential.privateMapKey) params.privateMapKey = credential.privateMapKey
    this.privateMapKey = credential.privateMapKey
    this.currentRole = request.role
    this.currentUserId = request.userId
    this.currentChannelId = request.channelId
    this.audioWanted = request.localAudioEnabled
    this.videoWanted = request.localVideoEnabled
    if (this.videoWanted && !this.startVideoInput()) return false
    if (this.videoWanted) console.info('[rtc][trtc][phase] video_input_ready')
    const scene = credential.scene === TRTC_LIVE ? TRTCAppScene.TRTCAppSceneLIVE :
      TRTCAppScene.TRTCAppSceneVoiceChatRoom
    // 纯音频会话的订阅名单可能在入房后才到；手动模式必须在 enterRoom 前设置。
    // 未下发名单时对已知远端逐个订阅，后续名单变化无需切换接收模式。
    this.manualAudioReceive = request.mediaMode === 'audio' || this.allowedRemoteUsers !== undefined
    cloud.setDefaultStreamRecvMode(!this.manualAudioReceive, true)
    if (request.remoteAudioPlaybackMuted !== undefined) this.allRemoteMuted = request.remoteAudioPlaybackMuted
    if (!this.manualAudioReceive) cloud.muteAllRemoteAudio(this.allRemoteMuted)
    this.enterSubmitted = true
    console.info('[rtc][trtc][phase] enter_room_submit')
    cloud.enterRoom(params, scene)
    return true
  }

  onEnterRoom(result: number): void {
    console.info(`[rtc][trtc][phase] enter_room_callback success:${result > 0}`)
    if (this.exiting) {
      // exitRoom 已提交，必须等待 onExitRoom 才能销毁实例。
      return
    }
    if (result <= 0) {
      this.enterSubmitted = false
      this.events.failure('join-failed')
      return
    }
    try {
      this.applyLocalAudio()
      this.inRoom = true
      this.reconcileRemoteAudio()
      if (this.videoSending) this.startFirstVideoFrameTimer()
      this.events.joined()
    } catch (_error) { this.events.failure('join-failed') }
  }

  onError(_errCode: TXLiteAVError, _errMsg: string,
    _extraInfo: Record<string, number | string>): void {
    if (!this.exiting) this.events.failure('connection-failed')
  }

  onRemoteUserEnterRoom(userId: string): void {
    this.remoteUsers.add(userId)
    this.applyRemoteAudioUser(userId, this.shouldMuteRemoteUser(userId))
    this.events.remoteUserJoined(userId)
  }
  onUserAudioAvailable(userId: string, available: number): void {
    // 远端用户可能先入房、后开麦；手动订阅需要在音频发布时再次应用当前规则。
    if (!this.exiting && userId && available > 0) {
      this.remoteUsers.add(userId)
      this.appliedRemoteMute.delete(userId)
      this.applyRemoteAudioUser(userId, this.shouldMuteRemoteUser(userId))
    }
  }
  onUserVideoAvailable(userId: string, available: number): void {
    if (this.cloud && !this.exiting && userId) this.events.remoteVideoAvailable(userId, available > 0)
  }
  onRemoteUserLeaveRoom(userId: string, _reason: number): void {
    this.remoteUsers.delete(userId)
    this.appliedRemoteMute.delete(userId)
    this.events.remoteUserLeft(userId)
  }
  onRecvSEIMsg(userId: string, data: ArrayBuffer): void {
    if (this.cloud && !this.exiting) this.events.dataMessage(userId, new Uint8Array(data).slice())
  }
  onLocalProcessedAudioFrame(frame: TRTCAudioFrame): void {
    if (!this.firstAudioFrameLogged) {
      this.firstAudioFrameLogged = true
      console.info(`[rtc][trtc][phase] first_audio_frame bytes:${frame.data ? frame.data.byteLength : 0}`)
    }
    if (this.cloud && !this.exiting) this.audioFrameSink?.onFrame(frame.data, frame.sampleRate, frame.channel)
  }
  onUserVoiceVolume(userVolumes: Array<TRTCVolumeInfo>, _userVolumesCount: number,
    _totalVolume: number): void {
    if (!this.cloud || this.exiting) return
    // 音量观察者可在回调中更换频谱订阅；本次样本只属于进入回调时的订阅。
    const callback = this.spectrumCallback
    const spectrumUser = this.spectrumUserId, spectrumOwner = this.spectrumOwner
    const now = Date.now()
    if (this.inRoom && this.audioLevelObservers.size > 0) {
      const levels: RtcAudioLevel[] = []
      userVolumes.forEach((info: TRTCVolumeInfo): void => {
        const uid = info.userId || this.currentUserId
        if (uid && Number.isFinite(info.volume)) {
          levels.push({ userId: uid, level: Math.max(0, Math.min(100, Math.round(info.volume))) })
        }
      })
      const sample: RtcAudioLevelSample = { channelId: this.currentChannelId,
        sampledAtEpochMs: now, levels: levels }
      const observers = new Map<string, (value: RtcAudioLevelSample) => void>(this.audioLevelObservers)
      observers.forEach((observer: (value: RtcAudioLevelSample) => void, owner: string): void => {
        if (this.audioLevelObservers.get(owner) !== observer) return
        try { observer(sample) } catch (_error) {}
      })
    }
    if (!callback || callback !== this.spectrumCallback || spectrumUser !== this.spectrumUserId ||
      spectrumOwner !== this.spectrumOwner) return
    for (const info of userVolumes) {
      if (info.userId !== spectrumUser &&
        !(info.userId === '' && spectrumUser === this.currentUserId)) continue
      // 未提供频谱数据的音量通知不作为频谱样本交付。
      if (!info.spectrumData || !Number.isInteger(info.spectrumDataLength) || info.spectrumDataLength <= 0) continue
      const bands: number[] = []
      const count = Math.min(info.spectrumDataLength, info.spectrumData.length)
      if (count === 0) continue
      for (let index = 0; index < count; index++) bands.push(info.spectrumData[index])
      callback(bands, now)
      return
    }
  }
  // SDK 仍会尝试重连；暂时断线只报告状态，真正错误和主动离房另走失败/清理。
  onConnectionLost(): void { this.events.connectionState('disconnected') }
  onTryToReconnect(): void { this.events.connectionState('reconnecting') }
  onConnectionRecovery(): void {
    this.appliedRemoteMute.clear()
    if (!this.exiting && this.inRoom) this.reconcileRemoteAudio()
    this.events.connectionState('connected')
  }

  onSwitchRole(errCode: TXLiteAVError, _errMsg: string): void {
    if (this.exiting) {
      this.pendingRole = undefined
      this.pendingPrivateMapKey = undefined
      this.restoreVideoAfterFailedAudienceSwitch = false
      return
    }
    if (errCode !== TXLiteAVError.ERR_NULL) {
      const failedRole = this.pendingRole
      this.pendingRole = undefined
      this.pendingPrivateMapKey = undefined
      if (failedRole === 'broadcaster' && this.videoWanted) this.setLocalVideoEnabled(false)
      this.restoreMediaAfterFailedRoleChange(failedRole)
      this.events.failure('role-change-failed', failedRole)
      return
    }
    if (this.pendingRole) this.currentRole = this.pendingRole
    if (this.pendingPrivateMapKey !== undefined) this.privateMapKey = this.pendingPrivateMapKey
    this.pendingRole = undefined
    this.pendingPrivateMapKey = undefined
    this.restoreVideoAfterFailedAudienceSwitch = false
    try { this.applyLocalAudio() } catch (_error) { this.events.failure('audio-input-failed') }
    if (this.currentRole === 'broadcaster' && this.videoWanted && this.videoSurfaceId &&
      !this.videoSending && !this.startVideoInput()) this.events.failure('operation-failed')
    this.events.roleChanged?.(this.currentRole)
  }

  private restoreMediaAfterFailedRoleChange(failedRole?: RtcRole): void {
    const restoreVideo = failedRole === 'audience' && this.restoreVideoAfterFailedAudienceSwitch
    this.restoreVideoAfterFailedAudienceSwitch = false
    // 切观众前已暂停发送；失败后按仍然生效的主播角色恢复音视频。
    try { this.applyLocalAudio() } catch (_error) {}
    if (restoreVideo && !this.setLocalVideoEnabled(true).ok) this.events.failure('video-input-failed')
  }

  onExitRoom(_reason: number): void {
    const expected = this.exiting
    this.inRoom = false
    this.finishExit()
    if (!expected) {
      this.events.failure('connection-failed')
      this.events.left()
    }
  }

  private finishExit(): void {
    this.enterSubmitted = false
    if (this.exitTimer !== undefined) clearTimeout(this.exitTimer)
    this.exitTimer = undefined
    const resolve = this.exitResolve
    this.exitResolve = undefined
    resolve?.()
  }

  private async waitForExit(): Promise<void> {
    const cloud = this.cloud
    if (!cloud || !this.enterSubmitted) return
    this.exiting = true
    await new Promise<void>((resolve, reject): void => {
      this.exitResolve = resolve
      this.exitTimer = setTimeout((): void => {
        this.exitResolve = undefined
        this.exitTimer = undefined
        reject(new Error('TRTC onExitRoom timeout'))
      }, 10000)
      try { cloud.exitRoom() } catch (error) {
        if (this.exitTimer !== undefined) clearTimeout(this.exitTimer)
        this.exitTimer = undefined
        this.exitResolve = undefined
        reject(new Error(String(error)))
      }
    })
  }

  async release(): Promise<void> {
    const cloud = this.cloud
    if (!cloud) return
    await this.waitForExit()
    // 只有确认退出房间后才销毁共享实例；失败时保留 callback 和占用供重试。
    this.videoWanted = false
    this.restoreVideoAfterFailedAudienceSwitch = false
    ++this.videoGeneration
    this.settleVideoOpen?.(false)
    if (this.frameBridgeOpening) await this.frameBridgeOpening
    this.stopVideoInput()
    if (this.audioFrameSink) cloud.setAudioFrameCallback(null)
    if (this.volumeParams) cloud.enableAudioVolumeEvaluation(false, this.volumeParams)
    if (this.callbackRegistered) cloud.removeCallback(this)
    this.callbackRegistered = false
    destroyTRTCShareInstance()
    this.cloud = undefined
    this.exiting = false
    this.remoteViews.clear()
    this.localView = ''
    this.audioFrameSink = undefined
    this.spectrumOwner = ''
    this.spectrumUserId = ''
    this.spectrumCallback = undefined
    this.currentUserId = ''
    this.currentChannelId = ''
    this.allowedRemoteUsers = undefined
    this.manualAudioReceive = false
    this.remoteUsers.clear()
    this.appliedRemoteMute.clear()
    this.remoteUserMuted.clear()
    this.allRemoteMuted = false
    this.audioLevelObservers.clear()
    this.privateMapKey = undefined
    this.pendingPrivateMapKey = undefined
    this.volumeParams = undefined
    this.videoInputHost = undefined
    this.videoProfile = undefined
  }

  supports(capability: RtcCapability): boolean {
    return capability === 'audio' || capability === 'remote-video' || capability === 'remote-audio-mute' ||
      capability === 'remote-audio-subscription' || capability === 'audio-levels' ||
      capability === 'data-message' || capability === 'spectrum' ||
      ((capability === 'video-send' || capability === 'local-video') &&
        this.videoInputHost !== undefined && this.videoProfile !== undefined) ||
      (capability === 'pcm-frames' && this.audioFrameSink !== undefined)
  }

  private success(): RtcResult { return { ok: true } }
  private unsupported(): RtcResult {
    return { ok: false, error: { code: 'unsupported-capability', retryable: false } }
  }

  setRole(role: RtcRole, privateMapKey?: string): RtcResult {
    if (!this.cloud) return this.unsupported()
    if (this.pendingRole) return { ok: false, error: { code: 'busy', retryable: true } }
    if (role === this.currentRole && !this.pendingRole) {
      if (privateMapKey !== undefined) this.privateMapKey = privateMapKey
      return this.success()
    }
    const restoreVideo = role === 'audience' && (this.videoWanted || this.videoSending)
    if (role === 'audience') {
      if (restoreVideo) {
        const stopped = this.setLocalVideoEnabled(false)
        if (!stopped.ok) return stopped
      }
    }
    this.pendingRole = role
    this.pendingPrivateMapKey = privateMapKey
    this.restoreVideoAfterFailedAudienceSwitch = restoreVideo
    try {
      if (role === 'audience') this.cloud.stopLocalAudio()
      const trtcRole = role === 'broadcaster' ? TRTCRoleType.TRTCRoleAnchor : TRTCRoleType.TRTCRoleAudience
      const effectiveKey = privateMapKey ?? this.privateMapKey
      if (effectiveKey) this.cloud.switchRole(trtcRole, effectiveKey)
      else this.cloud.switchRole(trtcRole)
    } catch (_error) {
      this.pendingRole = undefined
      this.pendingPrivateMapKey = undefined
      this.restoreMediaAfterFailedRoleChange(role)
      return { ok: false, error: { code: 'role-change-failed', retryable: true } }
    }
    // switchRole 异步完成；失败通过统一 error 事件报告。
    return this.success()
  }

  private applyLocalAudio(): void {
    if (!this.cloud) return
    if (this.currentRole === 'broadcaster' && this.audioWanted) {
      this.cloud.startLocalAudio(TRTCAudioQuality.TRTCAudioQualityDefault)
    } else this.cloud.stopLocalAudio()
  }

  setLocalAudioEnabled(enabled: boolean): RtcResult {
    if (!this.cloud || (enabled && this.currentRole !== 'broadcaster' && this.pendingRole !== 'broadcaster')) {
      return this.unsupported()
    }
    const previousWanted = this.audioWanted
    this.audioWanted = enabled
    try {
      if (!this.pendingRole) this.applyLocalAudio()
    } catch (error) {
      this.audioWanted = previousWanted
      throw new Error(String(error))
    }
    return this.success()
  }

  private async openVideoBridge(): Promise<boolean> {
    if (this.videoSurfaceId && this.frameBridge) return true
    if (this.frameBridgeOpening) return this.frameBridgeOpening
    // 上一次打开失败后若关闭原生桥也失败，先完成旧资源清理，不能覆盖其所有权。
    if (this.frameBridge) {
      this.frameBridge.close()
      this.frameBridge = undefined
    }
    const profile = this.videoProfile
    if (!profile || !this.videoInputHost || !this.cloud) return false
    const generation = ++this.videoGeneration
    const bridge = new RtcVideoFrameBridge()
    this.frameBridge = bridge
    const task = new Promise<boolean>((resolve: (ready: boolean) => void): void => {
      let settled = false
      let timer: number = -1
      const finish = (ready: boolean): void => {
        if (settled) return
        settled = true
        clearTimeout(timer)
        if (this.settleVideoOpen === finish) this.settleVideoOpen = undefined
        resolve(ready)
      }
      this.settleVideoOpen = finish
      timer = setTimeout((): void => {
        finish(false)
      }, 5000)
      try {
        bridge.open(profile.frameRate, profile.width, profile.height,
          (surfaceId: string): void => {
            if (!settled && surfaceId && generation === this.videoGeneration) {
              this.videoSurfaceId = surfaceId
              finish(true)
            } else finish(false)
          }, (data: ArrayBuffer, width: number, height: number, _timestamp: number): void => {
            if (generation !== this.videoGeneration || !this.videoSending || !this.inRoom ||
              !this.cloud || this.exiting) return
            try {
              const frame = new TRTCVideoFrame()
              frame.videoFormat = TRTCVideoPixelFormat.TRTCVideoPixelFormat_I420
              frame.bufferType = TRTCVideoBufferType.TRTCVideoBufferType_Buffer
              frame.data = data
              frame.width = width
              frame.height = height
              frame.rotatioin = TRTCVideoRotation.TRTCVideoRotation0
              // TRTC 的时钟用于自定义视频帧的音画同步。回调到达时立即取 PTS。
              frame.timestamp = this.cloud.generateCustomPTS()
              if (!this.firstVideoFrameSubmittedLogged) {
                this.firstVideoFrameSubmittedLogged = true
                console.info(`[rtc][trtc][phase] first_video_frame_submit bytes:${data.byteLength} size:${width}x${height}`)
              }
              this.cloud.sendCustomVideoData(TRTCVideoStreamType.TRTCVideoStreamTypeBig, frame)
              if (!this.firstVideoFrameReturnedLogged) {
                this.firstVideoFrameReturnedLogged = true
                console.info('[rtc][trtc][phase] first_video_frame_returned')
              }
              if (this.localView) this.events.localVideoFrame(data, width, height)
              if (this.firstVideoFrameTimer !== undefined) clearTimeout(this.firstVideoFrameTimer)
              this.firstVideoFrameTimer = undefined
            } catch (_error) {
              this.videoSending = false
              this.events.failure('video-input-failed')
            }
          })
      } catch (_error) {
        finish(false)
      }
    })
    this.frameBridgeOpening = task
    const ready = await task
    if (this.frameBridgeOpening === task) this.frameBridgeOpening = undefined
    if (!ready && this.frameBridge === bridge) {
      this.videoSurfaceId = ''
      bridge.close()
      this.frameBridge = undefined
    }
    return ready
  }

  private startVideoInput(): boolean {
    const cloud = this.cloud
    const host = this.videoInputHost
    const profile = this.videoProfile
    if (!cloud || !host || !profile || !this.videoSurfaceId || !this.frameBridge) return false
    const encoder = new TRTCVideoEncParam()
    const landscapeWidth = Math.max(profile.width, profile.height)
    encoder.videoResolution = landscapeWidth >= 1100 ? TRTCVideoResolution.TRTCVideoResolution_1280_720 :
      landscapeWidth >= 800 ? TRTCVideoResolution.TRTCVideoResolution_960_540 :
        TRTCVideoResolution.TRTCVideoResolution_640_360
    encoder.resMode = profile.height > profile.width ?
      TRTCVideoResolutionMode.TRTCVideoResolutionModePortrait :
      TRTCVideoResolutionMode.TRTCVideoResolutionModeLandscape
    encoder.videoFps = profile.frameRate
    encoder.videoBitrate = profile.bitrate
    try {
      cloud.setVideoEncoderParam(encoder)
      cloud.enableCustomVideoCapture(TRTCVideoStreamType.TRTCVideoStreamTypeBig, true)
      if (!this.videoWindowAttached) {
        host.updateInputSurface(this.videoSurfaceId, profile.width, profile.height, true)
        this.videoWindowAttached = true
      }
    } catch (_error) {
      try { cloud.enableCustomVideoCapture(TRTCVideoStreamType.TRTCVideoStreamTypeBig, false) }
      catch (_cleanupError) {}
      return false
    }
    this.videoSending = true
    if (this.inRoom) this.startFirstVideoFrameTimer()
    return true
  }

  private startFirstVideoFrameTimer(): void {
    if (this.firstVideoFrameTimer !== undefined) clearTimeout(this.firstVideoFrameTimer)
    this.firstVideoFrameTimer = setTimeout((): void => {
      this.firstVideoFrameTimer = undefined
      if (!this.videoSending || !this.cloud || this.exiting) return
      this.videoSending = false
      this.events.failure('video-input-failed')
    }, 5000)
  }

  private stopVideoInput(): void {
    const surfaceId = this.videoSurfaceId
    const profile = this.videoProfile
    // The producer must detach first. On failure keep the Surface and native
    // bridge and continue sending under the still-active broadcaster role.
    if (this.videoWindowAttached && surfaceId && profile) {
      this.videoInputHost?.updateInputSurface(surfaceId, profile.width, profile.height, false)
      this.videoWindowAttached = false
    }
    this.videoSending = false
    if (this.firstVideoFrameTimer !== undefined) clearTimeout(this.firstVideoFrameTimer)
    this.firstVideoFrameTimer = undefined
    this.cloud?.enableCustomVideoCapture(TRTCVideoStreamType.TRTCVideoStreamTypeBig, false)
    this.frameBridge?.close()
    this.frameBridge = undefined
    this.frameBridgeOpening = undefined
    this.videoSurfaceId = ''
  }

  setLocalVideoEnabled(enabled: boolean): RtcResult {
    if (!this.cloud) return this.unsupported()
    if (!enabled) {
      const previouslyWanted = this.videoWanted
      this.videoWanted = false
      this.settleVideoOpen?.(false)
      try { this.stopVideoInput() } catch (_error) {
        this.videoWanted = previouslyWanted
        // 宿主解绑失败时原发送链仍在；SDK 停采失败时重新接回已解绑的宿主输出。
        if (previouslyWanted && !this.videoSending && this.inRoom && !this.exiting &&
          this.currentRole === 'broadcaster' && !this.startVideoInput()) {
          this.videoWanted = false
          this.events.failure('video-input-failed')
        }
        return { ok: false, error: { code: 'operation-failed', retryable: true } }
      }
      ++this.videoGeneration
      return this.success()
    }
    if (!this.videoInputHost || !this.videoProfile) return this.unsupported()
    if (this.currentRole !== 'broadcaster' && this.pendingRole !== 'broadcaster') return this.unsupported()
    this.videoWanted = true
    if (this.videoSending) return this.success()
    if (this.videoSurfaceId) {
      return this.startVideoInput() ? this.success() :
        { ok: false, error: { code: 'operation-failed', retryable: true } }
    }
    this.openVideoBridge().then((ready: boolean): void => {
      if (!this.videoWanted || !this.cloud || this.exiting) return
      if (!ready || (this.currentRole === 'broadcaster' && !this.startVideoInput())) {
        this.videoWanted = false
        this.events.failure('video-input-failed')
      }
    }).catch((): void => {
      if (!this.videoWanted || !this.cloud || this.exiting) return
      this.videoWanted = false
      this.events.failure('video-input-failed')
    })
    return this.success()
  }

  setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult {
    if (!this.cloud) return this.unsupported()
    if (userId !== undefined) {
      this.remoteUserMuted.set(userId, muted)
      if (!this.manualAudioReceive || this.remoteUsers.has(userId)) {
        this.applyRemoteAudioUser(userId, this.shouldMuteRemoteUser(userId))
      }
      return this.success()
    }
    this.allRemoteMuted = muted
    this.reconcileRemoteAudio()
    return this.success()
  }

  setRemoteAudioSubscription(userIds?: string[]): RtcResult {
    if (!this.cloud) return this.unsupported()
    this.allowedRemoteUsers = userIds === undefined ? undefined : new Set<string>(userIds)
    if (this.enterSubmitted || this.inRoom) this.reconcileRemoteAudio()
    return this.success()
  }

  private reconcileRemoteAudio(): void {
    const cloud = this.cloud
    if (!cloud) return
    // 手动模式下未知用户默认不订阅；只对已知用户按名单和静音状态逐个处理。
    if (!this.manualAudioReceive) {
      cloud.muteAllRemoteAudio(this.allRemoteMuted || this.allowedRemoteUsers !== undefined)
      this.remoteUsers.forEach((userId: string): void => this.applyRemoteAudioUser(userId, this.shouldMuteRemoteUser(userId)))
      return
    }
    // 先关旧流再开新流。手动模式下相同状态不再调用 SDK。
    for (const muted of [true, false]) {
      this.remoteUsers.forEach((userId: string): void => {
        if (this.shouldMuteRemoteUser(userId) === muted) this.applyRemoteAudioUser(userId, muted)
      })
    }
  }

  private shouldMuteRemoteUser(userId: string): boolean {
    return this.allRemoteMuted || this.remoteUserMuted.get(userId) === true ||
      (this.allowedRemoteUsers !== undefined && !this.allowedRemoteUsers.has(userId))
  }

  private applyRemoteAudioUser(userId: string, muted: boolean): void {
    const cloud = this.cloud
    if (!cloud || !this.inRoom) return
    if (this.manualAudioReceive && this.appliedRemoteMute.get(userId) === muted) return
    cloud.muteRemoteAudio(userId, muted)
    if (this.manualAudioReceive) this.appliedRemoteMute.set(userId, muted)
  }

  subscribeAudioLevels(owner: string, callback: (sample: RtcAudioLevelSample) => void): () => void {
    this.audioLevelObservers.set(owner, callback)
    return (): void => {
      if (this.audioLevelObservers.get(owner) === callback) this.audioLevelObservers.delete(owner)
    }
  }

  subscribeSpectrum(owner: string, userId: string,
    callback: (bands: number[], timestamp: number) => void): () => void {
    this.spectrumOwner = owner
    this.spectrumUserId = userId
    this.spectrumCallback = callback
    return (): void => {
      if (this.spectrumOwner !== owner) return
      this.spectrumOwner = ''
      this.spectrumUserId = ''
      this.spectrumCallback = undefined
    }
  }
  spectrumNow(): number { return Date.now() }

  bindRemoteVideo(viewId: string, userId: string): boolean {
    if (!this.cloud) return false
    if (this.remoteViews.has(userId)) {
      this.cloud.updateRemoteView(userId, TRTCVideoStreamType.TRTCVideoStreamTypeBig, viewId)
    } else this.cloud.startRemoteView(userId, TRTCVideoStreamType.TRTCVideoStreamTypeBig, viewId)
    this.remoteViews.set(userId, viewId)
    return true
  }

  bindLocalVideo(viewId: string): boolean {
    if (!this.cloud || !this.videoInputHost || !this.videoProfile) return false
    this.localView = viewId
    return true
  }

  unbindRemoteVideo(viewId: string, userId: string): boolean {
    if (this.remoteViews.get(userId) !== viewId) return true
    if (!this.cloud) return false
    this.cloud.stopRemoteView(userId, TRTCVideoStreamType.TRTCVideoStreamTypeBig)
    this.remoteViews.delete(userId)
    return true
  }

  unbindLocalVideo(viewId: string): boolean {
    if (this.localView === viewId) this.localView = ''
    return true
  }
  videoLibraryName(): string { return 'liteavsdk' }
  localVideoRenderMode(): 'sdk' | 'frame' { return 'frame' }
}
