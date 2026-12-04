export class AudioFrameInfo {
  channelId: string
  sampleRate: number
  channels: number
  samplesPerCall: number

  constructor(channelId: string, sampleRate: number, channels: number, samplesPerCall: number) {
    this.channelId = channelId
    this.sampleRate = sampleRate
    this.channels = channels
    this.samplesPerCall = samplesPerCall
  }
}