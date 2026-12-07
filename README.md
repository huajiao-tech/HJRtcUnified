# HJRtcUnified

面向 **HarmonyOS（鸿蒙）ArkTS 应用** 的统一 RTC 会话库。应用通过 `RtcClient` / `RtcSession` 管理入房、音视频控制、画面显示、事件订阅和资源释放。

核心模块构建为 HAR，配套的 RTCDemo 示例应用构建为 HAP。

- [模块接入与 API](hjrtcunified/README.md)
- [运行 RTCDemo](#运行-rtcdemo)
- [示例源码](examples/rtcdemo/src/main/ets/pages/RtcDemoPage.ets)
- [更新日志](hjrtcunified/CHANGELOG.md)

## HarmonyOS ArkTS SDK 支持

下表列出 5 家提供 HarmonyOS RTC SDK 的厂商及本项目的适配状态。HJRtcUnified `1.1.0` 已适配其中 3 家，应用通过统一的 ArkTS API 使用对应的 RTC 能力。

| 厂商（链接至鸿蒙 SDK 文档） | 项目适配状态 | `provider` |
| --- | --- | --- |
| [声网 Agora](https://doc.shengwang.cn/doc/rtc/harmonyos/get-started/quick-start) | 已适配 | `RTC_AGORA` |
| [腾讯云 TRTC](https://cloud.tencent.com/document/product/647/130532) | 已适配 | `RTC_TRTC` |
| [即构 ZEGO](https://doc-zh.zego.im/real-time-video-harmonyos-arkts/quick-start/integrating-sdk) | 已适配 | `RTC_ZEGO` |
| [网易云信 NERtc](https://doc.yunxin.163.com/nertc/quick-start/zYzNjI3OTY) | 未适配 | — |
| [阿里云 RTC](https://help.aliyun.com/zh/document_detail/2864808.html) | 未适配 | — |

## 版本说明

| 版本 | 支持厂商 |
| --- | --- |
| `1.1.0` | Agora、TRTC、ZEGO。 |
| `1.0.0` | Agora、TRTC。 |

本文档适用于 `1.1.0`，该版本新增 ZEGO 支持。使用 `1.0.0` 时，以对应版本的 API 和依赖配置为准。公开仓库见 [huajiao-tech/HJRtcUnified](https://github.com/huajiao-tech/HJRtcUnified)，版本变化见[更新日志](hjrtcunified/CHANGELOG.md)。

## 功能

| 能力 | 说明 |
| --- | --- |
| 会话管理 | 统一的准备、入房、角色控制、退出和释放接口。 |
| 音频控制 | 本地麦克风、远端播放与订阅控制，以及音量、频谱和可选的本地采集 PCM。 |
| 视频输入 | 内置 CameraKit 输入实现，支持通过 `RtcVideoInputHost` 接入自定义 Surface 采集管线。 |
| 画面显示 | `RtcLocalVideo` 和 `RtcRemoteVideo` 提供本地及远端画面绑定。 |
| 会话事件 | 入房结果、远端用户、视频可用性、连接状态、错误和原始数据消息接收。 |

同一时间只允许一个活跃 RTC 会话。厂商由 `provider` 显式指定，所选厂商不可用时返回错误，不自动切换。

应用负责系统权限、业务角色权限和服务端鉴权。当前接口不提供运行中刷新凭据、自动重试入房或统一数据消息发送能力。完整约束见[模块文档](hjrtcunified/README.md)。

## 环境与依赖

| 项目 | 当前配置 |
| --- | --- |
| 开发工具 | DevEco Studio，安装工程所需的 HarmonyOS SDK。 |
| HarmonyOS SDK | `targetSdkVersion: 26.0.0`，`compatibleSdkVersion: 6.1.1(24)`。 |
| 原生架构 | `arm64-v8a`。 |
| Agora SDK | `@shengwang/rtc-full` `4.6.70-rc.1`（预发布版本）。 |
| TRTC SDK | `@tencentcloud/liteavsdk_professional` `13.5.9128`。 |
| ZEGO SDK | `@zego/zego-express-engine` `3.25.2`。 |

模块包名为 `@hj-live/hjrtcunified`，支持源码依赖和本地 HAR 依赖。使用 DevEco Studio 打开仓库根目录并同步 ohpm 依赖。示例应用的依赖配置见 [oh-package.json5](examples/rtcdemo/oh-package.json5)，应用接入配置见[接入前准备](hjrtcunified/README.md#1-接入前准备)。

厂商 SDK 由 ohpm 安装，本仓库不附带厂商 SDK HAR。核心 HAR 供应用依赖，不能单独安装运行。构建命令、产物路径和发布模式见[从源码构建与验证](hjrtcunified/README.md#9-从源码构建与验证)。

## 快速开始

以下以 TRTC 观众接收音频为例。应用提供 HarmonyOS `Context`、频道、用户 ID 和有效的 SDKAppID / UserSig，并提前配置网络权限。会话及订阅由页面或通话控制器持有。

```typescript
import {
  RTC_TRTC, TRTC_LIVE, RtcClient,
  RtcEvent, RtcEventCallbackListener, RtcJoinRequest
} from '@hj-live/hjrtcunified'

const session = RtcClient.createSession({ context })
const subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
  if (event.type === 'join-failed' || event.type === 'error') {
    // 按 event.error?.code 处理入房失败或异步错误。
  }
}))

const request: RtcJoinRequest = {
  provider: RTC_TRTC,
  credential: { provider: RTC_TRTC, sdkAppId, userSig, scene: TRTC_LIVE },
  channelId, userId,
  role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false
}

// 在异步方法中执行；ok 为 true 表示 SDK 已确认入房。
const result = await session.joinConfirmed(request)
if (!result.ok) { /* 处理 result.error?.code */ }
```

通话结束或页面最终退出时释放会话。释放失败时保留原对象，以便重试：

```typescript
try {
  await session.release()
  subscription.dispose()
} catch (_error) {
  // 保留 session，稍后对同一对象再次调用 release()。
}
```

Agora 和 ZEGO 使用相同的会话方法，分别提供对应的 `provider` 和凭据。发送本地音视频前需取得系统权限，发送视频还需提供采集宿主。完整示例见[入房流程](hjrtcunified/README.md#4-加入频道)、[视频接入](hjrtcunified/README.md#6-发布和显示视频)及[ZEGO 接入](hjrtcunified/README.md#10-zego-接入)。

## 运行 RTCDemo

RTCDemo 演示厂商和角色选择、入房、麦克风与摄像头控制、本地预览、远端画面及退出释放。示例不依赖特定业务房间服务，运行时使用接入方提供的测试参数。

1. 使用 DevEco Studio 打开仓库根目录，同步 ohpm 依赖。
2. 在本机为 `default` 产品配置有效的调试签名。证书、密钥库和密码由开发者管理。
3. 选择 `rtcdemo` 模块，连接 HarmonyOS 设备后运行。
4. 填写所选厂商的应用标识、房间、用户 ID 和有效凭据。
5. 双端测试使用同一厂商和房间、不同用户 ID 及各自凭据。双向音视频可让两端均选择发布者，再分别开启麦克风和摄像头。

| 厂商 | 鉴权与发布参数 |
| --- | --- |
| Agora | App ID / Token，UID 为 1～4294967295 的整数；仅 App ID 模式限控制台明确允许的调试项目。 |
| TRTC | SDKAppID / UserSig；服务端启用高级权限控制时提供 `privateMapKey`。 |
| ZEGO | AppID / Token；发布者还需独立的推流 ID。可选的远端用户 ID 与流 ID 成对提供，留空使用同房间流发现。 |

测试用户 `1`、`2` 分别保存对应凭据。ZEGO 两个用户默认使用 `test_stream_1`、`test_stream_2`，切换用户时同步选择各自的 Token 和推流 ID。鉴权身份及流 ID 需符合服务端权限。

麦克风和摄像头默认关闭，接收远端视频默认开启。示例使用 CameraKit 采集，并显示一路远端画面。页面输入不主动持久化，页面自身日志不输出凭据原文；正式应用应由服务端签发凭据，并处理过期后的重新入房。

也可在仓库根目录通过命令行构建示例，`hvigorw.bat` 需位于 `PATH`：

```powershell
hvigorw.bat assembleHap -p module=rtcdemo@default -p product=default --mode module --no-daemon
```

产物位于 `examples/rtcdemo/build/default/outputs/default/`。安装运行 HAP 需要有效的本机签名。

## 工程结构

| 路径 | 用途 |
| --- | --- |
| `hjrtcunified/Index.ets` | 模块公开入口。 |
| `hjrtcunified/src/main/ets/` | 会话 API、厂商适配器、视频组件和 CameraKit 输入实现。 |
| `hjrtcunified/src/main/cpp/` | 视频 Surface、帧转换、厂商送帧和音频处理的原生桥。 |
| `hjrtcunified/src/test/` | 模块 Node 回归测试。 |
| `examples/rtcdemo/` | RTCDemo 示例应用。 |
| `AppScope/` | 示例应用的应用级配置。 |
| `build-profile.json5` | 核心 HAR 与示例 HAP 的工程配置。 |

在同一工程内选择 `hjrtcunified` 构建核心库，选择 `rtcdemo` 运行示例，无需单独打开示例目录。

## 测试与贡献

模块回归使用 Node.js、TypeScript 编译器和模拟 SDK。在仓库根目录执行，将编译器路径替换为本机 DevEco Studio 的实际安装路径：

```powershell
$env:ARKTS_TYPESCRIPT_PATH = '<DevEco Studio 安装目录>/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'
$rtcTests = @(Get-ChildItem -LiteralPath './hjrtcunified/src/test' -Filter '*.test.cjs' | Select-Object -ExpandProperty FullName)
node --test @rtcTests
```

这些测试验证会话状态、厂商适配、媒体控制、视频绑定和异常清理。ArkTS / ArkUI 编译、SDK 二进制兼容性及实际通话需要另行通过工程构建和目标设备验证。

反馈问题时，请提供模块版本或提交号、厂商 SDK 版本、设备与系统版本、复现步骤、预期结果、实际结果及已脱敏日志。

欢迎提交 Pull Request。请说明问题和最终行为、影响范围及验证结果；功能行为变化应补充回归测试，并更新相关文档和[更新日志](hjrtcunified/CHANGELOG.md)。

## 许可证与第三方组件

- Copyright (c) 2026 huajiao。自研源码采用 [GNU LGPL v2.1 or later](LICENSE)，模块目录附有同一份[许可证正文](hjrtcunified/LICENSE)。第三方组件适用各自的许可。
- 分发包含厂商 SDK 的 HAP 或本模块 HAR 时，应按实际产物核对厂商分发条款和许可声明。
