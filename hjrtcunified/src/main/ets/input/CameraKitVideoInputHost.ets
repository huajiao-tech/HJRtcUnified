import { camera } from '@kit.CameraKit'
import { display } from '@kit.ArkUI'
import { RTC_AGORA, RtcVideoInputHost } from '../api/RtcTypes'
import { open as openCameraSurface, close as closeCameraSurface,
  isRunning as isCameraSurfaceRunning } from 'libhj_rtc_camera_input.so'

export type CameraKitVideoInputErrorCode = 'rotation-update-failed' | 'camera-start-failed' |
  'camera-output-failed'

/** 可选 CameraKit 输入；声网路径先处理预览帧，再写入 RTC 输入 Surface。 */
export class CameraKitVideoInputHost implements RtcVideoInputHost {
  private context: Context
  private onError: (code: CameraKitVideoInputErrorCode) => void
  private normalizeOutput: boolean
  private surfaceId: string = ''
  private cameraInput?: camera.CameraInput
  private previewOutput?: camera.PreviewOutput
  private cameraSession?: camera.VideoSession
  private startTask?: Promise<void>
  private stopTask?: Promise<void>
  private started: boolean = false
  private failed: boolean = false
  private detaching: boolean = false
  private outputGeneration: number = 0
  private displayChangeSubscribed: boolean = false
  private onDisplayChange = (_displayId: number): void => {
    if (!this.previewOutput || this.detaching) return
    try {
      this.updatePreviewRotation(this.previewOutput)
    } catch (_error) {
      this.onError('rotation-update-failed')
    }
  }

  constructor(context: Context, provider: 'a' | 't' | 'z', onError: (code: CameraKitVideoInputErrorCode) => void) {
    this.context = context
    this.onError = onError
    // 声网使用中间 Surface 规范相机纹理；TRTC 和 ZEGO 直接接收 CameraKit Surface。
    this.normalizeOutput = provider === RTC_AGORA
  }

  /** HAR 的同步 Surface 回调：创建时异步启动相机，解绑前由调用方等待停采集。 */
  updateInputSurface(surfaceId: string, width: number, height: number, create: boolean): void {
    if (create) {
      if (this.detaching) throw new Error('Camera Surface is detaching')
      if (!surfaceId || (this.surfaceId && this.surfaceId !== surfaceId)) {
        throw new Error('Camera Surface is already in use')
      }
      if (this.surfaceId === surfaceId) return
      // 旧输出线程迟到的失败回调不能污染新一轮 Surface。
      const generation = ++this.outputGeneration
      const cameraSurfaceId = this.normalizeOutput ?
        openCameraSurface(surfaceId, width, height, (): void => {
          if (generation !== this.outputGeneration || this.detaching || this.surfaceId !== surfaceId ||
            this.failed) return
          this.failed = true
          this.onError('camera-output-failed')
        }) : surfaceId
      this.surfaceId = surfaceId
      this.failed = false
      const task = this.startCamera(cameraSurfaceId, width, height)
      this.startTask = task
      task.then((): void => {
        if (this.startTask === task) this.startTask = undefined
      }).catch((): void => {
        if (this.startTask === task) this.startTask = undefined
        this.failed = true
        this.onError('camera-start-failed')
      })
      return
    }
    if (surfaceId !== this.surfaceId) return
    // CameraKit 的 stop/release 是异步的；解绑前必须先 await prepareForSurfaceDetach()。
    if (this.startTask || this.cameraInput || this.previewOutput || this.cameraSession ||
      (this.normalizeOutput && isCameraSurfaceRunning())) {
      throw new Error('Camera must stop before detaching RTC Surface')
    }
    ++this.outputGeneration
    this.surfaceId = ''
    this.failed = false
    this.detaching = false
  }

  private chooseProfile(profiles: Array<camera.Profile>, width: number, height: number): camera.Profile {
    if (profiles.length === 0) throw new Error('Camera has no preview profile')
    let selected = profiles[0]
    let bestScore = Number.MAX_VALUE
    // 评分更重视宽高比，其次考虑像素数，尽量减少输出纹理的裁切。
    const targetRatio = Math.max(width, height) / Math.min(width, height)
    for (const profile of profiles) {
      if (profile.format !== camera.CameraFormat.CAMERA_FORMAT_YUV_420_SP) continue
      const size = profile.size
      const ratio = Math.max(size.width, size.height) / Math.min(size.width, size.height)
      const score = Math.abs(ratio - targetRatio) * 1000 +
        Math.abs(size.width * size.height - width * height) / 10000
      if (score < bestScore) {
        selected = profile
        bestScore = score
      }
    }
    return selected
  }

  private updatePreviewRotation(output: camera.PreviewOutput): void {
    // 使用 CameraKit 根据镜头和屏幕方向计算的角度，不在 ArkTS 中猜测旋转常量。
    const displayRotation = display.getDefaultDisplaySync().rotation * camera.ImageRotation.ROTATION_90
    const previewRotation = output.getPreviewRotation(displayRotation)
    output.setPreviewRotation(previewRotation, false)
  }

  private async startCamera(surfaceId: string, width: number, height: number): Promise<void> {
    try {
      const manager = camera.getCameraManager(this.context)
      const devices = manager.getSupportedCameras()
      const front = devices.find((device: camera.CameraDevice): boolean =>
        device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_FRONT)
      const device = front ?? devices[0]
      if (!device) throw new Error('No camera available')
      const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_VIDEO)
      const profile = this.chooseProfile(capability.previewProfiles, width, height)
      const input = manager.createCameraInput(device)
      this.cameraInput = input
      await input.open()
      const output = manager.createPreviewOutput(profile, surfaceId)
      this.previewOutput = output
      const capture = manager.createSession<camera.VideoSession>(camera.SceneMode.NORMAL_VIDEO)
      this.cameraSession = capture
      capture.beginConfig()
      capture.addInput(input)
      capture.addOutput(output)
      await capture.commitConfig()
      // CameraKit 要求在配流完成后、启动采集前设置预览方向。
      this.updatePreviewRotation(output)
      display.on('change', this.onDisplayChange)
      this.displayChangeSubscribed = true
      await capture.start()
      this.started = true
    } catch (_error) {
      try { await this.cleanupResources() }
      catch (_cleanupError) {
        // 保留相机和原生输出供 prepareForSurfaceDetach() 重试，不能先释放 Surface。
        throw new Error('CameraKit preview start failed and cleanup failed')
      }
      if (this.normalizeOutput) closeCameraSurface()
      throw new Error('CameraKit preview start failed')
    }
  }

  private async cleanupResources(): Promise<void> {
    if (this.displayChangeSubscribed) {
      display.off('change', this.onDisplayChange)
      this.displayChangeSubscribed = false
    }
    if (this.cameraSession && this.started) {
      await this.cameraSession.stop()
      this.started = false
    }
    if (this.cameraInput) {
      await this.cameraInput.close()
      this.cameraInput = undefined
    }
    if (this.previewOutput) {
      await this.previewOutput.release()
      this.previewOutput = undefined
    }
    if (this.cameraSession) {
      await this.cameraSession.release()
      this.cameraSession = undefined
    }
  }

  async waitUntilReady(): Promise<void> {
    // Surface 回调不能等待异步相机启动；页面在入房后用此方法确认采集真的开始。
    for (let attempt = 0; attempt < 80; attempt++) {
      if (this.failed) throw new Error('Camera start failed')
      if (this.started) {
        if (this.normalizeOutput && !isCameraSurfaceRunning()) {
          throw new Error('Camera output stopped')
        }
        return
      }
      await new Promise<void>((resolve: () => void): void => {
        setTimeout((): void => resolve(), 100)
      })
    }
    throw new Error('Camera Surface was not ready')
  }

  async prepareForSurfaceDetach(): Promise<void> {
    // 多次退房或停视频可能同时到达，复用同一次停止任务，避免重复释放 CameraKit 对象。
    this.detaching = true
    if (this.stopTask) return this.stopTask
    const task = this.stopCamera()
    this.stopTask = task
    try {
      await task
      // 纯音频会话没有绑定 Surface；清理完成后允许同一宿主再次启用视频。
      if (!this.surfaceId) this.detaching = false
    } finally {
      if (this.stopTask === task) this.stopTask = undefined
    }
  }

  private async stopCamera(): Promise<void> {
    this.failed = true
    const task = this.startTask
    if (task) {
      // 启动可能还在 await CameraKit；先等它收尾，再释放资源，避免停完后又启动。
      try { await task } catch (_error) {}
    }
    await this.cleanupResources()
    if (this.normalizeOutput) closeCameraSurface()
  }
}
