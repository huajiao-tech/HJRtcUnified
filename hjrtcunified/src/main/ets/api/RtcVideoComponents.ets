import { RtcVideoBinding } from './RtcVideoBinding'
import { RtcEvent, RtcEventCallbackListener, RtcSubscription } from './RtcTypes'
import { image } from '@kit.ImageKit'

// 组件只负责画面绑定；会话的入房、退出和释放由宿主管理。
@Component
export struct RtcRemoteVideo {
  binding: RtcVideoBinding = new RtcVideoBinding()
  // 只改变当前设备显示远端画面的方式，不修改远端发送的帧。
  @Prop mirror: boolean = false
  // viewId 标识渲染窗口，userId 标识远端用户；更换其中任一项都需要解除旧绑定。
  @Prop @Watch('targetChanged') viewId: string = ''
  @Prop @Watch('targetChanged') userId: string = ''
  // loadedView 是已加载窗口，boundView/boundUser 是 SDK 已成功绑定的目标，两者可能暂时不同。
  private loadedView: string = ''
  private loadedWindowKey: string = ''
  private windowViewId: string = ''
  private windowEpoch: number = 0
  private boundView: string = ''
  private boundUser: string = ''
  private subscription?: RtcSubscription
  @State private libraryName: string = ''

  aboutToAppear(): void {
    this.windowViewId = this.viewId
    const session = this.binding.getSession()
    if (!session) return
    this.libraryName = session.videoLibraryName()
    this.subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
      if (event.type === 'joined') {
        const libraryName = session.videoLibraryName()
        if (this.libraryName !== libraryName) ++this.windowEpoch
        this.libraryName = libraryName
        this.bind()
      } else if (event.type === 'left' || event.type === 'join-failed') {
        this.boundView = ''
      }
    }))
  }

  private unbind(): void {
    // 使用绑定成功时保存的目标；属性已变化时不能用新 userId 去解绑旧窗口。
    if (this.boundView) this.binding.getSession()?.unbindRemoteVideo(this.boundView, this.boundUser)
    this.boundView = ''
    this.boundUser = ''
  }

  private bind(): void {
    // Surface 加载和入房完成顺序不固定；onLoad 与 joined 都会尝试绑定。
    if (!this.viewId || this.loadedView !== this.viewId || this.loadedWindowKey !== this.windowKey()) return
    const result = this.binding.getSession()?.bindRemoteVideo(this.viewId, this.userId)
    if (result?.ok) {
      this.boundView = this.viewId
      this.boundUser = this.userId
    }
  }

  private targetChanged(): void {
    if (this.windowViewId !== this.viewId) {
      this.windowViewId = this.viewId
      ++this.windowEpoch
    }
    this.unbind()
    this.bind()
  }

  private windowKey(): string { return `${this.windowEpoch}:${this.libraryName}:${this.viewId}` }

  private windowLoaded(key: string): void {
    if (key !== this.windowKey()) return
    this.loadedView = this.viewId
    this.loadedWindowKey = key
    this.bind()
  }

  private windowDestroyed(key: string): void {
    // 同一个 viewId 换厂商后，旧 XComponent 的迟到销毁不能解绑新画面。
    if (this.loadedWindowKey !== key) return
    this.unbind()
    this.loadedView = ''
    this.loadedWindowKey = ''
  }

  aboutToDisappear(): void {
    // 窗口离开只取消自己的事件与渲染绑定，不影响同一会话中的其他窗口和音频。
    this.subscription?.dispose()
    this.unbind()
    this.loadedView = ''
    this.loadedWindowKey = ''
  }

  build() {
    if (this.libraryName && this.viewId) {
      // 厂商原生库也是窗口身份的一部分；切厂商时必须重新创建 XComponent。
      ForEach([this.windowKey()], (key: string) => {
        XComponent({ id: this.viewId, type: XComponentType.SURFACE, libraryname: this.libraryName })
          .onLoad(() => { this.windowLoaded(key) })
          .onDestroy(() => { this.windowDestroyed(key) })
          .width('100%').height('100%')
          .scale({ x: this.mirror ? -1 : 1, y: 1 })
      }, (key: string): string => key)
    }
  }
}

@Component
export struct RtcLocalVideo {
  // 仅渲染已有本地视频；不会替宿主申请摄像头权限或启动采集、美颜。
  binding: RtcVideoBinding = new RtcVideoBinding()
  @Prop @Watch('targetChanged') viewId: string = ''
  private loadedView: string = ''
  private loadedWindowKey: string = ''
  private windowViewId: string = ''
  private windowEpoch: number = 0
  private boundView: string = ''
  private subscription?: RtcSubscription
  private frameSubscription?: RtcSubscription
  private frameBusy: boolean = false
  private frameGeneration: number = 0
  private lastFrameAt: number = 0
  @State private libraryName: string = ''
  @State private frameMode: boolean = false
  @State private framePixelMap: image.PixelMap | undefined = undefined

  aboutToAppear(): void {
    this.windowViewId = this.viewId
    const session = this.binding.getSession()
    if (!session) return
    this.libraryName = session.videoLibraryName()
    this.frameMode = session.localVideoRenderMode() === 'frame'
    this.frameSubscription = session.subscribeLocalVideoFrames((data: ArrayBuffer, width: number, height: number): void => {
      this.renderLocalFrame(data, width, height)
    })
    this.subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
      if (event.type === 'joined') {
        const libraryName = session.videoLibraryName()
        const previousFrameMode = this.frameMode
        const nextFrameMode = session.localVideoRenderMode() === 'frame'
        if (this.libraryName !== libraryName || previousFrameMode !== nextFrameMode) ++this.windowEpoch
        this.libraryName = libraryName
        this.frameMode = nextFrameMode
        if (this.frameMode) {
          this.loadedView = this.viewId
          this.loadedWindowKey = this.windowKey()
        }
        else if (previousFrameMode) {
          // 从帧渲染切到 SDK 画布时，必须等待新 XComponent 的 onLoad。
          this.loadedView = ''
          this.loadedWindowKey = ''
          this.clearFrame()
        }
        this.bind()
      } else if (event.type === 'left' || event.type === 'join-failed') {
        this.boundView = ''
        this.clearFrame()
      }
    }))
    if (session.getState() === 'joined' && this.frameMode) {
      this.loadedView = this.viewId
      this.loadedWindowKey = this.windowKey()
      this.bind()
    }
  }

  private clearFrame(): void {
    ++this.frameGeneration
    const previous = this.framePixelMap
    this.framePixelMap = undefined
    previous?.release().catch((): void => {})
  }

  private async renderLocalFrame(data: ArrayBuffer, width: number, height: number): Promise<void> {
    if (!this.frameMode || !this.boundView || this.boundView !== this.viewId || this.frameBusy ||
      width < 2 || height < 2 || width % 2 !== 0 || height % 2 !== 0) return
    const yLength = width * height
    const uvLength = yLength / 4
    if (data.byteLength < yLength + uvLength * 2) return
    const now = Date.now()
    if (now - this.lastFrameAt < 66) return
    this.lastFrameAt = now
    this.frameBusy = true
    const generation = this.frameGeneration
    try {
      // TRTC 收到的 I420 与发送给远端的是同一帧；转换为系统 PixelMap 显示，不启动第二路摄像头。
      const source = new Uint8Array(data)
      const nv12 = new Uint8Array(yLength + uvLength * 2)
      nv12.set(source.subarray(0, yLength))
      for (let index = 0; index < uvLength; index++) {
        nv12[yLength + index * 2] = source[yLength + index]
        nv12[yLength + index * 2 + 1] = source[yLength + uvLength + index]
      }
      const options: image.InitializationOptions = {
        size: { width: width, height: height }, srcPixelFormat: 9,
        pixelFormat: image.PixelMapFormat.RGBA_8888, editable: false, alphaType: 1
      }
      const next = await image.createPixelMap(nv12.buffer as ArrayBuffer, options)
      if (generation !== this.frameGeneration || !this.boundView) {
        next.release().catch((): void => {})
        return
      }
      const previous = this.framePixelMap
      this.framePixelMap = next
      previous?.release().catch((): void => {})
    } catch (_error) {
      // 渲染失败不影响同一帧通过 TRTC 发送。
    } finally {
      this.frameBusy = false
    }
  }

  private unbind(): void {
    if (this.boundView) this.binding.getSession()?.unbindLocalVideo(this.boundView)
    this.boundView = ''
    this.clearFrame()
  }

  private bind(): void {
    if (!this.viewId || this.loadedView !== this.viewId || this.loadedWindowKey !== this.windowKey()) return
    const result = this.binding.getSession()?.bindLocalVideo(this.viewId)
    if (result?.ok) {
      this.boundView = this.viewId
    }
  }

  private targetChanged(): void {
    if (this.windowViewId !== this.viewId) {
      this.windowViewId = this.viewId
      ++this.windowEpoch
    }
    this.unbind()
    if (this.frameMode) {
      this.loadedView = this.viewId
      this.loadedWindowKey = this.windowKey()
    }
    this.bind()
  }

  private windowKey(): string {
    return `${this.windowEpoch}:${this.frameMode ? 'frame' : 'sdk'}:${this.libraryName}:${this.viewId}`
  }

  private windowLoaded(key: string): void {
    if (key !== this.windowKey()) return
    this.loadedView = this.viewId
    this.loadedWindowKey = key
    this.bind()
  }

  private windowDestroyed(key: string): void {
    // SDK 画布销毁可能晚于新厂商帧画面挂载，不能清除新绑定。
    if (this.loadedWindowKey !== key) return
    this.unbind()
    this.loadedView = ''
    this.loadedWindowKey = ''
  }

  aboutToDisappear(): void {
    this.subscription?.dispose()
    this.frameSubscription?.dispose()
    this.unbind()
    this.loadedView = ''
    this.loadedWindowKey = ''
  }

  build() {
    if (this.frameMode && this.viewId) {
      Stack() {
        if (this.framePixelMap) {
          Image(this.framePixelMap).width('100%').height('100%').objectFit(ImageFit.Cover)
            .scale({ x: this.binding.getSession()?.localPreviewMirrored() ? -1 : 1, y: 1 })
        }
      }.width('100%').height('100%').backgroundColor(Color.Black)
    } else if (this.libraryName && this.viewId) {
      ForEach([this.windowKey()], (key: string) => {
        XComponent({ id: this.viewId, type: XComponentType.SURFACE, libraryname: this.libraryName })
          .onLoad(() => { this.windowLoaded(key) })
          .onDestroy(() => { this.windowDestroyed(key) })
          .width('100%').height('100%')
      }, (key: string): string => key)
    }
  }
}
