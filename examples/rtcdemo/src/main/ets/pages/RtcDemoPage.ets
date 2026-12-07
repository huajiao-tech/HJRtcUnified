import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit'
import {
  RTC_AGORA, RTC_TRTC, RTC_ZEGO, TRTC_LIVE,
  RtcClient, RtcEvent, RtcEventCallbackListener, RtcJoinRequest, RtcMediaMode,
  RtcRole, RtcSession, RtcSubscription, RtcRemoteVideo, RtcLocalVideo,
  RtcVideoBinding, RtcVideoProfile, CameraKitVideoInputHost, CameraKitVideoInputErrorCode
} from '@hj-live/hjrtcunified'

const DEMO_VIDEO_PROFILE: RtcVideoProfile = { width: 360, height: 640, frameRate: 15, bitrate: 900 }

// 页面销毁后若释放失败，保留会话供下次进入页面时重试清理。
let detachedSession: RtcSession | undefined

/** 独立 RTC 接入示例：页面手动输入凭据，不依赖宿主的业务房间或接口。 */
@Entry
@Component
struct RtcDemoPage {
  @State private provider: string = RTC_TRTC
  @State private role: RtcRole = 'broadcaster'
  @State private receiveVideo: boolean = true
  @State private startWithMicrophone: boolean = false
  @State private startWithCamera: boolean = false
  @State private channelId: string = 'rtc_demo_001'
  @State private userId: string = ''
  @State private token: string = ''
  @State private agoraAppIdOnly: boolean = false
  @State private sdkAppId: string = ''
  @State private appId: string = ''
  @State private userSig1: string = ''
  @State private userSig2: string = ''
  @State private otherUserSig: string = ''
  @State private privateMapKey: string = ''
  @State private zegoAppId: string = ''
  @State private zegoToken1: string = ''
  @State private zegoToken2: string = ''
  @State private otherZegoToken: string = ''
  @State private zegoPublishStreamId1: string = 'test_stream_1'
  @State private zegoPublishStreamId2: string = 'test_stream_2'
  @State private otherZegoPublishStreamId: string = ''
  @State private zegoRemoteUserId: string = ''
  @State private zegoRemoteStreamId: string = ''
  @State private remoteUserId: string = ''
  @State private remoteVideoOffUsers: string[] = []
  @State private status: string = '未入房'
  @State private connectionState: string = 'disconnected'
  @State private lastJoinDurationMs: number = -1
  @State private errorText: string = ''
  @State private busy: boolean = false
  @State private joined: boolean = false
  @State private microphoneEnabled: boolean = false
  @State private microphoneBusy: boolean = false
  @State private cameraEnabled: boolean = false
  @State private cameraBusy: boolean = false
  @State private remoteAudioMuted: boolean = false
  @State private showConnectionSettings: boolean = true

  private session?: RtcSession
  private subscription?: RtcSubscription
  private videoBinding: RtcVideoBinding = new RtcVideoBinding()
  private cameraHost?: CameraKitVideoInputHost
  private videoFailed: boolean = false
  private videoDisableAttempted: boolean = false
  private closing: boolean = false
  private disposed: boolean = false
  private joinSubmittedAt: number = 0

  aboutToAppear(): void { this.disposed = false }

  aboutToDisappear(): void {
    this.disposed = true
    // 页面生命周期不能等待异步释放；先保留引用，释放失败时下次进入页面还能重试。
    if (this.session) detachedSession = this.session
    void this.releaseSession()
  }

  // 示例分别保存两个测试用户的 UserSig，签名须与所选用户 ID 匹配。
  private selectedUserSig(): string {
    const userId = this.userId.trim()
    if (userId === '1') return this.userSig1
    if (userId === '2') return this.userSig2
    return this.otherUserSig
  }

  private updateSelectedUserSig(value: string): void {
    const userId = this.userId.trim()
    if (userId === '1') this.userSig1 = value
    else if (userId === '2') this.userSig2 = value
    else this.otherUserSig = value
  }

  // 按用户 ID 保存和选择 Token，确保凭据与当前测试用户匹配。
  private selectedZegoToken(): string {
    const userId = this.userId.trim()
    if (userId === '1') return this.zegoToken1
    if (userId === '2') return this.zegoToken2
    return this.otherZegoToken
  }

  private updateSelectedZegoToken(value: string): void {
    const userId = this.userId.trim()
    if (userId === '1') this.zegoToken1 = value
    else if (userId === '2') this.zegoToken2 = value
    else this.otherZegoToken = value
  }

  // 按用户 ID 保存推流 ID，支持默认测试流和自定义业务流。
  private selectedZegoPublishStreamId(): string {
    const userId = this.userId.trim()
    if (userId === '1') return this.zegoPublishStreamId1
    if (userId === '2') return this.zegoPublishStreamId2
    return this.otherZegoPublishStreamId
  }

  private updateSelectedZegoPublishStreamId(value: string): void {
    const userId = this.userId.trim()
    if (userId === '1') this.zegoPublishStreamId1 = value
    else if (userId === '2') this.zegoPublishStreamId2 = value
    else this.otherZegoPublishStreamId = value
  }

  private makeRequest(): RtcJoinRequest | undefined {
    const channelId = this.channelId.trim()
    const userId = this.userId.trim()
    if (!channelId || !userId) {
      this.errorText = '请填写房间号和用户 ID'
      return undefined
    }
    const role = this.role
    const localVideoEnabled = role === 'broadcaster' && this.startWithCamera
    // 接收视频也需要视频媒体路径；视频参数只在本端发布视频时随请求提交。
    const mediaMode: RtcMediaMode = this.receiveVideo || localVideoEnabled ? 'video' : 'audio'
    const localAudioEnabled = role === 'broadcaster' && this.startWithMicrophone
    if (this.provider === RTC_AGORA) {
      if (!/^[1-9]\d*$/.test(userId) || Number(userId) > 4294967295) {
        this.errorText = '声网用户 ID 必须是 1～4294967295 的整数'
        return undefined
      }
      if (!this.appId.trim()) {
        this.errorText = '请填写声网 App ID'
        this.showConnectionSettings = true
        return undefined
      }
      if (!this.agoraAppIdOnly && !this.token.trim()) {
        this.errorText = '请填写本次入房的声网 Token'
        this.showConnectionSettings = true
        return undefined
      }
      return {
        provider: RTC_AGORA,
        credential: { provider: RTC_AGORA, appId: this.appId.trim(),
          token: this.agoraAppIdOnly ? '' : this.token.trim() },
        channelId: channelId, userId: userId, role: role, mediaMode: mediaMode,
        localAudioEnabled: localAudioEnabled, localVideoEnabled: localVideoEnabled,
        videoProfile: localVideoEnabled ? DEMO_VIDEO_PROFILE : undefined
      }
    }
    if (this.provider === RTC_ZEGO) {
      const appId = Number(this.zegoAppId.trim())
      const token = this.selectedZegoToken().trim()
      const publishStreamId = this.selectedZegoPublishStreamId().trim()
      // 主播必须有发布流 ID；远端身份与流 ID 要成对填写，全部留空则使用同房间发现。
      if (!Number.isInteger(appId) || appId <= 0 || appId > 4294967295 || !token ||
        (role === 'broadcaster' && !publishStreamId) ||
        (!!this.zegoRemoteUserId.trim() !== !!this.zegoRemoteStreamId.trim())) {
        this.errorText = '请填写 ZEGO AppID、Token 和主播推流 ID；远端用户与流 ID 须成对填写'
        this.showConnectionSettings = true
        return undefined
      }
      return {
        provider: RTC_ZEGO,
        credential: { provider: RTC_ZEGO, appId: appId, token: token },
        publishStreamId: publishStreamId || undefined,
        channelId: channelId, userId: userId, role: role, mediaMode: mediaMode,
        localAudioEnabled: localAudioEnabled, localVideoEnabled: localVideoEnabled,
        videoProfile: localVideoEnabled ? DEMO_VIDEO_PROFILE : undefined
      }
    }
    if (!/^[1-9]\d*$/.test(this.sdkAppId.trim()) ||
      !Number.isSafeInteger(Number(this.sdkAppId.trim()))) {
      this.errorText = '请填写有效的 TRTC SDKAppID'
      this.showConnectionSettings = true
      return undefined
    }
    const userSig = this.selectedUserSig().trim()
    if (!userSig) {
      this.errorText = `请填写用户 ID ${userId} 对应的 UserSig`
      this.showConnectionSettings = true
      return undefined
    }
    return {
      provider: RTC_TRTC,
      credential: {
        provider: RTC_TRTC, sdkAppId: Number(this.sdkAppId.trim()), userSig: userSig,
        scene: TRTC_LIVE, privateMapKey: this.privateMapKey.trim() || undefined
      },
      channelId: channelId, userId: userId, role: role, mediaMode: mediaMode,
      localAudioEnabled: localAudioEnabled, localVideoEnabled: localVideoEnabled,
      videoProfile: localVideoEnabled ? DEMO_VIDEO_PROFILE : undefined
    }
  }

  private async requestPermission(permission: Permissions): Promise<boolean> {
    const context = getContext(this) as common.UIAbilityContext
    try {
      const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, [permission])
      return result.authResults.length === 1 &&
        result.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED
    } catch (_error) {
      return false
    }
  }

  private onRtcEvent(session: RtcSession, event: RtcEvent): void {
    // 退出后或旧会话迟到的 SDK 回调不得改写当前页面状态。
    if (this.disposed || this.session !== session) return
    if (event.type === 'joined') {
      this.joined = true
      this.status = '已入房'
      this.connectionState = 'connected'
      if (this.joinSubmittedAt > 0) this.lastJoinDurationMs = Date.now() - this.joinSubmittedAt
      this.joinSubmittedAt = 0
    } else if (event.type === 'join-failed') {
      this.joined = false
      this.errorText = `入房失败：${event.error?.code ?? 'join-failed'}`
      this.joinSubmittedAt = 0
      this.connectionState = 'failed'
    } else if (event.type === 'left') {
      // 厂商已离房且 HAR 已清理，直接释放页面会话，恢复可编辑的入房表单。
      void this.releaseSession()
    } else if (event.type === 'remote-user-joined') {
      // Demo 只有一个远端画面窗口，首次发现用户时自动选择；后续用户不抢占当前画面。
      if (!this.remoteUserId && event.userId) this.remoteUserId = event.userId
    } else if (event.type === 'remote-user-left') {
      if (event.userId) {
        this.remoteVideoOffUsers = this.remoteVideoOffUsers.filter((userId: string): boolean =>
          userId !== event.userId)
      }
      if (this.remoteUserId === event.userId) this.remoteUserId = ''
    } else if (event.type === 'remote-video-available' && event.userId) {
      // 远端停发视频时卸载画面组件，避免继续显示最后一帧。
      const userId = event.userId
      if (event.available === false && !this.remoteVideoOffUsers.includes(userId)) {
        this.remoteVideoOffUsers = this.remoteVideoOffUsers.concat(userId)
      } else if (event.available === true) {
        this.remoteVideoOffUsers = this.remoteVideoOffUsers.filter((id: string): boolean => id !== userId)
        if (!this.remoteUserId) this.remoteUserId = userId
      }
    } else if (event.type === 'connection-state') {
      this.connectionState = event.state ?? 'unknown'
    } else if (event.type === 'error') {
      this.errorText = `RTC 错误：${event.error?.code ?? 'operation-failed'}`
      if (event.error?.code === 'audio-input-failed') this.microphoneEnabled = false
      // 视频错误可能来自异步相机线程；统一走停采集和解绑流程，避免画面状态残留。
      if (event.error?.code === 'video-input-failed') void this.handleVideoFailure(session, this.errorText)
    }
  }

  private async handleVideoFailure(session: RtcSession, reason: string): Promise<void> {
    if (this.session !== session || this.closing) return
    this.errorText = reason
    this.videoFailed = true
    this.cameraEnabled = false
    const host = this.cameraHost
    if (!host) return
    try {
      // 相机停止是异步的；必须先停帧，再让 HAR 解绑 RTC 输入 Surface。
      await host.prepareForSurfaceDetach()
    } catch (_error) {
      if (this.session === session && !this.disposed) {
        this.errorText = `${reason}；本地相机停止失败，请退出房间重试`
      }
      return
    }
    if (this.session !== session || this.closing || this.disposed || session.getState() !== 'joined' ||
      this.videoDisableAttempted) return
    // 相机和 RTC 都可能报告同一次视频故障；本轮只尝试一次解绑，失败交给退出流程重试。
    this.videoDisableAttempted = true
    const stopped = session.setLocalVideoEnabled(false)
    if (!stopped.ok) this.errorText = `${reason}；关闭视频失败，请退出房间重试`
  }

  private async joinRoom(): Promise<void> {
    if (this.busy || this.session || this.disposed) return
    this.errorText = ''
    const request = this.makeRequest()
    if (!request) return
    this.lastJoinDurationMs = -1
    this.joinSubmittedAt = 0
    this.connectionState = 'disconnected'
    this.remoteAudioMuted = false
    this.remoteVideoOffUsers = []
    this.videoFailed = false
    this.videoDisableAttempted = false
    this.busy = true
    this.status = '准备入房…'
    try {
      // 重新入房前重试上一次页面退出时未完成的资源释放。
      const previousSession = detachedSession
      if (previousSession) {
        this.status = '正在清理上次会话…'
        try {
          await previousSession.release()
          if (detachedSession === previousSession) detachedSession = undefined
        } catch (_error) {
          this.errorText = '上次 RTC 会话释放失败，请重试进入房间'
          this.status = '未入房'
          return
        }
        if (this.disposed) return
        this.status = '准备入房…'
      }
      // 仅发布本地媒体时请求对应权限，纯观众无需开启本机采集。
      if (request.localAudioEnabled) {
        const granted = await this.requestPermission('ohos.permission.MICROPHONE')
        // 授权弹窗期间页面可能已退出，不能再继续申请权限或启动本轮会话。
        if (this.disposed) return
        if (!granted) {
          this.errorText = '未获得麦克风权限，无法开麦入房'
          this.status = '未入房'
          return
        }
      }
      if (request.localVideoEnabled) {
        const granted = await this.requestPermission('ohos.permission.CAMERA')
        if (this.disposed) return
        if (!granted) {
          this.errorText = '未获得相机权限，无法发送本地视频'
          this.status = '未入房'
          return
        }
      }
      if (this.disposed) return
      const context = getContext(this) as common.UIAbilityContext
      let cameraHost: CameraKitVideoInputHost | undefined = undefined
      // 即使入房时不开摄像头，主播也先提供输入宿主，以支持入房后开摄像头。
      if (request.role === 'broadcaster') {
        cameraHost = new CameraKitVideoInputHost(context, request.provider,
          (code: CameraKitVideoInputErrorCode): void => {
            if (!this.disposed && this.cameraHost === cameraHost) {
              this.errorText = code === 'rotation-update-failed' ?
                '相机画面方向更新失败，请退出房间后重试' :
                code === 'camera-output-failed' ? '相机画面输出中断，请退出房间后重试' :
                  '相机启动失败，请退出房间后重试'
              const active = this.session
              if (active) void this.handleVideoFailure(active, this.errorText)
            }
          })
      }
      const session = RtcClient.createSession({
        context: context, videoInputHost: cameraHost, defaultVideoProfile: DEMO_VIDEO_PROFILE,
        // TRTC CameraKit 本地画面已呈镜像；声网预览在显示层镜像。
        localPreviewMirrored: request.provider === RTC_AGORA
      })
      this.session = session
      this.cameraHost = cameraHost
      this.videoBinding = new RtcVideoBinding(session)
      this.subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
        this.onRtcEvent(session, event)
      }))
      if (request.provider === RTC_ZEGO) {
        // 先准备引擎并应用业务流快照，再提交入房，避免自动拉流先于业务映射而短暂收错流。
        // 未提供远端映射时使用同房间流发现，支持双端示例互通。
        const prepared = await session.prepare(request)
        if (this.disposed || this.session !== session || this.closing) return
        if (!prepared.ok) {
          const released = await this.releaseSession()
          if (released) this.errorText = `ZEGO 初始化失败：${prepared.error?.code ?? 'init-failed'}`
          return
        }
        if (this.zegoRemoteUserId.trim()) {
          const mapped = session.setRemoteStreams([
            { userId: this.zegoRemoteUserId.trim(), streamId: this.zegoRemoteStreamId.trim() }
          ])
          if (!mapped.ok) {
            const released = await this.releaseSession()
            if (released) this.errorText = `远端流映射无效：${mapped.error?.code ?? 'invalid-request'}`
            return
          }
          this.remoteUserId = this.zegoRemoteUserId.trim()
        }
      }
      this.status = '正在入房…'
      this.connectionState = 'connecting'
      this.joinSubmittedAt = Date.now()
      // joinConfirmed 等厂商确认入房；提交请求成功本身不算已入房。
      const result = await session.joinConfirmed(request)
      if (this.disposed || this.session !== session || this.closing) return
      if (result.ok) {
        this.microphoneEnabled = request.localAudioEnabled
        if (request.localVideoEnabled && cameraHost) {
          try {
            // 入房确认与 CameraKit 真正开始出帧是两个异步结果。
            await cameraHost.waitUntilReady()
            if (this.videoFailed) {
              await this.handleVideoFailure(session, this.errorText || '相机启动失败，请退出房间后重试')
            } else if (this.session === session && !this.disposed && !this.closing) {
              this.cameraEnabled = true
            }
          } catch (_cameraError) {
            if (this.session === session && !this.disposed) {
              await this.handleVideoFailure(session, this.errorText || '相机启动失败，请退出房间后重试')
            }
          }
        }
      } else {
        const code = result.error?.code ?? 'join-failed'
        const released = await this.releaseSession()
        if (released) {
          this.errorText = `入房失败：${code}`
          this.status = '未入房'
          this.joinSubmittedAt = 0
          this.connectionState = 'failed'
        }
      }
    } catch (_error) {
      if (!this.disposed) {
        const released = await this.releaseSession()
        if (released) {
          this.errorText = '入房操作失败，请检查凭据和网络'
          this.status = '未入房'
          this.joinSubmittedAt = 0
          this.connectionState = 'failed'
        }
      }
    } finally {
      if (!this.closing) this.busy = false
    }
  }

  private async releaseSession(): Promise<boolean> {
    const session = this.session
    if (!session) {
      this.cameraHost = undefined
      return true
    }
    if (this.closing) return false
    this.closing = true
    if (!this.disposed) {
      this.busy = true
      // 先卸载远端画面，使组件在会话仍可用时解绑窗口。
      this.joined = false
      this.microphoneEnabled = false
      this.cameraEnabled = false
      this.status = '正在退出…'
    }
    try {
      // HAR 负责先等待采集宿主停帧，再解绑 Surface 和释放厂商会话。
      await session.release()
      if (detachedSession === session) detachedSession = undefined
      if (this.session === session) {
        // 释放成功后再取消订阅；失败时保留订阅和会话，供后续重试清理。
        this.subscription?.dispose()
        this.subscription = undefined
        this.session = undefined
        this.videoBinding = new RtcVideoBinding()
        this.cameraHost = undefined
        this.joined = false
        this.microphoneEnabled = false
        this.cameraEnabled = false
        this.cameraBusy = false
        this.remoteUserId = ''
        this.remoteVideoOffUsers = []
        this.remoteAudioMuted = false
        this.connectionState = 'disconnected'
        this.joinSubmittedAt = 0
        if (!this.disposed) {
          this.status = '已退出'
        }
      }
      return true
    } catch (_error) {
      // 失败时保留原会话和相机宿主，页面仍在时可再次点击退出重试。
      if (!this.disposed) {
        this.errorText = '相机或 RTC 释放失败，请再次点击退出重试'
        this.status = '释放失败'
      }
      return false
    } finally {
      this.closing = false
      if (!this.disposed) this.busy = false
    }
  }

  private async toggleMicrophone(): Promise<void> {
    const session = this.session
    if (!session || !this.joined || this.role !== 'broadcaster' || this.microphoneBusy) return
    const enabled = !this.microphoneEnabled
    this.microphoneBusy = true
    try {
      if (enabled) {
        const granted = await this.requestPermission('ohos.permission.MICROPHONE')
        if (!granted) {
          this.errorText = '未获得麦克风权限'
          return
        }
      }
      if (this.session !== session || !this.joined) return
      const result = session.setLocalAudioEnabled(enabled)
      if (result.ok) {
        this.microphoneEnabled = enabled
        this.errorText = ''
      } else {
        this.errorText = `麦克风操作失败：${result.error?.code ?? 'operation-failed'}`
      }
    } finally {
      this.microphoneBusy = false
    }
  }

  private toggleRemoteAudio(): void {
    const session = this.session
    if (!session || !this.joined || this.closing) return
    const muted = !this.remoteAudioMuted
    const result = session.setRemoteAudioPlaybackMuted(muted)
    if (result.ok) {
      this.remoteAudioMuted = muted
      this.errorText = ''
    } else {
      this.errorText = `远端静音操作失败：${result.error?.code ?? 'operation-failed'}`
    }
  }

  private async toggleCamera(): Promise<void> {
    const session = this.session
    const host = this.cameraHost
    if (!session || !host || !this.joined || this.busy || this.role !== 'broadcaster' || this.cameraBusy ||
      this.closing || this.videoFailed) return
    const enabled = !this.cameraEnabled
    this.cameraBusy = true
    try {
      if (enabled) {
        if (!await this.requestPermission('ohos.permission.CAMERA')) {
          this.errorText = '未获得相机权限'
          return
        }
        if (this.session !== session || !this.joined || this.closing || this.disposed) return
        const started = session.setLocalVideoEnabled(true)
        if (!started.ok) {
          await this.handleVideoFailure(session, `开启摄像头失败：${started.error?.code ?? 'operation-failed'}`)
          return
        }
        try {
          // RTC 接受开启请求不代表 CameraKit 已启动，等待采集与输出桥就绪后再更新按钮状态。
          await host.waitUntilReady()
        } catch (_error) {
          if (this.session === session && !this.closing) {
            await this.handleVideoFailure(session, this.errorText || '相机启动失败，请退出房间后重试')
          }
          return
        }
        if (this.session === session && this.joined && !this.closing && !this.disposed && !this.videoFailed) {
          this.cameraEnabled = true
          this.errorText = ''
        }
      } else {
        // 手动关摄像头同样要遵守“先停采集、后解绑 Surface”的顺序。
        await host.prepareForSurfaceDetach()
        if (this.session !== session || !this.joined || this.closing || this.disposed) return
        const stopped = session.setLocalVideoEnabled(false)
        this.cameraEnabled = false
        if (stopped.ok) {
          this.errorText = ''
        } else {
          this.videoFailed = true
          this.errorText = `关闭摄像头失败：${stopped.error?.code ?? 'operation-failed'}，请退出房间重试`
        }
      }
    } catch (_error) {
      this.videoFailed = true
      this.errorText = '相机切换失败，请退出房间重试'
    } finally {
      this.cameraBusy = false
    }
  }

  private connectionLabel(): string {
    if (this.connectionState === 'connected') return '已连接'
    if (this.connectionState === 'connecting') return '连接中'
    if (this.connectionState === 'reconnecting') return '重连中'
    if (this.connectionState === 'failed') return '连接失败'
    if (this.connectionState === 'disconnected') return '未连接'
    return '未知'
  }

  build() {
    Column() {
      Column({ space: 8 }) {
        Row() {
          Text(this.joined ? '房间 ' + this.channelId.trim() : 'HJRtcUnified 示例')
            .fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1C1C1E').layoutWeight(1)
          if (this.joined) {
            Text(this.role === 'broadcaster' ? '主播' : '观众')
              .fontSize(13).fontColor('#6B7280')
          }
        }.width('100%').alignItems(VerticalAlign.Center)
        Row({ space: 10 }) {
          Text(this.status + ' · ' + this.connectionLabel())
            .fontSize(13).fontColor(this.joined ? '#1677FF' : '#6B7280').layoutWeight(1)
          if (this.lastJoinDurationMs >= 0) {
            Text('最近入房 ' + this.lastJoinDurationMs.toString() + ' ms')
              .fontSize(12).fontColor('#6B7280')
          }
        }.width('100%')
        if (this.errorText) {
          Text(this.errorText)
            .fontSize(13).fontColor('#C62828').width('100%')
            .padding(10).backgroundColor('#FFF1F1').borderRadius(10)
        }
      }.padding({ left: 20, right: 20, top: 18, bottom: 14 }).width('100%')
        .backgroundColor('#FFFFFF')

      if (this.joined) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Column() {
            if (this.receiveVideo && this.remoteUserId &&
              !this.remoteVideoOffUsers.includes(this.remoteUserId)) {
              // TRTC CameraKit 画面已呈镜像；声网远端窗口在显示层镜像。
              RtcRemoteVideo({
                binding: this.videoBinding, viewId: 'demo-remote-video', userId: this.remoteUserId,
                mirror: this.provider === RTC_AGORA
              })
            } else if (this.receiveVideo && this.remoteUserId) {
              Text('对方已关闭摄像头')
                .fontSize(15).fontColor('#6B7280')
            } else if (this.receiveVideo) {
              Text('等待远端画面')
                .fontSize(15).fontColor('#6B7280')
            } else if (this.role === 'broadcaster' && this.cameraEnabled) {
              RtcLocalVideo({ binding: this.videoBinding, viewId: 'demo-local-video' })
            } else if (this.role === 'broadcaster') {
              Text('摄像头已关闭')
                .fontSize(15).fontColor('#6B7280')
            } else {
              Text('纯音频观看')
                .fontSize(15).fontColor('#6B7280')
            }
          }.width('100%').height('100%')
            .backgroundColor((this.receiveVideo && this.remoteUserId &&
              !this.remoteVideoOffUsers.includes(this.remoteUserId)) ||
              (!this.receiveVideo && this.role === 'broadcaster' && this.cameraEnabled) ?
              '#111112' : '#EEF1F5')
            .justifyContent(FlexAlign.Center)
          if (this.receiveVideo && this.role === 'broadcaster') {
            Column() {
              if (this.cameraEnabled) {
                RtcLocalVideo({ binding: this.videoBinding, viewId: 'demo-local-video' })
              } else {
                Text('本地摄像头已关闭')
                  .fontSize(12).fontColor('#6B7280')
              }
            }.width(112).height(152)
              .backgroundColor(this.cameraEnabled ? '#303033' : '#EEF1F5')
              .justifyContent(FlexAlign.Center).margin(12)
          }
        }.width('100%').layoutWeight(1)

        Row({ space: 8 }) {
          if (this.role === 'broadcaster') {
            Button(this.microphoneEnabled ? '关麦' : '开麦')
              .enabled(!this.microphoneBusy && !this.cameraBusy && !this.closing)
              .onClick(() => { void this.toggleMicrophone() })
              .backgroundColor('#F1F2F6').fontColor('#1C1C1E')
              .fontSize(14).height(50).borderRadius(25).layoutWeight(1)
            Button(this.cameraEnabled ? '关摄像头' : '开摄像头')
              .enabled(!this.busy && !this.cameraBusy && !this.closing && !this.videoFailed)
              .onClick(() => { void this.toggleCamera() })
              .backgroundColor('#F1F2F6').fontColor('#1C1C1E')
              .fontSize(13).height(50).borderRadius(25).layoutWeight(1)
          }
          Button(this.remoteAudioMuted ? '恢复远端' : '静音远端')
            .enabled(!this.closing)
            .onClick(() => { this.toggleRemoteAudio() })
            .backgroundColor('#F1F2F6').fontColor('#1C1C1E')
            .fontSize(14).height(50).borderRadius(25).layoutWeight(1)
          Button('退出')
            .enabled(!this.closing && !this.cameraBusy)
            .onClick(() => { void this.releaseSession() })
            .backgroundColor('#E94B4B').fontColor('#FFFFFF')
            .fontSize(14).height(50).borderRadius(25).layoutWeight(1)
        }.padding({ left: 16, right: 16, top: 12, bottom: 18 }).width('100%')
          .backgroundColor('#FFFFFF')
      } else {
        Scroll() {
          Column({ space: 16 }) {
            Text('两台设备使用相同频道、不同用户 ID')
              .fontSize(13).fontColor('#6B7280').width('100%')
            Text('RTC 厂商').fontSize(14).fontColor('#1C1C1E').width('100%')
            Row({ space: 10 }) {
              Button('声网 Agora')
                .backgroundColor(this.provider === RTC_AGORA ? '#1677FF' : '#E8EAF0')
                .fontColor(this.provider === RTC_AGORA ? '#FFFFFF' : '#1C1C1E')
                .enabled(!this.busy && !this.session)
                .onClick(() => {
                  this.provider = RTC_AGORA
                  this.showConnectionSettings = true
                  this.errorText = ''
                })
                .fontSize(14).height(44).borderRadius(22).layoutWeight(1)
              Button('腾讯 TRTC')
                .backgroundColor(this.provider === RTC_TRTC ? '#1677FF' : '#E8EAF0')
                .fontColor(this.provider === RTC_TRTC ? '#FFFFFF' : '#1C1C1E')
                .enabled(!this.busy && !this.session)
                .onClick(() => {
                  this.provider = RTC_TRTC
                  this.showConnectionSettings = true
                  this.errorText = ''
                })
                .fontSize(14).height(44).borderRadius(22).layoutWeight(1)
              Button('即构 ZEGO')
                .backgroundColor(this.provider === RTC_ZEGO ? '#1677FF' : '#E8EAF0')
                .fontColor(this.provider === RTC_ZEGO ? '#FFFFFF' : '#1C1C1E')
                .enabled(!this.busy && !this.session)
                .onClick(() => {
                  this.provider = RTC_ZEGO
                  if (!this.userId.trim()) this.userId = '1'
                  this.showConnectionSettings = true
                  this.errorText = ''
                })
                .fontSize(14).height(44).borderRadius(22).layoutWeight(1)
            }.width('100%')
            Text('用户 ID').fontSize(14).fontColor('#1C1C1E').width('100%')
            TextInput({ text: this.userId, placeholder: '本端用户 ID' })
              .onChange((value: string) => { this.userId = value })
              .enabled(!this.busy && !this.session).fontSize(15).fontColor('#1C1C1E')
              .height(48).backgroundColor('#FFFFFF').borderRadius(12).width('100%')
            Text('房间号 / 频道').fontSize(14).fontColor('#1C1C1E').width('100%')
            TextInput({ text: this.channelId,
              placeholder: this.provider === RTC_TRTC ? '两台填同一房间；带权限票据时须匹配' : '两台设备填写相同频道' })
              .onChange((value: string) => { this.channelId = value })
              .enabled(!this.busy && !this.session).fontSize(15).fontColor('#1C1C1E')
              .height(48).backgroundColor('#FFFFFF').borderRadius(12).width('100%')
            Text('入房角色').fontSize(14).fontColor('#1C1C1E').width('100%')
            Row({ space: 10 }) {
              Button('主播')
                .backgroundColor(this.role === 'broadcaster' ? '#1677FF' : '#E8EAF0')
                .fontColor(this.role === 'broadcaster' ? '#FFFFFF' : '#1C1C1E')
                .enabled(!this.busy && !this.session)
                .onClick(() => { this.role = 'broadcaster' })
                .fontSize(14).height(44).borderRadius(22).layoutWeight(1)
              Button('观众')
                .backgroundColor(this.role === 'audience' ? '#1677FF' : '#E8EAF0')
                .fontColor(this.role === 'audience' ? '#FFFFFF' : '#1C1C1E')
                .enabled(!this.busy && !this.session)
                .onClick(() => { this.role = 'audience'; this.startWithMicrophone = false })
                .fontSize(14).height(44).borderRadius(22).layoutWeight(1)
            }.width('100%')
            Row() {
              Text('接收远端视频').fontSize(14).fontColor('#1C1C1E').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.receiveVideo })
                .enabled(!this.busy && !this.session)
                .onChange((value: boolean) => { this.receiveVideo = value })
            }.width('100%').height(42)
            if (this.role === 'broadcaster') {
              Row() {
                Text('入房时开启麦克风').fontSize(14).fontColor('#1C1C1E').layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.startWithMicrophone })
                  .enabled(!this.busy && !this.session)
                  .onChange((value: boolean) => { this.startWithMicrophone = value })
              }.width('100%').height(42)
              Row() {
                Text('入房时开启摄像头').fontSize(14).fontColor('#1C1C1E').layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.startWithCamera })
                  .enabled(!this.busy && !this.session)
                  .onChange((value: boolean) => { this.startWithCamera = value })
              }.width('100%').height(42)
            }
            Button(this.showConnectionSettings ? '收起连接设置' : '连接设置')
              .onClick(() => { this.showConnectionSettings = !this.showConnectionSettings })
              .backgroundColor('#E8EAF0').fontColor('#1C1C1E')
              .fontSize(14).height(44).borderRadius(12).width('100%')
            if (this.showConnectionSettings) {
              Column({ space: 14 }) {
                if (this.provider === RTC_TRTC) {
                  Text('TRTC SDKAppID').fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.sdkAppId, placeholder: 'SDKAppID' })
                    .type(InputType.Number)
                    .onChange((value: string) => { this.sdkAppId = value })
                    .enabled(!this.busy && !this.session).fontSize(14).fontColor('#1C1C1E')
                    .height(46).backgroundColor('#F1F2F6').borderRadius(10).width('100%')
                  Text(this.userId.trim() === '1' ? 'UserSig1（用户 ID 1）' :
                    this.userId.trim() === '2' ? 'UserSig2（用户 ID 2）' : '本次用户的 UserSig')
                    .fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.selectedUserSig(), placeholder: '为当前用户 ID 生成的 UserSig' })
                    .type(InputType.Password)
                    .onChange((value: string) => { this.updateSelectedUserSig(value) })
                    .enabled(!this.busy && !this.session).fontSize(14).fontColor('#1C1C1E')
                    .height(46).backgroundColor('#F1F2F6').borderRadius(10).width('100%')
                  Text('private_map_key（开启高级权限控制时填写）')
                    .fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.privateMapKey, placeholder: 'private_map_key' })
                    .type(InputType.Password)
                    .onChange((value: string) => { this.privateMapKey = value })
                    .enabled(!this.busy && !this.session).fontSize(14).fontColor('#1C1C1E')
                    .height(46).backgroundColor('#F1F2F6').borderRadius(10).width('100%')
                } else if (this.provider === RTC_ZEGO) {
                  Text('ZEGO AppID').fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.zegoAppId, placeholder: 'AppID' })
                    .type(InputType.Number).onChange((value: string) => { this.zegoAppId = value })
                    .enabled(!this.busy && !this.session).width('100%')
                  Row({ space: 10 }) {
                    Button('测试用户 1')
                      .backgroundColor(this.userId.trim() === '1' ? '#1677FF' : '#E8EAF0')
                      .fontColor(this.userId.trim() === '1' ? '#FFFFFF' : '#1C1C1E')
                      .onClick(() => { this.userId = '1' })
                      .enabled(!this.busy && !this.session).layoutWeight(1)
                    Button('测试用户 2')
                      .backgroundColor(this.userId.trim() === '2' ? '#1677FF' : '#E8EAF0')
                      .fontColor(this.userId.trim() === '2' ? '#FFFFFF' : '#1C1C1E')
                      .onClick(() => { this.userId = '2' })
                      .enabled(!this.busy && !this.session).layoutWeight(1)
                  }.width('100%')
                  Text(this.userId.trim() === '1' ? '用户 ID 1 的临时 Token' :
                    this.userId.trim() === '2' ? '用户 ID 2 的临时 Token' : '本次用户的 Token')
                    .fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.selectedZegoToken(), placeholder: '为当前用户 ID 生成的完整 Token' })
                    .type(InputType.Password).onChange((value: string) => { this.updateSelectedZegoToken(value) })
                    .enabled(!this.busy && !this.session).width('100%')
                  Text('本端推流 ID（主播必填）').fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.selectedZegoPublishStreamId(), placeholder: '服务端分配的 sn / streamID' })
                    .onChange((value: string) => { this.updateSelectedZegoPublishStreamId(value) })
                    .enabled(!this.busy && !this.session).width('100%')
                  Text('远端主流（可选；留空自动发现同房间流）')
                    .fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.zegoRemoteUserId, placeholder: '远端用户 ID' })
                    .onChange((value: string) => { this.zegoRemoteUserId = value })
                    .enabled(!this.busy && !this.session).width('100%')
                  TextInput({ text: this.zegoRemoteStreamId, placeholder: '远端 sn / streamID' })
                    .onChange((value: string) => { this.zegoRemoteStreamId = value })
                    .enabled(!this.busy && !this.session).width('100%')
                } else {
                  Text('声网 App ID').fontSize(13).fontColor('#6B7280').width('100%')
                  TextInput({ text: this.appId, placeholder: 'App ID' })
                    .onChange((value: string) => { this.appId = value })
                    .enabled(!this.busy && !this.session).fontSize(14).fontColor('#1C1C1E')
                    .height(46).backgroundColor('#F1F2F6').borderRadius(10).width('100%')
                  Row() {
                    Text('仅 App ID 调试项目').fontSize(14).fontColor('#1C1C1E').layoutWeight(1)
                    Toggle({ type: ToggleType.Switch, isOn: this.agoraAppIdOnly })
                      .enabled(!this.busy && !this.session)
                      .onChange((value: boolean) => { this.agoraAppIdOnly = value })
                  }.width('100%').height(42)
                  if (!this.agoraAppIdOnly) {
                    Text('本次用户的 Token').fontSize(13).fontColor('#6B7280').width('100%')
                    TextInput({ text: this.token, placeholder: 'Token' })
                      .type(InputType.Password)
                      .onChange((value: string) => { this.token = value })
                      .enabled(!this.busy && !this.session).fontSize(14).fontColor('#1C1C1E')
                      .height(46).backgroundColor('#F1F2F6').borderRadius(10).width('100%')
                  }
                }
              }.padding(14).width('100%').backgroundColor('#FFFFFF').borderRadius(12)
            }
          }.padding({ left: 20, right: 20, top: 12, bottom: 24 }).width('100%')
        }.layoutWeight(1).width('100%').backgroundColor('#F7F8FA')

        Column() {
          Button(this.session ? (this.status === '释放失败' ? '重试退出并释放' : '取消入房') :
            (this.busy ? '正在准备入房…' : '进入房间'))
            .enabled(this.session ? !this.closing && !this.cameraBusy : !this.busy)
            .onClick(() => {
              if (this.session) {
                void this.releaseSession()
              } else {
                void this.joinRoom()
              }
            })
            .backgroundColor(this.session ? '#E8EAF0' : '#1677FF')
            .fontColor(this.session ? '#1C1C1E' : '#FFFFFF')
            .fontSize(16).height(52).borderRadius(26).width('100%')
        }.padding({ left: 20, right: 20, top: 10, bottom: 18 }).width('100%')
          .backgroundColor('#FFFFFF')
      }
    }.width('100%').height('100%').backgroundColor('#F7F8FA')
  }
}
