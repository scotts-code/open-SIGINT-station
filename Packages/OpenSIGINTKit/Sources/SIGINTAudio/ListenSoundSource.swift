// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Sound for Listen that something other than the demodulator makes, such
/// as an HD Radio decoder. It gathers its sound at its own pace; Listen asks
/// for each stretch as it plays.
public protocol ListenSoundSource: AnyObject, Sendable {
    /// The sound to play for a stretch whose ordinary sound is `analog`:
    /// just as many samples, mono at 48 kHz. Returns `analog` unchanged when
    /// it has nothing to play. Called on the sound thread, so it must not wait.
    func replace(_ analog: [Float]) -> [Float]
}
