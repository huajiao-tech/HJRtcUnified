import { RTC_AGORA, RTC_TRTC, RtcErrorCode, RtcSessionOptions } from '../api/RtcTypes'
import { RtcProviderAdapter, RtcProviderEvents } from './RtcProviderAdapter'

export interface RtcProviderCreateResult {
  adapter?: RtcProviderAdapter
  error?: RtcErrorCode
}

function importErrorCode(provider: string, error: ESObject): RtcErrorCode {
  const sdkName = provider === RTC_AGORA ? '@shengwang/rtc-full' : '@tencentcloud/liteavsdk_professional'
  const message = String(error).toLowerCase()
  const missingModule = message.match(
    /(?:cannot find module|module not found|failed to resolve module|could not find module)\s*:?\s*['"`]?([^\s'"`:,;()]+)/)
  // 只比较错误中的缺失目标；堆栈里提到厂商包不等于厂商包本身缺失。
  return missingModule !== null && missingModule[1] === sdkName ? 'sdk-not-installed' : 'provider-load-failed'
}

/**
 * 厂商选择只看显式 provider，不做静默回退。
 * 接入时需一起检查：RtcCredential 凭据类型、adapter 实现、此处注册、SDK 依赖与回归测试。
 * 各厂商的入房回调和错误统一交给 RtcProviderEvents，避免页面直接接触厂商 SDK。
 * 只新增一个 provider 分支并不代表接入完成，还需验证视频输入、渲染和失败释放契约。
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
    return { error: 'unsupported-provider' }
  }
}
