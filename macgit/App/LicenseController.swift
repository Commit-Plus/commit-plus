// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import Foundation

@MainActor
final class LicenseController: ObservableObject {
    static let gracePeriod: TimeInterval = 30 * 24 * 60 * 60
    static let validationInterval: TimeInterval = 24 * 60 * 60
    /// Retry pace while suspended, so access returns soon after the network does.
    static let suspendedRetryInterval: TimeInterval = 60 * 60
    static let clockTolerance: TimeInterval = 24 * 60 * 60

    @Published private(set) var state: LicenseState = .unlicensed
    @Published private(set) var isWorking = false
    @Published private(set) var errorMessage: String?

    private let client: LicenseServing
    private let store: LicenseStoring
    private let now: () -> Date
    private let activationLabel: () -> String
    private var license: StoredLicense?
    private var lastAttemptAt: Date?
    private var schedule: Task<Void, Never>?

    init(
        client: LicenseServing,
        store: LicenseStoring,
        now: @escaping () -> Date = { .now },
        activationLabel: @escaping () -> String = LicenseController.defaultActivationLabel
    ) {
        self.client = client
        self.store = store
        self.now = now
        self.activationLabel = activationLabel
        // Read synchronously so a licensed user never starts on the Free plan.
        license = store.load()
        updateState()
    }

    deinit {
        schedule?.cancel()
    }

    /// The Mac model only: a computer name often contains the owner's name.
    nonisolated static func defaultActivationLabel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let name = String(decoding: model.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return "\(name.isEmpty ? "Mac" : name) · \(UUID().uuidString.prefix(4))"
    }

    func start() {
        guard schedule == nil else { return }
        schedule = Task { [weak self] in
            while !Task.isCancelled {
                await self?.revalidateIfNeeded()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    @discardableResult
    func activate(key: String) async -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !isWorking else { return false }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            if try await restoreStoredActivation(for: key) { return true }
            let previous = license
            let activationID = try await client.activate(key: key, label: activationLabel())
            let activated = StoredLicense(key: key, activationID: activationID, lastValidatedAt: now())
            do {
                try store.save(activated)
            } catch {
                try? await client.deactivate(key: key, activationID: activationID)
                throw error
            }
            license = activated
            updateState()
            if let previous, previous.activationID != activationID {
                // Free the slot this Mac no longer uses.
                try? await client.deactivate(key: previous.key, activationID: previous.activationID)
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Reuses this Mac's activation while Polar still accepts it for `key`. A key rotated in
    /// Polar's portal keeps its activations, so the new key must not take another slot.
    private func restoreStoredActivation(for key: String) async throws -> Bool {
        guard var stored = license else { return false }
        do {
            try await client.validate(key: key, activationID: stored.activationID)
        } catch LicenseError.invalidLicense {
            return false
        }
        stored.key = key
        stored.lastValidatedAt = now()
        stored.isRejected = false
        try store.save(stored)
        license = stored
        updateState()
        return true
    }

    /// Activates the saved key again after its activation was removed elsewhere.
    @discardableResult
    func reactivate() async -> Bool {
        guard let key = license?.key else { return false }
        return await activate(key: key)
    }

    func revalidateIfNeeded() async {
        updateState()
        guard let license, !license.isRejected, !isWorking else { return }
        let current = now()
        if state.grantsProAccess, current.timeIntervalSince(license.lastValidatedAt) < Self.validationInterval { return }
        if let lastAttemptAt {
            let interval = state.grantsProAccess ? Self.validationInterval : Self.suspendedRetryInterval
            // A negative age means the clock moved back, so it does not count as recent.
            if (0..<interval).contains(current.timeIntervalSince(lastAttemptAt)) { return }
        }
        await validate(userInitiated: false)
    }

    /// Validates now, ignoring the schedule.
    func validate(userInitiated: Bool = true) async {
        guard let checked = license, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        lastAttemptAt = now()
        defer { isWorking = false }
        var updated = checked
        do {
            try await client.validate(key: checked.key, activationID: checked.activationID)
            updated.lastValidatedAt = now()
            updated.isRejected = false
        } catch LicenseError.invalidLicense {
            updated.isRejected = true
            errorMessage = LicenseError.invalidLicense.localizedDescription
        } catch {
            updateState()
            if userInitiated || !state.grantsProAccess {
                errorMessage = error.localizedDescription
            }
            return
        }
        guard license?.activationID == checked.activationID else { return }
        license = updated
        do {
            try store.save(updated)
        } catch {
            errorMessage = error.localizedDescription
        }
        updateState()
    }

    func deactivate() async {
        guard let license, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await client.deactivate(key: license.key, activationID: license.activationID)
        } catch LicenseError.invalidLicense {
            // A key rotated in Polar's portal gets the same answer while its activation still
            // holds a slot, so keep the activation ID until the user decides.
            reject(license)
            return
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        removeLocalLicense()
    }

    private func reject(_ license: StoredLicense) {
        var rejected = license
        rejected.isRejected = true
        do {
            try store.save(rejected)
            self.license = rejected
            errorMessage = "Polar did not confirm the deactivation."
        } catch {
            errorMessage = error.localizedDescription
        }
        updateState()
    }

    /// Forgets a key Polar has already rejected, which may not be deactivatable.
    func removeRejectedLicense() async {
        guard let license, license.isRejected, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        // Best effort: a disabled key that is enabled again must not keep this Mac's slot.
        try? await client.deactivate(key: license.key, activationID: license.activationID)
        removeLocalLicense()
    }

    func clearError() {
        errorMessage = nil
    }

    private func removeLocalLicense() {
        do {
            try store.delete()
            license = nil
            lastAttemptAt = nil
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        updateState()
    }

    private func updateState() {
        let updated: LicenseState
        if let license {
            let age = now().timeIntervalSince(license.lastValidatedAt)
            if license.isRejected {
                updated = .rejected(maskedKey: license.maskedKey)
            } else if age >= Self.gracePeriod || age < -Self.clockTolerance {
                updated = .verificationRequired(maskedKey: license.maskedKey)
            } else {
                updated = .active(maskedKey: license.maskedKey)
            }
        } else {
            updated = .unlicensed
        }
        if state != updated { state = updated }
    }
}
