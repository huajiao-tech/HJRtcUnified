const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

const file = path.resolve(__dirname, '../main/ets/provider/RtcProviderFactory.ets');
const output = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

function loadFactory(available, importFailures = new Map(), constructorFailures = new Set()) {
  const loaded = [];
  const scope = {
    exports: {},
    require(name) {
      if (name === '../api/RtcTypes') return { RTC_AGORA: 'a', RTC_TRTC: 't', RTC_ZEGO: 'z' };
      if (name === './RtcProviderAdapter') return {};
      loaded.push(name);
      if (importFailures.has(name)) throw importFailures.get(name);
      if (!available.has(name)) {
        const sdkName = name === './agora/AgoraRtcAdapter' ? '@shengwang/rtc-full' :
          name === './zego/ZegoRtcAdapter' ? '@zego/zego-express-engine' : '@tencentcloud/liteavsdk_professional';
        throw new Error(`Cannot find module '${sdkName}'`);
      }
      if (name === './agora/AgoraRtcAdapter') return { AgoraRtcAdapter: class {
        provider = 'a';
        constructor() { if (constructorFailures.has(name)) throw new Error('constructor failed'); }
      } };
      if (name === './trtc/TrtcRtcAdapter') return { TrtcRtcAdapter: class {
        provider = 't';
        constructor() { if (constructorFailures.has(name)) throw new Error('constructor failed'); }
      } };
      if (name === './zego/ZegoRtcAdapter') return { ZegoRtcAdapter: class {
        provider = 'z';
        constructor() { if (constructorFailures.has(name)) throw new Error('constructor failed'); }
      } };
      throw new Error(`unexpected import: ${name}`);
    }
  };
  vm.runInNewContext(output, scope, { filename: file });
  return { factory: scope.exports.RtcProviderFactory, loaded };
}

test('only the selected available provider is loaded', async () => {
  const a = loadFactory(new Set(['./agora/AgoraRtcAdapter']));
  assert.equal((await a.factory.create('a', {}, {})).adapter.provider, 'a');
  assert.deepEqual(a.loaded, ['./agora/AgoraRtcAdapter']);
  const t = loadFactory(new Set(['./trtc/TrtcRtcAdapter']));
  assert.equal((await t.factory.create('t', {}, {})).adapter.provider, 't');
  assert.deepEqual(t.loaded, ['./trtc/TrtcRtcAdapter']);
  const z = loadFactory(new Set(['./zego/ZegoRtcAdapter']));
  assert.equal((await z.factory.create('z', {}, {})).adapter.provider, 'z');
  assert.deepEqual(z.loaded, ['./zego/ZegoRtcAdapter']);
});

test('missing selected SDK is reported without loading the other provider', async () => {
  for (const provider of ['a', 't', 'z']) {
    const fixture = loadFactory(new Set());
    assert.equal((await fixture.factory.create(provider, {}, {})).error, 'sdk-not-installed');
    assert.deepEqual(fixture.loaded, [provider === 'a' ? './agora/AgoraRtcAdapter' :
      provider === 'z' ? './zego/ZegoRtcAdapter' : './trtc/TrtcRtcAdapter']);
  }
});

test('unknown provider, unrelated import failure, and constructor failure have distinct errors', async () => {
  const unknown = loadFactory(new Set());
  assert.equal((await unknown.factory.create('other', {}, {})).error, 'unsupported-provider');
  assert.deepEqual(unknown.loaded, []);
  const brokenImport = loadFactory(new Set(), new Map([['./agora/AgoraRtcAdapter',
    new Error('native bridge initialization failed')]]));
  assert.equal((await brokenImport.factory.create('a', {}, {})).error, 'provider-load-failed');
  const brokenConstructor = loadFactory(new Set(['./trtc/TrtcRtcAdapter']), new Map(),
    new Set(['./trtc/TrtcRtcAdapter']));
  assert.equal((await brokenConstructor.factory.create('t', {}, {})).error, 'init-failed');
});

test('a missing transitive module is not reported as a missing selected SDK', async () => {
  for (const [provider, adapter, sdkName] of [
    ['a', './agora/AgoraRtcAdapter', '@shengwang/rtc-full'],
    ['t', './trtc/TrtcRtcAdapter', '@tencentcloud/liteavsdk_professional'],
    ['z', './zego/ZegoRtcAdapter', '@zego/zego-express-engine']
  ]) {
    for (const message of [
      `Cannot find module 'internal-native' required by '${sdkName}'`,
      `Cannot find module '${sdkName}/internal-native'`
    ]) {
      const fixture = loadFactory(new Set(), new Map([[adapter, new Error(message)]]));
      assert.equal((await fixture.factory.create(provider, {}, {})).error, 'provider-load-failed');
    }
  }
});
