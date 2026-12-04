import { RtcLogSink } from '../api/RtcTypes'

// 内部日志出口，默认使用系统 console，避免 HAR 依赖宿主日志模块。
export class RtcLogger {
  private static sink?: RtcLogSink

  static configure(sink: RtcLogSink): void {
    RtcLogger.sink = sink
  }

  static get isDebug(): boolean {
    return RtcLogger.sink?.isDebug ?? false
  }

  static d(tag: string, message: string): void {
    if (RtcLogger.sink) RtcLogger.sink.d(tag, message)
    else console.info(`${tag}: ${message}`)
  }

  static i(tag: string, message: string): void {
    if (RtcLogger.sink) RtcLogger.sink.i(tag, message)
    else console.info(`${tag}: ${message}`)
  }

  static w(tag: string, message: string): void {
    if (RtcLogger.sink) RtcLogger.sink.w(tag, message)
    else console.warn(`${tag}: ${message}`)
  }

  static e(tag: string, message: string): void {
    if (RtcLogger.sink) RtcLogger.sink.e(tag, message)
    else console.error(`${tag}: ${message}`)
  }

  static errorSummary(error: ESObject): string {
    return RtcLogger.sink?.errorSummary(error) ?? `errorType:${typeof error}`
  }

  static valueSummary(value: ESObject): string {
    return RtcLogger.sink?.valueSummary(value) ?? `valueType:${typeof value}`
  }
}
