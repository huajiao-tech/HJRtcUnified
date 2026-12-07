import { RTC_AGORA, RTC_TRTC, RTC_ZEGO, RtcErrorCode, RtcSessionOptions } from '../api/RtcTypes'
import { RtcProviderAdapter, RtcProviderEvents } from './RtcProviderAdapter'

export interface RtcProviderCreateResult {
  adapter?: RtcProviderAdapter
  error?: RtcErrorCode
}

function importErrorCode(provider: string, error: ESObject): RtcErrorCode {
  const sdkName = provider === RTC_AGORA ? '@shengwang/rtc-full' :
    provider === RTC_ZEGO ? '@zego/zego-express-engine' : '@tencentcloud/liteavsdk_professional'
  const message = String(error).toLowerCase()
  const missingModule = message.match(
    /(?:cannot find module|module not found|failed to resolve module|could not find module)\s*:?\s*['"`]?([^\s'"`:,;()]+)/)
  // 只比较错误中的缺失目标；堆栈里提到厂商包不等于厂商包本身缺失。
  return missingModule !== null && missingModule[1] === sdkName ? 'sdk-not-installed' : 'provider-load-failed'
}

/**
 * 根据显式 provider 创建厂商适配器，不自动回退到其他厂商。
 * 适配器按需装载；未选择的厂商不会在此初始化。
 * 各厂商的入房结果和错误通过 RtcProviderEvents 转换为统一会话事件。
 */
export class RtcProviderFactory {
  // 未知 provider 与已知厂商装载失败分开报告，不自动切换厂商。
  static async create(provider: string, events: RtcProviderEvents,
    options: RtcSessionOptions): Promise<RtcProviderCreateResult> {
    if (provider === RTC_AGORA) {
      try {
        const module = await import('./agora/AgoraRtcAdapter')
        try { return { adapter: new module.AgoraRtcAdapter(events, options.engineScope === 'shared') } }
        catch (_error) { return { error: 'init-failed' } }
      } catch (error) { return { error: importErrorCode(provider, error) } }
    }
    if (provider === RTC_TRTC) {
      try {
        const module = await import('./trtc/TrtcRtcAdapter')
        try { return { adapter: new module.TrtcRtcAdapter(events) } }
        catch (_error) { return { error: 'init-failed' } }
      } catch (error) { return { error: importErrorCode(provider, error) } }
    }
    if (provider === RTC_ZEGO) {
      try {
        // 运行时只为选中的厂商装载适配器，避免声网/腾讯会话主动加载 ZEGO SDK 和发送桥。
        const module = await import('./zego/ZegoRtcAdapter')
        try { return { adapter: new module.ZegoRtcAdapter(events) } }
        catch (_error) { return { error: 'init-failed' } }
      } catch (error) { return { error: importErrorCode(provider, error) } }
    }
    return { error: 'unsupported-provider' }
  }
}
