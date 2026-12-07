const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');
const sourceFile = path.resolve(__dirname, '../main/ets/provider/zego/ZegoRtcAdapter.ets');
const transpiled = ts.transpileModule(fs.readFileSync(sourceFile, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, reportDiagnostics: true
});
assert.equal(transpiled.diagnostics.filter(d => d.category === ts.DiagnosticCategory.Error).length, 0);
const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; }
const audience = { provider: 'z', credential: { provider: 'z', appId: 123, token: 'server-token' },
  channelId: 'signed-room', userId: 'alice', role: 'audience', mediaMode: 'audio',
  localAudioEnabled: false, localVideoEnabled: false, publishStreamId: 'server_sn_alice' };
const profile = { width: 360, height: 640, frameRate: 15, bitrate: 900 };

function fixture() {
  const calls = [], events = [], timers = new Map(), bridges = [], senders = [];
  let timerId = 0;
  const env = { calls, events, timers, bridges, senders, login: undefined, logout: undefined,
    create: undefined, destroyError: undefined, surface: undefined, startVideoError: undefined, senderOpenError: undefined };
  class Engine {
    constructor() { this.listeners = new Map(); }
    static async createEngine(p) { calls.push(['create', p]); if (env.create) await env.create.promise; return engine; }
    static destroyEngine() { calls.push(['destroy']); if (env.destroyError) throw env.destroyError; }
    static getInstance() { return engine; }
    on(name, callback) { this.listeners.set(name, callback); }
    off(name, callback) { assert.equal(this.listeners.get(name), callback); this.listeners.delete(name); }
    emit(name, ...args) { this.listeners.get(name)?.(...args); }
    loginRoom(...args) { calls.push(['login', ...args]); return env.login?.promise ?? Promise.resolve({ errorCode: 0 }); }
    logoutRoom(...args) { calls.push(['logout', ...args]); return env.logout?.promise ?? Promise.resolve({ errorCode: 0 }); }
    enableAudioCaptureDevice(enabled) { calls.push(['microphone', enabled]); }
    enableCamera(enabled) { calls.push(['camera', enabled]); }
    mutePublishStreamAudio(muted) { calls.push(['localAudioMute', muted]); }
    mutePublishStreamVideo(muted) { calls.push(['localVideoMute', muted]); }
    setSEIConfig(config) { calls.push(['seiConfig', config]); }
    setVideoSource(source) { calls.push(['source', source]); return 0; }
    enableCustomVideoCapture(...args) { calls.push(['customVideo', ...args]); }
    startSoundLevelMonitor(...args) { calls.push(['levelsStart', ...args]); }
    stopSoundLevelMonitor() { calls.push(['levelsStop']); }
    startAudioSpectrumMonitor(...args) { calls.push(['spectrumStart', ...args]); }
    stopAudioSpectrumMonitor() { calls.push(['spectrumStop']); }
    startAudioDataObserver(...args) { calls.push(['pcmStart', ...args]); }
    stopAudioDataObserver() { calls.push(['pcmStop']); }
    muteAllPlayStreamAudio(...args) { calls.push(['globalMute', ...args]); }
    mutePlayStreamAudio(...args) { calls.push(['audioMute', ...args]); }
    mutePlayStreamVideo(...args) { calls.push(['videoMute', ...args]); }
    startPlayingStream(...args) { calls.push(['play', ...args]); }
    stopPlayingStream(...args) { calls.push(['stop', ...args]); }
    updatePlayingCanvas(...args) { calls.push(['canvas', ...args]); return 0; }
    setVideoConfig(...args) { calls.push(['videoConfig', ...args]); }
    startPublishingStream(...args) { calls.push(['publish', ...args]); }
    stopPublishingStream(...args) { calls.push(['publishStop', ...args]); }
  }
  const engine = new Engine();
  const sdk = { default: Engine, ZegoScenario: { General: 0 }, ZegoSEIType: { UserUnregister: 1 },
    ZegoVideoSourceType: { None: 1, Custom: 3 }, ZegoVideoBufferType: { RawData: 1 }, ZegoPublishChannel: { Main: 0 },
    ZegoAudioSampleRate: { SampleRate16K: 16000 }, ZegoAudioChannel: { Mono: 1 }, ZegoViewMode: { AspectFill: 1 },
    ZegoStreamResourceMode: { OnlyRTC: 3 }, ZegoUpdateType: { Add: 0, Delete: 1 },
    ZegoPlayerMediaEvent: { AudioBreakOccur: 0, AudioBreakResume: 1, VideoBreakOccur: 2, VideoBreakResume: 3 },
    ZegoDeviceType: { Unknown: 0, Camera: 1, Microphone: 2, Speaker: 3, AudioDevice: 4, AudioSession: 5 },
    ZegoRemoteDeviceState: { Open: 0, Disable: 9, Mute: 10, NotSupport: 15 },
    ZegoPublisherState: { NoPublish: 0, PublishRequesting: 1, Publishing: 2 }, ZegoPlayerState: { NoPlay: 0, Playing: 2 },
    ZegoRoomStateChangedReason: { Logining: 0, Logined: 1, LoginFailed: 2, Reconnecting: 3, Reconnected: 4,
      ReconnectFailed: 5, KickOut: 6, Logout: 7, LogoutFailed: 8 } };
  for (const name of ['ZegoAudioFrameParam', 'ZegoCustomVideoCaptureConfig', 'ZegoPlayerConfig', 'ZegoPublisherConfig',
    'ZegoRoomConfig', 'ZegoSEIConfig', 'ZegoSoundLevelConfig', 'ZegoUser', 'ZegoVideoConfig', 'ZegoView']) sdk[name] = class {};
  sdk.ZegoEngineProfile = class { constructor(appId, appSign, scenario, context) { Object.assign(this, { appId, appSign, scenario, context }); } };
  class FrameBridge {
    constructor() { bridges.push(this); }
    open(fps, width, height, surface, frame) { Object.assign(this, { fps, width, height, surface, frame });
      if (env.surface) env.surface(surface); else surface('rtc-surface'); }
    close() { calls.push(['bridgeClose']); this.closed = true; }
  }
  class Sender {
    constructor() { senders.push(this); }
    open(callback) {
      calls.push(['senderOpen']);
      if (env.senderOpenError) throw env.senderOpenError;
      this.callback = callback; this.opened = true;
    }
    setEnabled(enabled, generation) {
      // Match the native contract: a constructed sender cannot accept controls until open succeeds.
      if (!this.opened) throw new Error('ZEGO video sender is not open');
      Object.assign(this, { enabled, generation }); calls.push(['senderEnabled', enabled]);
    }
    sendI420(...args) { calls.push(['frame', ...args]); this.callback(0, this.generation); }
    close() { this.closed = true; this.opened = false; calls.push(['senderClose']); }
  }
  const scope = { exports: {}, Date: class extends Date { static now() { return env.epochMs ?? Date.now(); } },
    setTimeout(callback, ms) { const id = ++timerId; timers.set(id, { callback, ms }); return id; },
    clearTimeout(id) { timers.delete(id); }, require(name) {
      if (name === '@zego/zego-express-engine') return sdk;
      if (name === '@kit.AbilityKit') return {};
      if (name === 'librtc_video_bridge.so') return { RtcVideoFrameBridge: FrameBridge };
      if (name === 'libhj_rtc_zego_bridge.so') return { ZegoVideoSender: Sender };
      if (name === '../../api/RtcTypes') return { RTC_ZEGO: 'z' };
      if (name === '../RtcProviderAdapter') return {};
      throw new Error(`Unmocked import ${name}`);
    } };
  vm.runInNewContext(transpiled.outputText, scope, { filename: sourceFile });
  const adapter = new scope.exports.ZegoRtcAdapter({
    joined() { events.push(['joined']); }, left() { events.push(['left']); },
    remoteUserJoined(id) { events.push(['in', id]); }, remoteUserLeft(id) { events.push(['out', id]); },
    remoteVideoAvailable(id, available) { events.push(['video', id, available]); },
    dataMessage(id, data) { events.push(['data', id, Array.from(data)]); },
    localVideoFrame(...args) { events.push(['localFrame', ...args]); },
    connectionState(state) { events.push(['connection', state]); }, roleChanged(role) { events.push(['role', role]); },
    failure(code, role) { events.push(['error', code, role]); }
  });
  const options = { context: { getApplicationContext() { return 'application-context'; } } };
  return Object.assign(env, { adapter, engine, sdk, options,
    fire(ms) { for (const [id, timer] of [...timers]) if (timer.ms === ms) { timers.delete(id); timer.callback(); } },
    streams(list, update = 0) { engine.emit('onRoomStreamUpdate', audience.channelId, update,
      list.map(([userID, streamID]) => ({ user: { userID }, streamID })), ''); },
    publisher(state, code = 0) { engine.emit('onPublisherStateUpdate', audience.publishStreamId, state, code, ''); },
    async join(request = audience, extraOptions = {}) {
      await adapter.init({ ...options, ...extraOptions }, request);
      assert.equal(adapter.join(request), true); await tick();
    }
  });
}

test('ZEGO level dispatch defers added observers and skips observers cancelled by an earlier callback', async () => {
  const f = fixture(); await f.join();
  let first = 0, removed = 0, replacement = 0;
  const stopFirst = f.adapter.subscribeAudioLevels('first', () => {
    first++; stopFirst(); stopRemoved();
    f.adapter.subscribeAudioLevels('replacement', () => { replacement++; });
  });
  const stopRemoved = f.adapter.subscribeAudioLevels('removed', () => { removed++; });
  const emit = () => f.engine.emit('onCapturedSoundLevelUpdate', 20);
  try {
    emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 0);
    emit(); assert.equal(first, 1); assert.equal(removed, 0); assert.equal(replacement, 1);
  } finally { await f.adapter.release(); }
});

test('ZEGO validates server identities, publish stream and video capability before initialization', () => {
  const f = fixture(), a = f.adapter;
  assert.equal(a.validate(audience, f.options), undefined);
  for (const request of [{ ...audience, userId: 'a b' }, { ...audience, publishStreamId: 'bad/sn' },
    { ...audience, role: 'broadcaster', publishStreamId: undefined }, { ...audience, localAudioEnabled: true },
    { ...audience, credential: { ...audience.credential, token: '' } }]) {
    assert.equal(a.validate(request, f.options).code, 'invalid-request');
  }
  assert.equal(a.validate({ ...audience, role: 'broadcaster', mediaMode: 'video', localVideoEnabled: true, videoProfile: profile },
    f.options).code, 'unsupported-capability');
  assert.equal(f.calls.length, 0);
});

test('ZEGO audience confirms room login once and never acquires microphone, camera or PCM', async () => {
  const f = fixture();
  await f.join(audience, { audioFrameSink: { onFrame() { throw new Error('must not capture'); } } });
  f.engine.emit('onRoomStateChanged', audience.channelId, 1, 0, '');
  assert.equal(f.events.filter(e => e[0] === 'joined').length, 1);
  assert.equal(f.calls.find(c => c[0] === 'create')[1].context, 'application-context');
  assert.equal(f.calls.some(c => c[0] === 'microphone' && c[1] || c[0] === 'pcmStart'), false);
  assert.equal(f.calls.some(c => c[0] === 'publish'), false);
  await f.adapter.release();
});

test('ZEGO broadcaster confirms publishing after login and ignores duplicate room confirmation', async () => {
  const f = fixture(); await f.join({ ...audience, role: 'broadcaster' });
  assert.equal(f.calls.filter(c => c[0] === 'publish').length, 1);
  assert.equal(f.events.some(e => e[0] === 'joined'), false);
  f.engine.emit('onRoomStateChanged', audience.channelId, 1, 0, '');
  f.publisher(2); f.publisher(2);
  assert.equal(f.events.filter(e => e[0] === 'joined').length, 1);
  assert.equal(f.calls.filter(c => c[0] === 'publish').length, 1);
  await f.adapter.release();
});

test('ZEGO waits until publishing before timing the first video frame and does not time it again after reconnect', async () => {
  const f = fixture(); await f.join({ ...audience, role: 'broadcaster', localVideoEnabled: true,
    mediaMode: 'video', videoProfile: profile }, { videoInputHost: { updateInputSurface() {} } });
  assert.equal([...f.timers.values()].some(t => t.ms === 5000), false);
  f.publisher(2); assert.equal([...f.timers.values()].some(t => t.ms === 5000), true);
  f.bridges[0].frame(new ArrayBuffer(360 * 640 * 3 / 2), 360, 640, 1200);
  f.publisher(2); assert.equal([...f.timers.values()].some(t => t.ms === 5000), false);
  await f.adapter.release();
});

test('ZEGO release waits for pending creation and destroys partial initialization', async () => {
  const f = fixture(); f.create = deferred();
  const preparing = f.adapter.init(f.options, audience), releasing = f.adapter.release();
  assert.equal(f.calls.some(c => c[0] === 'destroy'), false);
  f.create.resolve(); await preparing; await releasing;
  assert.equal(f.calls.filter(c => c[0] === 'destroy').length, 1);
  assert.equal(f.timers.size, 0);
});

test('ZEGO remote mapping uses server stream IDs and replaces old streams before new playback', async () => {
  const f = fixture(); await f.join();
  f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'server_bob_v1' }, { userId: 'carol', streamId: 'server_carol' }]);
  f.calls.length = 0;
  f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'server_bob_v2' }, { userId: 'carol', streamId: 'server_carol' }]);
  assert.ok(f.calls.findIndex(c => c[0] === 'stop' && c[1] === 'server_bob_v1') <
    f.calls.findIndex(c => c[0] === 'play' && c[1] === 'server_bob_v2'));
  assert.equal(f.calls.some(c => (c[0] === 'stop' || c[0] === 'play') && c[1] === 'server_carol'), false);
  assert.equal(f.calls.find(c => c[0] === 'play')[3].resourceMode, 3);
  assert.equal(f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'same' }, { userId: 'bob', streamId: 'other' }]).ok, false);
  assert.equal(f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'same' }, { userId: 'carol', streamId: 'same' }]).ok, false);
  await f.adapter.release();
});

test('ZEGO default discovery preserves main stream and explicit mapping overrides discovery', async () => {
  const f = fixture(); await f.join();
  f.streams([['bob', 'main']]); f.streams([['bob', 'aux']]);
  assert.equal(f.calls.filter(c => c[0] === 'play').length, 1);
  f.adapter.setRemoteStreams([]); f.streams([['carol', 'third']]);
  assert.equal(f.adapter.playing.size, 0);
  f.adapter.setRemoteStreams(undefined);
  assert.equal(f.adapter.playing.has('main') || f.adapter.playing.has('aux'), true);
  await f.adapter.release();
});

test('ZEGO audio allowlist revokes before granting and survives stream restart and global mute', async () => {
  const f = fixture(); await f.join(); f.streams([['bob', 'sn_b'], ['carol', 'sn_c']]);
  f.adapter.setRemoteAudioSubscription(['carol']); f.calls.length = 0;
  f.adapter.setRemoteAudioSubscription(['bob']);
  assert.ok(f.calls.findIndex(c => (c[0] === 'stop' || c[0] === 'audioMute') && c[1] === 'sn_c') <
    f.calls.findIndex(c => c[0] === 'play' && c[1] === 'sn_b'));
  f.adapter.setRemoteAudioPlaybackMuted(true); assert.equal(f.adapter.playing.size, 0);
  f.calls.length = 0; f.adapter.setRemoteAudioPlaybackMuted(false);
  assert.deepEqual(f.calls.filter(c => c[0] === 'play').map(c => c[1]), ['sn_b']);
  assert.ok(f.calls.findIndex(c => c[0] === 'audioMute' && c[1] === 'sn_b') < f.calls.findIndex(c => c[0] === 'play'));
  await f.adapter.release();
});

test('ZEGO views attach after mapping, unbind without stopping audio, and reject stale window detach', async () => {
  const f = fixture(); await f.join(); f.adapter.bindRemoteVideo('old', 'bob');
  f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'server_sn' }]);
  assert.equal(f.calls.find(c => c[0] === 'play')[2].view, 'old');
  f.adapter.bindRemoteVideo('new', 'bob'); f.calls.length = 0;
  assert.equal(f.adapter.unbindRemoteVideo('old', 'bob'), true); assert.equal(f.calls.length, 0);
  assert.equal(f.adapter.unbindRemoteVideo('new', 'bob'), true);
  assert.equal(f.calls.some(c => c[0] === 'stop'), false);
  assert.equal(f.calls.find(c => c[0] === 'canvas')[2], null);
  await f.adapter.release();
});

test('ZEGO custom video availability follows real frames and survives an unavailable window being removed', async () => {
  const f = fixture(); await f.join(); f.events.length = 0;
  f.streams([['bob', 'custom_main']]);
  assert.equal(f.events.some(e => e[0] === 'video'), false, 'an audio/main stream does not prove video availability');
  assert.equal(f.adapter.bindRemoteVideo('window', 'bob'), true);
  f.engine.emit('onPlayerRecvVideoFirstFrame', 'custom_main');
  f.engine.emit('onPlayerRecvVideoFirstFrame', 'custom_main');
  assert.deepEqual(f.events.filter(e => e[0] === 'video'), [['video', 'bob', true]]);
  f.engine.emit('onPlayerMediaEvent', 'custom_main', f.sdk.ZegoPlayerMediaEvent.VideoBreakOccur);
  assert.deepEqual(f.events.at(-1), ['video', 'bob', false]);
  f.calls.length = 0;
  assert.equal(f.adapter.unbindRemoteVideo('window', 'bob'), true);
  assert.equal(f.calls.some(c => c[0] === 'videoMute' && c[2]), false, 'keep the media path needed to observe recovery');
  f.engine.emit('onPlayerMediaEvent', 'custom_main', f.sdk.ZegoPlayerMediaEvent.VideoBreakResume);
  assert.deepEqual(f.events.at(-1), ['video', 'bob', true]);
  assert.equal(f.adapter.bindRemoteVideo('recreated', 'bob'), true);
  f.streams([['bob', 'custom_main']], f.sdk.ZegoUpdateType.Delete);
  const count = f.events.length;
  f.engine.emit('onPlayerMediaEvent', 'custom_main', f.sdk.ZegoPlayerMediaEvent.VideoBreakResume);
  f.engine.emit('onRemoteCameraStateUpdate', 'custom_main', f.sdk.ZegoRemoteDeviceState.Open);
  assert.equal(f.events.length, count, 'retired streams cannot revive the old picture');
  f.streams([['bob', 'new_main']]);
  assert.equal(f.calls.filter(c => c[0] === 'videoMute' && c[1] === 'new_main').at(-1)[2], false,
    'a cached live window still receives video when the publisher returns');
  await f.adapter.release();
});

for (const errorCode of [0, 1004001]) {
  test(`ZEGO clears remote video availability when playback stops with code ${errorCode}`, async () => {
    const f = fixture(); await f.join();
    f.adapter.setRemoteStreams([{ userId: 'business_bob', streamId: 'custom_main' }]);
    f.adapter.bindRemoteVideo('window', 'business_bob');
    f.engine.emit('onPlayerRecvVideoFirstFrame', 'custom_main');
    f.events.length = 0;
    // A terminal player state need not be preceded by VideoBreakOccur or room stream deletion.
    f.engine.emit('onPlayerStateUpdate', 'custom_main', f.sdk.ZegoPlayerState.NoPlay, errorCode, '');
    assert.deepEqual(f.events.filter(e => e[0] === 'video'), [['video', 'business_bob', false]]);
    assert.equal(f.events.some(e => e[0] === 'error' && e[1] === 'operation-failed'), errorCode !== 0);
    f.engine.emit('onPlayerStateUpdate', 'custom_main', f.sdk.ZegoPlayerState.NoPlay, errorCode, '');
    assert.equal(f.events.filter(e => e[0] === 'video').length, 1);
    f.engine.emit('onPlayerStateUpdate', 'custom_main', f.sdk.ZegoPlayerState.Playing, 0, '');
    assert.equal(f.events.filter(e => e[0] === 'video').length, 1, 'playing audio alone does not prove video recovery');
    f.engine.emit('onPlayerRecvVideoFirstFrame', 'custom_main');
    assert.deepEqual(f.events.filter(e => e[0] === 'video').at(-1), ['video', 'business_bob', true]);
    await f.adapter.release();
  });
}

for (const replacement of ['before', 'after']) {
  test(`ZEGO resumes custom video after unpublish and UI detach using stream main_${replacement}`, async () => {
    const f = fixture(); await f.join();
    f.engine.emit('onRoomUserUpdate', audience.channelId, f.sdk.ZegoUpdateType.Add, [{ userID: 'bob' }]);
    f.streams([['bob', 'main_before']]); f.adapter.bindRemoteVideo('window', 'bob');
    f.engine.emit('onPlayerRecvVideoFirstFrame', 'main_before');
    f.streams([['bob', 'main_before']], f.sdk.ZegoUpdateType.Delete);
    assert.deepEqual(f.events.at(-1), ['video', 'bob', false]);
    assert.equal(f.adapter.unbindRemoteVideo('window', 'bob'), true);
    assert.equal(f.adapter.videoRequestedUsers.has('bob'), true, 'room membership survives temporary unpublish');
    f.calls.length = 0; f.events.length = 0;
    f.streams([['bob', `main_${replacement}`]]);
    assert.equal(f.calls.find(c => c[0] === 'videoMute')[2], false, 'receive enough video to discover the new first frame');
    f.engine.emit('onPlayerRecvVideoFirstFrame', `main_${replacement}`);
    assert.deepEqual(f.events.at(-1), ['video', 'bob', true]);
    assert.equal(f.adapter.bindRemoteVideo('recreated', 'bob'), true);
    await f.adapter.release();
  });
}

test('ZEGO clears background video interest when the SDK room user actually leaves', async () => {
  const f = fixture(); await f.join(); f.streams([['bob', 'old_main']]);
  f.adapter.bindRemoteVideo('window', 'bob'); f.adapter.unbindRemoteVideo('window', 'bob');
  f.streams([['bob', 'old_main']], f.sdk.ZegoUpdateType.Delete);
  f.engine.emit('onRoomUserUpdate', audience.channelId, f.sdk.ZegoUpdateType.Delete, [{ userID: 'bob' }]);
  assert.equal(f.adapter.videoRequestedUsers.has('bob'), false);
  f.calls.length = 0; f.streams([['bob', 'next_main']]);
  assert.equal(f.calls.find(c => c[0] === 'videoMute')[2], true, 'an unrequested future user does not inherit old monitoring');
  await f.adapter.release();
});

test('ZEGO business snapshots revoke background monitoring even if the SDK room user still exists', async () => {
  const f = fixture(); await f.join();
  f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'old_main' }]);
  f.adapter.bindRemoteVideo('window', 'bob'); f.adapter.unbindRemoteVideo('window', 'bob');
  f.adapter.setRemoteStreams([]);
  assert.equal(f.adapter.videoRequestedUsers.has('bob'), false); assert.equal(f.adapter.playing.size, 0);
  f.calls.length = 0;
  f.adapter.setRemoteStreams([{ userId: 'bob', streamId: 'new_main' }]);
  assert.equal(f.calls.find(c => c[0] === 'videoMute')[2], true);
  await f.adapter.release();
});

test('ZEGO room discovery limits active players and prioritizes a newly visible video without stopping existing views', async () => {
  const f = fixture(); await f.join();
  f.streams(Array.from({ length: 21 }, (_, i) => [`bob_${i}`, `sn_${i}`]));
  assert.equal(f.adapter.selected.size, 21); assert.equal(f.adapter.playing.size, 20);
  assert.equal(f.events.some(e => e[0] === 'error'), false);
  f.adapter.bindRemoteVideo('keep-visible', 'bob_0'); f.calls.length = 0;
  assert.equal(f.adapter.bindRemoteVideo('new-visible', 'bob_20'), true);
  assert.equal(f.adapter.playing.size, 20); assert.equal(f.adapter.playing.has('sn_0'), true);
  assert.equal(f.adapter.playing.has('sn_20'), true);
  assert.ok(f.calls.findIndex(c => c[0] === 'stop') < f.calls.findIndex(c => c[0] === 'play'));
  f.streams([['bob_0', 'sn_0']], f.sdk.ZegoUpdateType.Delete);
  assert.equal(f.adapter.playing.size, 20, 'a vacant slot is filled without exceeding SDK capacity');
  await f.adapter.release();
});

test('ZEGO subscription allowlist can select one stream from a room with more than 20 publishers', async () => {
  const f = fixture(); await f.join(); f.adapter.setRemoteAudioSubscription(['bob_20']);
  f.streams(Array.from({ length: 25 }, (_, i) => [`bob_${i}`, `sn_${i}`]));
  assert.deepEqual(Array.from(f.adapter.playing), ['sn_20']);
  assert.equal(f.events.some(e => e[0] === 'error'), false);
  f.adapter.setRemoteAudioSubscription(['bob_21']);
  assert.deepEqual(Array.from(f.adapter.playing), ['sn_21']);
  await f.adapter.release();
});

test('ZEGO inactive video recovery cannot occupy all player slots ahead of an allowed audio subscription', async () => {
  const f = fixture(); await f.join();
  f.streams(Array.from({ length: 22 }, (_, i) => [`bob_${i}`, `sn_${i}`]));
  for (let i = 0; i < 20; i++) {
    f.adapter.bindRemoteVideo(`view_${i}`, `bob_${i}`);
    f.adapter.unbindRemoteVideo(`view_${i}`, `bob_${i}`);
  }
  assert.equal(f.adapter.views.size, 0); assert.equal(f.adapter.videoRequestedUsers.size, 20);
  f.calls.length = 0;
  assert.equal(f.adapter.setRemoteAudioSubscription(['bob_20']).ok, true);
  assert.equal(f.adapter.playing.has('sn_20'), true);
  assert.equal(f.adapter.playing.size, 20);
  assert.ok(f.calls.findIndex(c => c[0] === 'stop') < f.calls.findIndex(c => c[0] === 'play' && c[1] === 'sn_20'));
  f.adapter.setRemoteAudioSubscription(['bob_21']);
  assert.equal(f.adapter.playing.has('sn_21'), true); assert.equal(f.adapter.playing.has('sn_20'), false);
  assert.equal(f.adapter.playing.size, 20); await f.adapter.release();
});

test('ZEGO refuses a 21st visible player without stealing existing video windows or leaking the rejected request', async () => {
  const f = fixture(); await f.join();
  f.streams(Array.from({ length: 21 }, (_, i) => [`bob_${i}`, `sn_${i}`]));
  for (let i = 0; i < 20; i++) assert.equal(f.adapter.bindRemoteVideo(`view_${i}`, `bob_${i}`), true);
  assert.equal(f.adapter.bindRemoteVideo('excess', 'bob_20'), false);
  assert.equal(f.adapter.views.has('bob_20'), false); assert.equal(f.adapter.videoRequestedUsers.has('bob_20'), false);
  assert.equal(f.adapter.playing.size, 20); assert.equal(f.adapter.playing.has('sn_20'), false);
  await f.adapter.release();
});

test('ZEGO late video uses the existing room and publishes owned I420 while local preview reuses the frame', async () => {
  const f = fixture(), windows = [];
  await f.join({ ...audience, role: 'broadcaster' }, { videoInputHost: { updateInputSurface(...args) { windows.push(args); } },
    defaultVideoProfile: profile }); f.publisher(2);
  assert.equal(f.adapter.setLocalVideoEnabled(true).ok, true); await tick();
  f.adapter.bindLocalVideo('local');
  const data = new ArrayBuffer(360 * 640 * 3 / 2);
  f.bridges.at(-1).frame(data, 360, 640, 1200);
  assert.equal(f.calls.find(c => c[0] === 'frame')[1], data);
  assert.equal(f.events.some(e => e[0] === 'localFrame' && e[1] === data), true);
  assert.equal([...f.timers.values()].some(t => t.ms === 5000), false);
  assert.equal(f.calls.filter(c => c[0] === 'publish').length, 1);
  assert.equal(f.adapter.setLocalVideoEnabled(false).ok, true);
  assert.equal(windows.at(-1)[3], false); assert.equal(f.bridges.at(-1).closed, true);
  // Sender stays registered while publishing so a later enable does not miss the SDK's onStart.
  assert.equal(f.senders[0].closed, undefined);
  await f.adapter.release(); assert.equal(f.senders[0].closed, true);
});

test('ZEGO video uses UNIX milliseconds while preserving native frame intervals across wall-clock adjustments', async () => {
  const f = fixture(); f.epochMs = 1800000000000;
  await f.join({ ...audience, role: 'broadcaster' }, { defaultVideoProfile: profile,
    videoInputHost: { updateInputSurface() {} } }); f.publisher(2);
  f.adapter.setLocalVideoEnabled(true); await tick();
  const frame = new ArrayBuffer(360 * 640 * 3 / 2), bridge = f.bridges.at(-1);
  bridge.frame(frame, 360, 640, 900000);
  f.epochMs += 10000; bridge.frame(frame, 360, 640, 900033);
  f.epochMs -= 20000; bridge.frame(frame, 360, 640, 900066);
  assert.deepEqual(f.calls.filter(c => c[0] === 'frame').map(c => c[4]),
    [1800000000000, 1800000000033, 1800000000066]);
  await f.adapter.release();
});

test('ZEGO video restart establishes a new UNIX anchor and ignores the previous producer clock', async () => {
  const f = fixture(); f.epochMs = 1800000000000;
  await f.join({ ...audience, role: 'broadcaster' }, { defaultVideoProfile: profile,
    videoInputHost: { updateInputSurface() {} } }); f.publisher(2);
  f.adapter.setLocalVideoEnabled(true); await tick();
  const frame = new ArrayBuffer(360 * 640 * 3 / 2), old = f.bridges.at(-1);
  old.frame(frame, 360, 640, 900000);
  assert.equal(f.adapter.setLocalVideoEnabled(false).ok, true);
  f.epochMs = 1800000100000; f.adapter.setLocalVideoEnabled(true); await tick();
  const count = f.calls.filter(c => c[0] === 'frame').length;
  old.frame(frame, 360, 640, 900033);
  assert.equal(f.calls.filter(c => c[0] === 'frame').length, count);
  f.bridges.at(-1).frame(frame, 360, 640, 1000000);
  assert.equal(f.calls.filter(c => c[0] === 'frame').at(-1)[4], 1800000100000);
  await f.adapter.release();
});

test('ZEGO failed host detach retains Surface and sender until cleanup retry', async () => {
  const f = fixture(); let fail = true;
  await f.join({ ...audience, role: 'broadcaster', localVideoEnabled: true, mediaMode: 'video', videoProfile: profile },
    { videoInputHost: { updateInputSurface(_id, _w, _h, create) { if (!create && fail) throw new Error('busy camera'); } } });
  f.publisher(2);
  await assert.rejects(f.adapter.release(), /busy camera/);
  assert.equal(f.bridges[0].closed, undefined); assert.equal(f.calls.some(c => c[0] === 'destroy'), false);
  fail = false; await f.adapter.release(); assert.equal(f.bridges[0].closed, true);
});

test('ZEGO detaches a host that partially attaches and throws before closing its video bridge', async () => {
  const f = fixture(); let attached = '';
  const host = { async prepareForSurfaceDetach() { f.calls.push(['hostStopped']); },
    updateInputSurface(id, _w, _h, create) {
      if (create) { attached = id; throw new Error('partial attach'); }
      assert.equal(id, attached); attached = ''; f.calls.push(['hostDetached']);
    } };
  await f.join({ ...audience, role: 'broadcaster' }, { defaultVideoProfile: profile, videoInputHost: host }); f.publisher(2);
  f.adapter.setLocalVideoEnabled(true); await tick();
  assert.equal(f.events.some(e => e[0] === 'error' && e[1] === 'video-input-failed'), true);
  assert.notEqual(attached, ''); assert.equal(f.adapter.surfaceAttached, true);
  await host.prepareForSurfaceDetach(); await f.adapter.release();
  assert.equal(attached, '');
  assert.ok(f.calls.findIndex(c => c[0] === 'hostStopped') < f.calls.findIndex(c => c[0] === 'hostDetached'));
  assert.ok(f.calls.findIndex(c => c[0] === 'hostDetached') < f.calls.findIndex(c => c[0] === 'bridgeClose'));
});

test('ZEGO retains a partial attachment when detach fails, retries it, and permits the same host in a later session', async () => {
  let attached = '', failAttach = true, failDetach = true;
  const host = { async prepareForSurfaceDetach() {}, updateInputSurface(id, _w, _h, create) {
    if (create) {
      if (attached && attached !== id) throw new Error('old Surface still bound');
      attached = id; if (failAttach) throw new Error('partial attach');
    } else { if (failDetach) throw new Error('detach rejected'); attached = ''; }
  } };
  const f = fixture();
  await f.join({ ...audience, role: 'broadcaster' }, { defaultVideoProfile: profile, videoInputHost: host }); f.publisher(2);
  f.adapter.setLocalVideoEnabled(true); await tick(); await host.prepareForSurfaceDetach();
  await assert.rejects(f.adapter.release(), /detach rejected/);
  assert.equal(f.adapter.surfaceAttached, true); assert.equal(f.bridges[0].closed, undefined);
  assert.equal(f.calls.some(c => c[0] === 'destroy'), false);
  failDetach = false; await f.adapter.release(); assert.equal(attached, '');
  failAttach = false;
  const g = fixture(); g.surface = callback => callback('next-session-surface');
  await g.join({ ...audience, role: 'broadcaster', mediaMode: 'video', localVideoEnabled: true, videoProfile: profile },
    { videoInputHost: host }); g.publisher(2);
  assert.equal(attached, 'next-session-surface'); assert.equal(g.adapter.videoActive, true);
  await host.prepareForSurfaceDetach(); await g.adapter.release(); assert.equal(attached, '');
});

test('ZEGO release cancels an opening video bridge and ignores a late Surface', async () => {
  const f = fixture(); let attach; const windows = [];
  await f.join({ ...audience, role: 'broadcaster' }, { videoInputHost: { updateInputSurface(...args) { windows.push(args); } },
    defaultVideoProfile: profile }); f.publisher(2); f.surface = callback => { attach = callback; };
  f.adapter.setLocalVideoEnabled(true); const releasing = f.adapter.release(); attach('late'); await releasing;
  assert.equal(windows.length, 0); assert.equal(f.bridges[0].closed, true); assert.equal(f.timers.size, 0);
});

test('ZEGO role promotion and demotion acknowledge publisher state and serialize producer shutdown', async () => {
  const f = fixture(), stopped = deferred(), windows = [];
  await f.join(audience, { videoInputHost: { async prepareForSurfaceDetach() { await stopped.promise; },
    updateInputSurface(...args) { windows.push(args); } }, defaultVideoProfile: profile });
  assert.equal(f.adapter.setRole('broadcaster').ok, true); await tick();
  assert.equal(f.events.some(e => e[0] === 'role'), false); f.publisher(2);
  assert.deepEqual(f.events.at(-1), ['role', 'broadcaster']);
  f.adapter.setLocalVideoEnabled(true); await tick(); f.calls.length = 0;
  assert.equal(f.adapter.setRole('audience').ok, true); await tick();
  assert.equal(windows.at(-1)[3], true); assert.equal(f.calls.some(c => c[0] === 'publishStop'), false);
  stopped.resolve(); await tick(); assert.equal(windows.at(-1)[3], false); f.publisher(0);
  assert.deepEqual(f.events.at(-1), ['role', 'audience']); await f.adapter.release();
});

test('ZEGO failed promotion cannot be revived by late publish success', async () => {
  const f = fixture(); await f.join(); f.adapter.setRole('broadcaster'); await tick(); f.fire(10000);
  assert.equal(f.events.some(e => e[0] === 'error' && e[1] === 'role-change-failed'), true);
  f.calls.length = 0; f.publisher(2);
  assert.equal(f.calls.some(c => c[0] === 'publishStop'), true);
  assert.equal(f.adapter.setLocalAudioEnabled(true).ok, false);
  assert.equal(f.adapter.setRole('broadcaster').ok, false);
  await f.adapter.release();
});

test('ZEGO cannot reopen microphone or video while demotion awaits producer stop or SDK acknowledgement', async () => {
  const f = fixture(), stopping = deferred();
  await f.join({ ...audience, role: 'broadcaster' }, { defaultVideoProfile: profile,
    videoInputHost: { updateInputSurface() {}, async prepareForSurfaceDetach() { await stopping.promise; } } });
  f.publisher(2); f.adapter.setRole('audience');
  assert.equal(f.adapter.setLocalAudioEnabled(true).error.code, 'busy');
  assert.equal(f.adapter.setLocalVideoEnabled(true).error.code, 'busy');
  stopping.resolve(); await tick();
  assert.equal(f.adapter.setLocalAudioEnabled(true).error.code, 'busy');
  assert.equal(f.adapter.setLocalVideoEnabled(true).error.code, 'busy');
  f.publisher(0);
  assert.equal(f.adapter.currentRole, 'audience'); assert.equal(f.adapter.videoActive, false);
  assert.deepEqual(f.calls.filter(c => c[0] === 'microphone').at(-1), ['microphone', false]);
  assert.deepEqual(f.calls.filter(c => c[0] === 'camera').at(-1), ['camera', false]);
  await f.adapter.release();
});

test('ZEGO PCM is opt-in local capture at 16K mono and stops when microphone closes', async () => {
  const f = fixture(), frames = [];
  await f.join({ ...audience, role: 'broadcaster', localAudioEnabled: true },
    { audioFrameSink: { onFrame(...args) { frames.push(args); } } }); f.publisher(2);
  const pcm = f.calls.find(c => c[0] === 'pcmStart'); assert.equal(pcm[1], 1); assert.equal(pcm[2].sampleRate, 16000);
  f.engine.emit('onCapturedAudioData', new ArrayBuffer(640), { sampleRate: 16000, channel: 1 });
  assert.equal(frames.length, 1); f.adapter.setLocalAudioEnabled(false);
  f.engine.emit('onCapturedAudioData', new ArrayBuffer(640), { sampleRate: 16000, channel: 1 });
  assert.equal(frames.length, 1); await f.adapter.release();
  let checked = 0;
  const skipped = fixture(); await skipped.join({ ...audience, role: 'broadcaster', localAudioEnabled: true },
    { audioFrameSink: { shouldCapture() { checked++; return false; }, onFrame() {} } });
  assert.equal(skipped.adapter.supports('pcm-frames'), false); assert.equal(checked, 1);
  assert.equal(skipped.adapter.supports('unknown'), false);
  assert.equal(skipped.calls.some(c => c[0] === 'pcmStart'), false); await skipped.adapter.release();
});

test('ZEGO rejected microphone enable restores mute and does not leave a live audio publication', async () => {
  const f = fixture(); await f.join({ ...audience, role: 'broadcaster' }); f.publisher(2);
  const enable = f.engine.enableAudioCaptureDevice.bind(f.engine);
  f.engine.enableAudioCaptureDevice = enabled => { if (enabled) throw new Error('permission rejected'); enable(false); };
  assert.equal(f.adapter.setLocalAudioEnabled(true).ok, false);
  assert.deepEqual(f.calls.filter(c => c[0] === 'localAudioMute').at(-1), ['localAudioMute', true]);
  assert.equal(f.adapter.audioWanted, false); await f.adapter.release();
});

test('ZEGO failed replacement canvas preserves the successfully bound window owner', async () => {
  const f = fixture(); await f.join(); f.streams([['bob', 'sn_bob']]);
  assert.equal(f.adapter.bindRemoteVideo('old', 'bob'), true);
  const update = f.engine.updatePlayingCanvas.bind(f.engine);
  f.engine.updatePlayingCanvas = (stream, view) => view?.view === 'rejected' ? 1 : update(stream, view);
  assert.equal(f.adapter.bindRemoteVideo('rejected', 'bob'), false);
  assert.equal(f.adapter.views.get('bob'), 'old');
  assert.equal(f.adapter.unbindRemoteVideo('old', 'bob'), true); await f.adapter.release();
});

test('ZEGO translates stream levels, spectrum and SEI to user IDs and suppresses retired callbacks', async () => {
  const f = fixture(), samples = [], spectra = []; await f.join(); f.streams([['bob', 'opaque_sn']]);
  f.adapter.subscribeAudioLevels('one', sample => samples.push(sample));
  f.engine.emit('onRemoteSoundLevelUpdate', { opaque_sn: 85.6 });
  assert.equal(samples.at(-1).levels[0].userId, 'bob'); assert.equal(samples.at(-1).levels[0].level, 86);
  f.adapter.subscribeSpectrum('one', 'bob', (...args) => spectra.push(args));
  f.engine.emit('onRemoteAudioSpectrumUpdate', { opaque_sn: [0.2, 0.5] }); assert.equal(spectra.length, 1);
  assert.ok(Math.abs(spectra[0][1] - f.adapter.spectrumNow()) < 1);
  f.engine.emit('onPlayerRecvSEI', 'opaque_sn', Uint8Array.from([1, 2, 3]).buffer);
  assert.deepEqual(f.events.at(-1), ['data', 'bob', [1, 2, 3]]);
  const late = f.engine.listeners.get('onRoomUserUpdate'); await f.adapter.release();
  const count = f.events.length; late(audience.channelId, 0, [{ userID: 'retired' }]); assert.equal(f.events.length, count);
});

test('ZEGO logout and destroy failures retain ownership for an explicit retry', async () => {
  const f = fixture(); await f.join(); f.logout = deferred();
  const first = f.adapter.release(); await tick(); f.logout.resolve({ errorCode: 1 });
  await assert.rejects(first, /logout failed/); assert.equal(f.calls.some(c => c[0] === 'destroy'), false);
  f.logout = undefined; f.destroyError = new Error('destroy failed');
  await assert.rejects(f.adapter.release(), /destroy failed/);
  f.destroyError = undefined; await f.adapter.release();
  assert.equal(f.calls.filter(c => c[0] === 'logout').length, 2); assert.equal(f.timers.size, 0);
});

test('ZEGO temporary reconnect does not report join failure while server kick cleans the room', async () => {
  const f = fixture(); await f.join(); f.events.length = 0;
  f.engine.emit('onRoomStateChanged', audience.channelId, 3, 1002051, '');
  f.engine.emit('onRoomStateChanged', audience.channelId, 4, 0, '');
  assert.deepEqual(f.events, [['connection', 'reconnecting'], ['connection', 'connected']]);
  f.engine.emit('onRoomStateChanged', audience.channelId, 6, 1002050, '');
  assert.equal(f.events.some(e => e[0] === 'left'), true);
  f.engine.emit('onRoomStateChanged', audience.channelId, 1, 0, '');
  assert.equal(f.events.filter(e => e[0] === 'joined').length, 0);
  await f.adapter.release();
  assert.equal(f.calls.some(c => c[0] === 'logout'), false, 'a kicked user is already logged out');
});

test('ZEGO asynchronous SDK errors reach the host and do not leak SDK diagnostic strings', async () => {
  const f = fixture(); await f.join();
  f.engine.emit('onDebugError', 1, 'enableCamera', 'sensitive SDK diagnostic');
  assert.deepEqual(f.events.at(-1), ['error', 'video-input-failed', undefined]);
  assert.equal(JSON.stringify(f.events).includes('sensitive'), false); await f.adapter.release();
});

test('ZEGO device exceptions close an active microphone and reach the host without device identifiers', async () => {
  const f = fixture(); await f.join({ ...audience, role: 'broadcaster', localAudioEnabled: true }); f.publisher(2);
  f.events.length = 0;
  f.engine.emit('onLocalDeviceExceptionOccurred', 3, f.sdk.ZegoDeviceType.Microphone, 'private-device');
  assert.deepEqual(f.events, [['error', 'audio-input-failed', undefined]]);
  assert.equal(f.adapter.audioWanted, false);
  assert.deepEqual(f.calls.filter(c => c[0] === 'microphone').at(-1), ['microphone', false]);
  assert.deepEqual(f.calls.filter(c => c[0] === 'localAudioMute').at(-1), ['localAudioMute', true]);
  const late = f.engine.listeners.get('onLocalDeviceExceptionOccurred');
  await f.adapter.release(); const count = f.events.length;
  late(5, f.sdk.ZegoDeviceType.Microphone, 'private-device'); assert.equal(f.events.length, count);
  const audienceOnly = fixture(); await audienceOnly.join(); audienceOnly.events.length = 0;
  audienceOnly.engine.emit('onLocalDeviceExceptionOccurred', 3, audienceOnly.sdk.ZegoDeviceType.Microphone, '');
  assert.equal(audienceOnly.events.length, 0, 'an unused capture device must not fail a receiving session');
  await audienceOnly.adapter.release();
});

function loadPublicSession(f) {
  const typesFile = path.resolve(__dirname, '../main/ets/api/RtcTypes.ets');
  const types = { exports: {} };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(typesFile, 'utf8'), { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  } }).outputText, types);
  // Use the real session and real ZEGO adapter with only the external SDK/native boundaries mocked.
  const adapterConstructor = f.adapter.constructor;
  const sessionFile = path.resolve(__dirname, '../main/ets/api/RtcSession.ets');
  const scope = { exports: {}, setTimeout(callback, ms) { const id = Symbol(); f.timers.set(id, { callback, ms }); return id; },
    clearTimeout(id) { f.timers.delete(id); }, require(name) {
      if (name === './RtcTypes') return types.exports;
      if (name === '../provider/RtcProviderAdapter') return {};
      if (name === '../provider/RtcProviderFactory') return { RtcProviderFactory: {
        async create(_provider, events) { return { adapter: new adapterConstructor(events) }; }
      } };
      throw new Error(name);
    } };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(sessionFile, 'utf8'), { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  } }).outputText, scope);
  return scope.exports.RtcSession;
}

test('ZEGO public session keeps global ownership after a failed logout and exposes stream mapping before join', async () => {
  const f = fixture(), Session = loadPublicSession(f);
  const first = new Session(f.options), second = new Session(f.options);
  assert.equal(first.setRemoteStreams([]).error.code, 'busy');
  assert.equal((await first.prepare(audience)).ok, true);
  assert.equal(first.setRemoteStreams([{ userId: 'bob', streamId: 'business_sn' }]).ok, true);
  assert.equal(first.setRemoteStreams([{ userId: 'bob', streamId: 1 }]).error.code, 'invalid-request');
  assert.equal((await first.joinConfirmed(audience)).ok, true);
  f.logout = deferred(); const releasing = first.release(); await tick(); f.logout.resolve({ errorCode: 9 });
  await assert.rejects(releasing); assert.equal(first.getState(), 'failed');
  assert.equal((await second.prepare(audience)).error.code, 'busy');
  f.logout = undefined; await first.release(); assert.equal(first.getState(), 'released');
  assert.equal((await second.prepare(audience)).ok, true); await second.release();
});

test('ZEGO public session delivers audio levels to multiple subscribers without cross-canceling', async () => {
  const f = fixture(), Session = loadPublicSession(f), session = new Session(f.options);
  const first = [], second = [];
  assert.equal((await session.prepare(audience)).ok, true);
  const a = session.subscribeAudioLevels(sample => first.push(sample));
  const b = session.subscribeAudioLevels(sample => second.push(sample));
  assert.equal((await session.joinConfirmed(audience)).ok, true);
  f.streams([['bob', 'business_sn']]);
  f.engine.emit('onRemoteSoundLevelUpdate', { business_sn: 72 });
  assert.equal(first.length, 1); assert.equal(second.length, 1);
  assert.equal(first[0].levels.find(level => level.userId === 'bob').level, 72);
  assert.equal(second[0].levels.find(level => level.userId === 'bob').level, 72);
  a.dispose(); f.engine.emit('onRemoteSoundLevelUpdate', { business_sn: 18 });
  assert.equal(first.length, 1); assert.equal(second.length, 2);
  assert.equal(second[1].levels.find(level => level.userId === 'bob').level, 18);
  await session.leave(); b.dispose();
  assert.equal((await session.joinConfirmed(audience)).ok, true);
  f.engine.emit('onRemoteSoundLevelUpdate', { business_sn: 90 });
  assert.equal(first.length, 1); assert.equal(second.length, 2);
  await session.release();
});

for (const failure of ['sender-open', 'video-source']) {
  test(`ZEGO cleans partially initialized video resources after ${failure} failure`, async () => {
    const f = fixture();
    if (failure === 'sender-open') f.senderOpenError = new Error('native video API unavailable');
    else f.engine.setVideoSource = () => 1;
    await assert.rejects(f.adapter.init({ ...f.options, videoInputHost: { updateInputSurface() {} },
      defaultVideoProfile: profile }, audience));
    if (failure === 'sender-open') {
      assert.equal(f.adapter.supports('video-send'), false);
      assert.equal(f.adapter.supports('local-video'), false);
      assert.equal(f.adapter.bindLocalVideo('preview'), false);
    }
    await f.adapter.release();
    assert.equal(f.senders[0].closed, true);
    assert.equal(f.adapter.sender, undefined);
    assert.equal(f.adapter.engine, undefined);
    assert.equal(f.engine.listeners.size, 0);
    assert.equal(f.calls.some(c => c[0] === 'senderEnabled'), failure !== 'sender-open');
    assert.ok(f.calls.findIndex(c => c[0] === 'senderClose') < f.calls.findIndex(c => c[0] === 'destroy'));
    const count = f.calls.length;
    await f.adapter.release(); assert.equal(f.calls.length, count);
  });
}

for (const provider of ['a', 't']) {
  for (const exit of ['normal', 'login-rejected-room-absent', 'logout-failed-then-retried', 'sender-open-failed']) {
    test(`real sessions switch ZEGO -> ${provider} -> ZEGO after ${exit}`, async () => {
      const f = fixture();
      // Reuse the existing SDK/service mocks while running the actual legacy adapter classes.
      // Loading their test definitions with test() disabled does not run other test cases.
      const legacyFile = path.join(__dirname, provider === 'a' ? 'AgoraRtcAdapterRuntime.test.cjs' : 'TrtcRtcAdapterRuntime.test.cjs');
      const legacy = { __dirname, process, setTimeout, clearTimeout, module: { exports: {} },
        require(name) { return name === 'node:test' ? () => {} : require(name); } };
      const legacyExports = provider === 'a'
        ? '{ Adapter: AgoraRtcAdapter, request: audioRequest }'
        : '{ Adapter: TrtcRtcAdapter, request, getCloud: () => cloud }';
      vm.runInNewContext(`${fs.readFileSync(legacyFile, 'utf8')}\nmodule.exports=${legacyExports};`, legacy, { filename: legacyFile });
      const legacyHarness = legacy.module.exports;
      const load = (relative, resolve) => {
        const file = path.resolve(__dirname, relative);
        const scope = { exports: {}, setTimeout, clearTimeout, require: resolve };
        vm.runInNewContext(ts.transpileModule(fs.readFileSync(file, 'utf8'), { compilerOptions: {
          module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
        } }).outputText, scope, { filename: file });
        return scope.exports;
      };
      const types = load('../main/ets/api/RtcTypes.ets', name => { throw new Error(name); });
      const loaded = [], adapters = [];
      const factory = load('../main/ets/provider/RtcProviderFactory.ets', name => {
        if (name === '../api/RtcTypes') return types;
        if (name === './RtcProviderAdapter') return {};
        loaded.push(name);
        const Adapter = name === './zego/ZegoRtcAdapter' ? f.adapter.constructor :
          name === (provider === 'a' ? './agora/AgoraRtcAdapter' : './trtc/TrtcRtcAdapter') ? legacyHarness.Adapter : undefined;
        if (!Adapter) throw new Error(`Unexpected provider import ${name}`);
        const Tracked = class extends Adapter { constructor(...args) { super(...args); adapters.push(this); } };
        return name === './zego/ZegoRtcAdapter' ? { ZegoRtcAdapter: Tracked } :
          provider === 'a' ? { AgoraRtcAdapter: Tracked } : { TrtcRtcAdapter: Tracked };
      });
      const { RtcSession } = load('../main/ets/api/RtcSession.ets', name => {
        if (name === './RtcTypes') return types;
        if (name === '../provider/RtcProviderAdapter') return {};
        if (name === '../provider/RtcProviderFactory') return factory;
        throw new Error(name);
      });
      const first = new RtcSession(exit === 'sender-open-failed' ? {
        ...f.options, videoInputHost: { updateInputSurface() {} }, defaultVideoProfile: profile
      } : f.options);
      if (exit === 'sender-open-failed') {
        f.senderOpenError = new Error('native video API unavailable');
        const prepared = await first.prepare(audience);
        assert.equal(prepared.ok, false);
        assert.equal(prepared.error.code, 'init-failed');
        assert.equal(f.senders[0].closed, true);
      } else if (exit === 'login-rejected-room-absent') {
        f.login = deferred(); f.login.resolve({ errorCode: 1002033 });
        f.logout = deferred(); f.logout.resolve({ errorCode: 1002002 });
        assert.equal((await first.joinConfirmed(audience)).ok, false);
        await tick();
      } else assert.equal((await first.joinConfirmed(audience)).ok, true);
      if (exit === 'logout-failed-then-retried') {
        f.logout = deferred(); f.logout.resolve({ errorCode: 1002053 });
        await assert.rejects(first.release());
        const blocked = new RtcSession(f.options);
        assert.equal((await blocked.prepare(legacyHarness.request)).error.code, 'busy');
        await blocked.release();
        f.logout = undefined;
      }
      await first.release();
      assert.equal(first.getState(), 'released');
      assert.equal(f.calls.some(c => c[0] === 'destroy'), true);
      const second = new RtcSession(f.options);
      const joining = second.joinConfirmed(legacyHarness.request); await tick();
      const adapter = adapters.at(-1);
      if (provider === 'a') adapter.service.onJoinChannelSuccess();
      else legacyHarness.getCloud().callback.onEnterRoom(10);
      assert.equal((await joining).ok, true); assert.equal(second.getState(), 'joined');
      assert.equal(second.setLocalAudioEnabled(false).ok, true);
      assert.equal(second.setRemoteAudioPlaybackMuted(true).ok, true);
      assert.equal(second.supports('remote-stream-mapping'), false);
      assert.equal(second.setRemoteStreams([]).error.code, 'unsupported-capability');
      const releasing = second.release(); await tick();
      if (provider === 't') legacyHarness.getCloud().callback.onExitRoom(0);
      await releasing;
      f.login = undefined; f.logout = undefined; f.senderOpenError = undefined;
      const third = new RtcSession(f.options);
      assert.equal((await third.joinConfirmed(audience)).ok, true); await third.release();
      assert.ok(loaded.every(name => name === './zego/ZegoRtcAdapter' ||
        name === (provider === 'a' ? './agora/AgoraRtcAdapter' : './trtc/TrtcRtcAdapter')));
    });
  }
}
