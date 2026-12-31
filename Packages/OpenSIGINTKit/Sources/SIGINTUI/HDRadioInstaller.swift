// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation) && (os(macOS) || os(Linux))
import Foundation
import Observation

/// Installs nrsc5 with Homebrew when the user asks. The commands run in a
/// Terminal window, so the user sees each step and answers Homebrew's
/// questions there; the app only looks for the result.
@MainActor
@Observable
final class HDRadioInstaller {
    enum State: Equatable {
        case idle
        case running
        case failed(String)
    }

    /// Writes a Homebrew recipe on the Mac and installs from it (Homebrew
    /// installs only from a "tap", a folder of recipes). It names the exact
    /// versions of nrsc5 and of the sound library it uses that were tested,
    /// not whatever is newest.
    nonisolated static let commands = #"""
    F="$(brew --repository)/Library/Taps/local/homebrew-nrsc5/Formula"
    mkdir -p "$F" && cat > "$F/nrsc5.rb" <<'END'
    class Nrsc5 < Formula
      desc "HD Radio decoder"
      homepage "https://github.com/theori-io/nrsc5"
      url "https://github.com/theori-io/nrsc5.git", revision: "5c0de4d593defb94d03896fa4798b8ab20bf448b"
      version "5c0de4d"
      depends_on "autoconf" => :build
      depends_on "automake" => :build
      depends_on "cmake" => :build
      depends_on "libtool" => :build
      depends_on "pkgconf" => :build
      depends_on "fftw"
      depends_on "libao"
      depends_on "librtlsdr"
      def install
        inreplace "CMakeLists.txt", "GIT_TAG 2.11.2", "GIT_TAG 673a22a3c7c33e96e2ff7aae7c4d2bc190dfbf92"
        system "cmake", "-S", ".", "-B", "build", *std_cmake_args
        system "cmake", "--build", "build"
        system "cmake", "--install", "build"
      end
    end
    END
    brew install local/nrsc5/nrsc5
    """#

    /// Where Homebrew puts itself (Apple and Intel processors).
    nonisolated static let brewFolders = ["/opt/homebrew/bin", "/usr/local/bin"]

    private(set) var state = State.idle
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var watch: Task<Void, Never>?

    /// The folder Homebrew is in, or nil when it is not installed.
    nonisolated static func brewFolder(_ folders: [String] = brewFolders) -> String? {
        folders.first { FileManager.default.isExecutableFile(atPath: $0 + "/brew") }
    }

    /// The whole script: the commands shown to the user, then a file that
    /// says how they ended. Paths are quoted for the shell.
    nonisolated static func script(brewFolder: String, resultFile: String) -> String {
        """
        #!/bin/bash
        # Written by open-SIGINT-station. Installs nrsc5 with Homebrew.
        export PATH=\(quoted(brewFolder)):"$PATH"
        (
        set -e
        \(commands)
        )
        code=$?
        echo "$code" > \(quoted(resultFile))
        echo
        if [ "$code" -eq 0 ]; then
          echo "nrsc5 is installed. You can close this window and go back to the app."
        else
          echo "nrsc5 was not installed. The lines above say why."
        fi
        exit "$code"
        """
    }

    nonisolated static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Writes the script and hands it to `open` (Terminal). `installed` is
    /// called when it ends well.
    func start(brewFolder: String, open: (URL) -> Bool, installed: @escaping @MainActor () -> Void) {
        guard state != .running else { return }
        cleanUp()
        do {
            // Only the user may read or change what is about to run.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nrsc5-install-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            self.folder = folder
            let file = folder.appendingPathComponent("Install nrsc5.command"), result = folder.appendingPathComponent("result")
            try Self.script(brewFolder: brewFolder, resultFile: result.path).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            guard open(file) else {
                cleanUp()
                state = .failed("Terminal could not be opened. Copy the lines below into it yourself.")
                return
            }
            state = .running
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    if self?.check(installed) != false { return }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            cleanUp()
            state = .failed("The install could not be started: \(error.localizedDescription)")
        }
    }

    /// Stops waiting, for a Terminal window the user closed. What runs in
    /// Terminal is the user's to stop.
    func forget() {
        watch?.cancel()
        watch = nil
        state = .idle
    }

    /// True once the script has ended.
    private func check(_ installed: @MainActor () -> Void) -> Bool {
        guard state == .running, let folder else { return true }
        guard let text = try? String(contentsOf: folder.appendingPathComponent("result"), encoding: .utf8),
              let code = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        cleanUp()
        state = code == 0 ? .idle : .failed("Homebrew did not install nrsc5. The Terminal window says why.")
        if code == 0 { installed() }
        return true
    }

    private func cleanUp() {
        watch?.cancel()
        watch = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}
#endif
