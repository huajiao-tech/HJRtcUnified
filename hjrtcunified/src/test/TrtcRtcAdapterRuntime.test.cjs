const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

const file = path.resolve(__dirname, '../main/ets/provider/trtc/TrtcRtcAdapter.ets');
const sdk = {
  TRTCAppScene: { TRTCAppSceneLIVE: 1, TRTCAppSceneVoiceChatRoom: 3 },
  TRTCAudioFrameCallbackFormat: class {},
  TRTCAudioFrameOperationMode: { TRTCAudioFrameOperationModeReadOnly: 1 },
  TRTCAudioVolumeEvaluateParams: class {},
  TRTCAudioQuality: { TRTCAudioQualityDefault: 2 },
  TRTCRoleType: { TRTCRoleAnchor: 20, TRTCRoleAudience: 21 },
  TRTCVideoBufferType: { TRTCVideoBufferType_Buffer: 1 },
  TRTCVideoPixelFormat: { TRTCVideoPixelFormat_I420: 1 },
  TRTCVideoResolution: { TRTCVideoResolution_640_360: 108, TRTCVideoResolution_960_540: 110,
    TRTCVideoResolution_1280_720: 112 },
  TRTCVideoResolutionMode: { TRTCVideoResolutionModePortrait: 1, TRTCVideoResolutionModeLandscape: 0 },
  TRTCVideoRotation: { TRTCVideoRotation0: 0 },
  TRTCVideoEncParam: class {},
  TRTCVideoFrame: class {},
  TRTCVideoStreamType: { TRTCVideoStreamTypeBig: 0 },
  TXLiteAVError: { ERR_NULL: 0 },
  TRTCParams: class {}
};
let cloud;
let destroyed;
let frameBridge;
let frameBridgeConstructorError;
let frameBridgeOpenHook;
class MockFrameBridge {
  constructor() {
    if (frameBridgeConstructorError) {
      const error = frameBridgeConstructorError;
      frameBridgeConstructorError = undefined;
      throw error;
    }
    this.closed = false; frameBridge = this;
  }
  open(fps, width, height, onSurface, onFrame) {
    this.profile = [fps, width, height];
    this.onFrame = onFrame;
    if (frameBridgeOpenHook) {
      const hook = frameBridgeOpenHook;
      frameBridgeOpenHook = undefined;
      hook(onSurface);
      return;
    }
    setTimeout(() => onSurface('beauty-surface'), 0);
  }
  close() { this.closed = true; }
}
class MockCloud {
  constructor() { this.calls = []; }
  addCallback(callback) { this.callback = callback; }
  removeCallback(callback) { assert.equal(callback, this.callback); this.callback = undefined; }
  enterRoom(params, scene) { this.calls.push(['enter', params, scene]); }
  exitRoom() { this.calls.push(['exit']); }
  startLocalAudio(quality) { this.calls.push(['startAudio', quality]); }
  stopLocalAudio() { this.calls.push(['stopAudio']); }
  switchRole(role, privateMapKey) { this.calls.push(['role', role, privateMapKey]); }
  setDefaultStreamRecvMode(audio, video) { this.calls.push(['recvMode', audio, video]); }
  muteAllRemoteAudio(muted) { this.calls.push(['muteAll', muted]); }
  muteRemoteAudio(userId, muted) { this.calls.push(['muteUser', userId, muted]); }
  setLocalProcessedAudioFrameCallbackFormat(format) { this.calls.push(['audioFormat', format]); return 0; }
  setAudioFrameCallback(callback) { this.audioCallback = callback; this.calls.push(['audioCallback', callback]); }
  enableAudioVolumeEvaluation(enabled, params) { this.calls.push(['volumeEvaluation', enabled, params]); }
  setVideoEncoderParam(param) { this.calls.push(['videoEncoder', param]); }
  enableCustomVideoCapture(stream, enabled) { this.calls.push(['customVideo', stream, enabled]); }
  generateCustomPTS() { this.calls.push(['pts']); return 1234; }
  sendCustomVideoData(stream, frame) { this.calls.push(['videoFrame', stream, frame]); }
  startRemoteView(userId, stream, viewId) { this.calls.push(['remoteStart', userId, stream, viewId]); }
  updateRemoteView(userId, stream, viewId) { this.calls.push(['remoteUpdate', userId, stream, viewId]); }
  stopRemoteView(userId, stream) { this.calls.push(['remoteStop', userId, stream]); }
}
sdk.getTRTCShareInstance = () => { cloud = new MockCloud(); return cloud; };
sdk.destroyTRTCShareInstance = () => { destroyed = true; };

const result = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, reportDiagnostics: true
});
assert.equal(result.diagnostics.filter(item => item.category === ts.DiagnosticCategory.Error).length, 0);
const scope = { exports: {}, setTimeout, clearTimeout, Map, Promise,
  require(name) {
    if (name === '@tencentcloud/liteavsdk_professional') return sdk;
    if (name === 'librtc_video_bridge.so') return { RtcVideoFrameBridge: MockFrameBridge };
    if (name === '../../api/RtcTypes') return { RTC_TRTC: 't', TRTC_LIVE: 'live',
      TRTC_VOICE_CHAT_ROOM: 'voice-chat-room' };
    if (name === '../RtcProviderAdapter') return {};
    throw new Error(`Unmocked import: ${name}`);
  }
};
vm.runInNewContext(result.outputText, scope, { filename: file });
const { TrtcRtcAdapter } = scope.exports;
const request = { provider: 't', credential: { provider: 't', sdkAppId: 123, userSig: 'signed',
  scene: 'voice-chat-room' }, channelId: 'room-string', userId: 'alice', role: 'audience',
  mediaMode: 'audio', localAudioEnabled: false, localVideoEnabled: false,
  remoteAudioPlaybackMuted: true };
function fixture() {
  const events = [];
  const adapter = new TrtcRtcAdapter({
    joined() { events.push('joined'); }, left() { events.push('left'); },
    remoteUserJoined(id) { events.push(['remote-in', id]); },
    remoteUserLeft(id) { events.push(['remote-out', id]); },
    remoteVideoAvailable(id, available) { events.push(['remote-video', id, available]); },
    dataMessage(id, payload) { events.push(['data', id, Array.from(payload)]); },
    localVideoFrame(data, width, height) { events.push(['local-frame', data, width, height]); },
    connectionState(state) { events.push(['connection', state]); },
    roleChanged(role) { events.push(['role-changed', role]); },
    failure(code, role) { events.push(role ? ['error', code, role] : ['error', code]); }
  });
  destroyed = false;
  frameBridgeConstructorError = undefined;
  frameBridgeOpenHook = undefined;
  return { adapter, events };
}

test('TRTC level dispatch defers added observers and skips observers cancelled by an earlier callback', async () => {
  const { adapter } = fixture(); await adapter.init({ context: {} }, request);
  adapter.join(request); adapter.onEnterRoom(1);
  let first = 0, removed = 0, replacement = 0;
  const stopFirst = adapter.subscribeAudioLevels('first', () => {
    first++; stopFirst(); stopRemoved();
    adapter.subscribeAudioLevels('replacement', () => { replacement++; });
  });
  const stopRemoved = adapter.subscribeAudioLevels('removed', () => { removed++; });
  const emit = () => adapter.onUserVoiceVolume([{ userId: 'bob', volume: 40 }], 1, 40);
  try {
    emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 0);
    emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 1);
  } finally { const leaving = adapter.release(); adapter.onExitRoom(0); await leaving; }
});

test('TRTC starts spectrum from the next valid sample when a level callback subscribes to it', async () => {
  const { adapter } = fixture(); await adapter.init({ context: {} }, request);
  adapter.join(request); adapter.onEnterRoom(1);
  let samples = 0, stopSpectrum;
  adapter.subscribeAudioLevels('l', () => {
    if (!stopSpectrum) stopSpectrum = adapter.subscribeSpectrum('s', 'bob', () => { samples++; });
  });
  try {
    assert.doesNotThrow(() => adapter.onUserVoiceVolume([{ userId: 'bob', volume: 40 }], 1, 40));
    assert.equal(samples, 0);
    // Voice volume notifications may have no spectrum payload.
    assert.doesNotThrow(() => adapter.onUserVoiceVolume([{ userId: 'bob', volume: 40 }], 1, 40));
    adapter.onUserVoiceVolume([{ userId: 'bob', volume: 40, spectrumData: new Float32Array(), spectrumDataLength: 0 }], 1, 40);
    assert.equal(samples, 0);
    adapter.onUserVoiceVolume([{ userId: 'bob', volume: 40, spectrumData: Float32Array.of(0.1), spectrumDataLength: 1 }], 1, 40);
    assert.equal(samples, 1);
  } finally { const leaving = adapter.release(); adapter.onExitRoom(0); await leaving; }
});

test('TRTC does not deliver an old spectrum sample to a replacement subscription', async () => {
  const { adapter } = fixture(); await adapter.init({ context: {} }, request);
  adapter.join(request); adapter.onEnterRoom(1); const seen = [];
  adapter.subscribeSpectrum('s', 'bob', () => seen.push('old'));
  const stopLevels = adapter.subscribeAudioLevels('l', () => {
    adapter.subscribeSpectrum('s', 'bob', () => seen.push('new')); stopLevels();
  });
  try {
    const sample = [{ userId: 'bob', volume: 40, spectrumData: Float32Array.of(0.1), spectrumDataLength: 1 }];
    adapter.onUserVoiceVolume(sample, 1, 40); assert.deepEqual(seen, []);
    adapter.onUserVoiceVolume(sample, 1, 40); assert.deepEqual(seen, ['new']);
  } finally { const leaving = adapter.release(); adapter.onExitRoom(0); await leaving; }
});

test('TRTC spectrumNow returns UNIX milliseconds matching the original spectrum callback clock', async () => {
  const { adapter } = fixture(); await adapter.init({ context: {} }, request);
  adapter.join(request); adapter.onEnterRoom(1);
  try {
    let timestamp;
    adapter.subscribeSpectrum('s', 'bob', (_bands, at) => { timestamp = at; });
    const before = Date.now();
    adapter.onUserVoiceVolume([{ userId: 'bob', volume: 65, spectrumData: Float32Array.of(0.1), spectrumDataLength: 1 }], 1, 65);
    const now = adapter.spectrumNow(), after = Date.now();
    assert.ok(timestamp >= before && timestamp <= after);
    assert.ok(now >= timestamp && now <= after);
    assert.notEqual(now, 65, 'total volume is not a clock');
  } finally { const leaving = adapter.release(); adapter.onExitRoom(0); await leaving; }
});

test('TRTC forwards remote camera off/on and ignores callbacks after release', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  cloud.callback.onUserVideoAvailable('bob', 1);
  cloud.callback.onUserVideoAvailable('bob', 0);
  assert.deepEqual(events, [['remote-video', 'bob', true], ['remote-video', 'bob', false]]);
  await adapter.release();
  adapter.onUserVideoAvailable('bob', 1);
  assert.equal(events.length, 2);
});

test('TRTC joins with manual audio subscription and follows later seat changes', async () => {
  const { adapter } = fixture();
  const currentRequest = { ...request, remoteAudioPlaybackMuted: false };
  await adapter.init({ context: {} }, currentRequest);
  assert.equal(adapter.setRemoteAudioSubscription(['bob']).ok, true);
  assert.equal(adapter.join(currentRequest), true);
  assert.deepEqual(cloud.calls.find(call => call[0] === 'recvMode'), ['recvMode', false, true]);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onRemoteUserEnterRoom('bob');
  cloud.callback.onRemoteUserEnterRoom('alice');
  assert.deepEqual(cloud.calls.filter(call => call[0] === 'muteUser').slice(-2),
    [['muteUser', 'bob', false], ['muteUser', 'alice', true]]);
  const callsBeforeAudioPublish = cloud.calls.length;
  cloud.callback.onUserAudioAvailable('bob', 1);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', false]);
  cloud.callback.onUserAudioAvailable('bob', 0);
  assert.equal(cloud.calls.length, callsBeforeAudioPublish + 1);
  assert.equal(adapter.setRemoteAudioSubscription(['alice']).ok, true);
  assert.deepEqual(cloud.calls.filter(call => call[0] === 'muteUser').slice(-2),
    [['muteUser', 'bob', true], ['muteUser', 'alice', false]]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC retains an audio publisher seen before the remote-enter callback for later rule changes', async () => {
  const { adapter } = fixture();
  const currentRequest = { ...request, remoteAudioPlaybackMuted: false };
  await adapter.init({ context: {} }, currentRequest);
  assert.equal(adapter.setRemoteAudioSubscription(['bob']).ok, true);
  assert.equal(adapter.join(currentRequest), true);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onUserAudioAvailable('bob', 1);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', false]);
  assert.equal(adapter.setRemoteAudioSubscription([]).ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', true]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC audio room enters manual mode before a late subscription rule and preserves default playback', async () => {
  const { adapter } = fixture();
  const currentRequest = { ...request, remoteAudioPlaybackMuted: false };
  await adapter.init({ context: {} }, currentRequest);
  assert.equal(adapter.join(currentRequest), true);
  const receiveMode = cloud.calls.findIndex(call => call[0] === 'recvMode');
  const enter = cloud.calls.findIndex(call => call[0] === 'enter');
  assert.ok(receiveMode < enter);
  assert.deepEqual(cloud.calls[receiveMode], ['recvMode', false, true]);
  assert.equal(cloud.calls.slice(receiveMode, enter).some(call => call[0] === 'muteAll'), false);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onUserAudioAvailable('bob', 1);
  cloud.callback.onUserAudioAvailable('carol', 1);
  assert.deepEqual(cloud.calls.filter(call => call[0] === 'muteUser').slice(-2),
    [['muteUser', 'bob', false], ['muteUser', 'carol', false]]);
  const takeMutes = () => cloud.calls.splice(0).filter(call => call[0] === 'muteUser');
  takeMutes();
  assert.equal(adapter.setRemoteAudioSubscription(['bob']).ok, true);
  assert.deepEqual(takeMutes(), [['muteUser', 'carol', true]]);
  assert.equal(adapter.setRemoteAudioPlaybackMuted(true).ok, true);
  assert.deepEqual(takeMutes(), [['muteUser', 'bob', true]]);
  assert.equal(adapter.setRemoteAudioPlaybackMuted(false).ok, true);
  assert.deepEqual(takeMutes(), [['muteUser', 'bob', false]]);
  cloud.callback.onConnectionRecovery();
  assert.deepEqual(takeMutes(), [['muteUser', 'carol', true], ['muteUser', 'bob', false]]);
  assert.equal(adapter.setRemoteAudioSubscription(undefined).ok, true);
  assert.deepEqual(takeMutes(), [['muteUser', 'carol', false]]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC revokes old streams before new ones regardless of join order and preserves the intersection', async () => {
  const { adapter } = fixture();
  const join = { ...request, remoteAudioPlaybackMuted: false };
  await adapter.init({ context: {} }, join);
  adapter.setRemoteAudioSubscription(['1', '2', '3']);
  adapter.join(join);
  cloud.callback.onEnterRoom(20);
  for (const uid of ['4', '3', '2', '1']) cloud.callback.onRemoteUserEnterRoom(uid);
  cloud.calls.length = 0;
  adapter.setRemoteAudioSubscription(['3', '4', '5']);
  assert.deepEqual(cloud.calls, [['muteUser', '2', true], ['muteUser', '1', true], ['muteUser', '4', false]]);
  cloud.calls.length = 0;
  adapter.setRemoteAudioSubscription(['5', '4', '3']);
  assert.deepEqual(cloud.calls, []);
  cloud.callback.onRemoteUserLeaveRoom('3', 0);
  cloud.callback.onRemoteUserEnterRoom('3');
  cloud.callback.onUserAudioAvailable('5', 1);
  assert.deepEqual(cloud.calls, [['muteUser', '3', false], ['muteUser', '5', false]]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC exposes measured audio levels through the provider-neutral sample', async () => {
  const { adapter } = fixture(), samples = [];
  await adapter.init({ context: {} }, request);
  adapter.subscribeAudioLevels('game', sample => samples.push(sample));
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onUserVoiceVolume([{ userId: '', volume: 80 }, { userId: 'bob', volume: 101 }], 2, 80);
  assert.equal(samples.length, 1);
  assert.equal(samples[0].channelId, 'room-string');
  assert.deepEqual(JSON.parse(JSON.stringify(samples[0].levels)),
    [{ userId: 'alice', level: 80 }, { userId: 'bob', level: 100 }]);
  cloud.callback.onUserVoiceVolume([], 0, 0);
  cloud.callback.onUserVoiceVolume([{ userId: 'bob', volume: 84 }], 1, 84);
  cloud.callback.onUserVoiceVolume([{ userId: '', volume: 0 }], 1, 0);
  assert.deepEqual(JSON.parse(JSON.stringify(samples.slice(1).map(sample => sample.levels))),
    [[], [{ userId: 'bob', level: 84 }], [{ userId: 'alice', level: 0 }]]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC role switch uses the join key and updates it only after a successful role change', async () => {
  const { adapter, events } = fixture();
  const signedRequest = { ...request, credential: { ...request.credential, privateMapKey: 'watch-key' } };
  await adapter.init({ context: {} }, signedRequest);
  assert.equal(adapter.join(signedRequest), true);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('broadcaster', 'anchor-key').ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['role', 20, 'anchor-key']);
  cloud.callback.onSwitchRole(1, 'rejected');
  assert.equal(adapter.currentRole, 'audience');
  assert.equal(adapter.setRole('broadcaster').ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['role', 20, 'watch-key']);
  cloud.callback.onSwitchRole(0, '');
  assert.equal(adapter.currentRole, 'broadcaster');
  assert.deepEqual(events.at(-1), ['role-changed', 'broadcaster']);
  assert.equal(adapter.setRole('audience').ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['role', 21, 'watch-key']);
  cloud.callback.onSwitchRole(0, '');
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC preserves requested audio state when the SDK rejects an audio toggle', async () => {
  const { adapter } = fixture();
  const anchorRequest = { ...request, role: 'broadcaster', localAudioEnabled: false };
  await adapter.init({ context: {} }, anchorRequest);
  adapter.join(anchorRequest);
  cloud.callback.onEnterRoom(20);
  const originalStart = cloud.startLocalAudio.bind(cloud);
  cloud.startLocalAudio = () => { throw new Error('audio rejected'); };
  assert.throws(() => adapter.setLocalAudioEnabled(true), /audio rejected/);
  cloud.startLocalAudio = originalStart;
  assert.equal(adapter.setRole('audience').ok, true);
  cloud.callback.onSwitchRole(0, '');
  assert.equal(adapter.setRole('broadcaster').ok, true);
  cloud.callback.onSwitchRole(0, '');
  assert.equal(cloud.calls.some(call => call[0] === 'startAudio'), false);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC reports audio input failure after an asynchronous broadcaster switch', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('broadcaster').ok, true);
  assert.equal(adapter.setLocalAudioEnabled(true).ok, true);
  cloud.startLocalAudio = () => { throw new Error('microphone rejected'); };
  cloud.callback.onSwitchRole(0, '');
  assert.equal(events.some(item => Array.isArray(item) && item[0] === 'error' &&
    item[1] === 'audio-input-failed'), true);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC keeps a temporary connection loss available for SDK recovery', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onConnectionLost();
  cloud.callback.onTryToReconnect();
  cloud.callback.onConnectionRecovery();
  assert.deepEqual(events.slice(-3), [['connection', 'disconnected'], ['connection', 'reconnecting'],
    ['connection', 'connected']]);
  cloud.callback.onError(-1, 'fatal', {});
  assert.deepEqual(events.at(-1), ['error', 'connection-failed']);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC validates signed string room and requires a video host for local video', () => {
  const { adapter } = fixture();
  assert.equal(adapter.validate(request, { context: {} }), undefined);
  assert.equal(adapter.validate({ ...request, credential: { ...request.credential, userSig: '' } },
    { context: {} }).code, 'invalid-request');
  assert.equal(adapter.validate({ ...request, localVideoEnabled: true }, { context: {} }).code,
    'unsupported-capability');
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video', localVideoEnabled: true,
    videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  assert.equal(adapter.validate(videoRequest, { context: {}, videoInputHost: {} }), undefined);
  assert.equal(adapter.validate({ ...videoRequest, videoProfile: { ...videoRequest.videoProfile, width: 361 } },
    { context: {}, videoInputHost: {} }).code, 'unsupported-capability');
  assert.equal(adapter.validate({ ...request, localAudioEnabled: true }, { context: {} }).code,
    'invalid-request');
  assert.equal(adapter.supports('video-send'), false);
  assert.equal(adapter.supports('remote-video'), true);
  assert.equal(adapter.supports('spectrum'), true);
  assert.equal(adapter.supports('data-message'), true);
  assert.equal(adapter.supports('pcm-frames'), false);
});

test('TRTC sends host Surface frames through custom I420 capture and detaches on exit', async () => {
  const { adapter, events } = fixture();
  const windows = [];
  const videoInputHost = { updateInputSurface(...args) { windows.push(args); } };
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost }, videoRequest);
  assert.deepEqual(frameBridge.profile, [15, 360, 640]);
  assert.equal(adapter.supports('video-send'), true);
  assert.equal(adapter.join(videoRequest), true);
  assert.deepEqual(windows[0], ['beauty-surface', 360, 640, true]);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.localVideoRenderMode(), 'frame');
  assert.equal(adapter.bindLocalVideo('local-view'), true);
  const pixels = new ArrayBuffer(360 * 640 * 3 / 2);
  frameBridge.onFrame(pixels, 360, 640, 100);
  const pushed = cloud.calls.find(call => call[0] === 'videoFrame');
  assert.equal(pushed[2].data, pixels);
  assert.equal(pushed[2].videoFormat, 1);
  assert.equal(pushed[2].timestamp, 1234);
  assert.deepEqual(events.at(-1), ['local-frame', pixels, 360, 640]);
  adapter.unbindLocalVideo('local-view');
  frameBridge.onFrame(pixels, 360, 640, 200);
  assert.equal(events.filter(item => Array.isArray(item) && item[0] === 'local-frame').length, 1);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
  assert.deepEqual(windows.at(-1), ['beauty-surface', 360, 640, false]);
  assert.equal(frameBridge.closed, true);
  assert.equal(cloud.calls.some(call => call[0] === 'customVideo' && call[2] === false), true);
});

test('TRTC audience can start and stop a later video mic using the host profile', async () => {
  const { adapter } = fixture();
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  }, defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  cloud.callback.onSwitchRole(0, '');
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows[0], ['beauty-surface', 360, 640, true]);
  assert.equal(adapter.setLocalVideoEnabled(false).ok, true);
  assert.deepEqual(windows[1], ['beauty-surface', 360, 640, false]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC video detach failure retains the bridge and engine for cleanup retry', async () => {
  const { adapter } = fixture();
  let failDetach = true;
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(_surface, _width, _height, create) {
      if (!create && failDetach) throw new Error('detach failed');
    }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  const first = adapter.release();
  cloud.callback.onExitRoom(0);
  await assert.rejects(first, /detach failed/);
  assert.equal(frameBridge.closed, false);
  assert.equal(destroyed, false);
  failDetach = false;
  await adapter.release();
  assert.equal(frameBridge.closed, true);
  assert.equal(destroyed, true);
});

test('TRTC failed video detach keeps broadcaster frames sending until a successful retry', async () => {
  const { adapter } = fixture();
  let failDetach = true;
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(_surface, _width, _height, create) {
      if (!create && failDetach) throw new Error('detach failed');
    }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('audience').error.code, 'operation-failed');
  assert.equal(cloud.calls.some(call => call[0] === 'role'), false);
  assert.equal(adapter.videoWanted, true);
  assert.equal(adapter.videoSending, true);
  const pixels = new ArrayBuffer(360 * 640 * 3 / 2);
  frameBridge.onFrame(pixels, 360, 640, 100);
  assert.equal(cloud.calls.at(-1)[0], 'videoFrame');
  failDetach = false;
  assert.equal(adapter.setRole('audience').ok, true);
  cloud.callback.onSwitchRole(0, '');
  assert.equal(adapter.videoSending, false);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC reports a rejected late video bridge creation and permits retry', async () => {
  const { adapter, events } = fixture();
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  }, defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  cloud.callback.onSwitchRole(0, '');
  frameBridgeConstructorError = new Error('bridge constructor failed');
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(events.at(-1), ['error', 'video-input-failed']);
  assert.equal(adapter.videoWanted, false);
  assert.equal(windows.length, 0);
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows[0], ['beauty-surface', 360, 640, true]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC restores broadcaster frames when disabling custom capture throws after detach', async () => {
  const { adapter } = fixture();
  const windows = [];
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  const originalCapture = cloud.enableCustomVideoCapture.bind(cloud);
  let failDisable = true;
  cloud.enableCustomVideoCapture = (stream, enabled) => {
    if (!enabled && failDisable) { failDisable = false; throw new Error('SDK disable failed'); }
    originalCapture(stream, enabled);
  };
  assert.equal(adapter.setRole('audience').error.code, 'operation-failed');
  assert.equal(cloud.calls.some(call => call[0] === 'role'), false);
  assert.deepEqual(windows.map(item => item[3]), [true, false, true]);
  assert.equal(adapter.videoWanted, true);
  assert.equal(adapter.videoSending, true);
  const pixels = new ArrayBuffer(360 * 640 * 3 / 2);
  frameBridge.onFrame(pixels, 360, 640, 100);
  assert.equal(cloud.calls.at(-1)[0], 'videoFrame');
  assert.equal(adapter.setRole('audience').ok, true);
  cloud.callback.onSwitchRole(0, '');
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC reports video input failure if recovery after SDK stop rejection also fails', async () => {
  const { adapter, events } = fixture();
  const windows = [];
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  const originalCapture = cloud.enableCustomVideoCapture.bind(cloud);
  let failDisable = true;
  let failRestore = true;
  cloud.enableCustomVideoCapture = (stream, enabled) => {
    if (!enabled && failDisable) { failDisable = false; throw new Error('SDK disable failed'); }
    if (enabled && failRestore) { failRestore = false; throw new Error('SDK restore failed'); }
    originalCapture(stream, enabled);
  };
  assert.equal(adapter.setRole('audience').error.code, 'operation-failed');
  assert.deepEqual(events.at(-1), ['error', 'video-input-failed']);
  assert.equal(adapter.videoWanted, false);
  assert.equal(adapter.videoSending, false);
  assert.deepEqual(windows.map(item => item[3]), [true, false]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC ignores a late Surface callback after failed bridge open and retries with a new bridge', async () => {
  const { adapter, events } = fixture();
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  }, defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  cloud.callback.onSwitchRole(0, '');
  let lateSurface;
  frameBridgeOpenHook = callback => { lateSurface = callback; callback(''); };
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(events.at(-1), ['error', 'video-input-failed']);
  lateSurface('stale-surface');
  assert.equal(adapter.videoSurfaceId, '');
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows[0], ['beauty-surface', 360, 640, true]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC release cancels an opening video bridge and ignores its late Surface callback', async () => {
  const { adapter } = fixture();
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  }, defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  cloud.callback.onSwitchRole(0, '');
  let lateSurface;
  frameBridgeOpenHook = callback => { lateSurface = callback; };
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
  lateSurface('stale-after-release');
  assert.equal(adapter.videoSurfaceId, '');
  assert.deepEqual(windows, []);
  assert.equal(destroyed, true);
});

test('TRTC failed video-window attach does not turn a join failure into a failed release', async () => {
  const { adapter } = fixture();
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(_surfaceId, _width, _height, create) {
      windows.push(create);
      throw new Error('window unavailable');
    }
  } }, videoRequest);
  assert.equal(adapter.join(videoRequest), false);
  await adapter.release();
  assert.deepEqual(windows, [true], 'a window that was never attached must not be detached');
  assert.equal(frameBridge.closed, true);
  assert.equal(destroyed, true);
});

test('TRTC waits for the broadcaster role callback before publishing a later video mic', async () => {
  const { adapter } = fixture();
  const windows = [];
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  }, defaultVideoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.equal(windows.length, 0);
  cloud.callback.onSwitchRole(0, '');
  assert.deepEqual(windows[0], ['beauty-surface', 360, 640, true]);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC forwards SEI, PCM, and spectrum callbacks and clears them on release', async () => {
  const { adapter, events } = fixture();
  const frames = [];
  const bands = [];
  let started = 0;
  await adapter.init({ context: {}, audioFrameSink: {
    onStart() { started++; }, onFrame(data, sampleRate, channels) {
      frames.push([data.byteLength, sampleRate, channels]);
    }
  } }, request);
  assert.equal(started, 1);
  assert.equal(adapter.supports('pcm-frames'), true);
  assert.equal(cloud.calls.some(call => call[0] === 'volumeEvaluation' && call[1] === true), true);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onRecvSEIMsg('bob', Uint8Array.from([1, 2, 3]).buffer);
  assert.deepEqual(events.at(-1), ['data', 'bob', [1, 2, 3]]);
  cloud.audioCallback.onLocalProcessedAudioFrame({ data: new ArrayBuffer(640), sampleRate: 16000, channel: 1 });
  assert.deepEqual(frames, [[640, 16000, 1]]);
  const unsubscribe = adapter.subscribeSpectrum('owner', 'bob', (values, timestamp) => {
    bands.push([values, timestamp]);
  });
  cloud.callback.onUserVoiceVolume([{ userId: 'bob', spectrumData: Float32Array.from([0.2, 0.5]),
    spectrumDataLength: 2 }], 1, 65);
  assert.ok(Math.abs(bands[0][0][0] - 0.2) < 0.00001);
  assert.equal(bands[0][0][1], 0.5);
  const now = adapter.spectrumNow();
  assert.ok(now >= bands[0][1] && now - bands[0][1] < 1000);
  unsubscribe();
  cloud.callback.onUserVoiceVolume([{ userId: 'bob', spectrumData: Float32Array.from([1]),
    spectrumDataLength: 1 }], 1, 0);
  assert.equal(bands.length, 1);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
  assert.equal(cloud.audioCallback, null);
  assert.equal(cloud.calls.some(call => call[0] === 'volumeEvaluation' && call[1] === false), true);
});

test('TRTC video PK does not register PCM callbacks when the host does not need recognition', async () => {
  const { adapter } = fixture();
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video', localAudioEnabled: true,
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  let started = 0, checked = 0;
  await adapter.init({ context: {}, videoInputHost: { updateInputSurface() {} }, audioFrameSink: {
    shouldCapture() { checked++; return false; }, onStart() { started++; }, onFrame() {}
  } }, videoRequest);
  assert.equal(started, 0);
  assert.equal(adapter.supports('pcm-frames'), false);
  assert.equal(checked, 1); assert.equal(adapter.supports('unknown'), false);
  assert.equal(cloud.calls.some(call => call[0] === 'audioFormat' || call[0] === 'audioCallback'), false);
  assert.equal(adapter.join(videoRequest), true);
  assert.deepEqual(cloud.calls.find(call => call[0] === 'recvMode'), ['recvMode', true, true]);
  cloud.callback.onEnterRoom(20);
  assert.equal(cloud.calls.some(call => call[0] === 'startAudio'), true);
  assert.equal(cloud.calls.some(call => call[0] === 'customVideo' && call[2] === true), true);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC joins via callback, switches role, controls audio, and waits for exit', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  assert.equal(adapter.join(request), true);
  const joinCalls = cloud.calls.filter(call => call[0] === 'recvMode' || call[0] === 'muteAll' || call[0] === 'enter');
  assert.deepEqual(joinCalls[0], ['recvMode', false, true]);
  assert.equal(joinCalls[1][0], 'enter');
  assert.equal(joinCalls[1][1].strRoomId, 'room-string');
  assert.equal(joinCalls[1][1].roomId, 0);
  assert.equal(joinCalls[1][1].userId, 'alice');
  assert.equal(joinCalls[1][2], 3);
  cloud.callback.onEnterRoom(31);
  assert.equal(events[0], 'joined');
  cloud.callback.onUserAudioAvailable('bob', 1);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', true]);
  assert.equal(adapter.setRemoteAudioPlaybackMuted(false).ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', false]);
  assert.equal(adapter.setRole('broadcaster').ok, true);
  assert.equal(adapter.setLocalAudioEnabled(true).ok, true);
  assert.equal(cloud.calls.at(-1)[0], 'role');
  cloud.callback.onSwitchRole(0, '');
  assert.deepEqual(cloud.calls.at(-1), ['startAudio', 2]);
  assert.equal(adapter.setRemoteAudioPlaybackMuted(true, 'bob').ok, true);
  assert.deepEqual(cloud.calls.at(-1), ['muteUser', 'bob', true]);
  adapter.bindRemoteVideo('first', 'bob');
  adapter.bindRemoteVideo('second', 'bob');
  adapter.unbindRemoteVideo('first', 'bob');
  assert.equal(cloud.calls.at(-1)[0], 'remoteUpdate');
  adapter.unbindRemoteVideo('second', 'bob');
  assert.equal(cloud.calls.at(-1)[0], 'remoteStop');
  const leaving = adapter.release();
  await Promise.resolve();
  assert.equal(destroyed, false);
  assert.equal(cloud.calls.at(-1)[0], 'exit');
  cloud.callback.onExitRoom(0);
  await leaving;
  assert.equal(destroyed, true);
});

test('TRTC failed entry reports join failure and releases without a live room', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(-1);
  assert.deepEqual(events[0], ['error', 'join-failed']);
  await adapter.release();
  assert.equal(cloud.calls.some(call => call[0] === 'exit'), false);
  assert.equal(destroyed, true);
});

test('TRTC failed exit retains callback and instance for a release retry', async () => {
  const { adapter } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  const callback = cloud.callback;
  cloud.exitRoom = () => { throw new Error('exit failed'); };
  await assert.rejects(adapter.release(), /exit failed/);
  assert.equal(destroyed, false);
  assert.equal(cloud.callback, callback);
  cloud.exitRoom = () => { callback.onExitRoom(0); };
  await adapter.release();
  assert.equal(destroyed, true);
});

test('TRTC server exit reports left and releases without a second exit request', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  cloud.callback.onExitRoom(1);
  assert.deepEqual(events.slice(-2), [['error', 'connection-failed'], 'left']);
  await adapter.release();
  assert.equal(cloud.calls.some(call => call[0] === 'exit'), false);
});

test('TRTC rejects overlapping role changes and restores audio on failed demotion', async () => {
  const { adapter, events } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('broadcaster').ok, true);
  assert.equal(adapter.setRole('audience').error.code, 'busy');
  cloud.callback.onSwitchRole(0, '');
  adapter.setLocalAudioEnabled(true);
  assert.equal(adapter.setRole('audience').ok, true);
  assert.equal(cloud.calls.at(-1)[0], 'role');
  cloud.callback.onSwitchRole(-1, 'too many hosts');
  assert.deepEqual(cloud.calls.at(-1), ['startAudio', 2]);
  assert.deepEqual(events.at(-1), ['error', 'role-change-failed', 'audience']);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC restores host video when audience role callback rejects the demotion', async () => {
  const { adapter, events } = fixture();
  const windows = [];
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('audience').ok, true);
  assert.deepEqual(windows.at(-1), ['beauty-surface', 360, 640, false]);
  cloud.callback.onSwitchRole(-1, 'rejected');
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows.at(-1), ['beauty-surface', 360, 640, true]);
  assert.equal(adapter.videoSending, true);
  const pixels = new ArrayBuffer(360 * 640 * 3 / 2);
  frameBridge.onFrame(pixels, 360, 640, 100);
  assert.equal(cloud.calls.at(-1)[0], 'videoFrame');
  assert.deepEqual(events.at(-1), ['error', 'role-change-failed', 'audience']);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC restores host video when switchRole throws before submitting demotion', async () => {
  const { adapter } = fixture();
  const windows = [];
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  cloud.switchRole = () => { throw new Error('role rejected'); };
  assert.equal(adapter.setRole('audience').error.code, 'role-change-failed');
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows.at(-1), ['beauty-surface', 360, 640, true]);
  assert.equal(adapter.videoSending, true);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC keeps video stopped after a successful audience role switch', async () => {
  const { adapter } = fixture();
  const windows = [];
  const videoRequest = { ...request, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: { width: 360, height: 640, frameRate: 15, bitrate: 900 } };
  await adapter.init({ context: {}, videoInputHost: {
    updateInputSurface(...args) { windows.push(args); }
  } }, videoRequest);
  adapter.join(videoRequest);
  cloud.callback.onEnterRoom(20);
  assert.equal(adapter.setRole('audience').ok, true);
  cloud.callback.onSwitchRole(0, '');
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(windows.map(item => item[3]), [true, false]);
  assert.equal(adapter.videoSending, false);
  const leaving = adapter.release();
  cloud.callback.onExitRoom(0);
  await leaving;
});

test('TRTC does not destroy after a late join failure until exit callback arrives', async () => {
  const { adapter } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  const leaving = adapter.release();
  cloud.callback.onEnterRoom(-1);
  assert.equal(destroyed, false);
  cloud.callback.onExitRoom(0);
  await leaving;
  assert.equal(destroyed, true);
});

test('TRTC ignores a late role callback while leaving', async () => {
  const { adapter } = fixture();
  await adapter.init({ context: {} }, request);
  adapter.join(request);
  cloud.callback.onEnterRoom(20);
  adapter.setRole('broadcaster');
  adapter.setLocalAudioEnabled(true);
  const leaving = adapter.release();
  const count = cloud.calls.length;
  cloud.callback.onSwitchRole(0, '');
  assert.equal(cloud.calls.length, count, 'late callback must not restart the microphone');
  cloud.callback.onExitRoom(0);
  await leaving;
});
