// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Which build is running: the version, the build number (commits in the
/// checkout it was built from) and the short git commit, all stamped into
/// the app's Info.plist by the "Stamp Build Version" build phase.
public struct AppVersion: Equatable, Sendable {
    public var version: String
    public var build: String
    /// Short commit, with "-modified" when built from uncommitted changes.
    public var commit: String?

    public init(version: String, build: String, commit: String?) {
        self.version = version
        self.build = build
        self.commit = commit
    }

    public init(info: [String: Any]) {
        self.init(version: info["CFBundleShortVersionString"] as? String ?? "dev",
                  build: info["CFBundleVersion"] as? String ?? "0",
                  commit: info["OSSGitCommit"] as? String)
    }

    /// The running app's version (from its Info.plist).
    public static var current: AppVersion { AppVersion(info: Bundle.main.infoDictionary ?? [:]) }

    /// "build 142 · a1b2c3d", for the About window's version line.
    public var buildText: String {
        guard let commit else { return "build " + build }
        return "build " + build + " · " + commit
    }

    /// "0.1.0 (build 142 · a1b2c3d)".
    public var text: String { version + " (" + buildText + ")" }
}
