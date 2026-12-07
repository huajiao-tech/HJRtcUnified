const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const moduleRoot = path.resolve(__dirname, '../..');

function etsFiles(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap(entry => {
    const file = path.join(directory, entry.name);
    if (entry.isDirectory()) return etsFiles(file);
    return entry.name.endsWith('.ets') ? [file] : [];
  });
}

test('RTC HAR imports only platform APIs and declared packages', () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(moduleRoot, 'oh-package.json5'), 'utf8'));
  const declaredPackages = new Set([
    ...Object.keys(manifest.dependencies), ...Object.keys(manifest.devDependencies)
  ]);
  for (const file of etsFiles(path.join(moduleRoot, 'src/main/ets'))) {
    const source = fs.readFileSync(file, 'utf8');
    for (const match of source.matchAll(/\bfrom\s+['"]([^'"]+)['"]/g)) {
      const importedPackage = match[1];
      assert.ok(importedPackage.startsWith('.') || importedPackage.startsWith('@kit.') ||
        declaredPackages.has(importedPackage),
      `${path.relative(moduleRoot, file)} imports undeclared package ${importedPackage}`);
    }
  }
});

test('public session and UI code does not import a provider SDK', () => {
  for (const file of etsFiles(path.join(moduleRoot, 'src/main/ets/api'))) {
    const source = fs.readFileSync(file, 'utf8');
    assert.doesNotMatch(source, /from\s+['"](?:@shengwang\/rtc-full|agorabridgelibrary)/,
      path.relative(moduleRoot, file));
  }
});

test('HAR root exports the unified API without legacy provider or layout components', () => {
  const source = fs.readFileSync(path.join(moduleRoot, 'Index.ets'), 'utf8');
  assert.match(source, /api\/RtcClient/);
  assert.match(source, /api\/RtcSession/);
  assert.match(source, /api\/RtcVideoComponents/);
  assert.doesNotMatch(source, /service\/AgoraService|player\/AgoraComponent|player\/AgroaXComponent/);
  assert.doesNotMatch(source, /RtcLegacyHost|RtcLegacyAudioSink|RtcLogSink/);
});

test('identical HAR declares only internal native packages as production dependencies', () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(moduleRoot, 'oh-package.json5'), 'utf8'));
  assert.deepEqual(Object.keys(manifest.dependencies).sort(),
    ['libhj_rtc_camera_input.so', 'libhj_rtc_zego_bridge.so', 'librawdataprocessing.so', 'librtc_video_bridge.so'].sort());
  assert.deepEqual(Object.keys(manifest.devDependencies).sort(),
    ['@shengwang/rtc-full', '@tencentcloud/liteavsdk_professional', '@zego/zego-express-engine'].sort());
  assert.equal(manifest.devDependencies['@shengwang/rtc-full'], '4.6.70-rc.1');
  assert.equal(manifest.devDependencies['@tencentcloud/liteavsdk_professional'],
    '13.5.9128');
  assert.equal(manifest.devDependencies['@zego/zego-express-engine'], '3.25.2');
  const factory = fs.readFileSync(path.join(moduleRoot, 'src/main/ets/provider/RtcProviderFactory.ets'), 'utf8');
  assert.doesNotMatch(factory, /^import\s+.*(?:AgoraRtcAdapter|TrtcRtcAdapter|ZegoRtcAdapter)/m);
  assert.match(factory, /await import\('\.\/agora\/AgoraRtcAdapter'\)/);
  assert.match(factory, /await import\('\.\/trtc\/TrtcRtcAdapter'\)/);
  assert.match(factory, /await import\('\.\/zego\/ZegoRtcAdapter'\)/);
  const cmake = fs.readFileSync(path.join(moduleRoot, 'src/main/cpp/rtc_bridge/CMakeLists.txt'), 'utf8');
  assert.match(cmake, /add_library\(rawdataprocessing SHARED/);
  assert.match(cmake, /add_library\(rtc_video_bridge SHARED/);
  assert.match(cmake, /add_library\(hj_rtc_camera_input SHARED/);
  assert.match(cmake, /add_library\(hj_rtc_zego_bridge SHARED/);
  assert.doesNotMatch(cmake, /target_link_libraries\(rawdataprocessing[^)]*agora_rtc_sdk/s);
  assert.doesNotMatch(cmake, /aux_source_directory/);
});
