const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

// Exercise lifecycle methods only. ArkUI rendering/decorators still require DevEco + device validation.
function component(kind, mode = 'sdk') {
  const file = path.resolve(__dirname, '../main/ets/api/RtcVideoComponents.ets');
  const source = fs.readFileSync(file, 'utf8');
  const start = source.indexOf(`export struct Rtc${kind}Video`);
  const end = source.indexOf('  build() {', start);
  const body = source.slice(start, end).replace('export struct', 'export class')
    .replace(/@Prop\s*/g, '').replace(/@Watch\('[^']+'\)\s*/g, '').replace(/@State\s*/g, '') + '\n}';
  const pixelMaps = [];
  const scope = { exports: {}, RtcVideoBinding: class {},
    image: { PixelMapFormat: { RGBA_8888: 3 }, async createPixelMap(buffer, options) {
      const pixelMap = { buffer, options, released: false, async release() { this.released = true; } };
      pixelMaps.push(pixelMap);
      return pixelMap;
    } },
    RtcEventCallbackListener: class { constructor(onEvent) { this.onEvent = onEvent; } } };
  vm.runInNewContext(ts.transpileModule(body, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  } }).outputText, scope);
  const instance = new scope.exports[`Rtc${kind}Video`]();
  const calls = [];
  let listener, frameListener, joined = false, libraryName = 'agora', renderMode = mode;
  const session = {
    videoLibraryName: () => libraryName,
    localVideoRenderMode: () => renderMode,
    getState: () => joined ? 'joined' : 'joining',
    subscribe(value) { listener = value; return { dispose() { calls.push(['dispose']); } }; },
    subscribeLocalVideoFrames(callback) { frameListener = callback;
      return { dispose() { calls.push(['frameDispose']); } }; },
    bindRemoteVideo(view, user) { if (joined) calls.push(['bind', view, user]); return { ok: joined }; },
    unbindRemoteVideo(view, user) { calls.push(['unbind', view, user]); return { ok: true }; },
    bindLocalVideo(view) { if (joined) calls.push(['bind', view]); return { ok: joined }; },
    unbindLocalVideo(view) { calls.push(['unbind', view]); return { ok: true }; }
  };
  instance.binding = { getSession: () => session };
  instance.viewId = 'view'; instance.userId = '100';
  instance.aboutToAppear();
  return { instance, calls, pixelMaps,
    setRenderer(nextLibraryName, nextMode = renderMode) { libraryName = nextLibraryName; renderMode = nextMode; },
    join() { joined = true; listener.onEvent({ type: 'joined' }); },
    frame(data, width, height) { frameListener(data, width, height);
      return new Promise(resolve => setImmediate(resolve)); },
    leave() { joined = false; listener.onEvent({ type: 'left' }); } };
}

test('remote component binds after joined, rebinds a changed user, and detaches on disappear', () => {
  const { instance, calls, join } = component('Remote');
  instance.windowLoaded(instance.windowKey());
  assert.deepEqual(calls, []);
  join();
  instance.userId = '200'; instance.targetChanged();
  instance.aboutToDisappear();
  assert.deepEqual(calls, [['bind', 'view', '100'], ['unbind', 'view', '100'],
    ['bind', 'view', '200'], ['dispose'], ['unbind', 'view', '200']]);
});

test('changing view waits for the replacement XComponent before rebinding', () => {
  const { instance, calls, join } = component('Remote');
  instance.windowLoaded(instance.windowKey()); join();
  instance.viewId = 'next'; instance.targetChanged();
  assert.equal(calls.at(-1)[0], 'unbind');
  instance.windowLoaded(instance.windowKey());
  assert.deepEqual(calls.at(-1), ['bind', 'next', '100']);
});

test('local component can join before onLoad and cleanly detach', () => {
  const { instance, calls, join } = component('Local');
  join();
  assert.deepEqual(calls, []);
  instance.windowLoaded(instance.windowKey());
  instance.aboutToDisappear();
  assert.deepEqual(calls, [['bind', 'view'], ['dispose'], ['frameDispose'], ['unbind', 'view']]);
});

test('TRTC local component binds without XComponent and renders the same I420 frame as NV12', async () => {
  const { instance, calls, pixelMaps, join, frame, leave } = component('Local', 'frame');
  join();
  assert.deepEqual(calls, [['bind', 'view']]);
  const i420 = Uint8Array.from([1, 2, 3, 4, 5, 6]); // 2x2: Y x4, U, V
  await frame(i420.buffer, 2, 2);
  assert.deepEqual(Array.from(new Uint8Array(pixelMaps[0].buffer)), [1, 2, 3, 4, 5, 6]);
  assert.equal(instance.framePixelMap, pixelMaps[0]);
  leave();
  assert.equal(instance.framePixelMap, undefined);
  assert.equal(pixelMaps[0].released, true);
  instance.aboutToDisappear();
  assert.deepEqual(calls.slice(-2), [['dispose'], ['frameDispose']]);
});

test('TRTC local component ignores invalid frames and stale async frames after unbind', async () => {
  const { instance, pixelMaps, join, frame } = component('Local', 'frame');
  join();
  await frame(new ArrayBuffer(5), 2, 2);
  await frame(new ArrayBuffer(6), 3, 2);
  assert.equal(pixelMaps.length, 0);
  const pending = frame(new ArrayBuffer(6), 2, 2);
  instance.aboutToDisappear();
  await pending;
  assert.equal(instance.framePixelMap, undefined);
  assert.equal(pixelMaps[0].released, true);
});

test('remote view waits for a new provider window and ignores the old destroy callback', () => {
  const { instance, calls, join, leave, setRenderer } = component('Remote');
  const oldWindowKey = instance.windowKey();
  instance.windowLoaded(oldWindowKey);
  join();
  leave();
  setRenderer('liteavsdk');
  join();
  assert.deepEqual(calls, [['bind', 'view', '100']]);
  instance.windowLoaded(oldWindowKey);
  assert.equal(calls.length, 1);
  instance.windowLoaded(instance.windowKey());
  instance.windowDestroyed(oldWindowKey);
  assert.deepEqual(calls, [['bind', 'view', '100'], ['bind', 'view', '100']]);
});

test('late Agora window destruction does not unbind a new TRTC local frame view', () => {
  const { instance, calls, join, leave, setRenderer } = component('Local');
  join();
  const oldWindowKey = instance.windowKey();
  instance.windowLoaded(oldWindowKey);
  leave();
  setRenderer('liteavsdk', 'frame');
  join();
  instance.windowDestroyed(oldWindowKey);
  assert.deepEqual(calls, [['bind', 'view'], ['bind', 'view']]);
  assert.equal(instance.boundView, 'view');
});

test('reusing a view ID after another view does not accept an old window callback', () => {
  const { instance, calls, join } = component('Remote');
  join();
  const oldWindowKey = instance.windowKey();
  instance.windowLoaded(oldWindowKey);
  instance.viewId = 'next';
  instance.targetChanged();
  instance.windowLoaded(instance.windowKey());
  instance.viewId = 'view';
  instance.targetChanged();
  instance.windowLoaded(oldWindowKey);
  assert.deepEqual(calls, [['bind', 'view', '100'], ['unbind', 'view', '100'],
    ['bind', 'next', '100'], ['unbind', 'next', '100']]);
  instance.windowLoaded(instance.windowKey());
  instance.windowDestroyed(oldWindowKey);
  assert.deepEqual(calls.at(-1), ['bind', 'view', '100']);
});
