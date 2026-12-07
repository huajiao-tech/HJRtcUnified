import { RtcProviderAdapter, RtcProviderEvents } from '../provider/RtcProviderAdapter'
import { RtcProviderFactory } from '../provider/RtcProviderFactory'
import {
  RTC_AGORA, RTC_TRTC, RTC_ZEGO, TRTC_LIVE, TRTC_VOICE_CHAT_ROOM,
  RtcAudioLevelSample,
  RtcCapability, RtcConnectionState, RtcError, RtcErrorCode, RtcEvent, RtcEventCallbackListener, RtcEventListener, RtcJoinRequest,
  RtcResult, RtcSessionOptions, RtcSubmitResult, RtcSubscription, RtcRole, RtcSessionState, RtcRemoteStream
} from './RtcTypes'

function failure(code: RtcErrorCode, retryable: boolean = false): RtcError {
  return { code: code, retryable: retryable }
}

// 原生引擎同一时间只交给一个会话；释放失败时保留占用，避免新会话接管未清干净的资源。
let activeSession: RtcSession | undefined
let nextSessionId: number = 0

function claim(session: RtcSession): boolean {
  if (activeSession && activeSession !== session) return false
  activeSession = session
  return true
}

function relinquish(session: RtcSession): void {
  if (activeSession === session) activeSession = undefined
}

class RtcSubscriptionHandle implements RtcSubscription {
  private stop: () => void
  private disposed: boolean = false
  private disposing: boolean = false

  constructor(stop: () => void) {
    this.stop = stop
  }

  dispose(): void {
    if (this.disposed || this.disposing) return
    this.disposing = true
    try {
      this.stop()
      this.disposed = true
    } finally {
      // SDK 同步回调再次取消时不重入；抛错后仍允许调用方重试。
      this.disposing = false
    }
  }
}

interface PendingConfirmedJoin {
  resolve: (result: RtcResult) => void
  subscription?: RtcSubscription
}

class SessionProviderEvents implements RtcProviderEvents {
  private onJoined: () => void
  private onLeft: () => void
  private onRemoteJoined: (userId: string) => void
  private onRemoteLeft: (userId: string) => void
  private onRemoteVideoAvailable: (userId: string, available: boolean) => void
  private onData: (userId: string, payload: Uint8Array) => void
  private onLocalVideoFrame: (data: ArrayBuffer, width: number, height: number) => void
  private onConnection: (state: RtcConnectionState) => void
  private onRoleChanged: (role: RtcRole) => void
  private onFailure: (code: RtcErrorCode, role?: RtcRole) => void

  constructor(onJoined: () => void, onLeft: () => void, onRemoteJoined: (userId: string) => void,
    onRemoteLeft: (userId: string) => void,
    onRemoteVideoAvailable: (userId: string, available: boolean) => void,
    onData: (userId: string, payload: Uint8Array) => void,
    onConnection: (state: RtcConnectionState) => void, onFailure: (code: RtcErrorCode, role?: RtcRole) => void,
    onLocalVideoFrame: (data: ArrayBuffer, width: number, height: number) => void,
    onRoleChanged: (role: RtcRole) => void) {
    this.onJoined = onJoined
    this.onLeft = onLeft
    this.onRemoteJoined = onRemoteJoined
    this.onRemoteLeft = onRemoteLeft
    this.onRemoteVideoAvailable = onRemoteVideoAvailable
    this.onData = onData
    this.onConnection = onConnection
    this.onRoleChanged = onRoleChanged
    this.onFailure = onFailure
    this.onLocalVideoFrame = onLocalVideoFrame
  }

  joined(): void { this.onJoined() }
  left(): void { this.onLeft() }
  remoteUserJoined(userId: string): void { this.onRemoteJoined(userId) }
  remoteUserLeft(userId: string): void { this.onRemoteLeft(userId) }
  remoteVideoAvailable(userId: string, available: boolean): void {
    this.onRemoteVideoAvailable(userId, available)
  }
  dataMessage(userId: string, payload: Uint8Array): void { this.onData(userId, payload) }
  localVideoFrame(data: ArrayBuffer, width: number, height: number): void {
    this.onLocalVideoFrame(data, width, height)
  }
  connectionState(state: RtcConnectionState): void { this.onConnection(state) }
  roleChanged(role: RtcRole): void { this.onRoleChanged(role) }
  failure(code: RtcErrorCode, role?: RtcRole): void { this.onFailure(code, role) }
}

/**
 * 统一会话门面：管理状态、事件与释放顺序，厂商参数转换由内部 adapter 承担。
 * 普通接入：createSession → subscribe → joinConfirmed → 控制音视频 → await release。
 * 需要提前准备视频时：先 prepare，再准备宿主采集，最后使用相同请求提交入房。
 * leave 清理本轮资源后允许重入；release 一旦发起，此对象就只允许继续完成清理。
 * 本类不请求业务 token、不决定上下麦权限，也不创建宿主摄像头或美颜实例。
 */
export class RtcSession {
  private adapter?: RtcProviderAdapter
  private options: RtcSessionOptions
  private listeners: RtcEventListener[] = []
  private localVideoListeners: Array<(data: ArrayBuffer, width: number, height: number) => void> = []
  private id: string = ''
  // channelId 在 prepare 时就赋值；非空只说明已有目标频道，是否入房成功必须看 state。
  private channelId: string = ''
  // 使上一轮初始化、入房的迟到回调失效，防止退出或切房后更新新会话状态。
  private generation: number = 0
  // 与 SDK 回调代次分开：取消正在等待旧资源清理的 prepare/submitJoin 请求。
  private cancellationGeneration: number = 0
  private state: RtcSessionState = 'idle'
  private preparedProvider: string = ''
  private preparedUserId: string = ''
  private spectrumStop?: () => void
  private audioLevelStops: Array<() => void> = []
  private nextAudioLevelSubscription: number = 0
  private cleanupPending?: Promise<void>
  // releaseRequested 表示永久退出意图，不等于销毁已完成；清理中/失败时仍需保留资源引用。
  private releaseRequested: boolean = false
  private joinTimer?: number
  private pendingJoinError?: RtcErrorCode
  private confirmedJoin?: PendingConfirmedJoin

  constructor(options: RtcSessionOptions) {
    this.options = options
  }

  private emit(event: RtcEvent): void {
    // 回调内可能新增或取消订阅：本次只遍历快照，并跳过已被取消的观察者。
    const snapshot = this.listeners.slice()
    snapshot.forEach((listener: RtcEventListener) => {
      if (this.listeners.indexOf(listener) < 0) return
      try { listener.onEvent(event) } catch (_error) {
        // 单个宿主回调抛错不能打断 SDK 清理，也不能阻止其他观察者接收事件。
      }
    })
  }

  /** 建议在提交入房前订阅；观察者退出时 dispose，不会因此退出 RTC 房间。 */
  public subscribe(listener: RtcEventListener): RtcSubscription {
    if (this.releaseRequested) return new RtcSubscriptionHandle((): void => {})
    this.listeners.push(listener)
    return new RtcSubscriptionHandle((): void => {
      const index = this.listeners.indexOf(listener)
      if (index >= 0) this.listeners.splice(index, 1)
    })
  }

  /** 本地自定义视频帧仅供画面组件展示，不改变采集或发送状态。 */
  public subscribeLocalVideoFrames(callback: (data: ArrayBuffer, width: number, height: number) => void): RtcSubscription {
    if (this.releaseRequested) return new RtcSubscriptionHandle((): void => {})
    this.localVideoListeners.push(callback)
    return new RtcSubscriptionHandle((): void => {
      const index = this.localVideoListeners.indexOf(callback)
      if (index >= 0) this.localVideoListeners.splice(index, 1)
    })
  }

  public getState(): RtcSessionState { return this.state }
  public currentChannelId(): string { return this.channelId }

  public supports(capability: RtcCapability): boolean {
    // 依赖已创建的适配器及宿主配置；prepare 前返回 false，不代表厂商永久不支持。
    if (this.releaseRequested || this.state === 'leaving' || this.state === 'failed') return false
    return this.adapter?.supports(capability) ?? false
  }

  private validRequest(request: RtcJoinRequest): RtcError | undefined {
    if (!request || typeof request.provider !== 'string' || !request.provider.trim() ||
      typeof request.channelId !== 'string' || !request.channelId.trim() ||
      typeof request.userId !== 'string' || !request.userId.trim() ||
      !request.credential || typeof request.credential !== 'object' ||
      request.provider !== request.credential.provider) return failure('invalid-request')
    if (request.role !== 'audience' && request.role !== 'broadcaster') return failure('invalid-request')
    if (request.mediaMode !== 'audio' && request.mediaMode !== 'video') return failure('invalid-request')
    if (typeof request.localAudioEnabled !== 'boolean' || typeof request.localVideoEnabled !== 'boolean' ||
      (request.remoteAudioPlaybackMuted !== undefined &&
        typeof request.remoteAudioPlaybackMuted !== 'boolean')) return failure('invalid-request')
    if (request.localVideoEnabled && request.mediaMode !== 'video') return failure('invalid-request')
    if (request.videoProfile !== undefined &&
      (!request.videoProfile || typeof request.videoProfile !== 'object' ||
      !Number.isFinite(request.videoProfile.width) || request.videoProfile.width <= 0 ||
      !Number.isFinite(request.videoProfile.height) || request.videoProfile.height <= 0 ||
      !Number.isFinite(request.videoProfile.frameRate) || request.videoProfile.frameRate <= 0 ||
      !Number.isFinite(request.videoProfile.bitrate) || request.videoProfile.bitrate <= 0)) return failure('invalid-request')
    // 公开类型只能约束编译期；服务端 JSON 仍需在装载厂商 adapter 前检查字段类型。
    if (request.provider === RTC_AGORA) {
      if (typeof request.credential.appId !== 'string' ||
        typeof request.credential.token !== 'string') return failure('invalid-request')
    } else if (request.provider === RTC_TRTC) {
      if (!Number.isInteger(request.credential.sdkAppId) ||
        typeof request.credential.userSig !== 'string' ||
        (request.credential.scene !== TRTC_LIVE && request.credential.scene !== TRTC_VOICE_CHAT_ROOM) ||
        (request.credential.privateMapKey !== undefined &&
          typeof request.credential.privateMapKey !== 'string')) return failure('invalid-request')
    } else if (request.provider === RTC_ZEGO) {
      if (!Number.isInteger(request.credential.appId) || typeof request.credential.token !== 'string' ||
        (request.publishStreamId !== undefined && typeof request.publishStreamId !== 'string')) {
        return failure('invalid-request')
      }
    }
    return undefined
  }

  private createProviderEvents(generation: number, sessionId: string): SessionProviderEvents {
    return new SessionProviderEvents((): void => {
      if (generation !== this.generation || this.state !== 'joining') return
      this.clearJoinTimer()
      this.state = 'joined'
      this.emit({ type: 'joined', sessionId: sessionId })
    }, (): void => {
      if (generation !== this.generation || this.state !== 'joined') return
      // 厂商已经离房，仍由会话统一释放引擎；释放完成后才通知页面 left。
      this.cleanup(true).catch((): void => {})
    }, (userId: string): void => {
      if (generation === this.generation) this.emit({ type: 'remote-user-joined', sessionId: sessionId, userId: userId })
    }, (userId: string): void => {
      if (generation === this.generation) this.emit({ type: 'remote-user-left', sessionId: sessionId, userId: userId })
    }, (userId: string, available: boolean): void => {
      if (generation === this.generation) {
        this.emit({ type: 'remote-video-available', sessionId: sessionId,
          userId: userId, available: available })
      }
    }, (userId: string, data: Uint8Array): void => {
      if (generation === this.generation) this.emit({ type: 'data-message', sessionId: sessionId,
        userId: userId, payload: data })
    }, (state: RtcConnectionState): void => {
      if (generation === this.generation) this.emit({ type: 'connection-state', sessionId: sessionId, state: state })
    }, (code: RtcErrorCode, role?: RtcRole): void => {
      if (generation !== this.generation) return
      // 初始化错误交给 prepare 收尾，入房错误触发清理；已入房错误只通知宿主，不擅自重入。
      if (this.state === 'preparing') {
        this.pendingJoinError = code
      } else if (this.state === 'joining') {
        this.failJoin(code)
      } else if (this.state === 'joined') {
        this.emit({ type: 'error', sessionId: sessionId, role: role,
          error: failure(code, code === 'connection-failed' || code === 'role-change-failed') })
      }
    }, (data: ArrayBuffer, width: number, height: number): void => {
      if (generation !== this.generation || this.state !== 'joined') return
      const snapshot = this.localVideoListeners.slice()
      snapshot.forEach((listener: (data: ArrayBuffer, width: number, height: number) => void): void => {
        if (this.localVideoListeners.indexOf(listener) < 0) return
        try { listener(data, width, height) } catch (_error) {}
      })
    }, (role: RtcRole): void => {
      if (generation === this.generation && this.state === 'joined') {
        this.emit({ type: 'role-changed', sessionId: sessionId, role: role })
      }
    })
  }

  /** 可选的预初始化步骤，不入房；视频页面可在此后准备宿主采集，再提交同一身份的请求。 */
  public async prepare(request: RtcJoinRequest): Promise<RtcResult> {
    const cancellation = this.cancellationGeneration
    if (this.releaseRequested) return { ok: false, error: failure('busy') }
    if (this.cleanupPending) {
      try { await this.cleanupPending } catch (_error) { return { ok: false, error: failure('release-failed') } }
    }
    if (cancellation !== this.cancellationGeneration || this.releaseRequested || this.state !== 'idle') {
      return { ok: false, error: failure('busy') }
    }
    const error = this.validRequest(request)
    if (error) return { ok: false, error: error }
    if (!this.options.context) return { ok: false, error: failure('invalid-request') }
    const generation = this.generation + 1
    const sessionId = `rtc-${++nextSessionId}`
    const providerResult = await RtcProviderFactory.create(request.provider, this.createProviderEvents(generation, sessionId),
      this.options)
    if (cancellation !== this.cancellationGeneration || this.releaseRequested || this.state !== 'idle') {
      return { ok: false, error: failure('busy') }
    }
    if (!providerResult.adapter) return { ok: false, error: failure(providerResult.error ?? 'provider-load-failed') }
    const adapter = providerResult.adapter
    const providerError = adapter.validate(request, this.options)
    if (providerError) return { ok: false, error: providerError }
    if (!claim(this)) return { ok: false, error: failure('busy') }
    this.generation = generation
    this.adapter = adapter
    this.id = sessionId
    this.state = 'preparing'
    this.pendingJoinError = undefined
    this.channelId = request.channelId
    this.preparedProvider = request.provider
    this.preparedUserId = request.userId
    try {
      const initialized = await adapter.init(this.options, request)
      if (generation !== this.generation) return { ok: false, error: failure('busy') }
      if (!initialized || this.pendingJoinError) {
        const result = await this.abortJoin(this.pendingJoinError ?? 'init-failed')
        return { ok: false, error: result.error }
      }
      this.state = 'ready'
      return { ok: true }
    } catch (_error) {
      // An old init rejection must not destroy a newer session or cancel its cleanup.
      if (generation !== this.generation) return { ok: false, error: failure('busy') }
      const result = await this.abortJoin('init-failed')
      return { ok: false, error: result.error }
    }
  }

  /** idle 时自动 prepare；submitted=true 后仍需等待 joined 或 join-failed 事件。 */
  public async submitJoin(request: RtcJoinRequest): Promise<RtcSubmitResult> {
    const cancellation = this.cancellationGeneration
    if (this.releaseRequested) return { submitted: false, error: failure('busy') }
    if (this.cleanupPending) {
      try { await this.cleanupPending } catch (_error) { return { submitted: false, error: failure('release-failed') } }
    }
    if (cancellation !== this.cancellationGeneration || this.releaseRequested) {
      return { submitted: false, error: failure('busy') }
    }
    const error = this.validRequest(request)
    if (error) return { submitted: false, error: error }
    if (this.state === 'idle') {
      const prepared = await this.prepare(request)
      if (!prepared.ok) return { submitted: false, error: prepared.error }
    }
    if (cancellation !== this.cancellationGeneration) return { submitted: false, error: failure('busy') }
    const adapter = this.adapter
    if (this.releaseRequested || this.state !== 'ready' || !adapter || request.provider !== this.preparedProvider ||
      request.channelId !== this.channelId || request.userId !== this.preparedUserId ||
      !adapter.matchesPrepared(request)) return { submitted: false, error: failure('busy') }
    const providerError = adapter.validate(request, this.options)
    if (providerError) return { submitted: false, error: providerError }
    this.state = 'joining'
    const sessionId = this.id
    const generation = this.generation
    try {
      const accepted = adapter.join(request)
      if (generation !== this.generation) return { submitted: false, error: failure(this.pendingJoinError ?? 'busy') }
      if (!accepted) return await this.abortJoin('join-failed')
      if (this.state === 'joining') {
        // SDK 接受请求后仍可能无结果回调；超时走统一失败与清理流程，避免一直停在 joining。
        this.joinTimer = setTimeout((): void => {
          if (generation === this.generation && this.state === 'joining') this.failJoin('connection-failed')
        }, 30000)
      }
      return { submitted: true, sessionId: sessionId }
    } catch (_error) {
      if (generation !== this.generation) return { submitted: false, error: failure(this.pendingJoinError ?? 'busy') }
      return await this.abortJoin('join-failed')
    }
  }

  /** 等待本轮真正入房；失败、超时或主动退出均返回失败，不把 submitted 当作 joined。 */
  public joinConfirmed(request: RtcJoinRequest): Promise<RtcResult> {
    if (this.confirmedJoin || this.releaseRequested ||
      (this.state !== 'idle' && this.state !== 'ready')) {
      const busy: RtcResult = { ok: false, error: failure('busy') }
      return Promise.resolve(busy)
    }
    return new Promise<RtcResult>((resolve: (result: RtcResult) => void): void => {
      const pending: PendingConfirmedJoin = { resolve: resolve }
      this.confirmedJoin = pending
      pending.subscription = this.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
        if (event.sessionId !== this.id) return
        if (event.type === 'joined') this.finishConfirmedJoin(pending, { ok: true })
        else if (event.type === 'join-failed') {
          this.finishConfirmedJoin(pending, { ok: false, error: event.error ?? failure('join-failed') })
        } else if (event.type === 'left') {
          this.finishConfirmedJoin(pending, { ok: false, error: failure('busy') })
        }
      }))
      this.submitJoin(request).then((result: RtcSubmitResult): void => {
        if (!result.submitted) {
          this.finishConfirmedJoin(pending, { ok: false, error: result.error ?? failure('join-failed') })
        }
      }).catch((): void => {
        this.finishConfirmedJoin(pending, { ok: false, error: failure('operation-failed') })
      })
    })
  }

  private finishConfirmedJoin(pending: PendingConfirmedJoin, result: RtcResult): void {
    if (this.confirmedJoin !== pending) return
    this.confirmedJoin = undefined
    pending.subscription?.dispose()
    pending.resolve(result)
  }

  private failJoin(code: RtcErrorCode): void {
    const sessionId = this.id
    this.pendingJoinError = code
    // 先登记清理再通知失败，避免宿主在回调中立即退出或重试时遗漏正在释放的资源。
    this.cleanup(false).catch((): void => {})
    this.emit({ type: 'join-failed', sessionId: sessionId, error: failure(code, code === 'connection-failed') })
  }

  private async abortJoin(code: RtcErrorCode): Promise<RtcSubmitResult> {
    this.failJoin(code)
    try { await this.cleanupPending } catch (_error) { code = 'release-failed' }
    return { submitted: false, error: failure(code, code === 'connection-failed') }
  }

  private clearJoinTimer(): void {
    if (this.joinTimer !== undefined) clearTimeout(this.joinTimer)
    this.joinTimer = undefined
  }

  /** 退出并清理本轮资源；成功后回到 idle，同一对象可再次提交入房，事件订阅保留。 */
  public leave(): Promise<void> {
    // Every exit cancels earlier queued requests, even when cleanup is already running.
    ++this.cancellationGeneration
    if (this.confirmedJoin) this.finishConfirmedJoin(this.confirmedJoin, { ok: false, error: failure('busy') })
    return this.cleanup(true)
  }

  /** 永久结束此对象；失败应保留对象并重试释放，成功后不可再次入房。 */
  public release(): Promise<void> {
    ++this.cancellationGeneration
    if (this.confirmedJoin) this.finishConfirmedJoin(this.confirmedJoin, { ok: false, error: failure('busy') })
    this.releaseRequested = true
    return this.cleanup(false)
  }

  private cleanup(notifyLeft: boolean): Promise<void> {
    // 页面退出、切房和错误回调可能同时触发清理，复用同一任务避免重复销毁原生引擎。
    if (this.cleanupPending) return this.cleanupPending
    if (!this.adapter) {
      this.state = this.releaseRequested ? 'released' : 'idle'
      if (this.releaseRequested) {
        this.listeners = []
        this.localVideoListeners = []
      }
      return Promise.resolve()
    }
    ++this.generation
    this.clearJoinTimer()
    this.state = 'leaving'
    this.cleanupPending = this.cleanupCore(notifyLeft)
    return this.cleanupPending
  }

  private async cleanupCore(notifyLeft: boolean): Promise<void> {
    // 延后一轮执行，保证 cleanupPending 已赋值；厂商同步抛错也走同一个清理任务。
    await Promise.resolve()
    const sessionId = this.id
    try {
      this.spectrumStop?.()
      this.spectrumStop = undefined
      // 取消操作会移除自身，遍历快照避免跳过相邻订阅。
      this.audioLevelStops.slice().forEach((stop: () => void): void => stop())
      this.audioLevelStops = []
      await this.options.videoInputHost?.prepareForSurfaceDetach?.()
      await this.adapter?.release()
      this.adapter = undefined
      relinquish(this)
      this.channelId = ''
      this.preparedProvider = ''
      this.preparedUserId = ''
      this.state = this.releaseRequested ? 'released' : 'idle'
    } catch (error) {
      // 销毁尚未确认成功，保留 adapter 和引擎占用，供调用方再次释放；此时不能接纳新会话。
      this.state = 'failed'
      this.emit({ type: 'error', sessionId: sessionId, error: failure('release-failed', true) })
      throw new Error(String(error))
    } finally {
      this.cleanupPending = undefined
    }
    if (this.releaseRequested) {
      this.listeners = []
      this.localVideoListeners = []
    }
    else if (notifyLeft) this.emit({ type: 'left', sessionId: sessionId })
  }

  private activeResult(): RtcResult {
    return this.state === 'joined' && !this.releaseRequested ? { ok: true } : { ok: false, error: failure('busy') }
  }

  // 控制操作必须等到 joined；调用方应检查 RtcResult，不能把方法返回当成操作成功。
  private control(action: (adapter: RtcProviderAdapter) => RtcResult): RtcResult {
    const result = this.activeResult()
    if (!result.ok || !this.adapter) return result
    try { return action(this.adapter) } catch (_error) { return { ok: false, error: failure('operation-failed') } }
  }

  /** TRTC 可在切换角色时传入服务端最新的 privateMapKey；省略时沿用入房凭据。 */
  public setRole(role: RtcRole, privateMapKey?: string): RtcResult {
    if (role !== 'audience' && role !== 'broadcaster') return { ok: false, error: failure('invalid-request') }
    return this.control((adapter: RtcProviderAdapter): RtcResult => adapter.setRole(role, privateMapKey))
  }

  /** 控制本地采集；不会代替宿主申请麦克风权限，也不改变业务上下麦状态。 */
  public setLocalAudioEnabled(enabled: boolean): RtcResult {
    return this.control((adapter: RtcProviderAdapter): RtcResult => adapter.setLocalAudioEnabled(enabled))
  }

  /** 控制 RTC 视频发送链路；宿主仍负责自身摄像头与预览的启动、停止。 */
  public setLocalVideoEnabled(enabled: boolean): RtcResult {
    return this.control((adapter: RtcProviderAdapter): RtcResult => adapter.setLocalVideoEnabled(enabled))
  }

  /** 控制远端声音播放；省略 userId 表示全局静音，不影响本地麦克风发送。 */
  public setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult {
    return this.control((adapter: RtcProviderAdapter): RtcResult => {
      if (userId !== undefined && !adapter.isValidUserId(userId)) return { ok: false, error: failure('invalid-request') }
      return adapter.setRemoteAudioPlaybackMuted(muted, userId)
    })
  }

  /** 可在 prepare 成功后、提交入房前设置允许接收的远端用户；undefined 恢复普通订阅。 */
  public setRemoteAudioSubscription(userIds?: string[]): RtcResult {
    const adapter = this.adapter
    if (this.releaseRequested || !adapter ||
      (this.state !== 'ready' && this.state !== 'joining' && this.state !== 'joined')) {
      return { ok: false, error: failure('busy') }
    }
    if (userIds !== undefined && (!Array.isArray(userIds) || userIds.length > 200 ||
      userIds.some((userId: string): boolean => typeof userId !== 'string' || !userId.trim() || userId !== userId.trim()))) {
      return { ok: false, error: failure('invalid-request') }
    }
    try { return adapter.setRemoteAudioSubscription(userIds) }
    catch (_error) { return { ok: false, error: failure('operation-failed') } }
  }

  /**
   * ZEGO 主流映射在 prepare 后即可设置，让宿主在入房自动收流前落实业务订阅身份。
   * 参数是完整快照：undefined 恢复同房间发现，[] 停止所有主流；业务跨房间流也由此提供。
   * 这是可选适配器能力，原有厂商无需实现此方法，调用时返回 unsupported-capability。
   */
  public setRemoteStreams(streams?: RtcRemoteStream[]): RtcResult {
    const adapter = this.adapter
    if (this.releaseRequested || !adapter ||
      (this.state !== 'ready' && this.state !== 'joining' && this.state !== 'joined')) {
      return { ok: false, error: failure('busy') }
    }
    if (!adapter.setRemoteStreams) return { ok: false, error: failure('unsupported-capability') }
    if (streams !== undefined && (!Array.isArray(streams) || streams.length > 20 ||
      streams.some((stream: RtcRemoteStream): boolean => !stream ||
        typeof stream.userId !== 'string' || typeof stream.streamId !== 'string'))) {
      return { ok: false, error: failure('invalid-request') }
    }
    try { return adapter.setRemoteStreams(streams) }
    catch (_error) { return { ok: false, error: failure('operation-failed') } }
  }

  /** 音量采样属于当前会话；退出或切换厂商后不会把旧引擎回调交给新房间。 */
  public subscribeAudioLevels(callback: (sample: RtcAudioLevelSample) => void): RtcSubscription | undefined {
    if (this.releaseRequested || !this.adapter ||
      (this.state !== 'ready' && this.state !== 'joining' && this.state !== 'joined')) return undefined
    const generation = this.generation
    let active = true
    // 适配器按 owner 保存订阅；同一会话的多个观察者需要独立标识，避免互相覆盖。
    const owner = `${this.id}:audio-level-${++this.nextAudioLevelSubscription}`
    const stop = this.adapter.subscribeAudioLevels(owner, (sample: RtcAudioLevelSample): void => {
      if (!active || generation !== this.generation || this.state !== 'joined' ||
        sample.channelId !== this.channelId) return
      try { callback(sample) } catch (_error) {}
    })
    const stopCurrent = (): void => {
      if (!active) return
      active = false
      try { stop() } catch (error) {
        active = true
        throw error instanceof Error ? error : new Error(String(error))
      }
      const index = this.audioLevelStops.indexOf(stopCurrent)
      if (index >= 0) this.audioLevelStops.splice(index, 1)
    }
    this.audioLevelStops.push(stopCurrent)
    return new RtcSubscriptionHandle(stopCurrent)
  }

  /** 当前每个会话只保留一项频谱订阅；新订阅会停止旧订阅，退出时也会自动停止。 */
  public subscribeSpectrum(userId: string, callback: (bands: number[], timestamp: number) => void): RtcSubscription | undefined {
    if (this.state !== 'joined' || !this.adapter?.isValidUserId(userId)) return undefined
    this.spectrumStop?.()
    const generation = this.generation
    let active = true
    const guardedCallback = (bands: number[], timestamp: number): void => {
      if (!active || generation !== this.generation || this.state !== 'joined') return
      try { callback(bands, timestamp) } catch (_error) {
        // 宿主绘制频谱失败不能中断 SDK 的音频回调。
      }
    }
    const stop = this.adapter.subscribeSpectrum(this.id, userId, guardedCallback)
    let stopped = false
    const stopCurrent = (): void => {
      if (stopped) return
      active = false
      try { stop() } catch (error) {
        active = true
        throw error instanceof Error ? error : new Error(String(error))
      }
      stopped = true
    }
    this.spectrumStop = stopCurrent
    return new RtcSubscriptionHandle((): void => {
      if (this.spectrumStop !== stopCurrent) return
      stopCurrent()
      this.spectrumStop = undefined
    })
  }

  /** 与当前厂商频谱回调的 timestamp 使用相同的时间基准和单位。 */
  public spectrumNow(): number { return this.adapter?.spectrumNow() ?? 0 }

  private renderResult(ok: boolean): RtcResult {
    if (ok) return { ok: true }
    const error = failure('render-failed')
    this.emit({ type: 'error', sessionId: this.id, error: error })
    return { ok: false, error: error }
  }

  /** 将远端用户绑定到已加载的 XComponent；通常由 RtcRemoteVideo 自动调用。 */
  public bindRemoteVideo(viewId: string, userId: string): RtcResult {
    return this.control((adapter: RtcProviderAdapter): RtcResult => {
      if (!viewId.trim() || !adapter.isValidUserId(userId)) return { ok: false, error: failure('invalid-request') }
      return this.renderResult(adapter.bindRemoteVideo(viewId, userId))
    })
  }

  public bindLocalVideo(viewId: string): RtcResult {
    return this.control((adapter: RtcProviderAdapter): RtcResult => {
      if (!viewId.trim()) return { ok: false, error: failure('invalid-request') }
      return this.renderResult(adapter.bindLocalVideo(viewId))
    })
  }

  public unbindRemoteVideo(viewId: string, userId: string): RtcResult {
    if (!this.adapter || this.state !== 'joined') return { ok: true }
    return this.control((adapter: RtcProviderAdapter): RtcResult =>
      this.renderResult(adapter.unbindRemoteVideo(viewId, userId)))
  }

  public unbindLocalVideo(viewId: string): RtcResult {
    if (!this.adapter || this.state !== 'joined') return { ok: true }
    return this.control((adapter: RtcProviderAdapter): RtcResult =>
      this.renderResult(adapter.unbindLocalVideo(viewId)))
  }

  public videoLibraryName(): string { return this.adapter?.videoLibraryName() ?? '' }
  public localVideoRenderMode(): 'sdk' | 'frame' { return this.adapter?.localVideoRenderMode() ?? 'sdk' }
  public localPreviewMirrored(): boolean { return this.options.localPreviewMirrored === true }
}
