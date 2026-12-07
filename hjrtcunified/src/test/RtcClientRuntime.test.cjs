const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

const file = path.resolve(__dirname, '../main/ets/api/RtcSession.ets');
const instances = [];
let configureNext;
class MockAdapter {
  constructor(events) {
    this.events = events; this.destroyed = false; this.joinCalls = 0; instances.push(this);
    if (configureNext) { configureNext(this); configureNext = undefined; }
  }
  validate(request, options) {
    if (request.provider === 'a' && (!/^\d+$/.test(request.userId) || Number(request.userId) <= 0)) return { code: 'invalid-request' };
    return undefined;
  }
  matchesPrepared() { return true; }
  isValidUserId(userId) { return !!userId; }
  async init() { if (this.initGate) await this.initGate.promise; return this.initResult !== false; }
  join() { this.joinCalls++; return this.joinResult !== false; }
  async release() { this.releaseCalls = (this.releaseCalls || 0) + 1; if (this.releaseError) throw this.releaseError; if (this.releaseGate) await this.releaseGate.promise; this.destroyed = true; }
  supports() { return true; }
  setRole() { return this.controlResult || { ok: true }; }
  setLocalAudioEnabled() { return this.controlResult || { ok: true }; }
  setLocalVideoEnabled() { return this.controlResult || { ok: true }; }
  setRemoteAudioPlaybackMuted() { return this.controlResult || { ok: true }; }
  bindRemoteVideo() { return true; }
  bindLocalVideo() { return true; }
  videoLibraryName() { return 'agora'; }
  localVideoRenderMode() { return 'frame'; }
  subscribeSpectrum() { return () => {}; }
  spectrumNow() { return 100; }
}
const result = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  reportDiagnostics: true
});
assert.equal(result.diagnostics.filter(item => item.category === ts.DiagnosticCategory.Error).length, 0);
const timers = new Map();
let nextTimer = 0;
const scope = {
  exports: {},
  setTimeout(callback) { const id = ++nextTimer; timers.set(id, callback); return id; },
  clearTimeout(id) { timers.delete(id); },
  require(name) {
    if (name === '../provider/RtcProviderFactory') return {
      RtcProviderFactory: { create: (provider, events) => ['a', 'test-provider'].includes(provider)
        ? { adapter: new MockAdapter(events) }
        : { error: provider === 't' ? 'sdk-not-installed' : 'unsupported-provider' } }
    };
    if (name === '../provider/RtcProviderAdapter') return {};
    if (name === './RtcTypes') return { RTC_AGORA: 'a', RTC_TRTC: 't', RTC_ZEGO: 'z',
      TRTC_LIVE: 'live', TRTC_VOICE_CHAT_ROOM: 'voice-chat-room',
      RtcEventCallbackListener: class {
      constructor(callback) { this.callback = callback; }
      onEvent(event) { this.callback(event); }
    } };
    throw new Error(`Unmocked import: ${name}`);
  }
};
vm.runInNewContext(result.outputText, scope, { filename: file });
const clientFile = path.resolve(__dirname, '../main/ets/api/RtcClient.ets');
const clientSource = ts.transpileModule(fs.readFileSync(clientFile, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
const clientScope = { exports: {}, require(name) {
  if (name === './RtcSession') return scope.exports;
  if (name === './RtcTypes') return {};
  throw new Error(`Unmocked client import: ${name}`);
} };
vm.runInNewContext(clientSource, clientScope, { filename: clientFile });
const { RtcClient } = clientScope.exports;
const request = { provider: 'a', credential: { provider: 'a', appId: 'app', token: 'secret' },
  channelId: 'room', userId: '123',
  role: 'audience', mediaMode: 'audio', localAudioEnabled: false, localVideoEnabled: false };

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((done, fail) => { resolve = done; reject = fail; });
  return { promise, resolve, reject };
}

for (const operation of ['prepare', 'submitJoin']) {
  for (const cancel of ['leave', 'release']) {
    test(`${cancel} cancels a ${operation} waiting for previous cleanup`, async () => {
      const session = RtcClient.createSession({ context: {} });
      await session.submitJoin(request);
      const oldAdapter = instances.at(-1);
      const gate = deferred();
      oldAdapter.releaseGate = gate;
      const leaving = session.leave();
      const queued = session[operation](request);
      const cancelled = session[cancel]();
      gate.resolve();
      await Promise.all([leaving, cancelled]);
      const result = await queued;
      try {
        assert.equal(operation === 'submitJoin' ? result.submitted : result.ok, false);
        assert.equal(instances.at(-1), oldAdapter, 'cancelled request must not create another adapter');
        assert.equal(oldAdapter.releaseCalls, 1);
        assert.equal(session.getState(), cancel === 'release' ? 'released' : 'idle');
        if (cancel === 'leave') assert.equal((await session.submitJoin(request)).submitted, true);
      } finally {
        await session.release();
      }
    });
  }
}

test('common session accepts a provider-defined string UID without a surface host', async () => {
  const session = RtcClient.createSession({ context: {} });
  const alternate = { ...request, provider: 'test-provider', credential: { provider: 'test-provider' },
    userId: 'alice@example', mediaMode: 'video', localVideoEnabled: true };
  assert.equal((await session.submitJoin(alternate)).submitted, true);
  instances.at(-1).events.joined();
  assert.equal(session.getState(), 'joined');
  await session.release();
  assert.equal(session.getState(), 'released');
});

test('provider-initiated exit cleans the session and emits left', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  session.subscribe({ onEvent: event => seen.push(event.type) });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.events.joined();
  adapter.events.left();
  await session.leave();
  assert.equal(session.getState(), 'idle');
  assert.equal(adapter.releaseCalls, 1);
  assert.deepEqual(seen, ['joined', 'left']);
  await session.release();
});

test('local video frame subscription only receives joined current-session frames', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  const subscription = session.subscribeLocalVideoFrames((data, width, height) => {
    seen.push([data, width, height]);
  });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  const pixels = new ArrayBuffer(6);
  adapter.events.localVideoFrame(pixels, 2, 2);
  assert.equal(seen.length, 0);
  adapter.events.joined();
  assert.equal(session.localVideoRenderMode(), 'frame');
  adapter.events.localVideoFrame(pixels, 2, 2);
  assert.deepEqual(seen, [[pixels, 2, 2]]);
  subscription.dispose();
  adapter.events.localVideoFrame(pixels, 2, 2);
  assert.equal(seen.length, 1);
  await session.release();
  adapter.events.localVideoFrame(pixels, 2, 2);
  assert.equal(seen.length, 1);
});

test('spectrum callbacks cannot escape into the SDK or outlive their subscription', async () => {
  const session = RtcClient.createSession({ context: {} });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.events.joined();
  const callbacks = [];
  const stops = [];
  adapter.subscribeSpectrum = (_owner, _userId, callback) => {
    callbacks.push(callback);
    return () => stops.push(callback);
  };
  const first = session.subscribeSpectrum('123', () => { throw new Error('host rendering failed'); });
  assert.doesNotThrow(() => callbacks[0]([1], 1));
  const seen = [];
  const second = session.subscribeSpectrum('123', (bands, at) => seen.push([bands, at]));
  assert.equal(stops.length, 1);
  callbacks[0]([2], 2);
  assert.equal(seen.length, 0);
  callbacks[1]([3], 3);
  assert.deepEqual(seen, [[[3], 3]]);
  first.dispose();
  assert.equal(stops.length, 1, 'disposing an old handle must keep the new subscription');
  await session.leave();
  callbacks[1]([4], 4);
  assert.equal(seen.length, 1);
  assert.equal(stops.length, 2);
  second.dispose();
  await session.release();
});

test('a failed spectrum stop remains retryable during session release', async () => {
  const session = RtcClient.createSession({ context: {} });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.events.joined();
  let stopCalls = 0;
  adapter.subscribeSpectrum = () => () => {
    stopCalls++;
    if (stopCalls === 1) throw new Error('stop failed');
  };
  session.subscribeSpectrum('123', () => {});
  await assert.rejects(session.release(), /stop failed/);
  assert.equal(session.getState(), 'failed');
  await session.release();
  assert.equal(stopCalls, 2);
  assert.equal(adapter.destroyed, true);
  assert.equal(session.getState(), 'released');
});

test('release during prepare suppresses late initialization and prevents reuse', async () => {
  const init = deferred();
  configureNext = adapter => { adapter.initGate = init; };
  const session = RtcClient.createSession({ context: {} });
  const prepared = session.prepare(request);
  await Promise.resolve(); // Allow the selected adapter's asynchronous import to complete.
  const adapter = instances.at(-1);
  adapter.releaseGate = init;
  const releasing = session.release();
  init.resolve();
  assert.equal((await prepared).ok, false);
  await releasing;
  adapter.events.joined();
  assert.equal(session.getState(), 'released');
  assert.equal((await session.submitJoin(request)).submitted, false);
  assert.equal(adapter.releaseCalls, 1);
});

test('failed destroy keeps engine ownership and can be explicitly retried', async () => {
  const first = RtcClient.createSession({ context: {} });
  const second = RtcClient.createSession({ context: {} });
  await first.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.releaseError = new Error('native destroy failed');
  await assert.rejects(first.release(), /destroy failed/);
  assert.equal(first.getState(), 'failed');
  assert.equal((await second.submitJoin(request)).error.code, 'busy');
  assert.equal((await first.submitJoin(request)).error.code, 'busy');
  adapter.releaseError = undefined;
  await first.release();
  assert.equal(first.getState(), 'released');
  assert.equal((await second.submitJoin(request)).submitted, true);
  await second.release();
});

test('join failure starts one cleanup, blocks other sessions, and allows retry after cleanup', async () => {
  const session = RtcClient.createSession({ context: {} });
  const other = RtcClient.createSession({ context: {} });
  const seen = [];
  session.subscribe({ onEvent: event => seen.push(event.type) });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  const gate = deferred();
  adapter.releaseGate = gate;
  adapter.events.failure('connection-failed');
  adapter.events.failure('connection-failed');
  const retry = session.submitJoin(request);
  assert.equal(session.getState(), 'leaving');
  assert.equal((await other.submitJoin(request)).error.code, 'busy');
  gate.resolve();
  assert.equal((await retry).submitted, true);
  adapter.events.joined();
  assert.deepEqual(seen, ['join-failed']);
  assert.equal(adapter.releaseCalls, 1);
  await session.release();
  await other.release();
});

test('join failure stops an async video producer before adapter release', async () => {
  const gate = deferred();
  const calls = [];
  const host = { async prepareForSurfaceDetach() {
    calls.push('stop-start');
    await gate.promise;
    calls.push('stop-done');
  } };
  configureNext = adapter => {
    adapter.release = async () => {
      calls.push('release');
      assert.equal(calls.includes('stop-done'), true);
      adapter.destroyed = true;
    };
  };
  const session = RtcClient.createSession({ context: {}, videoInputHost: host });
  assert.equal((await session.submitJoin(request)).submitted, true);
  instances.at(-1).events.failure('join-failed');
  const closing = session.release();
  await Promise.resolve();
  assert.equal(calls.includes('release'), false);
  gate.resolve();
  await closing;
  assert.deepEqual(calls, ['stop-start', 'stop-done', 'release']);
});

test('a failed async video stop keeps the session available for release retry', async () => {
  let stops = 0;
  const host = { async prepareForSurfaceDetach() {
    stops++;
    if (stops === 1) throw new Error('camera close failed');
  } };
  const session = RtcClient.createSession({ context: {}, videoInputHost: host });
  assert.equal((await session.submitJoin(request)).submitted, true);
  const adapter = instances.at(-1);
  await assert.rejects(session.release());
  assert.equal(session.getState(), 'failed');
  assert.equal(adapter.releaseCalls || 0, 0);
  await session.release();
  assert.equal(stops, 2);
  assert.equal(adapter.releaseCalls, 1);
  assert.equal(session.getState(), 'released');
});

test('synchronous join failure and immediate host release do not double-destroy', async () => {
  configureNext = adapter => { adapter.join = () => { adapter.events.failure('join-failed'); return false; }; };
  const session = RtcClient.createSession({ context: {} });
  let closing;
  session.subscribe({ onEvent: event => { if (event.type === 'join-failed') closing = session.release(); } });
  assert.equal((await session.submitJoin(request)).submitted, false);
  const adapter = instances.at(-1);
  await closing;
  assert.equal(adapter.releaseCalls, 1);
  assert.equal(session.getState(), 'released');
});

test('a rejected old init cannot clean up the next attempt', async () => {
  const init = deferred();
  configureNext = adapter => { adapter.initGate = init; };
  const session = RtcClient.createSession({ context: {} });
  const preparing = session.prepare(request);
  await Promise.resolve();
  await session.leave();
  assert.equal((await session.submitJoin(request)).submitted, true);
  const current = instances.at(-1);
  init.reject(new Error('old init'));
  assert.equal((await preparing).ok, false);
  assert.equal(current.destroyed, false);
  current.events.joined();
  assert.equal(session.getState(), 'joined');
  await session.release();
});

test('SDK control failures and exceptions reach callers', async () => {
  const session = RtcClient.createSession({ context: {} });
  const roleEvents = [];
  const roleErrors = [];
  session.subscribe({ onEvent: event => {
    if (event.type === 'role-changed') roleEvents.push(event.role);
    if (event.type === 'error' && event.error.code === 'role-change-failed') roleErrors.push(event.role);
  } });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.events.joined();
  adapter.setRole = (role, privateMapKey) => {
    assert.equal(role, 'broadcaster');
    assert.equal(privateMapKey, 'role-key');
    return { ok: true };
  };
  assert.equal(session.setRole('broadcaster', 'role-key').ok, true);
  adapter.events.roleChanged('broadcaster');
  assert.deepEqual(roleEvents, ['broadcaster']);
  adapter.events.failure('role-change-failed', 'audience');
  assert.deepEqual(roleErrors, ['audience']);
  adapter.controlResult = { ok: false, error: { code: 'operation-failed' } };
  adapter.setRole = MockAdapter.prototype.setRole;
  assert.equal(session.setRole('broadcaster').error.code, 'operation-failed');
  assert.equal(session.setLocalAudioEnabled(true).ok, false);
  assert.equal(session.setRemoteAudioPlaybackMuted(true).ok, false);
  adapter.setLocalVideoEnabled = () => { throw new Error('native'); };
  assert.equal(session.setLocalVideoEnabled(true).error.code, 'operation-failed');
  await session.release();
});

test('render rejection is returned and reported to the host event listener', async () => {
  const session = RtcClient.createSession({ context: {} });
  const errors = [];
  session.subscribe({ onEvent: event => { if (event.type === 'error') errors.push(event.error.code); } });
  await session.submitJoin(request);
  const adapter = instances.at(-1);
  adapter.events.joined();
  adapter.bindRemoteVideo = () => false;
  assert.equal(session.bindRemoteVideo('view', '123').error.code, 'render-failed');
  assert.deepEqual(errors, ['render-failed']);
  await session.release();
});

test('reports missing SDK, unknown provider, and malformed UID before engine ownership', async () => {
  const session = RtcClient.createSession({ context: {} });
  const trtcRequest = { ...request, provider: 't',
    credential: { provider: 't', sdkAppId: 1400000000, userSig: 'sig', scene: 'live' } };
  assert.equal((await session.submitJoin(trtcRequest)).error.code, 'sdk-not-installed');
  assert.equal((await session.submitJoin({ ...request, provider: 'other', credential: { provider: 'other' } })).error.code,
    'unsupported-provider');
  assert.equal((await session.submitJoin({ ...request, userId: 'abc' })).error.code, 'invalid-request');
  await session.release();
});

test('dynamic malformed join fields return invalid-request without throwing', async () => {
  const session = RtcClient.createSession({ context: {} });
  const before = instances.length;
  const trtc = { ...request, provider: 't',
    credential: { provider: 't', sdkAppId: 1400000000, userSig: 'sig', scene: 'live' } };
  for (const malformed of [undefined, { ...request, provider: null },
    { ...request, channelId: 123 }, { ...request, userId: undefined },
    { ...request, credential: 7 },
    { ...request, credential: { provider: 'a', appId: 12, token: 'token' } },
    { ...request, credential: { provider: 'a', appId: 'app', token: 12 } },
    { ...trtc, credential: { ...trtc.credential, userSig: 12 } },
    { ...trtc, credential: { ...trtc.credential, sdkAppId: '1400000000' } },
    { ...trtc, credential: { ...trtc.credential, scene: 'invalid' } },
    { ...trtc, credential: { ...trtc.credential, privateMapKey: 12 } },
    { ...request, localAudioEnabled: 'false' },
    { ...request, remoteAudioPlaybackMuted: 1 },
    { ...request, videoProfile: null }]) {
    assert.equal((await session.prepare(malformed)).error.code, 'invalid-request');
    assert.equal((await session.submitJoin(malformed)).error.code, 'invalid-request');
  }
  assert.equal((await session.joinConfirmed({ ...trtc,
    credential: { ...trtc.credential, userSig: 12 } })).error.code, 'invalid-request');
  assert.equal(instances.length, before, 'invalid dynamic values must not create an SDK adapter');
  await session.release();
});

test('submission is distinct from join callback; dispose suppresses later events', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  const subscription = session.subscribe({ onEvent: event => seen.push(event.type) });
  const submitted = await session.submitJoin(request);
  assert.equal(submitted.submitted, true);
  assert.equal(seen.length, 0);
  const adapter = instances.at(-1);
  adapter.events.joined();
  assert.deepEqual(seen, ['joined']);
  subscription.dispose();
  adapter.events.remoteUserJoined('456');
  assert.deepEqual(seen, ['joined']);
  await session.release();
  assert.equal(adapter.destroyed, true);
});

test('remote camera availability reaches subscribers and stale callbacks are ignored', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  session.subscribe({ onEvent: event => {
    if (event.type === 'remote-video-available') seen.push([event.userId, event.available]);
  } });
  assert.equal((await session.submitJoin(request)).submitted, true);
  const adapter = instances.at(-1);
  adapter.events.joined();
  adapter.events.remoteVideoAvailable('456', false);
  adapter.events.remoteVideoAvailable('456', true);
  assert.deepEqual(seen, [['456', false], ['456', true]]);
  await session.leave();
  adapter.events.remoteVideoAvailable('456', false);
  assert.equal(seen.length, 2);
  await session.release();
});

test('video session can initialize before preview and submit join afterward', async () => {
  const session = RtcClient.createSession({ context: {}, videoInputHost: {} });
  const video = { ...request, mediaMode: 'video', localVideoEnabled: true };
  assert.equal((await session.prepare(video)).ok, true);
  const adapter = instances.at(-1);
  assert.equal(adapter.joinCalls, 0);
  assert.equal((await session.submitJoin(video)).submitted, true);
  assert.equal(adapter.joinCalls, 1);
  adapter.events.joined();
  assert.equal(session.currentChannelId(), 'room');
  await session.leave();
  assert.equal(session.currentChannelId(), '');
  await session.release();
});

test('one active public session, then release permits another', async () => {
  const first = RtcClient.createSession({ context: {} });
  const second = RtcClient.createSession({ context: {} });
  assert.equal((await first.submitJoin(request)).submitted, true);
  assert.equal((await second.submitJoin(request)).error.code, 'busy');
  await first.release();
  assert.equal((await second.submitJoin(request)).submitted, true);
  await second.release();
});

test('release waits for an in-flight leave before another session claims the engine', async () => {
  const first = RtcClient.createSession({ context: {} });
  const second = RtcClient.createSession({ context: {} });
  assert.equal((await first.submitJoin(request)).submitted, true);
  const adapter = instances.at(-1);
  adapter.releaseGate = deferred();
  const leaving = first.leave();
  const releasing = first.release();
  assert.equal((await second.submitJoin(request)).error.code, 'busy');
  adapter.releaseGate.resolve();
  await Promise.all([leaving, releasing]);
  assert.equal(adapter.destroyed, true);
  assert.equal((await second.submitJoin(request)).submitted, true);
  await second.release();
});

test('same session waits for the old channel to leave before preparing the next channel', async () => {
  const session = RtcClient.createSession({ context: {} });
  assert.equal((await session.submitJoin(request)).submitted, true);
  const oldAdapter = instances.at(-1);
  oldAdapter.releaseGate = deferred();
  const leaving = session.leave();
  const next = session.prepare({ ...request, channelId: 'next' });
  assert.equal(instances.at(-1), oldAdapter);
  oldAdapter.releaseGate.resolve();
  await leaving;
  assert.equal((await next).ok, true);
  assert.notEqual(instances.at(-1), oldAdapter);
  await session.release();
});

test('connection failure ends pending join and late success cannot revive it', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  session.subscribe({ onEvent: event => seen.push(event.type === 'connection-state'
    ? `${event.type}:${event.state}` : event.type) });
  assert.equal((await session.submitJoin(request)).submitted, true);
  const adapter = instances.at(-1);
  adapter.events.connectionState('failed');
  adapter.events.failure('connection-failed');
  adapter.events.joined();
  assert.deepEqual(seen, ['connection-state:failed', 'join-failed']);
  assert.equal(session.setLocalAudioEnabled(true).ok, false);
  await session.leave();
  assert.equal(adapter.destroyed, true);
  await session.release();
});

test('a join without SDK callback times out and cannot be controlled as joined', async () => {
  const session = RtcClient.createSession({ context: {} });
  const seen = [];
  session.subscribe({ onEvent: event => seen.push(event.type) });
  assert.equal((await session.submitJoin(request)).submitted, true);
  assert.equal(timers.size, 1);
  const callback = timers.values().next().value;
  callback();
  assert.deepEqual(seen, ['join-failed']);
  assert.equal(session.setRole('broadcaster').ok, false);
  await session.release();
  assert.equal(timers.size, 0);
});

test('joinConfirmed waits for joined rather than accepting submission', async () => {
  const session = RtcClient.createSession({ context: {} });
  const joining = session.joinConfirmed(request);
  for (let i = 0; i < 20 && session.getState() !== 'joining'; i++) await Promise.resolve();
  assert.equal(session.getState(), 'joining');
  const adapter = instances.at(-1);
  let settled = false;
  joining.then(() => { settled = true; });
  await Promise.resolve();
  assert.equal(settled, false);
  adapter.events.joined();
  assert.equal((await joining).ok, true);
  await session.release();
});

test('joinConfirmed catches a synchronous joined callback and a synchronous failure', async () => {
  const joinedSession = RtcClient.createSession({ context: {} });
  configureNext = adapter => { adapter.join = () => { adapter.events.joined(); return true; }; };
  assert.equal((await joinedSession.joinConfirmed(request)).ok, true);
  await joinedSession.release();

  const failedSession = RtcClient.createSession({ context: {} });
  configureNext = adapter => { adapter.join = () => { adapter.events.failure('join-failed'); return true; }; };
  assert.equal((await failedSession.joinConfirmed(request)).error.code, 'join-failed');
  await failedSession.release();
});

test('joinConfirmed reports an asynchronous failure and the existing join timeout', async () => {
  const rejected = RtcClient.createSession({ context: {} });
  const pendingFailure = rejected.joinConfirmed(request);
  for (let i = 0; i < 20 && rejected.getState() !== 'joining'; i++) await Promise.resolve();
  instances.at(-1).events.failure('join-failed');
  assert.equal((await pendingFailure).error.code, 'join-failed');
  await rejected.release();

  const timedOut = RtcClient.createSession({ context: {} });
  const pendingTimeout = timedOut.joinConfirmed(request);
  for (let i = 0; i < 20 && timedOut.getState() !== 'joining'; i++) await Promise.resolve();
  const callback = timers.values().next().value;
  callback();
  assert.equal((await pendingTimeout).error.code, 'connection-failed');
  await timedOut.release();
});

test('joinConfirmed settles when leaving during preparation or joining', async () => {
  const preparing = RtcClient.createSession({ context: {} });
  const gate = deferred();
  configureNext = adapter => { adapter.initGate = gate; };
  const pendingPrepare = preparing.joinConfirmed(request);
  await Promise.resolve();
  const leaving = preparing.leave();
  assert.equal((await pendingPrepare).error.code, 'busy');
  gate.resolve();
  await leaving;
  await preparing.release();

  const joining = RtcClient.createSession({ context: {} });
  const pendingJoin = joining.joinConfirmed(request);
  for (let i = 0; i < 20 && joining.getState() !== 'joining'; i++) await Promise.resolve();
  assert.equal(joining.getState(), 'joining');
  const oldAdapter = instances.at(-1);
  const releasing = joining.release();
  assert.equal((await pendingJoin).error.code, 'busy');
  await releasing;
  oldAdapter.events.joined();
  assert.equal(joining.getState(), 'released');
});

test('joinConfirmed reports missing SDK and rejects a second waiter', async () => {
  const missing = RtcClient.createSession({ context: {} });
  assert.equal((await missing.joinConfirmed({ ...request, provider: 't',
    credential: { provider: 't', sdkAppId: 1400000000, userSig: 'sig', scene: 'live' } })).error.code,
    'sdk-not-installed');
  await missing.release();

  const session = RtcClient.createSession({ context: {} });
  const first = session.joinConfirmed(request);
  assert.equal((await session.joinConfirmed(request)).error.code, 'busy');
  await session.leave();
  assert.equal((await first).error.code, 'busy');
  await session.release();
});

test('audio level subscribers receive samples independently and dispose only their own registration', async () => {
  const observers = new Map(), first = [], second = [];
  configureNext = adapter => { adapter.subscribeAudioLevels = (owner, callback) => {
    observers.set(owner, callback);
    return () => { if (observers.get(owner) === callback) observers.delete(owner); };
  }; };
  const session = RtcClient.createSession({ context: {} });
  await session.prepare(request);
  const a = session.subscribeAudioLevels(sample => first.push(sample));
  const b = session.subscribeAudioLevels(sample => second.push(sample));
  const sample = { channelId: 'room', sampledAtEpochMs: 123, levels: [{ userId: '456', level: 60 }] };
  const notify = () => { for (const callback of observers.values()) callback(sample); };
  notify(); assert.equal(first.length + second.length, 0, 'preparing subscriptions do not deliver before joined');
  await session.submitJoin(request); instances.at(-1).events.joined();
  notify(); assert.equal(first.length, 1); assert.equal(second.length, 1);
  a.dispose(); notify(); assert.equal(first.length, 1); assert.equal(second.length, 2);
  const late = [...observers.values()];
  await session.leave();
  for (const callback of late) callback(sample);
  assert.equal(second.length, 2); assert.equal(observers.size, 0);
  b.dispose(); await session.release();
});

test('leaving stops every audio level subscription even when each stop removes itself', async () => {
  let stops = 0;
  configureNext = adapter => { adapter.subscribeAudioLevels = () => () => { stops++; }; };
  const session = RtcClient.createSession({ context: {} });
  try {
    await session.prepare(request);
    const handles = Array.from({ length: 3 }, () => session.subscribeAudioLevels(() => {}));
    await session.leave(); assert.equal(stops, 3);
    handles.forEach(handle => handle.dispose()); assert.equal(stops, 3);
  } finally { await session.release(); }
});

for (const kind of ['levels', 'spectrum']) {
  test(`${kind} handle can retry a failed dispose without losing callback ownership`, async () => {
    const session = RtcClient.createSession({ context: {} });
    try {
      await session.submitJoin(request); const adapter = instances.at(-1); adapter.events.joined();
      let stopCalls = 0, emit, delivered = 0;
      const subscribe = (...args) => { emit = args.at(-1); return () => {
        if (++stopCalls === 1) throw new Error('stop rejected');
      }; };
      adapter.subscribeAudioLevels = subscribe; adapter.subscribeSpectrum = subscribe;
      const handle = kind === 'levels' ? session.subscribeAudioLevels(() => delivered++) :
        session.subscribeSpectrum('123', () => delivered++);
      assert.throws(() => handle.dispose(), /stop rejected/);
      if (kind === 'levels') emit({ channelId: 'room', levels: [], sampledAtEpochMs: 1 }); else emit([1], 1);
      assert.equal(delivered, 1);
      handle.dispose(); handle.dispose(); assert.equal(stopCalls, 2);
    } finally { await session.release(); }
  });

  test(`${kind} dispose remains retryable when a synchronous SDK event disposes the same handle`, async () => {
    const session = RtcClient.createSession({ context: {} });
    try {
      await session.submitJoin(request); const adapter = instances.at(-1); adapter.events.joined();
      let handle, stopCalls = 0;
      const subscribe = () => () => {
        if (++stopCalls === 1) { handle.dispose(); throw new Error('stop rejected after callback'); }
      };
      adapter.subscribeAudioLevels = subscribe; adapter.subscribeSpectrum = subscribe;
      handle = kind === 'levels' ? session.subscribeAudioLevels(() => {}) : session.subscribeSpectrum('123', () => {});
      assert.throws(() => handle.dispose(), /stop rejected after callback/);
      assert.equal(stopCalls, 1, 'a synchronous event must not enter the SDK stop twice');
      handle.dispose(); assert.equal(stopCalls, 2);
      handle.dispose(); assert.equal(stopCalls, 2);
    } finally { await session.release(); }
  });

  for (const nonError of [false, true]) {
    test(`${kind} cancellation preserves Error objects and normalizes non-Error failures (${nonError})`, async () => {
      const session = RtcClient.createSession({ context: {} });
      try {
        await session.submitJoin(request); const adapter = instances.at(-1); adapter.events.joined();
        // Construct the Error in the same VM realm as the production session code.
        const failure = nonError ? 'native cancellation failed' :
          vm.runInContext('new Error("native cancellation failed")', vm.createContext(scope));
        if (!nonError) failure.marker = 42;
        let stopCalls = 0;
        const subscribe = () => () => { if (++stopCalls === 1) throw failure; };
        adapter.subscribeAudioLevels = subscribe; adapter.subscribeSpectrum = subscribe;
        const handle = kind === 'levels' ? session.subscribeAudioLevels(() => {}) : session.subscribeSpectrum('123', () => {});
        assert.throws(() => handle.dispose(), error => {
          if (!nonError) return error === failure && error.marker === 42;
          return Object.prototype.toString.call(error) === '[object Error]' && error.message === failure;
        });
        handle.dispose(); assert.equal(stopCalls, 2);
      } finally { await session.release(); }
    });
  }
}

test('RTC exception paths satisfy the SDK ArkTS limited-throw rule without building the project',
  { skip: !ts.ArkTSLinter_1_1 ? 'Requires the HarmonyOS SDK TypeScript checker' : false }, () => {
    const root = path.resolve(__dirname, '../main/ets');
    const files = ['api/RtcSession', 'provider/agora/AgoraService', 'provider/trtc/TrtcRtcAdapter',
      'provider/zego/ZegoRtcAdapter'].map(name => path.join(root, name + '.ets'));
    const control = path.resolve(__dirname, 'RtcUnsafeThrowControl.ets');
    const controlSource = 'export function unsafe(): void { try { throw new Error("test"); } ' +
      'catch (error) { throw error; } }';
    const options = { noEmit: true, strict: true, skipLibCheck: true, allowNonTsExtensions: true,
      target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS };
    const host = ts.createCompilerHost(options);
    const read = host.getSourceFile.bind(host), exists = host.fileExists.bind(host);
    host.fileExists = file => path.resolve(file) === control || exists(file);
    host.getSourceFile = (file, ...args) => {
      const source = path.resolve(file) === control ? ts.createSourceFile(file, controlSource, args[0]) : read(file, ...args);
      if (source) source.version = '1';
      return source;
    };
    const builder = ts.createEmitAndSemanticDiagnosticsBuilderProgram([...files, control], options, host);
    // This checks the reported throw rule only; it does not replace project compilation or SDK resolution.
    const diagnostics = ts.ArkTSLinter_1_1.runArkTSLinter(builder, undefined, undefined, '1.1')
      .filter(item => ts.flattenDiagnosticMessageText(item.messageText, ' ').includes('arkts-limited-throw'));
    assert.equal(diagnostics.filter(item => path.resolve(item.file.fileName) === control).length, 1,
      'The negative control must reproduce the ArkTS error');
    const failures = diagnostics.filter(item => path.resolve(item.file.fileName) !== control)
      .map(item => path.relative(root, item.file.fileName) + ':' + (item.file.getLineAndCharacterOfPosition(item.start).line + 1));
    assert.deepEqual(failures, []);
  });
