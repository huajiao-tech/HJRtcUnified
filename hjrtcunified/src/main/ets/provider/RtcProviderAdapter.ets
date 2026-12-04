import { RtcAudioLevelSample, RtcCapability, RtcConnectionState, RtcError, RtcErrorCode, RtcJoinRequest,
  RtcRole, RtcResult, RtcSessionOptions } from '../api/RtcTypes'

// 适配器只报告厂商事实；RtcSession 根据当前阶段决定更新状态、通知页面或清理资源。
export interface RtcProviderEvents {
  joined(): void
  // SDK 自行离房（踢出、房间解散等），由会话统一清理并转发 left。
  left(): void
  remoteUserJoined(userId: string): void
  remoteUserLeft(userId: string): void
  remoteVideoAvailable(userId: string, available: boolean): void
  dataMessage(userId: string, payload: Uint8Array): void
  localVideoFrame(data: ArrayBuffer, width: number, height: number): void
  connectionState(state: RtcConnectionState): void
  roleChanged?(role: RtcRole): void
  failure(code: RtcErrorCode, role?: RtcRole): void
}

// 内部厂商边界：页面只使用 RtcSession，SDK 类型、错误及回调在适配层转换。
export interface RtcProviderAdapter {
  // 只做厂商参数/宿主能力校验，不创建引擎；因此无效请求不会抢占当前活动会话。
  validate(request: RtcJoinRequest, options: RtcSessionOptions): RtcError | undefined
  // 检查本次请求能否沿用已初始化引擎，如 Agora 要求 appId 不变。
  matchesPrepared(request: RtcJoinRequest): boolean
  isValidUserId(userId: string): boolean
  init(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean>
  // 返回值只表示提交是否接受；实际入房结果通过 RtcProviderEvents 回传。
  join(request: RtcJoinRequest): boolean
  // 完整清理后才 resolve；失败须 reject，让会话保留占用并允许再次释放。
  release(): Promise<void>
  // 能力取决于厂商及宿主配置；新增实现不能对未实现的操作一律宣称支持。
  supports(capability: RtcCapability): boolean
  setRole(role: RtcRole, privateMapKey?: string): RtcResult
  setLocalAudioEnabled(enabled: boolean): RtcResult
  setLocalVideoEnabled(enabled: boolean): RtcResult
  setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult
  // undefined restores ordinary subscriptions; [] keeps all remote audio unsubscribed.
  setRemoteAudioSubscription(userIds?: string[]): RtcResult
  subscribeAudioLevels(owner: string, callback: (sample: RtcAudioLevelSample) => void): () => void
  subscribeSpectrum(owner: string, userId: string,
    callback: (bands: number[], timestamp: number) => void): () => void
  spectrumNow(): number
  bindRemoteVideo(viewId: string, userId: string): boolean
  bindLocalVideo(viewId: string): boolean
  unbindRemoteVideo(viewId: string, userId: string): boolean
  unbindLocalVideo(viewId: string): boolean
  videoLibraryName(): string
  localVideoRenderMode(): 'sdk' | 'frame'
}
