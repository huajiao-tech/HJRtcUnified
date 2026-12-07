# HJRtcUnified 模块接入与 API

本文说明 HJRtcUnified 的依赖配置、鉴权、会话生命周期、媒体控制和资源释放。项目介绍、示例运行及测试命令见[项目首页](../README.md)。

本文档适用于 `1.1.0`，支持 Agora、TRTC 和 ZEGO。`1.0.0` 支持 Agora、TRTC。使用 HAR 时，应采用对应版本的文档和依赖配置，版本记录见 [CHANGELOG](CHANGELOG.md)。

Copyright (c) 2026 huajiao。本模块的自研源码采用 [GNU LGPL v2.1 or later](LICENSE)。随模块提供的第三方组件适用各自的许可，详情见[项目 README](../README.md)的“许可证与第三方组件”。

公开接口从 `@hj-live/hjrtcunified` 导入。应用提供 Context、频道、用户身份、鉴权凭据和系统权限，并负责业务角色权限。

模块同一时间只允许一个活跃 RTC 会话。厂商由 `provider` 显式选择；当前不提供运行中刷新凭据、自动重试入房或自动切换厂商的能力。

## 阅读导航

| 目标 | 阅读位置 |
| --- | --- |
| 在应用中创建 RTC 会话 | 本文第 1～4 节：依赖、权限、入房参数、事件和入房示例。 |
| 发送或显示音视频 | 本文第 5～6 节：音频控制、视频输入宿主和画面组件。 |
| 处理退出与异常 | 本文第 7～8 节：释放、常用 API 和错误处理。 |
| 从源码构建 HAR | 本文第 9 节：构建命令、输出位置和接入验证。 |
| 接入 ZEGO 或兼容已有 ZEGO 客户端 | 本文第 10 节：服务端身份、流映射、自定义采集和验证范围。 |
| 运行示例 | [项目首页的 RTCDemo 运行步骤](../README.md#运行-rtcdemo)。 |

## 1. 接入前准备

接入前需要以下环境与配置：

1. 一个 HarmonyOS 应用工程，以及本模块源码或由它构建的 `hjrtcunified.har`。
2. 所用厂商的 SDK，包名和版本见下表。
3. 由应用服务端提供的频道、用户 ID 和鉴权凭据。声网安全模式使用 App ID / Token；仅允许 App ID 加入的声网调试项目可以传空 Token；TRTC 使用 SDKAppID / UserSig；ZEGO 使用 AppID / Token，发布者还需服务端分配的流 ID。
4. 需要发送音频或视频时，由应用声明并动态申请麦克风或摄像头权限。应用还需声明网络权限。

在导入 `@hj-live/hjrtcunified` 的应用或业务模块中配置 `oh-package.json5`，选择源码或本地 HAR 依赖，并声明使用的厂商 SDK：

- **源码依赖**：本仓库将模块放在根目录 `hjrtcunified/`，示例应用位于 `examples/rtcdemo/`，声明 `"@hj-live/hjrtcunified": "file:../../hjrtcunified"`。其他工程按应用模块的位置调整相对路径。
- **HAR 依赖**：按[第 9 节](#9-从源码构建与验证)构建模块，将 `hjrtcunified.har` 放在应用工程的 `libs/`，应用模块位于 `entry/` 时，使用下面的配置。

应用声明 HJRtcUnified 和实际使用的厂商 SDK。下面以应用模块位于 `entry/`、仅使用声网为例：

```json5
{
  "dependencies": {
    "@hj-live/hjrtcunified": "file:../libs/hjrtcunified.har",
    "@shengwang/rtc-full": "4.6.70-rc.1"
  }
}
```

仅使用 TRTC 或 ZEGO 时，将声网依赖替换为下表对应项；使用多家厂商时，添加各自的 SDK 依赖。会话的 `provider` 须与所用 SDK 一致。

| 厂商 | SDK 包名 | 版本 | `provider` |
| --- | --- | --- | --- |
| 声网 Agora | `@shengwang/rtc-full` | `4.6.70-rc.1` | `RTC_AGORA` |
| 腾讯 TRTC | `@tencentcloud/liteavsdk_professional` | `13.5.9128` | `RTC_TRTC` |
| 即构 ZEGO | `@zego/zego-express-engine` | `3.25.2` | `RTC_ZEGO` |

源码构建需先在 `hjrtcunified/` 中同步 `devDependencies` 中的三家 SDK，供适配器和原生桥编译使用。应用的普通 `file:` 依赖不会自动安装这些开发依赖。接入已构建的字节码 HAR 时，应用无需编译适配器源码，只需声明实际使用的 SDK。声网 SDK `4.6.70-rc.1` 为预发布版本。

HAR 包含 Agora 桥、通用视频帧桥、CameraKit 输入桥和 ZEGO 发送桥，目标架构为 `arm64-v8a`。厂商专用桥按对应适配器装载；CameraKit 输入实现可按需使用，其原生库随 HAR 构建。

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

示例仅说明权限申请时序。后台采集和后台运行能力由应用按产品场景管理。

生产环境的鉴权凭据由服务端签发，并与用户、频道及所需权限保持匹配。Agora 仅 App ID 鉴权限控制台允许的调试项目。凭据过期后，应用获取新凭据并安排退出、重新入房。

## 2. 入房参数

| 参数 | 含义 |
| --- | --- |
| `provider` | `RTC_AGORA`（`'a'`）、`RTC_TRTC`（`'t'`）或 `RTC_ZEGO`（`'z'`）。HAR 不会自动切换厂商。 |
| `credential` | 所选厂商的鉴权数据，`credential.provider` 须与 `provider` 相同。 |
| `channelId` | 厂商侧频道标识。TRTC 将它作为**字符串房间号**使用。 |
| `userId` | 本端用户身份。Agora 使用 1～4294967295 的整数身份字符串；TRTC、ZEGO 使用与凭据匹配的字符串用户 ID。 |
| `role` | `'audience'` 只接收；`'broadcaster'` 可发布音视频。 |
| `mediaMode` | `'audio'` 或 `'video'`，决定本次入房的初始媒体路径。 |
| `localAudioEnabled` | 入房时是否开启本地麦克风，接收远端声音无需开启。 |
| `localVideoEnabled` | 入房时是否发送本地视频；为 `true` 时 `mediaMode` 必须为 `'video'`。 |
| `remoteAudioPlaybackMuted?` | 可选；入房时是否先静音本机接收的所有远端声音。 |
| `videoProfile?` | 视频宽、高、帧率和码率。TRTC 入房时发布视频必须提供；ZEGO 可由此项或 `defaultVideoProfile` 提供。 |
| `publishStreamId?` | ZEGO 发布流 ID；发布者必填，计划由观众切换发布者时也需在准备阶段提供。 |

`mediaMode: 'audio'` 与 `localAudioEnabled: true` 可以同时使用：表示以音频方式入房并发送本地声音。`mediaMode` 没有运行中修改接口；入房后开关本地音视频使用会话控制方法。

各厂商的凭据字段如下，`credential.provider` 必须与请求的 `provider` 一致：

| 厂商 | 必填凭据 | 可选配置 |
| --- | --- | --- |
| Agora | `appId: string`、`token: string`。 | 允许仅 App ID 鉴权的调试项目可传空 Token。 |
| TRTC | `sdkAppId: number`、`userSig: string`、`scene`。 | `privateMapKey` 用于服务端启用的高级权限。 |
| ZEGO | `appId: number`、`token: string`。 | 发布身份通过请求的 `publishStreamId` 指定。 |

TRTC 的 `scene` 支持 `TRTC_LIVE` 和 `TRTC_VOICE_CHAT_ROOM`，须与同房间客户端一致。请求对象仅作为入房输入，入房后通过会话控制方法修改媒体状态。

## 3. 创建会话并监听事件

在页面或通话控制器中持有一个 `RtcSession`。先订阅事件，再提交入房；示例中的 `context` 由应用提供：

```typescript
import {
  RTC_AGORA, RTC_TRTC, RTC_ZEGO, TRTC_LIVE,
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

### Agora 示例

以下请求以观众身份接收音频，示例使用安全模式。App ID、Token、频道和 UID 由应用服务端提供；本模块要求有效的非零 UID；仅允许 App ID 加入的声网调试项目可以把 `token` 设为空字符串：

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

### ZEGO 示例

接收端使用 AppID / Token 入房。仅以观众身份接收时，无需提供本端推流 ID；发布和业务流映射见[第 10 节](#10-zego-接入)。

```typescript
const request: RtcJoinRequest = {
  provider: RTC_ZEGO,
  credential: { provider: RTC_ZEGO, appId, token },
  channelId, userId,
  role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false
}

const result = await session.joinConfirmed(request)
if (!result.ok) { /* 处理 result.error?.code */ }
```

`joinConfirmed()` 等到厂商确认入房后才返回 `ok: true`。如果需要在**提交入房调用后**继续执行其他操作，可改用 `await session.submitJoin(request)`；`submitted: true` 只表示提交成功，仍须等待 `joined` 或 `join-failed` 事件。没有入房结果时，会话约 30 秒后按失败处理。

每轮入房使用以下任一方式，避免对同一轮重复提交：

```typescript
// 方式 A：等待入房确认（以上三个厂商示例采用此方式）。
const confirmed = await session.joinConfirmed(request)
if (confirmed.ok) { /* 此时可以执行需要已入房的操作 */ }

// 方式 B：只提交，再由第 3 节的事件监听器处理 joined / join-failed。
// const submitted = await session.submitJoin(request)
// if (!submitted.submitted) { /* 处理 submitted.error?.code */ }
```

预初始化时先调用 `prepare(request)` 并检查 `ok`，随后提交入房。两阶段的 `provider`、`channelId` 和 `userId` 必须一致；Agora 的 `appId`、TRTC 的 `sdkAppId` / `scene`、ZEGO 的 `appId` / `publishStreamId` 及已准备的视频配置须保持兼容。

Token、UserSig 或 TRTC 的 `privateMapKey` 可在提交前更新。身份或固定配置变化时，先退出当前准备周期再重新创建引擎。准备、入房或清理期间的并发请求可能返回 `busy`。

### 语音会话控制器示例

下面将创建、监听、入房、开关麦克风和释放放在同一个控制器里。调用方提供 HarmonyOS `Context`、服务端下发的 `RtcJoinRequest`，并在离开页面或结束通话时调用 `close()`。请求支持声网、TRTC 或 ZEGO；发送本地音频前需取得麦克风权限，再以 `role: 'broadcaster'`、`localAudioEnabled: true` 入房。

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

入房时就要发送声音，可将请求设置为 `role: 'broadcaster'`、`mediaMode: 'audio'`、`localAudioEnabled: true`、`localVideoEnabled: false`。TRTC 和 ZEGO 观众需先切换为发布者，才能开启本地采集。入房后可调用：

```typescript
const mic = session.setLocalAudioEnabled(true)  // 开启本地麦克风
if (!mic.ok) { /* 处理 mic.error?.code */ }
const muted = session.setLocalAudioEnabled(false) // 关闭本地麦克风
if (!muted.ok) { /* 处理 muted.error?.code */ }
```

这些控制方法要求会话已处于 `joined`；应用仍需取得系统麦克风权限。若要从观众改为发布者，先调用 `session.setRole('broadcaster')` 并检查返回值。TRTC 和 ZEGO 的角色切换为异步操作：`role-changed` 表示已确认，失败通过 `error` 事件的 `role-change-failed` 错误码报告。使用 TRTC 高级权限时，可把服务端最新的 `privateMapKey` 作为 `setRole` 第二个参数。

对 TRTC，`setRole('broadcaster')` 返回 `ok: true` 表示切换请求已提交。此时可以设置 `setLocalAudioEnabled(true)` 的开麦意图；适配器在角色切换成功后才实际开启麦克风。切回观众前先 `setLocalAudioEnabled(false)`，再 `setRole('audience')`。如果角色原本已经是目标值，`setRole()` 会直接返回成功，不会再产生一次 `role-changed` 事件；应用需结合已保存的目标角色处理。

远端音频由会话接收。只在本机静音某个远端用户，可调用 `session.setRemoteAudioPlaybackMuted(true, userId)`；传 `false` 恢复，省略 `userId` 控制全部远端。这不会关闭对方的麦克风。

## 6. 发布和显示视频

### 6.1 提供本地视频输入

发送本地视频需要提供 `RtcVideoInputHost`，由宿主将采集或处理后的画面写入指定 Surface。可使用内置 CameraKit 实现，也可接入现有采集管线。仅接收远端视频时不需要采集宿主。

`CameraKitVideoInputHost` 提供前置摄像头采集及 Surface 输出。Agora 路径处理输入画面的方向与镜像，TRTC 和 ZEGO 使用通用自定义帧桥。应用负责相机权限、启动失败处理，以及关闭视频前的异步停采集。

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

第 6.2～6.3 节沿用此 TRTC `cameraHost` / `cameraSession`。应用需持有这些对象并订阅异步错误。下方自定义采集器为独立方案，其会话和停止流程应与内置 CameraKit 方案分别管理。

`CameraKitVideoInputHost` 的厂商在构造时确定。开启视频后通过 `waitUntilReady()` 等待采集就绪，入房确认不代表摄像头已输出帧。关闭视频时先等待 `prepareForSurfaceDetach()`，再调用 `setLocalVideoEnabled(false)`；退出或释放由会话协调此顺序。

`camera-output-failed` 表示 Agora 相机转发线程停止。发生输入错误时，应用先停止相机，再关闭视频或释放会话；停止失败时保留资源并重试清理。

如果应用已经有能向 Surface 输出画面的采集器，可以用下面的适配器接入。`VideoSurfaceProducer` 表示应用实现的采集与输出对象；`attachOutput()` 负责向指定的 `surfaceId` 写入视频帧，`detachOutput()` 必须停止并解绑该输出。它不是 HAR 提供的类。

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

`producer` 由应用创建并持有，负责将实际采集管线连接到指定 Surface。示例适配器本身不生成视频帧。TRTC、ZEGO 的输入宽高须为不超过 1920 的正偶数，帧率须为不超过 60 的正整数。

`updateInputSurface(..., true)` 可能在入房确认前调用，宿主需据此连接输出。关闭视频或退出时，模块调用 `updateInputSurface(..., false)` 解绑。

异步采集宿主应实现 `prepareForSurfaceDetach(): Promise<void>`，会话在入房失败、离房和释放时先等待停采集，再解绑 Surface。直接调用 `setLocalVideoEnabled(false)` 前，应用仍需自行等待停采集。停止或解绑失败时抛出 `Error`，模块会保留资源归属并报告失败。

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

上述 `release()` 失败会向调用方抛出异常；应用应捕获异常、保留原对象并重试释放，见第 7 节。使用自定义采集器时，将创建会话时的 `videoInputHost` 换成应用实现，并采用对应的就绪检测方式。

Agora 使用相同的控制流程，将请求和 CameraKit 构造参数改为 `RTC_AGORA`，提供 App ID / Token 凭据；可通过 `localPreviewMirrored: true` 镜像本地预览。ZEGO 使用 `RTC_ZEGO` 和对应凭据，发布身份见第 10 节。三家厂商发送本地视频均需提供 `videoInputHost`。

### 6.3 入房后开关视频

已入房会话通过 `setLocalVideoEnabled(true)` 开始发送视频，传 `false` 停止。应用需在创建会话时提供 `videoInputHost`，确保角色允许发布；TRTC、ZEGO 音频入房后再启用视频时，还需提前提供 `defaultVideoProfile`。TRTC 视频会话使用与同房客户端一致的 `TRTC_LIVE` 场景。

应用需监听 `video-input-failed`，该错误可能在同步控制方法返回后发生。处理失败时先等待宿主停采集，再关闭视频并解绑 Surface；停止或解绑失败则保留会话并重试释放。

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

`viewId` 标识稳定且唯一的渲染窗口，`userId` 指定显示的远端用户。组件在窗口加载和入房确认后绑定，并在销毁时解绑。`remote-user-joined` 仅表示用户入房，视频可用性通过 `remote-video-available` 判断。

视频不可用时可卸载组件并显示占位内容，恢复后重新挂载。手动渲染时，在窗口已加载且会话为 `joined` 后调用 `bindRemoteVideo()`，并在窗口销毁前调用 `unbindRemoteVideo()`。

需要镜子效果时，可传 `RtcRemoteVideo({ ..., mirror: true })`；默认 `false`。该属性只翻转当前设备的远端显示窗口，不修改发送或录制的画面。`RtcSessionOptions.localPreviewMirrored` 同样只影响本地预览，默认 `false`。

## 7. 退出和释放

离开当前频道调用 `await session.leave()`，成功后会话对象可再次用于新一轮入房；完全结束时调用 `await session.release()`，成功后该对象不能再使用。若宿主采集停止是异步的，通过 `prepareForSurfaceDetach()` 让 HAR 在解绑 Surface 前等待停采集；然后等待 HAR 完成会话释放。退出时捕获释放异常；失败时保留原会话并重试清理。当前会话完成清理后，才能创建其他活跃 RTC 会话。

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

`join-failed` 后 HAR 会发起本轮资源清理；如果马上开始下一轮，新的请求会等待正在进行的清理。清理失败时状态为 `failed`，并收到 `error.code === 'release-failed'`；此时须对原对象显式重试 `leave()` 或 `release()`。TRTC 已提交入房时，适配器会等待 `onExitRoom` 后再销毁实例。会话被释放后，监听器和画面绑定也不能再用于新会话。

`subscription.dispose()` 只取消事件监听，不会退出频道。可以在页面不再需要事件时调用；通话结束时还须执行 `leave()` 或 `release()`。

## 8. 常用 API 与排查

| API | 用途 |
| --- | --- |
| `getState()` / `currentChannelId()` | 查看会话状态和当前频道。 |
| `supports(capability)` | 查看当前适配器的能力；`prepare()` 前返回 `false` 不代表厂商永久不支持。 |
| `subscribe(listener)` | 监听 `joined`、`join-failed`、`left`、远端用户进出、角色及错误事件。 |
| `RtcRemoteVideo` / `RtcLocalVideo` | 显示远端或已有本地画面。 |
| `setRemoteAudioSubscription(userIds?)` | 指定允许接收的远端用户；省略参数恢复普通订阅。 |
| `subscribeAudioLevels(callback)` | 订阅当前频道的音量采样；不用时取消订阅。 |
| `subscribeSpectrum()` / `spectrumNow()` | 按需获取音频频谱；订阅须在入房后进行。 |
| `RtcSessionOptions.audioFrameSink` | 按需接收本地采集 PCM 帧。 |
| `setRemoteStreams(streams?)` | ZEGO 远端主流映射；其他厂商返回 `unsupported-capability`。 |

### 8.1 会话事件

| `RtcEvent.type` | 语义 |
| --- | --- |
| `joined` | SDK 已确认本轮入房，可执行角色、媒体及远端播放控制。 |
| `join-failed` | 本轮入房失败；查看 `event.error?.code`，HAR 会开始清理。 |
| `left` | 本轮 `leave()` 或厂商主动退房的清理已完成；不代表 `release()` 会另发一次 `left`。 |
| `remote-user-joined` / `remote-user-left` | `event.userId` 指远端 RTC 用户；是否有音视频轨道由应用界面另行判断。 |
| `remote-video-available` | 远端主路视频的可用状态。不可用时隐藏旧画面，恢复后重新绑定；不表示当前窗口已完成渲染。 |
| `role-changed` | TRTC 或 ZEGO 切角色已确认；目标角色在 `event.role`。 |
| `connection-state` | `event.state` 是连接状态，如 `disconnected`、`reconnecting`、`connected`；它不是会话入房状态。 |
| `data-message` | `event.payload` 是收到的原始字节；具体消息协议由应用解析。 |
| `error` | 查看 `event.error?.code`；异步角色、音视频输入和清理失败都可能在这里报告。 |

事件的 `sessionId` 标识一次准备/入房周期，可用于忽略上一轮迟到的业务处理；它不是频道号。当前公开接口提供 `data-message` 接收事件，没有统一的数据消息发送方法。已入房后的致命错误是否退出，由应用决定；应用应持续监听连接和错误事件，`joined` 只表示本轮入房已确认。

### 8.2 错误处理

| 错误码 | 排查方向 |
| --- | --- |
| `invalid-request` | 厂商与凭据是否配对，UID、频道、角色及布尔开关是否有效。 |
| `unsupported-provider` | `provider` 是否为当前支持的 `'a'`、`'t'` 或 `'z'`。 |
| `sdk-not-installed` / `provider-load-failed` | 宿主是否安装了所选厂商 SDK、包名是否正确、设备能否装载。只有明确识别为缺包时才报告前者。 |
| `unsupported-capability` | 是否具备发布角色、视频输入宿主、TRTC 视频参数。 |
| `busy` | 当前会话是否正在准备、入房、退房，或旧会话尚未完成释放。 |
| `init-failed` / `join-failed` | 初始化和鉴权、频道、网络；失败后等资源清理完成再试。 |
| `connection-failed` | 网络与厂商连接状态；可能在入房超时或连接故障时出现。 |
| `audio-input-failed` / `video-input-failed` | 系统权限、宿主采集输入和异步视频桥状态。 |
| `role-change-failed` | 异步切角色失败；ZEGO 此时暂停发布，需要退出并重新入房。 |
| `render-failed` / `operation-failed` | 渲染窗口、用户 ID 和 SDK 控制操作的返回结果。 |
| `release-failed` | 原会话仍持有资源；保留对象，重试 `leave()` 或 `release()`。 |

`RtcResult.error?.retryable` 只是提示；HAR 不自动刷新凭据、重试入房或切换厂商。控制方法通常同步返回 `RtcResult`，要检查 `ok`；TRTC 和 ZEGO 的角色切换、视频输入仍可能在返回后通过 `error` 事件报告失败。

### 8.3 按需功能

- **能力查询**：`supports('video-send')` 等只反映当前已准备的适配器与会话选项；`prepare()` 前返回 `false` 不代表所选厂商永远不支持。`supports('pcm-frames')` 取决于有效的 `audioFrameSink`；`shouldCapture()` 返回 `false` 时不启用该能力。
- **远端音频订阅**：需要按用户控制收听时，在 `prepare()` 成功后调用 `setRemoteAudioSubscription(userIds)` 并检查 `RtcResult`；可在入房中或已入房时更新。传 `undefined` 恢复普通订阅。Agora UID 使用有效的正整数身份字符串；TRTC、ZEGO 使用字符串用户 ID。名单只控制本机接收，不会让远端用户离房。
- **音量采样**：`subscribeAudioLevels(callback)` 在会话准备完成后可调用；会话真正入房后才向回调交付当前频道的 `RtcAudioLevelSample`。样本包含 `channelId`、`sampledAtEpochMs` 和各用户 `userId`、`level`，音量范围为 0～100。会话尚未准备好时返回 `undefined`；不用时对返回的订阅调用 `dispose()`，退出时 HAR 也会清理订阅。
- **频谱**：入房后 `subscribeSpectrum(userId, callback)`；未入房或 UID 无效时返回 `undefined`。每个会话当前只保留一项频谱订阅，新订阅替换旧订阅；结束时对返回的订阅调用 `dispose()`。`spectrumNow()` 与当前厂商回调中的时间戳使用相同的时间基准和单位：声网为单调时钟秒数，TRTC 为 UNIX 毫秒，ZEGO 为 UNIX 秒数。计算样本时差时使用 `session.spectrumNow() - timestamp`，并按对应单位处理。音量样本的 `sampledAtEpochMs` 均为 UNIX 毫秒。
- **PCM 帧**：创建会话时传 `RtcSessionOptions.audioFrameSink`，实现 `onFrame(data, sampleRate, channels)`。当前接收本地采集音频：声网来自录音帧观察者，TRTC 来自本地处理后音频回调，ZEGO 来自采集音频观察者，不提供远端用户音频或远端混音。三家均请求 16000 Hz、单声道，消费时按回调中的采样率和声道数处理。可用 `shouldCapture()` 决定是否需要注册；`onStart()` 表示回调初始化，不保证已经采集到首帧。ZEGO 延迟到本地麦克风开启后才注册观察者。会话中改变捕获需求要重新入房。
- **本地视频帧**：`subscribeLocalVideoFrames()` 用于 TRTC 和 ZEGO 本地预览，数据格式为 I420。会话须已入房、正在发送本地视频，并通过 `RtcLocalVideo` 或 `bindLocalVideo()` 绑定本地画面后才会交付帧。声网由 SDK 画布显示本地预览，不通过此订阅交付帧。一般页面优先使用 `RtcLocalVideo`；订阅本身不启动摄像头，不用时调用返回句柄的 `dispose()`。

## 9. 从源码构建与验证

使用 DevEco Studio 打开仓库根目录并同步 ohpm 依赖。以下命令以 Windows 为例；`hvigorw.bat` 需位于 `PATH`，否则使用 DevEco Studio 安装目录中的绝对路径。

### 9.1 开发构建

使用 DevEco Studio 图形界面构建：

1. 在项目窗口中选中 `hjrtcunified` 模块。
2. 点击顶部菜单 **构建**。
3. 选择菜单第一项 **构建 hjrtcunified 模块**。

![在 DevEco Studio 中选中 hjrtcunified 模块并通过构建菜单生成 HAR](../docs/images/build-har-deveco.png)

也可通过命令行构建。本地联调时显式选择 `debug` 模式：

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

接入后按实际使用的厂商在目标设备上验证；共享代码发生变化时覆盖所有受影响厂商：

1. 验证所选厂商的会话入房与退出。
2. 用两个身份进入同一厂商频道：发布者能发声，观众能听到；随后关闭、恢复发布者的麦克风。
3. 使用视频时确认宿主采集的首帧能发出，远端组件显示对应用户，关闭视频后声音仍可继续。
4. 验证权限拒绝、错误凭据、入房超时、角色切换失败以及退出过程中的资源清理。下一次入房应等待上次清理完成。

厂商 SDK 的工程配置可参考[声网 HarmonyOS 快速开始](https://doc.shengwang.cn/doc/rtc/harmonyos/get-started/quick-start)与[TRTC HarmonyOS 快速接入](https://cloud.tencent.com/document/product/647/130532)。使用 HJRtcUnified 时，应用通过 `@hj-live/hjrtcunified` 的公开接口管理会话。

## 10. ZEGO 接入

ZEGO 使用 `@zego/zego-express-engine` `3.25.2`，通过同一套 `RtcClient` / `RtcSession` API 管理会话。SDK 工程配置见[官方集成文档](https://doc-zh.zego.im/real-time-video-harmonyos-arkts/quick-start/integrating-sdk)。

### 10.1 身份与鉴权

使用 `RTC_ZEGO`，提供数值 `appId` 和服务端签发的 `token`。客户端不配置 AppSign，也不从用户 ID 推导流 ID。

| 参数 | 约束 |
| --- | --- |
| `userId` | 1～64 个字母、数字或下划线，与 Token 的签发身份一致。 |
| `channelId` | 符合适配器校验的 ASCII 房间 ID，与服务端鉴权范围一致。 |
| `publishStreamId` | 1～256 个字母、数字、下划线或连字符；不同发布者使用不同流 ID。 |
| `token` | 与 AppID、用户和所需权限匹配；过期后获取新凭据并重新入房。 |

发布者必须提供 `publishStreamId`。观众如需在原会话中切换发布者，也应在 `prepare()` 前提供该字段。与已有客户端互通时，由应用将业务服务端参数映射为统一请求。

### 10.2 业务流映射与入房顺序

默认模式发现同房间发布流。需要指定业务主流时，在 `prepare()` 成功后、提交入房前调用 `setRemoteStreams()`，使订阅身份在开始拉流前生效。

以下参数由应用和服务端提供。示例省略外层事件处理与最终释放，实际应用应按第 3、7 节处理失败和清理。

```typescript
import { RtcClient, RTC_ZEGO } from '@hj-live/hjrtcunified'
import type { RtcJoinRequest } from '@hj-live/hjrtcunified'

const session = RtcClient.createSession({ context })
const request: RtcJoinRequest = {
  provider: RTC_ZEGO,
  credential: { provider: RTC_ZEGO, appId, token },
  channelId,
  userId,
  publishStreamId: localStreamId,
  role: 'broadcaster',
  mediaMode: 'audio',
  localAudioEnabled: false,
  localVideoEnabled: false
}
const prepared = await session.prepare(request)
if (!prepared.ok) throw new Error(prepared.error?.code)
const mapped = session.setRemoteStreams([
  { userId: remoteUserId, streamId: remoteStreamId }
])
if (!mapped.ok) {
  await session.release()
  throw new Error(mapped.error?.code)
}
const joined = await session.joinConfirmed(request)
if (!joined.ok) throw new Error(joined.error?.code)
```

该方法可在 `ready`、`joining` 或 `joined` 状态调用。参数为最多 20 个用户的完整快照，用户 ID 和流 ID 均须唯一，且不包含本端身份或本端发布流。

| 参数 | 行为 |
| --- | --- |
| 未调用或 `undefined` | 使用同房间流发现，按 SDK 发布者用户 ID 关联主流，同用户新增辅助流不覆盖已选主流。 |
| 映射数组 | 使用指定的用户与主流关系；更新时停止被替换的流，再应用新快照。 |
| `[]` | 停止所有远端主流的音视频播放。 |

显式映射下，画面、静音、音量、频谱和 SEI 使用映射后的用户 ID；房间成员事件保留 SDK 用户 ID。已知流 ID 的跨房间拉流仍取决于服务端权限。适配器仅使用 RTC 拉流，不推导 CDN 地址。

`setRemoteAudioSubscription([])` 仅限制远端音频，仍允许显示已绑定的视频，与空主流快照含义不同。可通过 `supports('remote-stream-mapping')` 查询此能力，Agora、TRTC 调用返回 `unsupported-capability`。

自动发现可记录超过 20 个发布者，实际同时播放最多 20 路。分配顺序为可见视频窗口、允许接收的音频、后台视频恢复监测；同优先级保留已有流。20 个视频窗口均占用时，新增窗口返回 `render-failed`。

### 10.3 媒体控制与事件

| 场景 | 行为与调用要求 |
| --- | --- |
| 观众入房 | 房间登录成功后报告 `joined`，不启动本地麦克风、摄像头或 PCM 观察者。 |
| 发布者入房 | 等待推流成功后报告 `joined`。 |
| 角色切换 | `setRole()` 返回成功表示请求已接受，最终结果由 `role-changed` 或 `role-change-failed` 报告。失败后需退出并重新入房。 |
| 切换观众期间 | 重新开启麦克风或视频返回 `busy`。 |
| 本地音频 | 开启前取得麦克风权限；设备异常时关闭本地音频并报告 `audio-input-failed`。 |
| 本地 PCM | 配置 `audioFrameSink` 且本地麦克风开启后订阅采集帧，请求 16000 Hz、单声道，不包含远端音频。 |
| 视频输入失败 | Surface 创建失败、首帧超时或送帧被拒绝时报告 `video-input-failed`；应用停止采集后关闭视频，清理失败时保留资源重试。 |

发送本地视频需在创建会话时提供 `videoInputHost`，并通过请求的 `videoProfile` 或选项的 `defaultVideoProfile` 提供参数。CameraKit 构造参数使用 `RTC_ZEGO`；计划音频入房后再开启视频时，提前提供默认视频参数。仅接收远端视频无需采集宿主。

自定义视频通过 Surface 转 I420 后由独立发送线程提交，本地预览复用输入帧，远端使用 ZEGO XComponent。视频时间戳转换由适配器处理。SDK 自定义采集说明见[官方文档](https://doc-zh.zego.im/real-time-video-harmonyos-arkts/video/custom-video-capture)。

远端视频可用状态由首帧、媒体中断与恢复、播放状态及设备回调共同更新，发现主流不代表该流含有视频。曾绑定画面的用户在卸载窗口后继续保留视频接收，以监测恢复，因此仍可能消耗视频流量。临时停推保留恢复需求；自动发现模式在用户离房时撤销，显式映射模式在快照移除用户时撤销，退出会话后全部清除。

音量归一化为 0～100，频谱时间戳使用秒，与 `spectrumNow()` 一致。SEI 使用 `UserUnregister` 模式，交付当前选中且已提交播放的主流原始字节，由应用解码。SEI 依赖视频拉流路径，从未请求视频的纯音频订阅不保证接收视频 SEI。

### 10.4 示例与验证范围

RTCDemo 支持填写 ZEGO AppID、Token、发布流 ID 及可选的远端主流映射。测试用户 `1`、`2` 分别保存 Token 和推流 ID，默认流名为 `test_stream_1`、`test_stream_2`。双端用户和发布流 ID 应保持不同，并符合服务端权限。

当前公开范围包括 RTC 音视频、主流映射、角色控制、音量、频谱、本地采集 PCM 和原始 SEI 接收。CDN 转推、L3、混流、KTV 和业务 SEI 解码未提供对应的统一接口。

Node 回归验证适配逻辑，工程构建验证 ArkTS 和原生接口；实际音视频通话仍需在目标设备上验证。建议覆盖双向音视频、流映射更新、断网重连、角色变化、权限拒绝及重复退出。安装示例前需配置有效的本机签名。
