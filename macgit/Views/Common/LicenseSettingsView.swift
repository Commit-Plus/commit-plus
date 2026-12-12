// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// The lifetime license pane. It needs no Commit+ account.
struct LicenseSettingsView: View {
    let controller: LicenseController?

    var body: some View {
        Form {
            if let controller {
                LicenseSettingsSection(controller: controller)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("License")
    }
}
