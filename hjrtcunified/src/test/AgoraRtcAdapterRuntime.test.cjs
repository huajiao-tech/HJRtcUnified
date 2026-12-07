const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

const file = path.resolve(__dirname, '../main/ets/provider/agora/AgoraRtcAdapter.ets');
const instances = [];
class MockAgoraService {
  constructor() { this.currentInitToken = 1; instances.push(this); }
  async initWithHost(context, appId, host, sink) {
    this.initArgs = [context, appId, host, sink];
    this.audioSink = sink?.shouldCapture?.() === false ? undefined : sink; return true;
  }
  hasAudioFrameSink() { return this.audioSink !== undefined; }
  AudioConfigEngineEx() { this.config = 'audio'; }
  videoConfigEngineEx(width, height, frameRate, bitrate) { this.config = [width, height, frameRate, bitrate]; }
  setRtcRole(broadcaster) { this.broadcaster = broadcaster; return true; }
  joinChannelWithAudio(...args) { this.audioJoin = args; return true; }
  joinChannelWithVideo(...args) { this.videoJoin = args; return true; }
  enableLocalAudio(enabled) { this.localAudio = enabled; return true; }
  async destroy() { this.destroyed = true; }
  startLocalVideo(profile) { this.startedVideoProfile = profile; return true; }
  stopLocalVideo() { return true; }
  muteRemoteAudioPlayback() { return true; }
  muteRemoteAudioPlaybackByUid() { return true; }
  subscribeAudioWave() { return () => {}; }
  audioWaveNow() { return 100; }
  setupRemoteVideo() { return true; }
  setupLocalVideo() { return true; }
}
const sharedAgoraService = new MockAgoraService();
const result = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  reportDiagnostics: true
});
assert.equal(result.diagnostics.filter(item => item.category === ts.DiagnosticCategory.Error).length, 0);
const scope = {
  exports: {},
  require(name) {
    if (name === '@shengwang/rtc-full') return {
      Constants: { AGORA_LIB_NAME: 'agora', ConnectionState: {
        DISCONNECTED: 1, CONNECTING: 2, CONNECTED: 3, RECONNECTING: 4, FAILED: 5 },
        ConnectionChangedReason: { JOIN_FAILED: 10, INVALID_APP_ID: 11, INVALID_TOKEN: 12,
          TOKEN_EXPIRED: 13, BANNED_BY_SERVER: 14, REJECTED_BY_SERVER: 15 },
        ClientRole: { BROADCASTER: 1, AUDIENCE: 2 }, VideoSourceType: { CUSTOM: 3 } },
      VideoCanvas: class { static VIDEO_MIRROR_MODE_ENABLED = 1; static VIDEO_MIRROR_MODE_DISABLED = 2;
        constructor(viewId) { this.viewId = viewId; } }
    };
    if (name === './AgoraService') return {
      AgoraService: MockAgoraService, agoraService: sharedAgoraService
    };
    if (name === '../../api/RtcTypes') return { RTC_AGORA: 'a' };
    if (name === '../RtcProviderAdapter') return {};
    throw new Error(`Unmocked import: ${name}`);
  }
};
vm.runInNewContext(result.outputText, scope, { filename: file });
const { AgoraRtcAdapter } = scope.exports;
const audioRequest = { provider: 'a', credential: { provider: 'a', appId: 'app', token: 'token' },
  channelId: 'room', userId: '123',
  role: 'audience', mediaMode: 'audio', localAudioEnabled: false, localVideoEnabled: false };

const quietEvents = { joined() {}, remoteUserJoined() {}, remoteUserLeft() {}, remoteVideoAvailable() {},
  dataMessage() {},
  connectionState() {}, failure() {} };

test('Agora exposes the effective PCM sink and rejects unknown capabilities', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents); let checked = 0;
  await adapter.init({ context: {}, audioFrameSink: { shouldCapture() { checked++; return false; }, onFrame() {} } }, audioRequest);
  assert.equal(adapter.supports('pcm-frames'), false); assert.equal(checked, 1);
  assert.equal(adapter.supports('unknown'), false); await adapter.release();
});

test('Agora adapter forwards remote camera availability with numeric UID as string', async () => {
  const seen = [];
  const adapter = new AgoraRtcAdapter({ ...quietEvents,
    remoteVideoAvailable(uid, available) { seen.push([uid, available]); } });
  await adapter.init({ context: {} }, audioRequest);
  adapter.service.onRemoteVideoAvailable(456, false);
  adapter.service.onRemoteVideoAvailable(456, true);
  assert.deepEqual(seen, [['456', false], ['456', true]]);
  await adapter.release();
});

test('Agora owns credential, numeric UID, and video input validation', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  const options = { context: {} };
  assert.equal(adapter.validate(audioRequest, options), undefined);
  assert.equal(adapter.validate({ ...audioRequest, credential: { ...audioRequest.credential, token: '' } }, options),
    undefined);
  for (const userId of ['', 'alice', '0', '-1', '1.5', '4294967296']) {
    assert.equal(adapter.validate({ ...audioRequest, userId }, options).code, 'invalid-request');
  }
  assert.equal(adapter.validate({ ...audioRequest, credential: { provider: 'a', appId: '', token: 't' } }, options).code,
    'invalid-request');
  assert.equal(adapter.validate({ ...audioRequest, localVideoEnabled: true }, options).code, 'unsupported-capability');
  await adapter.init(options, audioRequest);
  assert.equal(adapter.matchesPrepared({ ...audioRequest, credential: { ...audioRequest.credential, token: 'new' } }), true);
  assert.equal(adapter.matchesPrepared({ ...audioRequest, credential: { ...audioRequest.credential, appId: 'other' } }), false);
  await adapter.release();
});

test('partial initialization failure still destroys owned resources', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  const service = adapter.service;
  service.initWithHost = async () => { throw new Error('partial init'); };
  await assert.rejects(adapter.init({ context: {} }, audioRequest), /partial init/);
  await adapter.release();
  assert.equal(service.destroyed, true);
});

test('stale remote/local views cannot detach newer bindings', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  await adapter.init({ context: {}, videoInputHost: {} }, audioRequest);
  const service = adapter.service;
  const remote = [], local = [];
  service.setupRemoteVideo = canvas => { remote.push(canvas); return true; };
  service.setupLocalVideo = canvas => { local.push(canvas); return true; };
  adapter.bindRemoteVideo('old', '123');
  adapter.bindRemoteVideo('new', '123');
  adapter.unbindRemoteVideo('old', '123');
  assert.equal(remote.length, 2);
  adapter.unbindRemoteVideo('new', '123');
  assert.equal(remote.at(-1).viewId, '');
  assert.equal(remote.at(-1).uid, 123);
  adapter.bindLocalVideo('local-old');
  assert.equal(local[0].mirrorMode, 2);
  adapter.bindLocalVideo('local-new');
  adapter.unbindLocalVideo('local-old');
  assert.equal(local.length, 2);
  adapter.unbindLocalVideo('local-new');
  assert.equal(local.at(-1).viewId, '');
  await adapter.release();
});

test('local preview mirror option applies only to the local Agora canvas', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  await adapter.init({ context: {}, videoInputHost: {}, localPreviewMirrored: true }, audioRequest);
  const local = [], remote = [];
  adapter.service.setupLocalVideo = canvas => { local.push(canvas); return true; };
  adapter.service.setupRemoteVideo = canvas => { remote.push(canvas); return true; };
  assert.equal(adapter.bindLocalVideo('self'), true);
  assert.equal(local[0].mirrorMode, 1);
  assert.equal(adapter.bindRemoteVideo('peer', '456'), true);
  assert.equal(remote[0].mirrorMode, undefined);
  await adapter.release();
});

test('adapter propagates synchronous control rejection and missing video capability', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  await adapter.init({ context: {} }, audioRequest);
  assert.equal(adapter.supports('video-send'), false);
  assert.equal(adapter.supports('local-video'), false);
  assert.equal(adapter.bindLocalVideo('view'), false);
  const service = adapter.service;
  service.setRtcRole = () => false;
  service.enableLocalAudio = () => false;
  service.muteRemoteAudioPlayback = () => false;
  assert.equal(adapter.setRole('broadcaster').ok, false);
  assert.equal(adapter.setLocalAudioEnabled(true).ok, false);
  assert.equal(adapter.setRemoteAudioPlaybackMuted(true).ok, false);
  assert.equal(adapter.setLocalVideoEnabled(true).error.code, 'unsupported-capability');
  await adapter.release();
});

test('Agora reports local video capability when a video host is configured', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  await adapter.init({ context: {}, videoInputHost: {} }, audioRequest);
  assert.equal(adapter.supports('video-send'), true);
  assert.equal(adapter.supports('local-video'), true);
  assert.equal(adapter.bindLocalVideo('view'), true);
  await adapter.release();
});

test('enabling video after an audio join applies the configured camera profile', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  const profile = { width: 360, height: 640, frameRate: 15, bitrate: 900 };
  await adapter.init({ context: {}, videoInputHost: {}, defaultVideoProfile: profile }, audioRequest);
  const service = adapter.service;
  assert.equal(adapter.join({ ...audioRequest, role: 'broadcaster' }), true);
  assert.equal(service.config, 'audio');
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  assert.equal(service.config, 'audio');
  assert.equal(service.startedVideoProfile, profile);
  await adapter.release();
});

test('reopening video keeps the join profile ahead of the default profile', async () => {
  const adapter = new AgoraRtcAdapter(quietEvents);
  const fallback = { width: 360, height: 640, frameRate: 15, bitrate: 900 };
  const requested = { width: 720, height: 1280, frameRate: 24, bitrate: 1800 };
  await adapter.init({ context: {}, videoInputHost: {}, defaultVideoProfile: fallback }, audioRequest);
  assert.equal(adapter.join({ ...audioRequest, role: 'broadcaster', mediaMode: 'video',
    localVideoEnabled: true, videoProfile: requested }), true);
  assert.equal(adapter.setLocalVideoEnabled(true).ok, true);
  assert.equal(adapter.service.startedVideoProfile, requested);
  await adapter.release();
});

test('Agora adapter maps audio join, callbacks, and release', async () => {
  const seen = [];
  const events = { joined: () => seen.push('joined'), remoteUserJoined: uid => seen.push(`user:${uid}`),
    remoteUserLeft() {}, dataMessage() {}, connectionState: state => seen.push(`state:${state}`),
    failure: code => seen.push(`failure:${code}`) };
  const adapter = new AgoraRtcAdapter(events, true);
  const context = {}, host = {};
  await adapter.init({ context, videoInputHost: host }, audioRequest);
  const service = adapter.service;
  assert.equal(service.initArgs[1], 'app');
  assert.equal(service.initArgs[2], host);
  assert.equal(adapter.join(audioRequest), true);
  assert.equal(service.config, 'audio');
  assert.equal(service.audioJoin[3], 2);
  assert.equal(service.audioJoin[4], true);
  service.onJoinChannelSuccess('room', 123, 1);
  service.onUserJoined(456, 1);
  service.onConnectionStateChanged(1, 0);
  service.onConnectionStateChanged(2, 0);
  service.onConnectionStateChanged(3, 0);
  service.onConnectionStateChanged(4, 0);
  service.onConnectionStateChanged(5, 0);
  service.onConnectionStateChanged(99, 0);
  assert.deepEqual(seen, ['joined', 'user:456', 'state:disconnected', 'state:connecting',
    'state:connected', 'state:reconnecting', 'state:failed', 'failure:connection-failed', 'state:unknown']);
  await adapter.release();
  assert.equal(service.destroyed, true);
});

test('Agora reports a rejected join with the same public error as TRTC', async () => {
  const seen = [];
  const adapter = new AgoraRtcAdapter({ ...quietEvents,
    connectionState: state => seen.push(`state:${state}`),
    failure: code => seen.push(`failure:${code}`) });
  await adapter.init({ context: {} }, audioRequest);
  assert.equal(adapter.join(audioRequest), true);
  adapter.service.onConnectionStateChanged(5, 10);
  assert.deepEqual(seen, ['state:failed', 'failure:join-failed']);
  await adapter.release();
});

test('Agora adapter maps broadcaster video into the existing service', async () => {
  const events = { joined() {}, remoteUserJoined() {}, remoteUserLeft() {}, dataMessage() {},
    connectionState() {}, failure() {} };
  const adapter = new AgoraRtcAdapter(events, true);
  await adapter.init({ context: {}, videoInputHost: {} }, audioRequest);
  const service = adapter.service;
  const request = { ...audioRequest, role: 'broadcaster', mediaMode: 'video', localAudioEnabled: true,
    localVideoEnabled: true, videoProfile: { width: 720, height: 1280, frameRate: 15, bitrate: 1200 } };
  assert.equal(adapter.join(request), true);
  assert.deepEqual(Array.from(service.config), [720, 1280, 15, 1200]);
  assert.equal(service.broadcaster, true);
  assert.deepEqual(Array.from(service.videoJoin), ['token', 'room', 123]);
  assert.equal(adapter.videoLibraryName(), 'agora');
  await adapter.release();
});

test('initial remote mute intent is recorded before submitting join', async () => {
  const events = { joined() {}, remoteUserJoined() {}, remoteUserLeft() {}, dataMessage() {},
    connectionState() {}, failure() {} };
  const adapter = new AgoraRtcAdapter(events, true);
  await adapter.init({ context: {} }, audioRequest);
  const service = adapter.service;
  const calls = [];
  service.muteRemoteAudioPlayback = muted => { calls.push(`mute:${muted}`); return true; };
  service.joinChannelWithAudio = () => { calls.push('join'); return true; };
  assert.equal(adapter.join({ ...audioRequest, remoteAudioPlaybackMuted: true }), true);
  assert.deepEqual(calls, ['mute:true', 'join']);
  await adapter.release();
});

test('release waits for pending initialization before destroying the shared engine', async () => {
  const events = { joined() {}, remoteUserJoined() {}, remoteUserLeft() {}, dataMessage() {},
    connectionState() {}, failure() {} };
  const adapter = new AgoraRtcAdapter(events, true);
  const service = sharedAgoraService;
  const originalInit = service.initWithHost;
  const originalDestroy = service.destroy;
  const order = [];
  let finishInit;
  service.initWithHost = () => new Promise(resolve => { finishInit = resolve; });
  service.destroy = async token => { order.push(`destroy:${token}`); };
  try {
    const initializing = adapter.init({ context: {} }, audioRequest);
    const releasing = adapter.release();
    assert.deepEqual(order, []);
    finishInit(true);
    await Promise.all([initializing, releasing]);
    assert.deepEqual(order, ['destroy:1']);
  } finally {
    service.initWithHost = originalInit;
    service.destroy = originalDestroy;
  }
});

test('release uses its own initialization token after another owner takes over', async () => {
  const events = { joined() {}, remoteUserJoined() {}, remoteUserLeft() {}, dataMessage() {},
    connectionState() {}, failure() {} };
  const adapter = new AgoraRtcAdapter(events, true);
  const service = sharedAgoraService;
  const originalDestroy = service.destroy;
  const seen = [];
  service.currentInitToken = 7;
  service.destroy = async token => { seen.push(token); };
  try {
    assert.equal(await adapter.init({ context: {} }, audioRequest), true);
    service.currentInitToken = 8;
    await adapter.release();
    assert.deepEqual(seen, [7]);
  } finally {
    service.destroy = originalDestroy;
    service.currentInitToken = 1;
  }
});
