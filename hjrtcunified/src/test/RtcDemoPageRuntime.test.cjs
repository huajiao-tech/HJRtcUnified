const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

function fixture(provider = 'z') {
  const calls = [], permissions = [];
  let listener;
  const session = {
    subscribe(value) { listener = value; return { dispose() {} }; },
    async prepare(request) { calls.push(['prepare', request]); return { ok: true }; },
    setRemoteStreams(streams) { calls.push(['streams', streams]); return { ok: true }; },
    async joinConfirmed(request) {
      calls.push(['join', request]); listener.onEvent({ type: 'joined', sessionId: 'test-session' });
      return { ok: true };
    },
    async release() { calls.push(['release']); },
    getState() { return 'joined'; }
  };
  const api = {
    RTC_AGORA: 'a', RTC_TRTC: 't', RTC_ZEGO: 'z', TRTC_LIVE: 'live',
    RtcClient: { createSession(options) { calls.push(['create', options]); return session; } },
    RtcEventCallbackListener: class { constructor(callback) { this.onEvent = callback; } },
    RtcVideoBinding: class {},
    CameraKitVideoInputHost: class { async waitUntilReady() {} async prepareForSurfaceDetach() {} }
  };
  const file = path.resolve(__dirname, '../../../examples/rtcdemo/src/main/ets/pages/RtcDemoPage.ets');
  const source = fs.readFileSync(file, 'utf8');
  // Exercise the page controller without ArkUI rendering or loading a native SDK.
  const build = source.indexOf('\n  build() {');
  assert.ok(build > 0);
  const controller = source.slice(0, build).replace(/^@(Entry|Component)\s*$/gm, '')
    .replace(/@State\s+/g, '').replace('struct RtcDemoPage', 'class RtcDemoPage') +
    '\n}\nexports.Page = RtcDemoPage;';
  const output = ts.transpileModule(controller, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  }, reportDiagnostics: true });
  assert.equal(output.diagnostics.filter(item => item.category === ts.DiagnosticCategory.Error).length, 0);
  const scope = { exports: {}, getContext: () => ({}), require(name) {
    if (name === '@hj-live/hjrtcunified') return api;
    if (name === '@kit.AbilityKit') return {};
    throw new Error(`Unexpected import: ${name}`);
  } };
  vm.runInNewContext(output.outputText, scope, { filename: file });
  const page = new scope.exports.Page();
  // Use synthetic credentials in assertions so failures cannot print developer tokens.
  Object.assign(page, { provider, userId: '1', appId: 'test-app', token: 'test-agora-token',
    sdkAppId: '123', userSig1: 'test-user-sig-1', userSig2: 'test-user-sig-2',
    zegoAppId: '123', zegoToken1: 'test-zego-token-1', zegoToken2: 'test-zego-token-2' });
  page.requestPermission = async permission => { permissions.push(permission); return true; };
  return { page, session, calls, permissions };
}

test('ZEGO Demo selects each test user token and publishing stream without carrying over edits', () => {
  const { page } = fixture();
  for (const id of ['1', '2']) {
    page.userId = id;
    const request = page.makeRequest();
    assert.equal(request.provider, 'z');
    assert.equal(request.userId, id);
    assert.equal(request.credential.appId, 123);
    assert.equal(request.credential.token, `test-zego-token-${id}`);
    assert.equal(request.publishStreamId, `test_stream_${id}`);
  }
  page.updateSelectedZegoToken('edited-token-2'); page.updateSelectedZegoPublishStreamId('edited_stream_2');
  page.userId = '1';
  assert.equal(page.selectedZegoToken(), 'test-zego-token-1');
  assert.equal(page.selectedZegoPublishStreamId(), 'test_stream_1');
  page.userId = '2';
  assert.equal(page.selectedZegoToken(), 'edited-token-2');
  assert.equal(page.selectedZegoPublishStreamId(), 'edited_stream_2');
});

test('ZEGO Demo optional settings default to discovery and other users need separate credentials', () => {
  const { page } = fixture();
  assert.equal(page.zegoRemoteUserId, ''); assert.equal(page.zegoRemoteStreamId, '');
  assert.equal(page.otherZegoToken, ''); assert.equal(page.otherZegoPublishStreamId, '');
  page.userId = 'custom_user';
  assert.equal(page.makeRequest(), undefined);
  page.updateSelectedZegoToken('custom-token'); page.updateSelectedZegoPublishStreamId('custom_stream');
  assert.equal(page.makeRequest().credential.token, 'custom-token');
  page.zegoRemoteUserId = 'peer';
  assert.equal(page.makeRequest(), undefined, 'a partial remote mapping must not be submitted');
});

test('ZEGO Demo applies the remote mapping before submitting login', async () => {
  const { page, calls, permissions } = fixture();
  page.zegoRemoteUserId = '2'; page.zegoRemoteStreamId = 'test_stream_2';
  await page.joinRoom();
  assert.deepEqual(calls.map(call => call[0]), ['create', 'prepare', 'streams', 'join']);
  assert.equal(calls[2][1][0].userId, '2'); assert.equal(calls[2][1][0].streamId, 'test_stream_2');
  assert.equal(page.remoteUserId, '2'); assert.equal(page.joined, true);
  assert.deepEqual(permissions, []);
  await page.releaseSession();
});

test('ZEGO Demo leaves discovery enabled when remote mapping is empty', async () => {
  const { page, calls } = fixture();
  await page.joinRoom();
  assert.deepEqual(calls.map(call => call[0]), ['create', 'prepare', 'join']);
  await page.releaseSession();
});

for (const provider of ['a', 't']) {
  test(`${provider} Demo keeps its direct join path and selected credentials`, async () => {
    const { page, calls } = fixture(provider);
    await page.joinRoom();
    assert.deepEqual(calls.map(call => call[0]), ['create', 'join']);
    const request = calls[1][1];
    assert.equal(request.provider, provider);
    assert.equal(provider === 'a' ? request.credential.token : request.credential.userSig,
      provider === 'a' ? 'test-agora-token' : 'test-user-sig-1');
    assert.equal(page.joined, true);
    await page.releaseSession();
  });
}

test('leaving Demo during microphone permission does not request camera or create a session afterward', async () => {
  const { page, calls, permissions } = fixture(); let grant;
  page.startWithMicrophone = true; page.startWithCamera = true;
  page.requestPermission = permission => {
    permissions.push(permission);
    return permissions.length === 1 ? new Promise(resolve => { grant = resolve; }) : Promise.resolve(true);
  };
  const joining = page.joinRoom(); page.aboutToDisappear(); grant(true); await joining;
  assert.deepEqual(permissions, ['ohos.permission.MICROPHONE']);
  assert.deepEqual(calls, []);
});
