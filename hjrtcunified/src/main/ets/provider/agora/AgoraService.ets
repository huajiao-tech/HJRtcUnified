import { AudioSpectrum, audioWaveNow } from 'librawdataprocessing.so';
import {
  ChannelMediaOptions,
  AudioVolumeInfo,
  Constants,
  IRtcEngineEventHandler,
  OrientationMode,
  RtcEngine,
  RtcEngineConfig,
  RtcEngineEx,
  RtcStats,
  VideoCanvas,
  VideoDimensions,
  VideoEncoderConfiguration
} from "@shengwang/rtc-full";
import { PusherNapi, MediaMetadata } from "librawdataprocessing.so";
import { AudioFrameInfo } from './AudioFrameInfo';
import { RtcAudioFrameSink, RtcLegacyAudioSink, RtcLegacyHost, RtcVideoInputHost, RtcVideoProfile } from '../../api/RtcTypes';
import { RtcLogger } from '../../internal/RtcLogger';

const TAG: string = "AgoraService"

interface AgoraSongLyricMeta {
  id?: string
  p?: number
  d?: number
  s?: number
}

interface AgoraSongLyricPayload {
  v?: number
  p?: string
  u?: string
  m1?: AgoraSongLyricMeta
}

export interface AgoraSongLyricInfo {
  songId: string
  progress: number
  source: 'cdn' | 'rtc'
  uid?: string
}

export interface AgoraAudioLevel { uid: number; volume: number }
export interface AgoraAudioLevelSample {
  channel: string
  sampledAtEpochMs: number
  levels: AgoraAudioLevel[]
}

// HAR 内部的 Agora SDK 与原生桥实现；不持有宿主页面，视频输出通过宿主接口连接。
export class AgoraService {
  private audioLevelObservers: Map<string, (sample: AgoraAudioLevelSample) => void> = new Map()
  private audioPolicyChannel: string = ''
  private roomAudioAllowedUids?: Set<number>
  private remoteAudioSources: Set<number> = new Set<number>()
  private roomAudioAppliedUids: Set<number> = new Set<number>()
  private roomAudioRestricted: boolean = false
  private localRtcUid: number = 0

  public hasAudioFrameSink(): boolean { return this.audioFrameSink !== undefined }

  public subscribeAudioLevels(owner: string, callback: (sample: AgoraAudioLevelSample) => void): () => void {
    this.audioLevelObservers.set(owner, callback)
    return (): void => {
      if (this.audioLevelObservers.get(owner) === callback) this.audioLevelObservers.delete(owner)
    }
  }
  private rtcEngine: RtcEngineEx | undefined = undefined;
  private audioSpectrum?: AudioSpectrum = undefined;
  private spectrumOwner: string = '';
  private spectrumUid: number = 0;
  private spectrumLocalUid: number = 0;
  private spectrumGeneration: number = 0;
  private spectrumActive: boolean = false;
  private spectrumCallback?: (bands: number[], timestamp: number) => void = undefined;

  public audioWaveNow(): number { return audioWaveNow() }

  public subscribeAudioWave(owner: string, uid: string,
    callback: (bands: number[], timestamp: number) => void): () => void {
    this.stopAudioSpectrum()
    this.spectrumOwner = owner
    const numberUid = Number(uid)
    this.spectrumUid = Number.isInteger(numberUid) && numberUid > 0 && numberUid <= 0xffffffff ? numberUid : 0
    this.spectrumCallback = callback
    this.applyAudioSpectrum()
    return () => {
      if (this.spectrumOwner !== owner) return
      this.stopAudioSpectrum()
      this.spectrumOwner = ''
      this.spectrumUid = 0
      this.spectrumCallback = undefined
    }
  }

  private stopAudioSpectrum(): void {
    ++this.spectrumGeneration
    this.audioSpectrum?.stop()
    this.spectrumActive = false
  }

  private applyAudioSpectrum(): void {
    if (this.spectrumActive || !this.spectrumOwner || !this.isJoin || !this.rtcEngine) return
    if (!this.audioSpectrum) this.audioSpectrum = new AudioSpectrum(this.rtcEngine.getNativeHandle())
    const generation = ++this.spectrumGeneration
    const code = this.audioSpectrum.start(this.spectrumLocalUid, this.spectrumUid,
      (uid: number, bands: number[], timestamp: number): void => {
        if (generation !== this.spectrumGeneration || !this.isJoin || uid !== this.spectrumUid) return
        this.spectrumCallback?.(bands, timestamp)
      })
    this.spectrumActive = code === 0
    if (code !== 0) RtcLogger.w(TAG, `audio spectrum start failed: ${code}`)
  }

  private native: MediaMetadata | undefined = undefined;
  private config: RtcEngineConfig = new RtcEngineConfig();
  private pusher: PusherNapi | undefined = undefined;
  private videoInputHost?: RtcVideoInputHost;
  private legacyHost?: RtcLegacyHost;
  private audioFrameSink?: RtcAudioFrameSink;
  private frameRate: number = 15;
  private width: number = 720;
  private height: number = 1280;
  private bitrate: number = 0;
  channelId: string = "";
  enableSpeechRecognizer: boolean = true;
  speechRecognizerService?: RtcLegacyAudioSink
  onUserJoined?: (uid: number, elapse: number) => void
  onUserOffline?: (uid: number, reason: number) => void
  onRemoteVideoAvailable?: (uid: number, available: boolean) => void
  onJoinChannelSuccess?: (channel: string, uid: number, elapsed: number) => void
  onLeaveChannel?: (stats: RtcStats) => void
  onSongLyricProgress?: (lyricInfo: AgoraSongLyricInfo) => void
  onConnectionStateChanged?: (state: number, reason: number) => void
  onSdkError?: (code: number) => void
  onStreamMessage?: (uid: number, data: Uint8Array) => void
  onMetadataReceived?: (data: Uint8Array) => void
  onVideoWindowError?: () => void
  private isJoin: boolean = false;
  private previewStarted: boolean = false;
  private surfaceId: string = ""; // agora桥阶层nativeImage
  private remoteAudioPlaybackMuted: boolean = false;
  private remoteAudioPlaybackMutedByUid: Set<number> = new Set<number>();

  currentInitToken: number = 0;
  destroyPromise: Promise<void> | null = null;

  public getIsJoin() {
    return this.isJoin
  }

  private shouldWarnRtcConnectionState(state: Constants.ConnectionState,
    reason: Constants.ConnectionChangedReason): boolean {
    if (state === Constants.ConnectionState.FAILED) {
      return true
    }
    switch (reason) {
      case Constants.ConnectionChangedReason.INTERRUPTED:
      case Constants.ConnectionChangedReason.BANNED_BY_SERVER:
      case Constants.ConnectionChangedReason.JOIN_FAILED:
      case Constants.ConnectionChangedReason.INVALID_APP_ID:
      case Constants.ConnectionChangedReason.INVALID_CHANNEL_NAME:
      case Constants.ConnectionChangedReason.INVALID_TOKEN:
      case Constants.ConnectionChangedReason.TOKEN_EXPIRED:
      case Constants.ConnectionChangedReason.REJECTED_BY_SERVER:
      case Constants.ConnectionChangedReason.KEEP_ALIVE_TIMEOUT:
      case Constants.ConnectionChangedReason.LOST:
      case Constants.ConnectionChangedReason.SAME_UID_LOGIN:
      case Constants.ConnectionChangedReason.TOO_MANY_BROADCASTERS:
      case Constants.ConnectionChangedReason.LICENSE_VALIDATION_FAILURE:
        return true
      default:
        return false
    }
  }

  private initHandler() {
    const initToken = this.currentInitToken
    const eventHandler: IRtcEngineEventHandler = {
      onAudioVolumeIndication: (speakers: AudioVolumeInfo[], _totalVolume: number): void => {
        if (initToken !== this.currentInitToken || !this.isJoin || !this.channelId) return
        const levels: AgoraAudioLevel[] = []
        for (const speaker of speakers) {
          const uid = speaker.uid === 0 ? this.localRtcUid : speaker.uid
          if (!Number.isInteger(uid) || uid <= 0 || uid > 0xffffffff || !Number.isInteger(speaker.volume) ||
            speaker.volume < 0 || speaker.volume > 255) continue
          levels.push({ uid: uid, volume: speaker.volume })
        }
        const sample: AgoraAudioLevelSample = {
          channel: this.channelId, sampledAtEpochMs: Date.now(), levels: levels
        }
        // 回调可增删订阅；新订阅从下一次采样开始接收，已取消的订阅不再交付。
        const observers = new Map<string, (value: AgoraAudioLevelSample) => void>(this.audioLevelObservers)
        observers.forEach((observer: (value: AgoraAudioLevelSample) => void, owner: string): void => {
          if (this.audioLevelObservers.get(owner) !== observer) return
          try { observer(sample) } catch (_) { RtcLogger.w(TAG, 'audio level observer failed') }
        })
      },
      onUserJoined: (uid: number, elapse: number) => {
        if (initToken !== this.currentInitToken) return
        RtcLogger.d(TAG,
          `[rtc][remote_user_joined] elapsed:${elapse}, replayMuted:${this.remoteAudioPlaybackMutedByUid.has(uid) ? 'true' : 'false'}`)
        this.remoteAudioSources.add(uid)
        if (this.roomAudioAllowedUids !== undefined) {
          this.roomAudioAppliedUids.delete(uid)
          this.reconcileRestrictedAudio('user_joined')
        } else if (this.remoteAudioPlaybackMutedByUid.has(uid)) {
          this.applyRemoteAudioPlaybackMuteByUid(uid, true, 'user_joined')
        }
        this.onUserJoined?.(uid, elapse)
      },
      onUserOffline: (uid: number, reason: number) => {
        if (initToken !== this.currentInitToken) return
        RtcLogger.d(TAG, `[rtc][remote_user_offline] reason:${reason}`)
        this.remoteAudioSources.delete(uid)
        this.roomAudioAppliedUids.delete(uid)
        this.onUserOffline?.(uid, reason)
      },
      onRemoteVideoStateChanged: (uid: number, state: Constants.RemoteVideoStreamState,
        reason: Constants.RemoteVideoStreamReason, _elapsed: number): void => {
        if (initToken !== this.currentInitToken) return
        if (state === Constants.RemoteVideoStreamState.STOPPED &&
          (reason === Constants.RemoteVideoStreamReason.REMOTE_MUTED ||
            reason === Constants.RemoteVideoStreamReason.REMOTE_OFFLINE)) {
          this.onRemoteVideoAvailable?.(uid, false)
        } else if (state === Constants.RemoteVideoStreamState.STARTING ||
          state === Constants.RemoteVideoStreamState.DECODING) {
          this.onRemoteVideoAvailable?.(uid, true)
        }
      },
      onJoinChannelSuccess: (channel: string, uid: number, elapsed: number) => {
        if (initToken !== this.currentInitToken) return
        RtcLogger.d(TAG, `[rtc][join_success] elapsed:${elapsed}`)
        this.isJoin = true
        this.localRtcUid = uid
        this.spectrumLocalUid = uid
        this.applyAudioSpectrum()
        this.applyRemoteAudioPlaybackMute('join_success')
        this.replayRemoteAudioPlaybackMuteByUid('join_success')
        // this.addPublishStream(this.rtmpUrl)
        this.onJoinChannelSuccess?.(channel, uid, elapsed)
        // this.localUid = uid
      },
      onRejoinChannelSuccess: (channel: string, uid: number, _elapsed: number) => {
        if (initToken !== this.currentInitToken || channel !== this.channelId) return
        this.isJoin = true
        this.localRtcUid = uid
        this.roomAudioRestricted = false
        this.roomAudioAppliedUids.clear()
        this.applyRemoteAudioPlaybackMute('rejoin')
        this.replayRemoteAudioPlaybackMuteByUid('rejoin')
      },
      onLeaveChannel: (stats: RtcStats) => {
        if (initToken !== this.currentInitToken) return
        RtcLogger.d(TAG, '[rtc][leave_success]')
        this.onLeaveChannel?.(stats)
      },
      onRtmpStreamingStateChanged: (url: string, state: Constants.RtmpStreamPublishState,
        reason: Constants.RtmpStreamPublishReason) => {
      },
      onConnectionStateChanged: (state: Constants.ConnectionState, reason: Constants.ConnectionChangedReason) => {
        if (initToken !== this.currentInitToken) return
        this.onConnectionStateChanged?.(state, reason)
        if (this.shouldWarnRtcConnectionState(state, reason)) {
          RtcLogger.w(TAG, `[rtc][connection][warn] state:${state}, reason:${reason}`)
        } else {
          RtcLogger.d(TAG, `[rtc][connection_state] state:${state}, reason:${reason}`)
        }
      },
      onError: (err: Constants.ErrorCode, _message: string) => {
        if (initToken !== this.currentInitToken) return
        this.onSdkError?.(err)
        RtcLogger.e(TAG, `[rtc][sdk_error] err:${err}`);
      },
      onStreamMessage: (uid: number, streamId: number, data: Uint8Array) => {
        if (initToken !== this.currentInitToken) return
        this.onStreamMessage?.(uid, data)
        const decoded = this.legacyHost?.decodeSei(data)
        if (decoded !== undefined) {
          this.handleSongLyricPayloadFromString(decoded)
        }
      }
    }
    this.config.mEventHandler = eventHandler;
  }

  private handleSongLyricPayloadFromString(str: string) {
    try {
      const payload: AgoraSongLyricPayload = JSON.parse(str) as AgoraSongLyricPayload
      const songId = payload.m1?.id ?? ''
      const uid = (payload.u?.toString() ?? '').trim()
      const progress = Number(payload.m1?.p ?? 0)
      if (songId && progress >= 0) {
        this.onSongLyricProgress?.({ songId: songId, progress: progress, source: 'rtc', uid: uid })
      }
    } catch (_error) {
    }
  }

  public setSpeechRecognizerService(speechRecognizerService: RtcLegacyAudioSink) {
    this.speechRecognizerService = speechRecognizerService
  }

  public async init(context: Context, appId: string, videoInputHost: RtcLegacyHost,
    enableSpeechRecognizer: boolean = true): Promise<boolean> {
    this.videoInputHost = videoInputHost
    this.legacyHost = videoInputHost
    RtcLogger.configure(videoInputHost.logSink)
    this.audioFrameSink = undefined
    return this.initCore(context, appId, enableSpeechRecognizer)
  }

  public async initWithHost(context: Context, appId: string, videoInputHost?: RtcVideoInputHost,
    audioFrameSink?: RtcAudioFrameSink): Promise<boolean> {
    // 统一会话使用此入口；采集和 PCM 通过可选接口注入，不要求宿主实现旧版业务回调。
    this.videoInputHost = videoInputHost
    this.legacyHost = undefined
    this.audioFrameSink = audioFrameSink?.shouldCapture?.() === false ? undefined : audioFrameSink
    return this.initCore(context, appId, false)
  }

  private async initCore(context: Context, appId: string,
    enableSpeechRecognizer: boolean): Promise<boolean> {
    const initToken = ++this.currentInitToken;
    if (this.destroyPromise) {
      await this.destroyPromise
    }
    if (initToken !== this.currentInitToken) {
      return false
    }
    this.enableSpeechRecognizer = enableSpeechRecognizer
    if (this.rtcEngine) {
      RtcLogger.d(TAG, 'init rtcEngine already exists')
      return true;
    }

    this.config.mContext = context
    this.config.mAppId = appId
    this.initHandler()
    try {
      this.rtcEngine = RtcEngine.create(this.config) as RtcEngineEx;
    } catch (e) {
      RtcLogger.e(TAG, `[rtc][init][create_engine_fail] error:${RtcLogger.errorSummary(e)}`)
    }
    const nativeHandle: bigint = this.rtcEngine?.getNativeHandle() ?? 0n
    RtcLogger.d(TAG, 'init create rtcEngine')
    if (!nativeHandle) {
      await this.destroy(initToken)
      RtcLogger.e(TAG, 'RtcEngine create failed')
      return false
    }
    this.pusher = new PusherNapi(nativeHandle)
    this.native = new MediaMetadata(nativeHandle);
    this.native.enable(true)
    this.applyRemoteAudioPlaybackMute('init')
    this.native.setCall((buffer: ArrayBuffer)=>{
      if (initToken !== this.currentInitToken) return
      const rawData = new Uint8Array(buffer)
      this.onMetadataReceived?.(rawData)
      RtcLogger.d(TAG, `onMetadataReceived raw length=${rawData.length}`)
      const decoded = this.legacyHost?.decodeSei(rawData)
      if (decoded !== undefined) {
        this.handleSongLyricPayloadFromString(decoded)
      } else {
        RtcLogger.d(TAG, `onMetadataReceived unwrapSeiData return null`)
      }
    })
    if (this.enableSpeechRecognizer || this.audioFrameSink) {
      const audioFrameInfo: AudioFrameInfo = new AudioFrameInfo("channel", 16000, 1, 320)
      this.pusher?.openAudioFrameCall(this.rtcEngine?.getNativeHandle() ?? 0n, audioFrameInfo, (data: ArrayBuffer) => {
        if (initToken !== this.currentInitToken) return
        this.speechRecognizerService?.onFrame(data)
        this.audioFrameSink?.onFrame(data, 16000, 1)
      })
      if (this.enableSpeechRecognizer) {
        this.speechRecognizerService?.onStart()
      }
      this.audioFrameSink?.onStart?.()
    }
    return true
  }

  /**
   * @param width
   * @param height
   * @param frameRate
   * @param bitrate
   * @param rtmpUrl
   * @description 视频房配置声网
   * */
  public videoConfigEngineEx(width: number, height: number, frameRate: number, bitrate: number, rtmpUrl: string) {
    this.width = width
    this.height = height
    this.frameRate = frameRate
    this.bitrate = bitrate
    let encoderConfig = new VideoEncoderConfiguration()
    encoderConfig.dimensions = new VideoDimensions(width, height)
    encoderConfig.frameRate = frameRate
    encoderConfig.bitrate = bitrate
    encoderConfig.orientationMode = OrientationMode.ORIENTATION_MODE_ADAPTIVE
    this.rtcEngine?.setVideoEncoderConfiguration(encoderConfig)
    this.rtcEngine?.enableVideo()
    this.rtcEngine?.setExternalVideoSource(true, true, Constants.ExternalVideoSourceType.VIDEO_FRAME)
  }

  /**
   * @description 语音房配置声网
   * */
  public AudioConfigEngineEx() {
    this.rtcEngine?.enableAudio()
    this.rtcEngine?.enableVideo()
    this.rtcEngine?.enableAudioVolumeIndication(1000, 3, true)
    this.rtcEngine?.setAudioProfile(Constants.AudioProfileType.DEFAULT)
    this.rtcEngine?.setAudioScenario(Constants.AudioScenarioType.DEFAULT)
  }

  /**
   * @param isBroadcaster
   * @description 设置角色
   * */
  public setRtcRole(isBroadcaster: boolean): boolean {
    return this.rtcEngine?.setClientRole(isBroadcaster ? Constants.ClientRole.BROADCASTER : Constants.ClientRole.AUDIENCE) === 0
  }

  /**
   * @param enable
   * @description 开关音频采集，同时停止推送音频流
   * */
  public enableLocalAudio(enable: boolean): boolean {
    return this.rtcEngine?.enableLocalAudio(enable) === 0
  }

  public setRoomAudioPolicy(token: number, channel: string, uids?: number[]): boolean {
    if (!channel || token !== this.currentInitToken || (this.channelId && this.channelId !== channel)) return false
    const hadCustom = this.roomAudioAllowedUids !== undefined
    this.audioPolicyChannel = channel
    this.roomAudioAllowedUids = uids === undefined ? undefined : new Set<number>(uids)
    if (!this.isJoin) return true
    if (this.roomAudioAllowedUids !== undefined) return this.reconcileRestrictedAudio('room_subscription')
    if (hadCustom || this.roomAudioRestricted) {
      const restored = this.applyRemoteAudioPlaybackMute('room_subscription_clear')
      this.replayRemoteAudioPlaybackMuteByUid('room_subscription_clear')
      return restored
    }
    return true
  }

  public muteRemoteAudioPlayback(mute: boolean, source: string = ''): boolean {
    this.remoteAudioPlaybackMuted = mute
    const applied = this.applyRemoteAudioPlaybackMute(source)
    if (!mute && this.roomAudioAllowedUids === undefined) this.replayRemoteAudioPlaybackMuteByUid(source)
    return applied
  }

  public muteRemoteAudioPlaybackByUid(uid: string | number, mute: boolean, source: string = ''): boolean {
    const uidNumber = this.normalizeRemoteAudioUid(uid)
    if (uidNumber === 0) {
      RtcLogger.w(TAG, `[rtc][remote_audio_mute_uid][invalid_uid] mute:${mute ? 'true' : 'false'}, source:${source}`)
      return false
    }
    if (mute) {
      this.remoteAudioPlaybackMutedByUid.add(uidNumber)
    } else {
      this.remoteAudioPlaybackMutedByUid.delete(uidNumber)
    }
    return this.roomAudioAllowedUids !== undefined ? this.reconcileRestrictedAudio(source) :
      this.applyRemoteAudioPlaybackMuteByUid(uidNumber, mute || this.remoteAudioPlaybackMuted, source)
  }

  public replayRemoteAudioPlaybackMuteByUid(source: string = ''): void {
    if (this.roomAudioAllowedUids !== undefined) {
      this.reconcileRestrictedAudio(source)
      return
    }
    this.remoteAudioPlaybackMutedByUid.forEach((uid: number) => {
      this.applyRemoteAudioPlaybackMuteByUid(uid, true, source)
    })
  }

  public clearRemoteAudioPlaybackMuteByUid(source: string = ''): void {
    if (this.remoteAudioPlaybackMutedByUid.size === 0) {
      return
    }
    const mutedUids: number[] = Array.from(this.remoteAudioPlaybackMutedByUid)
    this.remoteAudioPlaybackMutedByUid.clear()
    if (this.roomAudioAllowedUids !== undefined) this.reconcileRestrictedAudio(source)
    else mutedUids.forEach((uid: number) => {
      this.applyRemoteAudioPlaybackMuteByUid(uid, this.remoteAudioPlaybackMuted, source)
    })
  }

  private normalizeRemoteAudioUid(uid: string | number): number {
    const text = typeof uid === 'number' ? uid.toString() : uid.trim()
    const uidNumber = Number(text)
    if (!Number.isFinite(uidNumber) || uidNumber <= 0) {
      return 0
    }
    return uidNumber
  }

  private applyRemoteAudioPlaybackMuteByUid(uid: number, mute: boolean, source: string = ''): boolean {
    if (!this.rtcEngine) {
      RtcLogger.d(TAG, `[rtc][remote_audio_mute_uid][pending] mute:${mute ? 'true' : 'false'}, source:${source}`)
      return false
    }
    if (!mute && !this.isJoin) {
      return true
    }
    const ret = this.rtcEngine.muteRemoteAudioStream(uid, mute)
    if (ret !== 0) {
      RtcLogger.w(TAG,
        `[rtc][remote_audio_mute_uid][fail] mute:${mute ? 'true' : 'false'}, source:${source}, ret:${ret}`)
    } else {
      RtcLogger.d(TAG,
        `[rtc][remote_audio_mute_uid] mute:${mute ? 'true' : 'false'}, source:${source}, ret:${ret}`)
    }
    return ret === 0
  }

  private applyRemoteAudioPlaybackMute(source: string = ''): boolean {
    if (this.roomAudioAllowedUids !== undefined) return this.reconcileRestrictedAudio(source)
    if (!this.rtcEngine) {
      RtcLogger.d(TAG, `[rtc][remote_audio_mute][pending] mute:${this.remoteAudioPlaybackMuted ? 'true' : 'false'}, source:${source}`)
      return false
    }
    // 入房前只保存静音意图；join 的 autoSubscribeAudio 已按该状态配置，
    // muteAllRemoteAudioStreams 要等 onJoinChannelSuccess 后才能调用。
    if (!this.isJoin) {
      return true
    }
    const ret = this.rtcEngine.muteAllRemoteAudioStreams(this.remoteAudioPlaybackMuted)
    if (ret !== 0) {
      RtcLogger.w(TAG,
        `[rtc][remote_audio_mute][fail] mute:${this.remoteAudioPlaybackMuted ? 'true' : 'false'}, source:${source}, ret:${ret}`)
    } else {
      this.roomAudioRestricted = false
      this.roomAudioAppliedUids.clear()
      RtcLogger.i(TAG,
        `[rtc][remote_audio_mute] mute:${this.remoteAudioPlaybackMuted ? 'true' : 'false'}, source:${source}`)
    }
    return ret === 0
  }

  private reconcileRestrictedAudio(source: string): boolean {
    const allowed = this.roomAudioAllowedUids
    if (allowed === undefined || !this.rtcEngine || !this.isJoin) return true
    if (!this.roomAudioRestricted) {
      const code = this.rtcEngine.muteAllRemoteAudioStreams(true)
      if (code !== 0) {
        RtcLogger.w(TAG, `[rtc][room_subscription_baseline][fail] source:${source}, ret:${code}`)
        return false
      }
      this.roomAudioRestricted = true
      this.roomAudioAppliedUids.clear()
    }
    const nextUids = new Set<number>()
    if (!this.remoteAudioPlaybackMuted) allowed.forEach((uid: number): void => {
      if (uid !== this.localRtcUid && this.remoteAudioSources.has(uid) && !this.remoteAudioPlaybackMutedByUid.has(uid)) {
        nextUids.add(uid)
      }
    })
    let ok = true
    this.roomAudioAppliedUids.forEach((uid: number): void => {
      if (!nextUids.has(uid)) {
        if (this.applyRemoteAudioPlaybackMuteByUid(uid, true, source)) this.roomAudioAppliedUids.delete(uid)
        else ok = false
      }
    })
    if (!ok) return false
    nextUids.forEach((uid: number): void => {
      if (!this.roomAudioAppliedUids.has(uid)) {
        if (this.applyRemoteAudioPlaybackMuteByUid(uid, false, source)) this.roomAudioAppliedUids.add(uid)
        else ok = false
      }
    })
    return ok
  }

  private clearRoomAudioPolicy(): void {
    this.audioPolicyChannel = ''
    this.roomAudioAllowedUids = undefined
    this.roomAudioAppliedUids.clear()
    this.remoteAudioSources.clear()
    this.roomAudioRestricted = false
    this.localRtcUid = 0
  }

  private videoGeneration: number = 0
  private videoOpening: boolean = false

  private startPushVideo(): boolean {
    if (this.surfaceId || this.videoOpening) return true
    const generation = ++this.videoGeneration
    const nativeHandle = this.rtcEngine?.getNativeHandle() ?? 0n
    RtcLogger.d(TAG, 'agoraRtc startPushVideo')
    if (!nativeHandle) {
      RtcLogger.e(TAG, '[rtc][start_push_video][fail] reason:no_native_handle')
      return false
    }
    if (!this.pusher || !this.videoInputHost) return false
    this.videoOpening = true
    try {
      // openRtc 原生接口返回 void，不能按数值错误码判断；Surface 就绪由回调通知。
      this.pusher.openRtc(nativeHandle, this.frameRate, this.width, this.height,
        (i_surfaceId: string) => {
          if (generation !== this.videoGeneration) return
          this.videoOpening = false
          RtcLogger.i(TAG, 'agoraRtc startPushVideo surface ready')
          this.surfaceId = i_surfaceId
          try {
            this.videoInputHost?.updateInputSurface(this.surfaceId, this.width, this.height, true)
          } catch (error) {
            this.onVideoWindowError?.()
            RtcLogger.e(TAG,
              `[rtc][start_push_video][set_window_fail] error:${RtcLogger.errorSummary(error)}`)
          }
        })
    } catch (error) {
      this.videoOpening = false
      this.onVideoWindowError?.()
      RtcLogger.e(TAG, `[rtc][start_push_video][fail] error:${RtcLogger.errorSummary(error)}`)
      return false
    }
    return true
  }

  /**
   * @param roleType
   * @description 获取媒体选项
   * */
  private getMediaOption(roleType: Constants.ClientRole = Constants.ClientRole.AUDIENCE,
    publishCustomVideoTrack: boolean = true) {
    let mediaOption = new ChannelMediaOptions();
    mediaOption.publishCustomVideoTrack = publishCustomVideoTrack
    mediaOption.publishMicrophoneTrack = true;
    mediaOption.autoSubscribeVideo = true;
    mediaOption.autoSubscribeAudio = this.roomAudioAllowedUids === undefined && !this.remoteAudioPlaybackMuted;
    mediaOption.channelProfile = Constants.ChannelProfile.LIVE_BROADCASTING;
    mediaOption.clientRoleType = roleType;
    return mediaOption;
  }

  /**
   * @param enable
   * @description 开关视频采集。
   * */
  private enableLocalVideo(enable: boolean, roleType: Constants.ClientRole = Constants.ClientRole.AUDIENCE): boolean {
    const enabled = this.rtcEngine?.enableLocalVideo(enable)
    const mediaOption = this.getMediaOption(roleType, enable);
    const updated = this.rtcEngine?.updateChannelMediaOptions(mediaOption);
    return enabled === 0 && updated === 0
  }

  /**
   * @description 启动语音房视频推流
   * */
  public startPRoomVideo() {
    this.startLocalVideo()
  }

  /**
   * @description 启动本地视频推流，不重复加入频道。
   * */
  public startLocalVideo(profile?: RtcVideoProfile): boolean {
    if (profile) {
      this.width = profile.width
      this.height = profile.height
      this.frameRate = profile.frameRate
      this.bitrate = profile.bitrate
    }
    let encoderConfig = new VideoEncoderConfiguration()
    encoderConfig.dimensions = new VideoDimensions(this.width, this.height)
    encoderConfig.frameRate = this.frameRate
    encoderConfig.bitrate = this.bitrate
    encoderConfig.orientationMode = OrientationMode.ORIENTATION_MODE_ADAPTIVE
    const encoded = this.rtcEngine?.setVideoEncoderConfiguration(encoderConfig)
    const external = this.rtcEngine?.setExternalVideoSource(true, true, Constants.ExternalVideoSourceType.VIDEO_FRAME)
    const enabled = this.enableLocalVideo(true, Constants.ClientRole.BROADCASTER)
    if (encoded !== 0 || external !== 0 || !enabled) {
      this.disableFailedVideoStart()
      return false
    }
    if (!this.startPushVideo()) {
      this.disableFailedVideoStart()
      return false
    }
    if (this.rtcEngine?.startPreview(Constants.VideoSourceType.CUSTOM) === 0) {
      this.previewStarted = true
      return true
    }
    // Surface 可能已交给异步 CameraKit；通知宿主先停采集，再解绑原生桥。
    this.disableFailedVideoStart()
    this.onVideoWindowError?.()
    return false
  }

  private disableFailedVideoStart(): void {
    this.rtcEngine?.enableLocalVideo(false)
    const mediaOption = new ChannelMediaOptions()
    mediaOption.publishCustomVideoTrack = false
    this.rtcEngine?.updateChannelMediaOptions(mediaOption)
  }

  /**
   * @description 停止本地视频推流，保留当前 RTC 频道和音频状态。
   * */
  public stopLocalVideo(): boolean {
    const stopped = this.stopPushVideo()
    const preview = this.previewStarted ? this.rtcEngine?.stopPreview(Constants.VideoSourceType.CUSTOM) : 0
    if (preview === 0) this.previewStarted = false
    const disabled = this.rtcEngine?.enableLocalVideo(false)
    // 异步关视频可能晚于下麦切换观众；此处只关视频轨道，不能覆盖角色或音频设置。
    const mediaOption = new ChannelMediaOptions()
    mediaOption.publishCustomVideoTrack = false
    const updated = this.rtcEngine?.updateChannelMediaOptions(mediaOption)
    return stopped && preview === 0 && disabled === 0 && updated === 0
  }

  /**
   * @param token
   * @param channelId
   * @param uid
   * @description 以视频的方式加入RTC频道
   * */
  public joinChannelWithVideo(token: string, channelId: string, uid: number): boolean {
    this.channelId = channelId
    let mediaOption = this.getMediaOption(Constants.ClientRole.BROADCASTER, true)
    if (!this.startPushVideo()) return false
    const joinRet = this.rtcEngine?.joinChannelWithOptions(token, channelId, uid, mediaOption);
    if (joinRet !== 0) {
      RtcLogger.e(TAG, `[rtc][join][fail] media:video, ret:${joinRet ?? ''}`);
    } else {
      RtcLogger.d(TAG, `agoraRtc joinChannelWithOptions:${joinRet}`);
    }
    const ret = this.rtcEngine?.startPreview(Constants.VideoSourceType.CUSTOM)
    if (ret === 0) this.previewStarted = true
    if (ret !== 0) {
      RtcLogger.e(TAG, `[rtc][start_preview][fail] media:video, ret:${ret ?? ''}`);
    } else {
      RtcLogger.d(TAG, `agoraRtc startPreview:${ret}`);
    }
    return joinRet === 0 && ret === 0
  }

  /**
   * @param token
   * @param channelId
   * @param uid
   * @description 以音频的方式加入RTC频道
   * */
  public joinChannelWithAudio(token: string, channelId: string, uid: number, roleType: Constants.ClientRole,
    mute: boolean): boolean {
    if (this.audioPolicyChannel && this.audioPolicyChannel !== channelId) this.clearRoomAudioPolicy()
    this.channelId = channelId
    this.localRtcUid = uid
    let mediaOption = this.getMediaOption(roleType, false)
    let ret = this.rtcEngine?.joinChannelWithOptions(token, channelId, uid, mediaOption);
    if (ret !== 0) {
      RtcLogger.e(TAG, `[rtc][join][fail] media:audio, role:${roleType}, mute:${mute ? 'true' : 'false'}, ret:${ret ?? ''}`);
    } else {
      RtcLogger.d(TAG, `agoraRtc joinChannelWithOptions:${ret}`);
    }
    const audioRet = this.rtcEngine?.enableLocalAudio(!mute) //默认闭麦
    const videoRet = this.rtcEngine?.enableLocalVideo(false); //默认关闭视频模块
    const muted = this.applyRemoteAudioPlaybackMute('join_audio')
    this.replayRemoteAudioPlaybackMuteByUid('join_audio')
    return ret === 0 && audioRet === 0 && videoRet === 0 && muted
  }

  public setupRemoteVideo(canvas: VideoCanvas): boolean {
    const ret = this.rtcEngine?.setupRemoteVideo(canvas)
    if (ret !== 0) {
      RtcLogger.e(TAG,
        `[rtc][setup_remote_video][fail] ret:${ret ?? ''}`)
    }
    return ret === 0
  }

  public setupLocalVideo(canvas: VideoCanvas): boolean {
    const i_err = this.rtcEngine?.setupLocalVideo(canvas)
    if (i_err !== 0) {
      RtcLogger.e(TAG, `[rtc][setup_local_video][fail] ret:${i_err ?? ''}`)
    } else {
      RtcLogger.d(TAG, `agoraRtc setupLocalVideo:${i_err}`)
    }
    return i_err === 0
  }

  public stopPushVideo(): boolean {
    // 先让迟到的开视频回调失效，再断开宿主输出，最后关闭原生 RTC 输入。
    ++this.videoGeneration
    this.videoOpening = false
    let stopped = true
    if (this.surfaceId) {
      RtcLogger.d(TAG, 'stopPushVideo')
      try {
        this.videoInputHost?.updateInputSurface(this.surfaceId, this.width, this.height, false)
        this.surfaceId = ""
      } catch (error) {
        stopped = false
        this.onVideoWindowError?.()
        RtcLogger.e(TAG, `[rtc][stop_push_video][set_window_fail] error:${RtcLogger.errorSummary(error)}`)
      }
    }
    const code = this.pusher?.closeRtc()
    return stopped && (code === undefined || code === 0)
  }

  public leaveChannel() {
    this.stopAudioSpectrum()
    this.spectrumLocalUid = 0
    const wasRemoteAudioPlaybackMuted = this.remoteAudioPlaybackMuted
    this.remoteAudioPlaybackMuted = false
    if (wasRemoteAudioPlaybackMuted) {
      this.applyRemoteAudioPlaybackMute('leave')
    }
    if (!this.stopPushVideo()) throw new Error('RTC video window cleanup failed')
    if (this.previewStarted) {
      if (this.rtcEngine?.stopPreview(Constants.VideoSourceType.CUSTOM) !== 0) {
        throw new Error('RTC video preview cleanup failed')
      }
      this.previewStarted = false
    }
    if (this.isJoin) {
      this.isJoin = false
      const code = this.rtcEngine?.leaveChannel()
      if (code !== 0) {
        RtcLogger.w(TAG, `[rtc][leave][fail] ret:${code ?? ''}`)
      } else {
        RtcLogger.d(TAG, `leaveChannel code = ${code}`)
      }
      if (this.enableSpeechRecognizer || this.audioFrameSink) {
        this.pusher?.closeAudioFrameCall()
      }
    }
    this.channelId = ''
    this.clearRoomAudioPolicy()
  }

  public async destroy(token: number) {
    if (this.destroyPromise) {
      // Cancel an initialization queued behind the old engine's destruction.
      if (token === this.currentInitToken) this.currentInitToken++
      const pending = this.destroyPromise
      try { await pending } catch (_error) {
        // Concurrent callers share one retry, rather than destroying the SDK twice.
        if (this.destroyPromise === pending) this.destroyPromise = RtcEngine.destroy()
        await this.destroyPromise
      }
      this.destroyPromise = null
      return
    }
    if (token !== this.currentInitToken) return
    if (this.rtcEngine != undefined) {
      const nativeHandle = this.rtcEngine?.getNativeHandle() ?? 0n
      const wasJoined = this.isJoin
      this.clearRemoteAudioPlaybackMuteByUid('destroy')
      this.leaveChannel()
      if (!wasJoined && (this.enableSpeechRecognizer || this.audioFrameSink)) this.pusher?.closeAudioFrameCall()
      this.audioFrameSink = undefined
      this.audioSpectrum?.close()
      this.audioSpectrum = undefined
      this.destroyPromise = RtcEngine.destroy()
      this.currentInitToken++
      this.rtcEngine = undefined;
      RtcLogger.d(TAG, 'agoraRtc destroy')
      await this.destroyPromise
      this.destroyPromise = null
    } else {
      this.previewStarted = false
      this.remoteAudioPlaybackMuted = false
      this.remoteAudioPlaybackMutedByUid.clear()
      this.audioFrameSink = undefined
      this.channelId = ''
      this.clearRoomAudioPolicy()
    }
  }
}

export const agoraService: AgoraService = new AgoraService();
