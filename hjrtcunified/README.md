# HJRtcUnified 模块接入与 API

本文介绍如何在 HarmonyOS 应用中接入 HJRtcUnified HAR，配置依赖和权限，并通过公开 API 管理会话、音视频及资源释放。项目介绍和 RTCDemo 运行入口见[项目首页](../README.md)。

Copyright (c) 2026 huajiao。本模块的自研源码采用 [GNU LGPL v2.1 or later](LICENSE)。随模块提供的第三方组件适用各自的许可，详情见[项目 README](../README.md)的“许可证与第三方组件”。

示例的 import 包名为 `@hj-live/hjrtcunified`。接入时使用与你所依赖源码或 HAR 对应的 API；应用标识、频道、用户 ID 和鉴权凭据均由应用提供。模块同一时间只允许一个活跃 RTC 会话，不负责业务权限判断、签发或运行中刷新凭据，也不自动重试入房或切换厂商。

## 阅读导航

| 目标 | 阅读位置 |
| --- | --- |
| 在应用中创建 RTC 会话 | 本文第 1～4 节：依赖、权限、入房参数、事件和入房示例。 |
| 发送或显示音视频 | 本文第 5～6 节：音频控制、视频输入宿主和画面组件。 |
| 处理退出与异常 | 本文第 7～8 节：释放、常用 API 和错误处理。 |
| 从源码构建 HAR | 本文第 9 节：构建命令、输出位置和接入验证。 |
| 先体验模块功能 | [项目首页的 RTCDemo 运行步骤](../README.md#运行-rtcdemo)。 |

## 1. 接入前准备

准备好以下内容：

1. 一个 HarmonyOS 应用工程，以及本模块源码或由它构建的 `hjrtcunified.har`。
2. 厂商 SDK：声网 `4.6.70-rc.1` 和 TRTC `13.5.9128`。从本仓库源码构建模块时，ohpm 会同步两家 SDK；接入已构建 HAR 时，在应用模块中声明对应依赖。
3. 由你的服务端提供的频道、用户 ID 和鉴权凭据。声网安全模式使用 App ID / Token；仅允许 App ID 加入的声网调试项目可以传空 Token；TRTC 使用 SDKAppID / UserSig。
4. 需要发送音频或视频时，由应用声明并动态申请麦克风或摄像头权限。应用还需声明网络权限。

在**直接 import** `@hj-live/hjrtcunified` 的应用或业务模块中配置 `oh-package.json5`。选择源码依赖或本地 HAR，并显式声明厂商 SDK：

- **源码依赖**：本仓库将模块放在根目录 `hjrtcunified/`，示例应用位于 `examples/rtcdemo/`，声明 `"@hj-live/hjrtcunified": "file:../../hjrtcunified"`。其他工程按应用模块的位置调整相对路径。
- **HAR 依赖**：按[第 9 节](#9-从源码构建与验证)构建模块，将 `hjrtcunified.har` 放在应用工程的 `libs/`，应用模块位于 `entry/` 时，使用下面的配置。

下面以应用模块位于 `entry/` 为例，展示本地 HAR 依赖配置：

```json5
{
  "dependencies": {
    "@hj-live/hjrtcunified": "file:../libs/hjrtcunified.har",
    "@shengwang/rtc-full": "4.6.70-rc.1",
    "@tencentcloud/liteavsdk_professional": "13.5.9128"
  }
}
```

上述配置同时声明两家厂商 SDK。创建会话时，通过 `provider` 选择声网或 TRTC。

从本仓库源码构建 HAR 时，ohpm 会同步两家厂商 SDK。源码依赖和二进制 HAR 依赖使用同一个包名，应用按所选方式配置实际路径。当前声网 `4.6.70-rc.1` 是预发布版本。同步依赖后构建应用。

统一 HAR 的包声明包含声网桥、TRTC 视频帧桥和 CameraKit 输入桥三份原生库；即使不使用 CameraKit 类，其原生库仍随该 HAR 构建。原生桥支持 `arm64-v8a`。

在应用模块的 `module.json5` 中按功能声明权限。下面是权限项示意，`reason` 所用字符串须由应用在资源中定义，`usedScene.abilities` 填实际使用 RTC 的 Ability：

```json5
{
  "requestPermissions": [
    { "name": "ohos.permission.INTERNET" },
    {
      "name": "ohos.permission.MICROPHONE",
      "reason": "$string:rtc_microphone_reason",
      "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" }
    },
    {
      "name": "ohos.permission.CAMERA",
      "reason": "$string:rtc_camera_reason",
      "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" }
    }
  ]
}
```

在开启采集前，应用还要通过系统权限 API **动态申请**对应权限，并处理拒绝结果。只接收远端声音或画面时，无需为本地采集申请麦克风或摄像头权限。TRTC 可能还要求网络信息、音频设置等权限，按所用 SDK 版本核对[TRTC 官方工程配置](https://cloud.tencent.com/document/product/647/130532)；声网要求可参阅[声网快速开始](https://doc.shengwang.cn/doc/rtc/harmonyos/get-started/quick-start)。

例如，在申请麦克风权限成功后再提交需要本地音频的入房请求；需要相机时把权限数组改为包含 `ohos.permission.CAMERA`：

```typescript
import abilityAccessCtrl from '@ohos.abilityAccessCtrl'
import type { BusinessError } from '@ohos.base'
import type { PermissionRequestResult } from '@ohos.abilityAccessCtrl'

const manager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager()
manager.requestPermissionsFromUser(context, ['ohos.permission.MICROPHONE'],
  (error: BusinessError, data: PermissionRequestResult): void => {
    if (error || data.authResults[0] !== 0) {
      // 向用户说明权限未获准；本次不要开启本地音频采集。
      return
    }
    // 此处再执行需要本地麦克风的入房或 setLocalAudioEnabled(true)。
  })
```

上例只演示权限时序。接收端不采集本地音视频时，可以先按你的产品需要处理授权，再创建接收会话。应用退到后台后是否继续采集、是否申请后台运行能力，也由应用按实际场景决定。

正式鉴权数据应由服务端为**本次最终用户和频道**下发。接入前确认 Token/UserSig 有效、用户 ID 与服务端签发的身份一致；声网仅 App ID 鉴权只用于控制台明确允许的调试项目。当前 HAR 没有运行中更新凭据的方法，过期后由应用重新取凭据并安排退出、重新入房。

## 2. 认识入房参数

| 参数 | 含义 |
| --- | --- |
| `provider` | `RTC_AGORA`（值为 `'a'`）使用声网；`RTC_TRTC`（值为 `'t'`）使用 TRTC。HAR 不会自动切换厂商。 |
| `credential` | 所选厂商的鉴权数据，`credential.provider` 须与 `provider` 相同。 |
| `channelId` | 厂商侧频道标识。TRTC 将它作为**字符串房间号**使用。 |
| `userId` | 本端用户身份。声网要求数值范围 1～4294967295 的整数身份字符串；TRTC 要与 UserSig 签发身份一致。 |
| `role` | `'audience'` 只接收；`'broadcaster'` 可发布音视频。 |
| `mediaMode` | `'audio'` 或 `'video'`，决定本次入房的初始媒体路径。 |
| `localAudioEnabled` | 入房时是否开启自己的麦克风。接收声音不需要开本地麦克风。 |
| `localVideoEnabled` | 入房时是否发送自己的视频；为 `true` 时 `mediaMode` 必须为 `'video'`。 |
| `remoteAudioPlaybackMuted?` | 可选；入房时是否先静音本机接收的所有远端声音。 |
| `videoProfile?` | 可选的视频宽、高、帧率、码率；TRTC 入房时发送视频必须提供。 |

`mediaMode: 'audio'` 与 `localAudioEnabled: true` 可以同时使用：表示以音频方式入房并发送自己的声音。`mediaMode` 没有运行中修改接口；入房后开关本地音视频使用会话控制方法。

TRTC 还需要在 `credential` 中提供 `sdkAppId: number`、`userSig: string` 和场景 `TRTC_LIVE`（值为 `'live'`）或 `TRTC_VOICE_CHAT_ROOM`（值为 `'voice-chat-room'`）；可选的 `privateMapKey` 只在服务端启用相应权限时传入。声网 `credential` 则需要 `appId: string` 和 `token: string`。一个请求中的 `provider` 与 `credential.provider` 必须相同。请求是一次入房的输入，入房后不要修改原对象并期望 SDK 自动更新。

## 3. 创建会话并监听事件

在页面或通话控制器中持有一个 `RtcSession`。先订阅事件，再提交入房；下面的 `context` 由你的应用提供：

```typescript
import {
  RTC_AGORA, RTC_TRTC, TRTC_LIVE,
  RtcClient, RtcEvent, RtcEventCallbackListener, RtcJoinRequest
} from '@hj-live/hjrtcunified'

const session = RtcClient.createSession({ context })
const subscription = session.subscribe(new RtcEventCallbackListener((event: RtcEvent): void => {
  if (event.type === 'joined') { /* 已真正入房 */ }
  if (event.type === 'remote-user-joined') { /* event.userId 是远端用户 */ }
  if (event.type === 'join-failed' || event.type === 'error') {
    /* 根据 event.error?.code 处理失败 */
  }
}))
```

`createSession()` 仅创建会话对象。首次入房时 HAR 会初始化所选 SDK；需要提前初始化时，调用 `await session.prepare(request)`，然后以相同厂商、频道和用户身份提交入房。`prepare()` 成功不代表已入房。

一个会话的正常状态顺序是 `idle → preparing → ready → joining → joined`。`getState()` 适合更新页面或排查状态；`currentChannelId()` 在准备阶段就可能非空，不能凭它判断是否已入房。事件订阅返回的 `subscription` 属于页面或控制器，直到不再需要事件时才 `dispose()`。

`engineScope` 默认值为 `'session'`。可选的 `'shared'` 复用模块内部的声网服务对象；两种设置均受单活跃会话限制。通常保持默认值即可。

## 4. 加入频道

### 声网示例

以下请求以观众身份接收音频，示例使用安全模式。App ID、Token、频道和 UID 应由你的服务端提供，不能直接照抄厂商示例中的 `uid=0`；仅允许 App ID 加入的声网调试项目可以把 `token` 设为空字符串：

```typescript
const request: RtcJoinRequest = {
  provider: RTC_AGORA,
  credential: { provider: RTC_AGORA, appId, token },
  channelId, userId,
  role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false
}

const result = await session.joinConfirmed(request)
if (!result.ok) { /* 查看 result.error?.code */ }
```

### TRTC 示例

会话调用不变，只需换成 TRTC 请求。当前 HAR 支持 `TRTC_LIVE` 和 `TRTC_VOICE_CHAT_ROOM` 两种 `scene`，场景须与同房客户端一致：

```typescript
const request: RtcJoinRequest = {
  provider: RTC_TRTC,
  credential: { provider: RTC_TRTC, sdkAppId, userSig, scene: TRTC_LIVE },
  channelId, userId,
  role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false
}

const result = await session.joinConfirmed(request)
if (!result.ok) { /* 查看 result.error?.code */ }
```

`joinConfirmed()` 等到厂商确认入房后才返回 `ok: true`。如果需要在**提交入房调用后**继续执行其他操作，可改用 `await session.submitJoin(request)`；`submitted: true` 只表示提交成功，仍须等待 `joined` 或 `join-failed` 事件。没有入房结果时，会话约 30 秒后按失败处理。

以下两种方式**选一种**，不要先调用 `submitJoin()`，再对同一轮调用 `joinConfirmed()`：

```typescript
// 方式 A：等到真正入房（上面的两个厂商示例采用这种方式）。
const confirmed = await session.joinConfirmed(request)
if (confirmed.ok) { /* 此时可以执行需要已入房的操作 */ }

// 方式 B：只提交，再由第 3 节的事件监听器处理 joined / join-failed。
// const submitted = await session.submitJoin(request)
// if (!submitted.submitted) { /* 处理 submitted.error?.code */ }
```

如果要预先初始化，先 `const prepared = await session.prepare(request)` 并检查 `prepared.ok`，然后再提交。提交请求要与准备阶段保持相同的 `provider`、`channelId` 和 `userId`；声网的 `appId`、TRTC 的 `sdkAppId` 与 `scene` 也不能变。声网 Token、TRTC UserSig 或可选的 `privateMapKey` 可以在准备成功后更新，再放入提交请求；身份或固定配置变化则应先退出这轮会话，再重新准备。一次会话未完成入房或清理时，新的请求可能返回 `busy`。入房后没有运行中刷新 Token/UserSig 的统一接口。

### 可直接套用的语音会话流程

下面将创建、监听、入房、开关麦克风和释放放在同一个控制器里。调用方提供 HarmonyOS `Context`、服务端下发的 `RtcJoinRequest`，并在离开页面或结束通话时调用 `close()`。请求可选声网或 TRTC；要发送自己的声音，先取得麦克风权限，再以 `role: 'broadcaster'`、`localAudioEnabled: true` 入房。

```typescript
import {
  RtcClient, RtcEvent, RtcEventCallbackListener, RtcJoinRequest,
  RtcResult, RtcSession, RtcSubscription
} from '@hj-live/hjrtcunified'

export class AudioCall {
  private session: RtcSession
  private subscription: RtcSubscription

  constructor(context: Context, onEvent: (event: RtcEvent) => void) {
    this.session = RtcClient.createSession({ context })
    this.subscription = this.session.subscribe(new RtcEventCallbackListener(onEvent))
  }

  async join(request: RtcJoinRequest): Promise<RtcResult> {
    return await this.session.joinConfirmed(request)
  }

  setMicrophoneEnabled(enabled: boolean): RtcResult {
    return this.session.setLocalAudioEnabled(enabled)
  }

  async leave(): Promise<void> {
    await this.session.leave() // 成功后可复用同一对象再次 join()
  }

  async close(): Promise<void> {
    await this.session.release() // 失败时保留对象，调用方稍后重试 close()
    this.subscription.dispose()
  }
}

// 放在页面或控制器的异步方法中；把 call 保存为字段，不要在入房后立即释放。
const call = new AudioCall(context, (event: RtcEvent): void => {
  if (event.type === 'remote-user-joined') { /* 显示 event.userId */ }
  if (event.type === 'join-failed' || event.type === 'error') {
    /* 记录 event.error?.code，并按实际状态处理 */
  }
})

// requestFromServer 已由服务端填好鉴权信息和频道/用户身份。
const joined = await call.join(requestFromServer)
if (!joined.ok) {
  /* 检查 joined.error?.code；结束时仍调用 close() */
} else {
  // 已入房且角色允许发布、麦克风权限已取得时：
  const mic = call.setMicrophoneEnabled(false)
  if (!mic.ok) { /* 检查 mic.error?.code */ }
}

// 在页面退出或通话结束的清理方法中调用：await call.close()
```

`join()` 失败后也应清理。`close()` 中只有 `release()` 成功才取消事件订阅，便于释放失败时接收错误并重试。若需要在入房前控制音频开关，把目标值写入请求；`setMicrophoneEnabled()` 只用于已入房会话。先退房但保留控制器时用 `leave()`，最终销毁时用 `close()`。

## 5. 发布和接收音频

入房时就要发送声音，可将请求设置为 `role: 'broadcaster'`、`mediaMode: 'audio'`、`localAudioEnabled: true`、`localVideoEnabled: false`。TRTC 观众不能开启本地音频。入房后可调用：

```typescript
const mic = session.setLocalAudioEnabled(true)  // 开启自己的麦克风
if (!mic.ok) { /* 处理 mic.error?.code */ }
const muted = session.setLocalAudioEnabled(false) // 关闭自己的麦克风
if (!muted.ok) { /* 处理 muted.error?.code */ }
```

这些控制方法要求会话已处于 `joined`；应用仍需取得系统麦克风权限。若要从观众改为发布者，先调用 `session.setRole('broadcaster')` 并检查返回值。TRTC 角色切换是异步的：`role-changed` 表示已确认，失败通过 `error` 事件的 `role-change-failed` 错误码报告。使用 TRTC 高级权限时，可把服务端最新的 `privateMapKey` 作为 `setRole` 第二个参数。

对 TRTC，`setRole('broadcaster')` 返回 `ok: true` 表示切换请求已提交。此时可以设置 `setLocalAudioEnabled(true)` 的开麦意图；adapter 在角色切换成功后才实际开启麦克风。切回观众前先 `setLocalAudioEnabled(false)`，再 `setRole('audience')`。如果角色原本已经是目标值，`setRole()` 会直接返回成功，不会再产生一次 `role-changed` 事件；应用要结合自己记录的目标角色处理。

远端音频由会话接收。只在本机静音某个远端用户，可调用 `session.setRemoteAudioPlaybackMuted(true, userId)`；传 `false` 恢复，省略 `userId` 控制全部远端。这不会关闭对方的麦克风。

## 6. 发布和显示视频

### 6.1 提供本地视频输入

发送本地视频时，宿主需要向会话提供一个 `RtcVideoInputHost`：可以使用下方的内置 CameraKit 实现，也可以自行实现接口，将现有相机或其他采集源处理后的帧送到 HAR 指定的 Surface。HAR 负责把输入交给所选厂商 SDK。仅接收远端视频时不需要提供视频输入宿主。

没有现成采集器时，可以使用 HAR 附带的 `CameraKitVideoInputHost`。它负责启动前置 CameraKit 预览、处理声网输入画面的方向与镜像，并将帧写入 RTC Surface；TRTC 路径将 CameraKit Surface 写入自定义帧桥，不额外翻转输入帧。已有视频采集管线的应用仍可自行实现 `RtcVideoInputHost`，无需改用 CameraKit。宿主仍须申请相机权限、处理启动失败，并在 `setLocalVideoEnabled(false)` 前等待异步停采集。

```typescript
import {
  CameraKitVideoInputHost, CameraKitVideoInputErrorCode,
  RTC_TRTC, TRTC_LIVE, RtcClient, RtcJoinRequest
} from '@hj-live/hjrtcunified'

const cameraHost = new CameraKitVideoInputHost(context, RTC_TRTC, (code: CameraKitVideoInputErrorCode): void => {
  // 应用需处理运行中的输入故障：停止采集，再关闭视频或释放原会话。
  console.error(code)
})
const cameraSession = RtcClient.createSession({
  context,
  videoInputHost: cameraHost,
  defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 }
})
// 入房和开摄像头前由应用申请 CAMERA 权限。
```

该 CameraKit 示例与第 6.2～6.3 节使用同一个 `cameraHost` / `cameraSession`，厂商均为 TRTC。应用需持有这些对象，并在入房前订阅会话事件，处理运行中的 `video-input-failed` 等错误。下方自定义采集器是另一种输入方案，按实际需求选择一种；不要将两种方案的会话或停止方法混用。

`CameraKitVideoInputHost` 在构造时固定使用指定厂商；切换厂商时，应在旧会话释放后创建新实例。`joinConfirmed()` 只确认已入房，不能证明相机已经出帧；开启本地视频后还应 `await cameraHost.waitUntilReady()`，并处理其失败结果。手动关闭本地视频时，先 `await cameraHost.prepareForSurfaceDetach()` 停止采集，再检查 `session.setLocalVideoEnabled(false)` 的结果；退出或释放会话时，HAR 会等待该宿主的停采集方法。其错误回调还会报告 `camera-output-failed`，表示声网相机转发线程在运行中停止。收到该错误后先停止相机，再关闭本地视频或释放会话；若停止失败，保留会话并重试释放。

如果应用已经有能向 Surface 输出画面的采集器，可以用下面的适配器接入。`VideoSurfaceProducer` 代表应用自己实现的采集与输出对象；它的 `attachOutput()` 必须真正开始向收到的 `surfaceId` 写入帧，`detachOutput()` 必须停止并解绑该输出。它不是 HAR 提供的类。

```typescript
import { RtcClient, RtcVideoInputHost } from '@hj-live/hjrtcunified'

interface VideoSurfaceProducer {
  attachOutput(surfaceId: string, width: number, height: number): void
  detachOutput(surfaceId: string): void
}

class ProducerVideoInputHost implements RtcVideoInputHost {
  private producer: VideoSurfaceProducer

  constructor(producer: VideoSurfaceProducer) {
    this.producer = producer
  }

  updateInputSurface(surfaceId: string, width: number, height: number, create: boolean): void {
    if (create) {
      this.producer.attachOutput(surfaceId, width, height)
    } else {
      this.producer.detachOutput(surfaceId)
    }
  }
}

const videoSession = RtcClient.createSession({
  context,
  videoInputHost: new ProducerVideoInputHost(producer),
  defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 }
})
```

上例中的 `producer` 需要由应用创建并持有，例如将 CameraKit 或现有视频处理管线的输出连到指定 Surface。**只复制适配器代码、没有真实的 `producer`，不会产生视频帧。**宿主负责相机权限、采集、预览和画面处理。TRTC 的视频参数需要正偶数宽高（均不超过 1920）和不超过 60 的正整数帧率。

`updateInputSurface(..., true)` 可能在**入房确认之前**调用，采集管线应能按收到的 Surface ID 连接输出。停止视频或退出时，HAR 会调用 `updateInputSurface(..., false)`。如果采集停止需要异步操作，实现可选的 `prepareForSurfaceDetach(): Promise<void>`：HAR 在入房失败、离房和释放会话时会先等待它，再同步解绑 Surface。直接调用 `setLocalVideoEnabled(false)` 前，宿主仍须自行等待采集停止。接口未规定特定相机库，接入方可以使用自己的采集实现。停止或解绑失败应抛出 `Error`，不要悄悄忽略，否则 HAR 无法判断清理失败。首次验证时确认采集器实际向该 Surface 写入了帧，再在远端设备检查画面。

### 6.2 入房时发布视频

沿用第 6.1 节的 TRTC CameraKit 会话，以发布者身份入房。`sdkAppId`、`userSig`、`channelId` 和 `userId` 由应用提供；开启相机和麦克风前已取得对应权限。以下操作放在应用的异步方法中：

```typescript
const videoRequest: RtcJoinRequest = {
  provider: RTC_TRTC,
  credential: { provider: RTC_TRTC, sdkAppId, userSig, scene: TRTC_LIVE },
  channelId, userId,
  role: 'broadcaster', mediaMode: 'video',
  localAudioEnabled: true, localVideoEnabled: true,
  videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 }
}

const joined = await cameraSession.joinConfirmed(videoRequest)
if (!joined.ok) {
  // 应用同时处理 joined.error?.code；入房失败后仍完成会话清理。
  await cameraSession.release()
} else {
  try {
    await cameraHost.waitUntilReady()
    // 此时才更新“摄像头已开启”的界面状态。
  } catch (_error) {
    // 已入房但相机启动失败；本例选择结束会话。
    await cameraSession.release()
  }
}
```

上述 `release()` 失败会向调用方抛出异常；应用应捕获异常、保留原对象并重试释放，见第 7 节。使用自定义采集器时，将创建会话时的 `videoInputHost` 换成自己的实现，并采用该实现的就绪检测方式。

声网沿用相同的会话方法，将请求和 `CameraKitVideoInputHost` 构造参数一并改为 `RTC_AGORA`，使用 App ID / Token 凭据；需要镜像本地预览时设置 `localPreviewMirrored: true`。两家都需要 `videoInputHost` 才能发送本地视频。

### 6.3 入房后开关视频

在音频方式入房后，仍可在**同一个已入房会话**中调用 `session.setLocalVideoEnabled(true)` 开始发送视频，传 `false` 停止。前提是创建会话时已经提供 `videoInputHost`，当前角色允许发布，宿主采集已准备好；TRTC 还须在创建会话时提供 `defaultVideoProfile`。计划在 TRTC 会话中使用视频时，入房场景选择 `TRTC_LIVE`，并与同房客户端保持一致。两家厂商都需监听 `error.code === 'video-input-failed'`；声网预览启动被拒绝时也会报告该事件。收到视频输入失败后，先等待宿主停止异步采集，再调用 `setLocalVideoEnabled(false)` 解绑输入 Surface；若停止或解绑失败，退出并重试释放会话。

以下是两个独立的按钮处理片段，均沿用第 6.1 节的 CameraKit 会话，并放在应用的异步方法中。会话须已以主播身份入房，且已取得相机权限；如果入房时不发视频，将请求中的 `localVideoEnabled` 设为 `false`。

```typescript
// 开启视频：先检查 RTC 返回值，再等待采集就绪。
const opened = cameraSession.setLocalVideoEnabled(true)
if (!opened.ok) {
  // 应用处理 opened.error?.code；本例选择结束会话。
  await cameraSession.release()
} else {
  try {
    await cameraHost.waitUntilReady()
    // 此时才更新“摄像头已开启”的界面状态。
  } catch (_error) {
    await cameraSession.release()
  }
}
```

```typescript
// 关闭视频：自定义宿主也要先等待异步停采集。
await cameraHost.prepareForSurfaceDetach()
// 再关闭 RTC 视频发送并解绑 Surface；检查结果后才能销毁采集对象。
const closed = cameraSession.setLocalVideoEnabled(false)
if (!closed.ok) { /* 保留采集资源，处理关闭失败 */ }
```

停采集或释放抛出异常时，保留原会话及输入宿主，按第 7 节重试清理。切换按钮的异步操作应串行执行，避免相机仍在启动时重复开关；可参考 RTCDemo 的 `cameraBusy` 处理。

### 6.4 显示远端视频

页面持有一个 `RtcVideoBinding`，在 ArkUI 中放置 `RtcRemoteVideo`。组件会在窗口可用、会话已入房时绑定对应用户；更换会话时重建组件和绑定。

```typescript
import { RtcRemoteVideo, RtcVideoBinding } from '@hj-live/hjrtcunified'

// 页面创建会话后保存为字段，不要在每次 build() 时重新创建：
const binding: RtcVideoBinding = new RtcVideoBinding(session)

// 在页面 build() 中使用保存的 binding 和要显示的远端用户 ID：
RtcRemoteVideo({ binding: binding, viewId: 'remote-view-1', userId: remoteUserId })
```

`RtcLocalVideo` 可显示已有的本地画面；它本身不会启动摄像头。纯语音应用可跳过整个视频章节。

`viewId` 应对应一个稳定且唯一的画面窗口，`userId` 是要显示的远端用户。`RtcRemoteVideo` 会处理窗口加载与 `joined` 回调先后顺序，并在组件退出时解绑；业务仍需决定要显示哪个用户。`remote-user-joined` 只表明远端用户进入 RTC，**不保证**该用户已经开始发送视频。远端关闭主路视频时会收到 `remote-video-available` 且 `event.available === false`；宿主可卸载 `RtcRemoteVideo` 并显示占位背景，恢复发布后再挂载。若不用组件而手动调用 `bindRemoteVideo(viewId, userId)`，须在窗口已加载且会话 `joined` 后调用，并在窗口销毁前 `unbindRemoteVideo()`。

需要镜子效果时，可传 `RtcRemoteVideo({ ..., mirror: true })`；默认 `false`。该属性只翻转当前设备的远端显示窗口，不修改发送或录制的画面。`RtcSessionOptions.localPreviewMirrored` 同样只影响本地预览，默认 `false`。

## 7. 退出和释放

离开当前频道调用 `await session.leave()`，成功后会话对象可再次用于新一轮入房；完全结束时调用 `await session.release()`，成功后该对象不能再使用。若宿主采集停止是异步的，通过 `prepareForSurfaceDetach()` 让 HAR 在解绑 Surface 前等待停采集；然后等待 HAR 完成会话释放。退出时捕获释放异常；失败时保留原会话并重试清理。同一时间不要创建另一个活跃 RTC 会话。

| 操作 | 完成后 | 适用情况 |
| --- | --- | --- |
| `await session.leave()` | 状态回到 `idle`，可继续用此对象入房；会收到 `left`。 | 页面仍保留同一个 RTC 控制器，准备进入下一频道。 |
| `await session.release()` | 状态变为 `released`，对象不可再入房。 | 页面或控制器最终销毁。 |

例如页面最终退出时按以下顺序处理。采集对象由应用持有，应在 HAR 成功解绑后再释放：

```typescript
try {
  await session.release()
  subscription.dispose()
  // 现在释放应用自己的相机或采集对象。
} catch (_error) {
  // 保留 session 和采集对象；稍后对同一 session 再次 await release()。
}
```

`join-failed` 后 HAR 会发起本轮资源清理；如果马上开始下一轮，新的请求会等待正在进行的清理。清理失败时状态为 `failed`，并收到 `error.code === 'release-failed'`；此时须对原对象显式重试 `leave()` 或 `release()`。TRTC 已提交入房时，adapter 会等待 `onExitRoom` 后再销毁实例。会话被释放后，监听器和画面绑定也不能再用于新会话。

`subscription.dispose()` 只取消事件监听，不会退出频道。可以在页面不再需要事件时调用；通话结束时还须执行 `leave()` 或 `release()`。

## 8. 常用 API 与排查

| API | 用途 |
| --- | --- |
| `getState()` / `currentChannelId()` | 查看会话状态和当前频道。 |
| `supports(capability)` | 查看当前 adapter 的能力；`prepare()` 前返回 `false` 不代表厂商永久不支持。 |
| `subscribe(listener)` | 监听 `joined`、`join-failed`、`left`、远端用户进出、角色及错误事件。 |
| `RtcRemoteVideo` / `RtcLocalVideo` | 显示远端或已有本地画面。 |
| `setRemoteAudioSubscription(userIds?)` | 指定允许接收的远端用户；省略参数恢复普通订阅。 |
| `subscribeAudioLevels(callback)` | 订阅当前频道的音量采样；不用时取消订阅。 |
| `subscribeSpectrum()` / `spectrumNow()` | 按需获取音频频谱；订阅须在入房后进行。 |
| `RtcSessionOptions.audioFrameSink` | 按需接收 PCM 帧；无此需求可省略。 |

### 8.1 事件如何使用

| `RtcEvent.type` | 应用应怎样理解 |
| --- | --- |
| `joined` | 本轮 RTC 已真正入房；可进行角色、音视频和远端播放控制。 |
| `join-failed` | 本轮入房失败；查看 `event.error?.code`，HAR 会开始清理。 |
| `left` | 本轮 `leave()` 或厂商主动退房的清理已完成；不代表 `release()` 会另发一次 `left`。 |
| `remote-user-joined` / `remote-user-left` | `event.userId` 指远端 RTC 用户；是否有音视频轨道由应用界面另行判断。 |
| `remote-video-available` | `event.userId` 是远端用户，`event.available` 表示主路视频是否正在发布；关闭时应隐藏旧画面，恢复时重新绑定。 |
| `role-changed` | TRTC 切角色已确认；目标角色在 `event.role`。 |
| `connection-state` | `event.state` 是连接状态，如 `disconnected`、`reconnecting`、`connected`；它不是会话入房状态。 |
| `data-message` | `event.payload` 是收到的原始字节；具体消息协议由应用解析。 |
| `error` | 查看 `event.error?.code`；异步角色、音视频输入和清理失败都可能在这里报告。 |

事件的 `sessionId` 标识一次准备/入房周期，可用于忽略上一轮迟到的业务处理；它不是频道号。当前公开接口提供 `data-message` 接收事件，没有统一的数据消息发送方法。已入房后的致命错误是否退出，由应用决定；不要仅凭之前收到过 `joined` 就假设连接仍然健康。

### 8.2 常见错误怎么处理

| 错误码 | 先检查什么 |
| --- | --- |
| `invalid-request` | 厂商与凭据是否配对，UID、频道、角色及布尔开关是否有效。 |
| `unsupported-provider` | `provider` 是否为当前支持的 `'a'` 或 `'t'`。 |
| `sdk-not-installed` / `provider-load-failed` | 宿主是否安装了所选厂商 SDK、包名是否正确、设备能否装载。只有明确识别为缺包时才报告前者。 |
| `unsupported-capability` | 是否具备发布角色、视频输入宿主、TRTC 视频参数。 |
| `busy` | 当前会话是否正在准备、入房、退房，或旧会话尚未完成释放。 |
| `init-failed` / `join-failed` | 初始化和鉴权、频道、网络；失败后等资源清理完成再试。 |
| `connection-failed` | 网络与厂商连接状态；可能在入房超时或连接故障时出现。 |
| `audio-input-failed` / `video-input-failed` | 系统权限、宿主采集输入和异步视频桥状态。 |
| `role-change-failed` | TRTC 异步切角色失败，按应用当前目标角色恢复或退出。 |
| `render-failed` / `operation-failed` | 画面窗口/用户 ID，或 SDK 拒绝控制操作。 |
| `release-failed` | 原会话仍持有资源；保留对象，重试 `leave()` 或 `release()`。 |

`RtcResult.error?.retryable` 只是提示；HAR 不自动刷新凭据、重试入房或切换厂商。控制方法通常同步返回 `RtcResult`，要检查 `ok`；TRTC 的角色切换、视频输入仍可能在返回后通过 `error` 事件报告失败。

### 8.3 按需功能

- **能力查询**：`supports('video-send')` 等只反映当前已准备 adapter 与会话选项；`prepare()` 前返回 `false` 不代表所选厂商永远不支持。
- **远端音频订阅**：需要按用户控制收听时，在 `prepare()` 成功后调用 `setRemoteAudioSubscription(userIds)` 并检查 `RtcResult`；可在入房中或已入房时更新。传 `undefined` 恢复普通订阅。声网 UID 使用有效的正整数身份字符串；TRTC 使用其字符串用户 ID。名单只控制本机接收，不会让远端用户离房。
- **音量采样**：`subscribeAudioLevels(callback)` 在会话准备完成后可调用；会话真正入房后才向回调交付当前频道的 `RtcAudioLevelSample`。样本包含 `channelId`、`sampledAtEpochMs` 和各用户 `userId`、`level`，音量范围为 0～100。会话尚未准备好时返回 `undefined`；不用时对返回的订阅调用 `dispose()`，退出时 HAR 也会清理订阅。
- **频谱**：入房后 `subscribeSpectrum(userId, callback)`；未入房或 UID 无效时返回 `undefined`。每个会话当前只保留一项频谱订阅，新订阅替换旧订阅；结束时对返回的订阅调用 `dispose()`。`spectrumNow()` 返回当前值。
- **PCM 帧**：创建会话时传 `RtcSessionOptions.audioFrameSink`，实现 `onFrame(data, sampleRate, channels)`。当前接收本地采集音频：声网来自录音帧观察者，TRTC 来自本地处理后音频回调，不提供远端用户音频或远端混音。两条路径均请求 16000 Hz、单声道，消费时按回调中的采样率和声道数处理。可用 `shouldCapture()` 决定初始化时是否注册；`onStart()` 表示回调初始化，不保证已经采集到首帧。会话中改变捕获需求要重新入房。
- **本地视频帧**：`subscribeLocalVideoFrames()` 当前用于 TRTC 本地预览，数据格式为 I420。会话须已入房、正在发送本地视频，并通过 `RtcLocalVideo` 或 `bindLocalVideo()` 绑定本地画面后才会交付帧。声网由 SDK 画布显示本地预览，不通过此订阅交付帧。一般页面优先使用 `RtcLocalVideo`；订阅本身不启动摄像头，不用时调用返回句柄的 `dispose()`。

## 9. 从源码构建与验证

使用 DevEco Studio 打开仓库根目录并同步 ohpm 依赖。以下命令以 Windows 为例；`hvigorw.bat` 需位于 `PATH`，否则使用 DevEco Studio 安装目录中的绝对路径。

### 9.1 开发构建

本地联调时显式选择 `debug` 模式：

```powershell
hvigorw.bat assembleHar -p module=hjrtcunified@default -p product=default -p buildMode=debug --mode module --no-daemon
```

输出位于 `hjrtcunified/build/default/outputs/default/hjrtcunified.har`。将该文件作为依赖接入应用，配置方式见第 1 节。HAR 不能独立安装运行；体验模块功能可运行仓库中的 `rtcdemo` 示例 HAP。第三方组件和分发说明见[项目许可证说明](../README.md#许可证与第三方组件)。

### 9.2 发布构建

用于对外分发或 ohpm 发布的 HAR，显式选择 `release` 模式：

```powershell
hvigorw.bat assembleHar -p module=hjrtcunified@default -p product=default -p buildMode=release --mode module --no-daemon
```

产物位于 `hjrtcunified/build/default/outputs/default/hjrtcunified.har`。debug 和 release 模式使用同一路径，后续构建会覆盖该文件；使用产物时应核对构建模式和对应的源码版本。

构建完成后核对：

- 包名、版本、作者和许可证与模块 `oh-package.json5` 一致。
- 包内包含非空的 `README.md`、`LICENSE` 和 [CHANGELOG.md](CHANGELOG.md)。
- 使用原生桥的 `arm64-v8a` 库已打包，示例 HAP 和本机配置未进入核心 HAR。
- 在独立宿主工程中安装该 HAR，同步厂商 SDK 并完成构建及目标设备验证。

`release` 指定构建模式，HAR 格式和依赖由模块配置决定。构建参数见 [Hvigor 官方命令说明](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-hvigor-commandline)。

### 9.3 接入验证

将模块接入应用或运行 RTCDemo 后，建议在目标 HarmonyOS 设备上检查：

1. 分别选择声网和 TRTC，验证两种会话的入房与退出。
2. 用两个身份进入同一厂商频道：发布者能发声，观众能听到；随后关闭、恢复发布者的麦克风。
3. 使用视频时确认宿主采集的首帧能发出，远端组件显示对应用户，关闭视频后声音仍可继续。
4. 验证权限拒绝、错误凭据、入房超时、角色切换失败以及退出过程中的资源清理。下一次入房应等待上次清理完成。

厂商 SDK 的工程配置可参考[声网 HarmonyOS 快速开始](https://doc.shengwang.cn/doc/rtc/harmonyos/get-started/quick-start)与[TRTC HarmonyOS 快速接入](https://cloud.tencent.com/document/product/647/130532)。使用 HJRtcUnified 时，应用通过 `@hj-live/hjrtcunified` 的公开接口管理会话。
