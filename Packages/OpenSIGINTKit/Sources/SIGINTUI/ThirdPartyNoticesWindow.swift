// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The licenses of the code from other projects that is in the app, written
/// by Tools/app_notices.py.
enum ThirdPartyNotices {
    static let text: String? = Bundle.module.url(forResource: "third-party-notices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
}

#if canImport(SwiftUI)
import SwiftUI

/// Help > Third-Party Notices.
struct ThirdPartyNoticesWindow: View {
    static let windowID = "third-party-notices"

    var body: some View {
        ScrollView {
            Text(verbatim: ThirdPartyNotices.text ?? "The notices are missing from this copy of the app.")
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Third-Party Notices")
    }
}
#endif
