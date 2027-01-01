// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CFreeDV
import Foundation

/// The trained models that FreeDV's RADE receiver and its voice run on, read
/// from the app's own files (13 MB) and shared by every receiver.
final class FreeDVModels: @unchecked Sendable {
    // Never changed after it is opened, so any thread may read it.
    let handle: OpaquePointer

    /// Nil when a file is missing or damaged.
    static let shared = FreeDVModels(folder: Bundle.module.resourceURL)

    init?(folder: URL?) {
        guard let folder else { return nil }
        func path(_ name: String) -> String { folder.appendingPathComponent(name + ".weights").path }
        guard let handle = oss_freedv_models_open(path("rade-v1"), path("rade-v2"), path("rade-v2-sync"), path("fargan")) else { return nil }
        self.handle = handle
    }

    deinit { oss_freedv_models_close(handle) }
}
