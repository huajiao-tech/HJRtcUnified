const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

function loadService() {
  const sdk = {
    RtcEngineConfig: class {}, VideoEncoderConfiguration: class {}, VideoDimensions: class {},
    ChannelMediaOptions: class {}, OrientationMode: { ORIENTATION_MODE_ADAPTIVE: 0 },
    Constants: { ClientRole: { BROADCASTER: 1, AUDIENCE: 2 }, VideoSourceType: { CUSTOM: 3 },
      RemoteVideoStreamState: { STOPPED: 0, STARTING: 1, DECODING: 2, FROZEN: 3 },
      RemoteVideoStreamReason: { NETWORK_CONGESTION: 1, REMOTE_MUTED: 5, REMOTE_OFFLINE: 7 },
      ExternalVideoSourceType: { VIDEO_FRAME: 0 }, ChannelProfile: { LIVE_BROADCASTING: 1 } },
    RtcEngine: { destroy: async () => {} }
  };
  const logger = { d() {}, i() {}, w() {}, e() {}, errorSummary: () => '' };
  const scope = { exports: {}, console: { log() {} }, require(name) {
    if (name === '@shengwang/rtc-full') return sdk;
    if (name === 'librawdataprocessing.so') return {};
    if (name === './AudioFrameInfo') return { AudioFrameInfo: class {} };
    if (name === '@kit.ArkUI') return {};
    if (name === '../../internal/RtcLogger') return { RtcLogger: logger };
    throw new Error(`Unexpected runtime import ${name}`);
  } };
  const source = fs.readFileSync(path.resolve(__dirname, '../main/ets/provider/agora/AgoraService.ets'), 'utf8');
  const output = ts.transpileModule(source, { compilerOptions: { module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2020 } });
  vm.runInNewContext(output.outputText, scope);
  return { service: new scope.exports.AgoraService(), sdk };
}

test('Agora PCM capability follows the effective sink without evaluating shouldCapture twice', async () => {
  const { service } = loadService(); service.initCore = async () => true; let checked = 0;
  await service.initWithHost({}, 'app', undefined, { shouldCapture() { checked++; return false; }, onFrame() {} });
  assert.equal(service.hasAudioFrameSink(), false); assert.equal(checked, 1);
  await service.initWithHost({}, 'app', undefined, { onFrame() {} });
  assert.equal(service.hasAudioFrameSink(), true);
});

test('Agora level dispatch defers added observers and skips observers cancelled by an earlier callback', () => {
  const { service } = loadService();
  service.rtcEngine = { enableAudioVolumeIndication: () => 0 };
  service.currentInitToken = 1; service.isJoin = true; service.channelId = 'room'; service.initHandler();
  let first = 0, removed = 0, replacement = 0, stopReplacement;
  const stopFirst = service.subscribeAudioLevels('first', () => {
    first++; stopFirst(); stopRemoved();
    stopReplacement = service.subscribeAudioLevels('replacement', () => { replacement++; });
  });
  const stopRemoved = service.subscribeAudioLevels('removed', () => { removed++; });
  const emit = () => service.config.mEventHandler.onAudioVolumeIndication([{ uid: 2, volume: 20 }], 20);
  emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 0);
  emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 1);
  stopReplacement();
});

test('Agora reports remote camera off/on without treating frozen video as camera off', () => {
  const { service, sdk } = loadService();
  const seen = [];
  service.currentInitToken = 1;
  service.onRemoteVideoAvailable = (uid, available) => seen.push([uid, available]);
  service.initHandler();
  const callback = service.config.mEventHandler.onRemoteVideoStateChanged;
  const state = sdk.Constants.RemoteVideoStreamState;
  const reason = sdk.Constants.RemoteVideoStreamReason;
  callback(456, state.DECODING, reason.NETWORK_CONGESTION, 0);
  callback(456, state.FROZEN, reason.NETWORK_CONGESTION, 0);
  callback(456, state.STOPPED, reason.REMOTE_MUTED, 0);
  callback(456, state.STARTING, reason.NETWORK_CONGESTION, 0);
  assert.deepEqual(seen, [[456, true], [456, false], [456, true]]);
  service.currentInitToken = 2;
  callback(456, state.STOPPED, reason.REMOTE_MUTED, 0);
  assert.equal(seen.length, 3);
});

test('role/audio/mute wrappers return SDK failure and reject a missing engine', () => {
  const { service } = loadService();
  assert.equal(service.setRtcRole(true), false);
  assert.equal(service.enableLocalAudio(true), false);
  service.isJoin = true;
  service.rtcEngine = { setClientRole: () => -1, enableLocalAudio: () => -1,
    muteAllRemoteAudioStreams: () => -1, muteRemoteAudioStream: () => -1 };
  assert.equal(service.setRtcRole(true), false);
  assert.equal(service.enableLocalAudio(true), false);
  assert.equal(service.muteRemoteAudioPlayback(false), false);
  assert.equal(service.muteRemoteAudioPlaybackByUid('123', true), false);
});

test('initial remote mute is deferred until Agora reports a joined channel', () => {
  const { service } = loadService();
  const calls = [];
  service.rtcEngine = { muteAllRemoteAudioStreams(muted) { calls.push(muted); return 0; } };
  assert.equal(service.muteRemoteAudioPlayback(true), true);
  assert.deepEqual(calls, []);
  assert.equal(service.getMediaOption().autoSubscribeAudio, false);
  service.isJoin = true;
  assert.equal(service.muteRemoteAudioPlayback(true), true);
  assert.deepEqual(calls, [true]);
});

test('cancelling pending video join closes its bridge and ignores a late surface callback', async () => {
  const { service } = loadService();
  let callback, closed = 0, windows = 0;
  service.currentInitToken = 1;
  service.rtcEngine = { getNativeHandle: () => 1n };
  service.pusher = { openRtc: (...args) => { callback = args.at(-1); }, closeRtc: () => { closed++; return 0; }, closeAudioFrameCall() {} };
  service.videoInputHost = { updateInputSurface() { windows++; } };
  assert.equal(service.startPushVideo(), true);
  assert.equal(service.startPushVideo(), true);
  await service.destroy(1);
  callback('late-surface');
  assert.equal(closed, 1);
  assert.equal(windows, 0);
});

test('video join reaches SDK when the native bridge opens asynchronously without a return value', () => {
  const { service } = loadService();
  const calls = [];
  let surfaceCallback;
  service.rtcEngine = {
    getNativeHandle: () => 1n,
    joinChannelWithOptions() { calls.push('join'); return 0; },
    startPreview() { calls.push('preview'); return 0; }
  };
  // PusherNapi.cpp openRtc returns nullptr; completion is delivered by its Surface callback.
  service.pusher = { openRtc(...args) { calls.push('open'); surfaceCallback = args.at(-1); } };
  service.videoInputHost = { updateInputSurface(id) { calls.push(`window:${id}`); } };
  assert.equal(service.joinChannelWithVideo('token', 'room', 123), true);
  assert.deepEqual(calls, ['open', 'join', 'preview']);
  surfaceCallback('rtc-surface');
  assert.deepEqual(calls, ['open', 'join', 'preview', 'window:rtc-surface']);
});

test('release stops a preview that started before the join callback', async () => {
  const { service } = loadService();
  const calls = [];
  service.currentInitToken = 1;
  service.rtcEngine = {
    getNativeHandle: () => 1n,
    joinChannelWithOptions() { return 0; },
    startPreview() { calls.push('start-preview'); return 0; },
    stopPreview() { calls.push('stop-preview'); return 0; }
  };
  service.pusher = { openRtc() {}, closeRtc() { calls.push('close-bridge'); return 0; },
    closeAudioFrameCall() {} };
  service.videoInputHost = { updateInputSurface() {} };
  assert.equal(service.joinChannelWithVideo('token', 'room', 123), true);
  assert.equal(service.previewStarted, true);
  await service.destroy(1);
  assert.deepEqual(calls, ['start-preview', 'close-bridge', 'stop-preview']);
  assert.equal(service.previewStarted, false);
});

test('enabling video after an audio join restarts custom preview', () => {
  const { service } = loadService();
  const calls = [];
  const profile = { width: 360, height: 640, frameRate: 15, bitrate: 900 };
  service.rtcEngine = {
    setVideoEncoderConfiguration(config) { calls.push(['encoder', config.bitrate]); return 0; },
    setExternalVideoSource() { calls.push('external'); return 0; },
    enableLocalVideo() { calls.push('video'); return 0; },
    updateChannelMediaOptions() { calls.push('media'); return 0; },
    startPreview() { calls.push('preview'); return 0; }
  };
  service.startPushVideo = () => { calls.push('bridge'); return true; };
  assert.equal(service.startLocalVideo(profile), true);
  assert.deepEqual(calls, [['encoder', 900], 'external', 'video', 'media', 'bridge', 'preview']);
});

test('failed custom preview stops video publication and reports the host cleanup event', () => {
  const { service } = loadService();
  const calls = [];
  service.rtcEngine = {
    setVideoEncoderConfiguration() { return 0; },
    setExternalVideoSource() { return 0; },
    enableLocalVideo(enabled) { calls.push(`video:${enabled}`); return 0; },
    updateChannelMediaOptions(options) { calls.push(`publish:${options.publishCustomVideoTrack}`); return 0; },
    startPreview() { calls.push('preview-failed'); return -1; }
  };
  service.startPushVideo = () => { calls.push('bridge'); return true; };
  service.onVideoWindowError = () => calls.push('host-cleanup');
  assert.equal(service.startLocalVideo(), false);
  assert.deepEqual(calls, ['video:true', 'publish:true', 'bridge', 'preview-failed',
    'video:false', 'publish:false', 'host-cleanup']);
  service.stopPushVideo = () => { calls.push('bridge-stopped'); return true; };
  assert.equal(service.stopLocalVideo(), true);
  assert.equal(calls.includes('bridge-stopped'), true);
});

test('a throwing video bridge still prevents SDK join', () => {
  const { service } = loadService();
  let joins = 0;
  service.rtcEngine = { getNativeHandle: () => 1n, joinChannelWithOptions() { joins++; return 0; } };
  service.pusher = { openRtc() { throw new Error('native bridge failed'); } };
  service.videoInputHost = { updateInputSurface() {} };
  assert.equal(service.joinChannelWithVideo('token', 'room', 123), false);
  assert.equal(joins, 0);
});

test('destroy failure is not silently reported as success on retry', async () => {
  const { service, sdk } = loadService();
  service.currentInitToken = 3;
  service.rtcEngine = { getNativeHandle: () => 1n };
  let attempts = 0;
  sdk.RtcEngine.destroy = async () => { attempts++; if (attempts < 2) throw new Error('destroy'); };
  await assert.rejects(service.destroy(3), /destroy/);
  await service.destroy(3);
  assert.equal(attempts, 2);
  assert.equal(service.destroyPromise, null);
});

test('failed host detach retains ownership and retries the same surface cleanup', async () => {
  const { service } = loadService();
  service.currentInitToken = 3;
  service.rtcEngine = { getNativeHandle: () => 1n };
  service.surfaceId = 'surface';
  let fails = true;
  const surfaces = [];
  service.videoInputHost = { updateInputSurface(id) { surfaces.push(id); if (fails) throw new Error('host'); } };
  await assert.rejects(service.destroy(3), /cleanup failed/);
  assert.equal(service.currentInitToken, 3);
  fails = false;
  await service.destroy(3);
  assert.deepEqual(surfaces, ['surface', 'surface']);
  assert.equal(service.surfaceId, '');
});

test('failed preview stop keeps ownership so destroy can retry', async () => {
  const { service } = loadService();
  service.currentInitToken = 3;
  service.previewStarted = true;
  let attempts = 0;
  service.rtcEngine = { getNativeHandle: () => 1n, stopPreview() { return ++attempts === 1 ? -1 : 0; } };
  await assert.rejects(service.destroy(3), /preview cleanup failed/);
  assert.equal(service.previewStarted, true);
  assert.equal(service.currentInitToken, 3);
  await service.destroy(3);
  assert.equal(attempts, 2);
  assert.equal(service.previewStarted, false);
});

test('callbacks from a retired engine cannot be delivered to a new owner', () => {
  const { service } = loadService();
  service.currentInitToken = 1;
  service.initHandler();
  const old = service.config.mEventHandler;
  const events = [];
  service.currentInitToken = 2;
  service.onUserJoined = () => events.push('joined');
  old.onUserJoined(123, 0);
  old.onJoinChannelSuccess('old', 1, 0);
  assert.equal(service.isJoin, false);
  assert.deepEqual(events, []);
});

for (const failedOperation of ['enableLocalVideo', 'updateChannelMediaOptions', 'stopPreview']) {
  test(`video stop still reports SDK failure from ${failedOperation}`, () => {
    const { service } = loadService();
    service.rtcEngine = { enableLocalVideo: () => 0, updateChannelMediaOptions: () => 0, stopPreview: () => 0 };
    if (failedOperation === 'stopPreview') service.previewStarted = true;
    service.rtcEngine[failedOperation] = () => -1;
    assert.equal(service.stopLocalVideo(), false);
  });
}
