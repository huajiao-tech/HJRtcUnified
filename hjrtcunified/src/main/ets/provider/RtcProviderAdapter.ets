import { RtcAudioLevelSample, RtcCapability, RtcConnectionState, RtcError, RtcErrorCode, RtcJoinRequest,
  RtcRemoteStream, RtcRole, RtcResult, RtcSessionOptions } from '../api/RtcTypes'

// 厂商适配器的事件边界；RtcSession 根据会话状态处理事件与资源清理。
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
  // 校验请求是否与已准备的引擎配置兼容，例如 Agora 的 appId 必须一致。
  matchesPrepared(request: RtcJoinRequest): boolean
  isValidUserId(userId: string): boolean
  init(options: RtcSessionOptions, request: RtcJoinRequest): Promise<boolean>
  // 返回值只表示提交是否接受；实际入房结果通过 RtcProviderEvents 回传。
  join(request: RtcJoinRequest): boolean
  // 完整清理后才 resolve；失败须 reject，让会话保留占用并允许再次释放。
  release(): Promise<void>
  // 返回当前厂商和宿主配置下可用的能力。
  supports(capability: RtcCapability): boolean
  setRole(role: RtcRole, privateMapKey?: string): RtcResult
  setLocalAudioEnabled(enabled: boolean): RtcResult
  setLocalVideoEnabled(enabled: boolean): RtcResult
  setRemoteAudioPlaybackMuted(muted: boolean, userId?: string): RtcResult
  // undefined restores ordinary subscriptions; [] keeps all remote audio unsubscribed.
  setRemoteAudioSubscription(userIds?: string[]): RtcResult
  // undefined 恢复同房间流发现；显式列表是业务主流映射的完整快照，[] 停止所有远端流。
  setRemoteStreams?(streams?: RtcRemoteStream[]): RtcResult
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
