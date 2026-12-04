export class RtcVideoFrameBridge {
  open(fps: number, width: number, height: number,
    onSurface: (surfaceId: string) => void,
    onFrame: (data: ArrayBuffer, width: number, height: number, timestamp: number) => void): void;
  close(): void;
}
