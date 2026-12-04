export class MediaMetadata {
  constructor(arg: bigint);
  enable: (enable:boolean) => number;
  send: (data: string) => number;
  setCall: (call: (buffer: ArrayBuffer) => void) => void;
}

export class PusherNapi {
  constructor(arg: bigint);
  openRtc: (rtcEngineHandle: bigint, renderFps: number, width: number, height: number, call: (i_surfaceId: string) => void) => void;
  closeRtc: () => number;
  openAudioFrameCall: (rtcEngineHandle: bigint, audioFrameInfo: AudioFrameInfo, call: (data: ArrayBuffer) => void) => void;
  closeAudioFrameCall: () => void;
}
export class AudioSpectrum {
  constructor(handle: bigint);
  start: (localUid: number, targetUid: number, callback: (uid: number, bands: number[], timestamp: number) => void) => number;
  stop: () => void;
  close: () => void;
}
export function audioWaveNow(): number;
