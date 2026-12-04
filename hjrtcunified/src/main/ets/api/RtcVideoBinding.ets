import { RtcSession } from './RtcSession'

// 通过普通属性显式传入会话，不要求接入方声明名为 rtcSession 的 @Provide。
// 一个 binding 对应一个会话；更换会话时应重建画面组件，使订阅与渲染绑定一起更新。
export class RtcVideoBinding {
  private session?: RtcSession

  constructor(session?: RtcSession) { this.session = session }
  getSession(): RtcSession | undefined { return this.session }
}
