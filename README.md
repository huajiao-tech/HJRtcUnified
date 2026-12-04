# HJRtcUnified

HJRtcUnified 是面向 HarmonyOS 的统一 RTC 会话库，通过 `RtcClient` / `RtcSession` 接口接入多种底层RTC供应商，提供入房、音视频控制、画面显示、事件订阅和资源释放能力。

模块以 **HAR** 形式供 HarmonyOS 应用接入。本仓库同时提供 **RTCDemo** 示例应用，演示如何使用模块公开接口；Demo 构建为可安装运行的 HAP。

- 接入模块：[模块接入与 API 文档](hjrtcunified/README.md)
- 查看示例：[RtcDemoPage.ets](examples/rtcdemo/src/main/ets/pages/RtcDemoPage.ets)
- 运行示例：[运行 RTCDemo](#运行-rtcdemo)

## 主要能力

| 能力 | 说明 |
| --- | --- |
| 统一会话 | 通过同一套接口选择声网或 TRTC，管理入房、退出及会话状态。 |
| 音频控制 | 控制本地麦克风、远端播放与音频订阅，获取音量、频谱及可选的本地采集 PCM 回调。 |
| 视频输入 | 使用内置 `CameraKitVideoInputHost`，或实现 `RtcVideoInputHost` 接入能够向 Surface 输出画面的采集与处理管线。 |
| 画面显示 | 使用 `RtcLocalVideo`、`RtcRemoteVideo` 绑定和显示本地、远端画面。 |
| 事件与错误 | 接收入房结果、远端用户、视频可用性、连接状态及错误事件。 |

模块同一时间只允许一个活跃 RTC 会话。应用负责厂商鉴权、系统权限和业务角色权限；模块不签发或运行中刷新凭据，也不自动重试入房或切换厂商。数据消息目前提供统一接收事件，没有统一发送接口。详细约束见[模块接入文档](hjrtcunified/README.md)。

## 获取与接入

本仓库提供 HJRtcUnified 模块源码和 RTCDemo 示例应用，模块包名为 `@hj-live/hjrtcunified`。获取源码后，使用 DevEco Studio 打开仓库根目录并同步依赖，即可运行示例或构建 HAR。

应用可通过源码依赖或本地 HAR 接入模块。厂商 SDK 由 ohpm 下载，需要在应用中显式声明；依赖配置、权限及鉴权说明见[接入前准备](hjrtcunified/README.md#1-接入前准备)。

| 项目 | 要求或配置 |
| --- | --- |
| 开发工具 | DevEco Studio，安装工程所需的 HarmonyOS SDK。 |
| 本仓库 SDK 配置 | `targetSdkVersion: 26.0.0`，`compatibleSdkVersion: 6.1.1(24)`。 |
| 原生架构 | `arm64-v8a`。 |
| 声网 SDK | `@shengwang/rtc-full` `4.6.70-rc.1`，为预发布版本。 |
| 腾讯 SDK | `@tencentcloud/liteavsdk_professional` `13.5.9128`。 |

本仓库的 Demo 应用模块通过以下配置依赖源码及两家厂商 SDK：

```json5
{
  "dependencies": {
    "@hj-live/hjrtcunified": "file:../../hjrtcunified",
    "@shengwang/rtc-full": "4.6.70-rc.1",
    "@tencentcloud/liteavsdk_professional": "13.5.9128"
  }
}
```

本仓库不附带厂商 SDK HAR。使用本地 HAR 时，按[接入前准备](hjrtcunified/README.md#1-接入前准备)配置依赖和系统权限；生成模块 HAR 的命令和输出路径，见[从源码构建与验证](hjrtcunified/README.md#9-从源码构建与验证)。HAR 供应用依赖，不能单独安装运行。

构建分发用 HAR 时选择 `release` 模式，命令见[发布构建](hjrtcunified/README.md#92-发布构建)。版本变化见 [CHANGELOG](hjrtcunified/CHANGELOG.md)。

## 快速开始

完成依赖和网络权限配置后，可以先以观众身份接收音频。下面是 TRTC 的核心调用片段：`context` 为应用提供的 HarmonyOS Context，`sdkAppId`、`userSig`、`channelId` 和 `userId` 为应用提供的有效参数；UserSig 须与用户身份匹配。将会话和订阅保存在页面或通话控制器中。

```typescript
import {
  RTC_TRTC, TRTC_LIVE, RtcClient,
  RtcEvent, RtcEventCallbackListener, RtcJoinRequest
} from '@hj-live/hjrtcunified'

const session = RtcClient.createSession({ context })
const subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
  if (event.type === 'error') { /* 按 event.error?.code 处理异步错误 */ }
}))

const request: RtcJoinRequest = {
  provider: RTC_TRTC,
  credential: { provider: RTC_TRTC, sdkAppId, userSig, scene: TRTC_LIVE },
  channelId, userId,
  role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false
}

// 在应用的异步方法中执行；ok 为 true 才表示厂商已确认入房。
const result = await session.joinConfirmed(request)
if (!result.ok) { /* 按 result.error?.code 处理失败，结束时仍需释放会话 */ }
```

通话结束或页面最终退出时执行以下清理；释放失败时保留原会话并重试：

```typescript
try {
  await session.release()
  subscription.dispose()
} catch (_error) {
  // 保留 session，稍后对同一对象再次调用 release()。
}
```

声网使用相同的会话方法，改用 `RTC_AGORA` 及 App ID / Token 凭据。发送本地音视频前需取得对应权限；视频还需提供输入宿主。完整的[入房流程](hjrtcunified/README.md#4-加入频道)、[视频接入](hjrtcunified/README.md#6-发布和显示视频)和[退出规则](hjrtcunified/README.md#7-退出和释放)见模块文档。

## 工程结构

| 路径 | 用途 |
| --- | --- |
| `hjrtcunified/` | HJRtcUnified 模块源码，构建产物为 HAR。 |
| `hjrtcunified/Index.ets` | 模块公共入口；应用通过此入口使用会话、类型和视频组件。 |
| `hjrtcunified/src/main/ets/` | 会话门面、厂商适配和 CameraKit 输入实现。 |
| `hjrtcunified/src/main/cpp/` | 视频 Surface、帧转换和音频处理所用的原生桥。 |
| `hjrtcunified/src/test/` | 模块自动化测试。 |
| `examples/rtcdemo/` | RTCDemo 示例应用，构建产物为 HAP。 |
| `AppScope/` | 示例应用的应用级配置。 |
| `build-profile.json5` | 同一工程内注册核心 HAR 模块与示例 HAP 模块。 |

使用 DevEco Studio 打开仓库根目录。`examples/rtcdemo` 是本工程内的应用模块，不需要单独打开；选择 `hjrtcunified` 构建库，选择 `rtcdemo` 运行示例。HAR 构建产物位于 `hjrtcunified/build/default/outputs/default/hjrtcunified.har`。

## 运行 RTCDemo

RTCDemo 展示厂商与角色选择、入房、开关麦克风和摄像头、本地预览、远端画面及退出释放。示例不依赖业务房间服务，使用者填写自己的测试凭据。

1. 使用 DevEco Studio 打开仓库根目录，同步 ohpm 依赖。
2. 在本机配置名为 `default` 的调试签名。工程保留 `signingConfig: "default"` 引用，证书、密钥库及密码由使用者本机配置。
3. 选择 `rtcdemo` 模块，连接 HarmonyOS 设备，点击 Run 编译、安装并启动示例 HAP。
4. 填写所选厂商的应用标识、频道、用户 ID 和鉴权凭据。声网使用 App ID / Token；TRTC 使用 SDKAppID / UserSig，开启高级权限控制时还需对应的 `private_map_key`。
5. 双机体验时，两台选择同一厂商和频道，填写不同用户 ID 及各自凭据。双向音视频可让两端都选择主播，入房后分别开启麦克风和摄像头。

也可在工程根目录通过 Windows 命令行构建示例；`hvigorw.bat` 需在 `PATH` 中：

```powershell
hvigorw.bat assembleHap -p module=rtcdemo@default -p product=default --mode module --no-daemon
```

输出目录为 `examples/rtcdemo/build/default/outputs/default/`。安装和运行 HAP 需要本机有效的签名配置。

### 页面使用要点

- 应用标识和鉴权凭据默认为空；麦克风和摄像头默认关闭，接收远端视频默认开启。
- 声网 UID 使用 1～4294967295 的整数。“仅 App ID 调试项目”默认关闭，仅适用于厂商控制台明确允许该方式入房的测试项目。
- TRTC 用户 `1`、`2` 分别使用页面的 UserSig1、UserSig2 输入，其他用户使用普通 UserSig 输入；签名须与当前用户 ID 对应。
- 本地视频使用模块提供的 CameraKit 输入实现。示例一次展示一路远端画面；应用可按自己的界面需求使用模块的视频组件。
- 退出时先停采集，再解绑 Surface 和释放会话；若释放失败，按页面提示再次退出重试。

Demo 页面不主动持久化这些输入，也不把它们的原文写入自身日志；厂商 SDK 的日志行为应按实际配置另行核对。实际应用应由服务端签发鉴权凭据，并处理过期后的重新入房。

## 测试与贡献

模块测试使用 Node.js、TypeScript 编译器和模拟 SDK。准备好 Node.js 后，在仓库根目录执行以下 PowerShell 命令；将编译器路径替换为本机 DevEco Studio 的实际安装路径：

```powershell
$env:ARKTS_TYPESCRIPT_PATH = '<DevEco Studio 安装目录>/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'
$rtcTests = @(Get-ChildItem -LiteralPath './hjrtcunified/src/test' -Filter '*.test.cjs' | Select-Object -ExpandProperty FullName)
node --test @rtcTests
```

这些测试检查会话状态、厂商适配、视频绑定和资源清理等逻辑；ArkTS / ArkUI 编译和实际音视频通话还需通过工程构建与真机运行验证。

反馈问题时，请在仓库 Issues 中提供模块版本或提交号、厂商 SDK 版本、设备与系统版本、复现步骤、预期和实际结果，以及已移除鉴权凭据和用户身份信息的相关日志。

欢迎通过 Pull Request 提交修复和改进。请说明变更目的、影响范围和验证结果，并为功能行为变化补充相应测试。

## 许可证与第三方组件

- Copyright (c) 2026 huajiao。自研源码采用 [GNU LGPL v2.1 or later](LICENSE)；模块目录附有同一份[许可证正文](hjrtcunified/LICENSE)。第三方组件适用各自的许可。
- 若分发包含厂商 SDK 的 HAP 或本模块 HAR，应按最终成品核对厂商分发条款和许可声明。
