//
//  FirebaseBootstrap.swift
//  macgit
//

//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import AppKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import Foundation

enum FirebaseBootstrap {
    /// Unit tests launch the real app as their host. They skip the cloud-backed
    /// stores (the shared Firestore LevelDB cache makes concurrent test hosts
    /// abort) and configure Firebase for a project that does not exist, so a test
    /// run cannot read, write or log anything in production.
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    static func configure(bundle: Bundle = .main) -> FirebaseBootstrapStatus {
        if FirebaseApp.app() != nil {
            return .configured
        }

        if isRunningUnitTests {
            FirebaseApp.configure(options: unitTestOptions())
            return .configured
        }

        guard let path = bundle.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path) else {
            return .missingConfiguration
        }

        FirebaseApp.configure(options: options)
        #if DEBUG
        if let emulatorHost {
            connectToEmulators(host: emulatorHost)
        } else {
            useMemoryCacheIfAnotherInstanceRuns()
        }
        signOutAfterSwitchingBackend()
        #endif
        return .configured
    }

    /// The Firebase Emulator Suite's host, when this debug build was made for it:
    /// `scripts/run-app.sh` sets the `COMMIT_PLUS_BACKEND` build setting (Info.plist
    /// `CommitPlusBackend`) to `emulator` or `emulator:<host>`. Empty, or any Release
    /// build, uses the real project.
    static let emulatorHost: String? = {
        #if DEBUG
        let value = (Bundle.main.object(forInfoDictionaryKey: "CommitPlusBackend") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value == "emulator" { return "127.0.0.1" }
        if value.hasPrefix("emulator:"), case let host = String(value.dropFirst("emulator:".count)), !host.isEmpty {
            return host
        }
        #endif
        return nil
    }()

    static var usesEmulator: Bool { emulatorHost != nil }

    #if DEBUG
    /// Auth and Firestore on the emulators started from `../landing-page` (its `firebase.json`
    /// ports). The Firestore cache stays in memory so test data never reaches the disk cache
    /// the real project uses.
    private static func connectToEmulators(host: String) {
        print("[firebase] Auth and Firestore → emulators on \(host)")
        Auth.auth().useEmulator(withHost: host, port: 9099)
        let settings = Firestore.firestore().settings
        settings.host = "\(host):8080"
        settings.isSSLEnabled = false
        settings.cacheSettings = MemoryCacheSettings()
        Firestore.firestore().settings = settings
    }

    /// An account signed in on the emulators means nothing on the real project, and the other
    /// way round, so switching sides signs out.
    private static func signOutAfterSwitchingBackend() {
        let key = "debug.firebaseBackend"
        let label = emulatorHost.map { "emulator:\($0)" } ?? "production"
        let last = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(label, forKey: key)
        if last.map({ $0 != label }) ?? usesEmulator {
            try? Auth.auth().signOut()
        }
    }
    #endif

    #if DEBUG
    /// Firestore's on-disk cache can be opened by only one process, and a second
    /// one aborts. A debug build started beside another copy of the app keeps
    /// its cache in memory instead, so both can run.
    private static func useMemoryCacheIfAnotherInstanceRuns() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let current = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != current }
        guard !others.isEmpty else { return }
        let settings = Firestore.firestore().settings
        settings.cacheSettings = MemoryCacheSettings()
        Firestore.firestore().settings = settings
    }
    #endif

    /// Well-formed placeholders: Auth-backed members stay constructible.
    static func unitTestOptions() -> FirebaseOptions {
        let options = FirebaseOptions(
            googleAppID: "1:000000000000:ios:0000000000000000",
            gcmSenderID: "000000000000"
        )
        options.apiKey = "A" + String(repeating: "0", count: 38)
        options.projectID = "demo-commitplus-tests"
        return options
    }
}
