import AVFAudio
import Foundation

/// Plays through the call's existing audio route. Unlike a reply-completion cue, this must
/// never switch the audio session to ambient or take the microphone away from the call.
nonisolated enum VoiceConnectedChime {
    // Confined to AudioWork.queue; retain the player only until both notes finish.
    nonisolated(unsafe) private static var player: AVAudioPlayer?
    nonisolated(unsafe) private static var releaseDelegate: ChimeReleaseDelegate?

    static func play() {
        AudioWork.later {
            // Never reactivate an audio session if the conversation already ended before this chime ran.
            guard AudioSessionCoordinator.isConversationHeld,
                  let url = Bundle.main.url(forResource: "voice-connected", withExtension: "wav") else { return }
            player?.delegate = nil
            player?.stop()
            let made = try? AVAudioPlayer(contentsOf: url)
            let delegate = ChimeReleaseDelegate { finishedID in
                AudioWork.later {
                    if let current = player, ObjectIdentifier(current) == finishedID {
                        current.delegate = nil
                        player = nil
                        releaseDelegate = nil
                    }
                }
            }
            made?.delegate = delegate
            releaseDelegate = delegate
            player = made
            player?.currentTime = 0
            player?.play()
        }
    }
}

private nonisolated final class ChimeReleaseDelegate: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let onDone: (ObjectIdentifier) -> Void
    init(_ onDone: @escaping (ObjectIdentifier) -> Void) { self.onDone = onDone }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onDone(ObjectIdentifier(player)) }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) { onDone(ObjectIdentifier(player)) }
}
