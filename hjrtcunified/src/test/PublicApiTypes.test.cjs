const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const ts = require(process.env.ARKTS_TYPESCRIPT_PATH || 'typescript');

test('public session passes strict TypeScript semantic checks (not ArkTS/ArkUI compilation)', () => {
  const root = path.resolve(__dirname, '../main/ets');
  const sources = new Map();
  for (const name of ['api/RtcClient', 'api/RtcSession', 'api/RtcTypes', 'api/RtcVideoBinding',
    'provider/RtcProviderAdapter']) {
    sources.set(path.resolve(root, name + '.ts'), fs.readFileSync(path.resolve(root, name + '.ets'), 'utf8'));
  }
  sources.set(path.resolve(root, 'Context.ts'), 'interface Context {}');
  sources.set(path.resolve(root, 'ArktsGlobals.d.ts'), 'type ESObject = object;');
  sources.set(path.resolve(root, 'JoinRequestTypeCheck.ts'), `
    import { RTC_AGORA, RTC_TRTC, RTC_ZEGO,
      TRTC_LIVE, TRTC_VOICE_CHAT_ROOM, RtcJoinRequest } from './api/RtcTypes';
    import { RtcSession } from './api/RtcSession';
    const base = { channelId: 'room', userId: '123', role: 'audience' as const,
      mediaMode: 'audio' as const, localAudioEnabled: false, localVideoEnabled: false };
    const agora: RtcJoinRequest = { ...base, provider: RTC_AGORA,
      credential: { provider: RTC_AGORA, appId: 'app', token: 'token' } };
    const trtc: RtcJoinRequest = { ...base, provider: RTC_TRTC,
      credential: { provider: RTC_TRTC, sdkAppId: 1, userSig: 'sig', scene: TRTC_LIVE } };
    const zego: RtcJoinRequest = { ...base, provider: RTC_ZEGO, publishStreamId: 'server_sn',
      credential: { provider: RTC_ZEGO, appId: 1, token: 'token' } };
    const voiceChatRoom: 'voice-chat-room' = TRTC_VOICE_CHAT_ROOM;
    const mismatch: RtcJoinRequest = { ...base, provider: RTC_TRTC,
      // @ts-expect-error TRTC selection cannot use Agora credentials.
      credential: { provider: 'a', appId: 'app', token: 'token' } };
    // @ts-expect-error Unknown providers are rejected at compile time.
    const unknown: RtcJoinRequest = { ...base, provider: 'other', credential: agora.credential };
    declare const session: RtcSession;
    session.submitJoin(agora);
    session.submitJoin(zego);
    session.setRemoteStreams([{ userId: 'bob', streamId: 'server_sn_bob' }]);
    session.setRemoteStreams(undefined);
    // @ts-expect-error The old ambiguous public method is no longer available.
    session.join(agora);
    void agora; void trtc; void mismatch; void unknown; void voiceChatRoom;
  `);
  sources.set(path.resolve(root, 'provider/RtcProviderFactory.ts'), `
    import { RtcProviderAdapter, RtcProviderEvents } from './RtcProviderAdapter';
    import { RtcErrorCode, RtcSessionOptions } from '../api/RtcTypes';
    export interface RtcProviderCreateResult { adapter?: RtcProviderAdapter; error?: RtcErrorCode }
    export class RtcProviderFactory {
      static async create(provider: string, events: RtcProviderEvents, options: RtcSessionOptions): Promise<RtcProviderCreateResult> {
        return { error: 'unsupported-provider' };
      }
    }`);
  const options = { strict: true, noEmit: true, target: ts.ScriptTarget.ES2020,
    module: ts.ModuleKind.CommonJS, skipLibCheck: true };
  const host = ts.createCompilerHost(options);
  const read = host.readFile.bind(host), exists = host.fileExists.bind(host);
  host.readFile = file => sources.get(path.resolve(file)) ?? read(file);
  host.fileExists = file => sources.has(path.resolve(file)) || exists(file);
  host.getSourceFile = (file, languageVersion) => {
    const source = host.readFile(file);
    return source === undefined ? undefined : ts.createSourceFile(file, source, languageVersion);
  };
  const program = ts.createProgram([...sources.keys()], options, host);
  const errors = ts.getPreEmitDiagnostics(program).filter(item => item.category === ts.DiagnosticCategory.Error);
  assert.equal(errors.length, 0, ts.formatDiagnosticsWithColorAndContext(errors, {
    getCanonicalFileName: file => file, getCurrentDirectory: () => root, getNewLine: () => '\n'
  }));
});
