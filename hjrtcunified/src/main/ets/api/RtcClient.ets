import { RtcSessionOptions } from './RtcTypes'
import { RtcSession } from './RtcSession'

/** Creates a session; the host provides credentials and permissions. */
export class RtcClient {
  public static createSession(options: RtcSessionOptions): RtcSession {
    return new RtcSession(options)
  }
}
