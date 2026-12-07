/**
 * ZEGO 专用原生发送器，由 ZegoVideoSender.cpp 的 Sender::Init 通过 napi_define_class 导出。
 * 类型声明与原生实例方法对应，方法实现在 C++ 中。
 * 只由 ZEGO 适配器装载，原生工作线程发送最新 I420 帧。
 */
export class ZegoVideoSender {
  /** 对应 Sender::Open；启动发送线程，回调报告首帧提交成功或送帧错误。 */
  open(onResult: (code: number, generation: number) => void): void;
  /** 对应 Sender::SetEnabled；开关送帧，generation 用于隔离旧轮次回调。 */
  setEnabled(enabled: boolean, generation: number): void;
  /** 对应 Sender::Send；复制待发 I420 数据，时间戳为 ZEGO 适配器转换后的 UNIX 毫秒。 */
  sendI420(data: ArrayBuffer, width: number, height: number, timestampEpochMs: number): void;
  /** 对应 Sender::Close；停止线程并注销回调，须在销毁 ZEGO 引擎前调用。 */
  close(): void;
}
