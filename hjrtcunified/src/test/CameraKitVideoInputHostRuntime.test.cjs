const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

const file = path.resolve(__dirname, '../main/ets/input/CameraKitVideoInputHost.ets');
const source = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

test('async camera stop finishes before Surface detach and rejects a late attach', async () => {
  const opened = deferred();
  const calls = [];
  let producerRunning = false;
  let producerErrorCallback;
  let failedClosesRemaining = 0;
  const errors = [];
  const rotations = [];
  const displayCallbacks = new Set();
  const screen = { rotation: 0 };
  let failPreview = false;
  const device = { cameraPosition: 1 };
  const input = { open: () => opened.promise, async close() {
    calls.push('close-input');
    if (failedClosesRemaining > 0) {
      failedClosesRemaining--;
      throw new Error('Camera close failed');
    }
  } };
  const output = {
    getPreviewRotation(rotation) { return rotation + 90; },
    setPreviewRotation(rotation, locked) { rotations.push([rotation, locked]); },
    async release() { calls.push('release-output'); }
  };
  const capture = {
    beginConfig() {}, addInput() {}, addOutput() {},
    async commitConfig() {},
    async start() { calls.push('start'); },
    async stop() { calls.push('stop'); },
    async release() { calls.push('release-session'); }
  };
  const manager = {
    getSupportedCameras: () => [device],
    getSupportedOutputCapability: () => ({ previewProfiles: [{ format: 1, size: { width: 360, height: 640 } }] }),
    createCameraInput: () => input,
    createPreviewOutput: (_profile, surfaceId) => {
      calls.push(`preview:${surfaceId}`);
      if (failPreview) throw new Error('Preview creation failed');
      return output;
    },
    createSession: () => capture
  };
  const scope = { exports: {}, setTimeout, require(name) {
    if (name === '@kit.CameraKit') return { camera: {
      CameraPosition: { CAMERA_POSITION_FRONT: 1 },
      CameraFormat: { CAMERA_FORMAT_YUV_420_SP: 1 },
      ImageRotation: { ROTATION_90: 90 },
      SceneMode: { NORMAL_VIDEO: 1 },
      getCameraManager: () => manager
    } };
    if (name === '@kit.ArkUI') return { display: {
      getDefaultDisplaySync: () => screen,
      on(type, callback) { assert.equal(type, 'change'); displayCallbacks.add(callback); },
      off(type, callback) { assert.equal(type, 'change'); displayCallbacks.delete(callback); }
    } };
    if (name === '../api/RtcTypes') return { RTC_AGORA: 'a' };
    if (name === 'libhj_rtc_camera_input.so') return {
      open(surfaceId, width, height, onRuntimeError) {
        assert.deepEqual([width, height], [360, 640]);
        assert.equal(typeof onRuntimeError, 'function');
        calls.push(`open:${surfaceId}`);
        producerRunning = true;
        producerErrorCallback = onRuntimeError;
        return `camera-input-${surfaceId}`;
      },
      close() { calls.push('close-producer'); producerRunning = false; },
      isRunning() { return producerRunning; }
    };
    throw new Error(`Unmocked import: ${name}`);
  } };
  vm.runInNewContext(source, scope, { filename: file });
  const host = new scope.exports.CameraKitVideoInputHost({}, 'a', code => errors.push(code));
  host.updateInputSurface('first', 360, 640, true);
  const firstStop = host.prepareForSurfaceDetach();
  const secondStop = host.prepareForSurfaceDetach();
  assert.throws(() => host.updateInputSurface('late', 360, 640, true), /detaching/);
  assert.throws(() => host.updateInputSurface('first', 360, 640, false), /must stop/);
  opened.resolve();
  await Promise.all([firstStop, secondStop]);
  host.updateInputSurface('first', 360, 640, false);
  assert.deepEqual(rotations, [[90, false]]);
  assert.equal(displayCallbacks.size, 0);
  assert.deepEqual(calls, ['open:first', 'preview:camera-input-first',
    'start', 'stop', 'close-input', 'release-output', 'release-session', 'close-producer']);
  host.updateInputSurface('second', 360, 640, true);
  await host.waitUntilReady();
  screen.rotation = 1;
  for (const callback of displayCallbacks) callback(0);
  assert.deepEqual(rotations, [[90, false], [90, false], [180, false]]);
  const retiredOutputError = producerErrorCallback;
  producerRunning = false;
  retiredOutputError();
  assert.deepEqual(errors, ['camera-output-failed']);
  await host.prepareForSurfaceDetach();
  host.updateInputSurface('second', 360, 640, false);
  retiredOutputError();
  assert.deepEqual(errors, ['camera-output-failed']);
  assert.equal(displayCallbacks.size, 0);
  assert.deepEqual(calls, ['open:first', 'preview:camera-input-first',
    'start', 'stop', 'close-input', 'release-output', 'release-session', 'close-producer',
    'open:second', 'preview:camera-input-second',
    'start', 'stop', 'close-input', 'release-output', 'release-session', 'close-producer']);

  const directHost = new scope.exports.CameraKitVideoInputHost({}, 't', () => {});
  const previousCallCount = calls.length;
  directHost.updateInputSurface('trtc', 360, 640, true);
  await directHost.waitUntilReady();
  await directHost.prepareForSurfaceDetach();
  directHost.updateInputSurface('trtc', 360, 640, false);
  assert.deepEqual(calls.slice(previousCallCount),
    ['preview:trtc', 'start', 'stop', 'close-input', 'release-output', 'release-session']);

  const idleHost = new scope.exports.CameraKitVideoInputHost({}, 't', () => {});
  await idleHost.prepareForSurfaceDetach();
  idleHost.updateInputSurface('after-audio-only', 360, 640, true);
  await idleHost.waitUntilReady();
  await idleHost.prepareForSurfaceDetach();
  idleHost.updateInputSurface('after-audio-only', 360, 640, false);

  failPreview = true;
  failedClosesRemaining = 2;
  const failureErrors = [];
  const failingHost = new scope.exports.CameraKitVideoInputHost({}, 'a', code => failureErrors.push(code));
  failingHost.updateInputSurface('broken', 360, 640, true);
  await assert.rejects(failingHost.waitUntilReady(), /Camera start failed/);
  assert.deepEqual(failureErrors, ['camera-start-failed']);
  assert.equal(producerRunning, true);
  await assert.rejects(failingHost.prepareForSurfaceDetach(), /Camera close failed/);
  assert.equal(producerRunning, true);
  await failingHost.prepareForSurfaceDetach();
  assert.equal(producerRunning, false);
  failingHost.updateInputSurface('broken', 360, 640, false);
});
