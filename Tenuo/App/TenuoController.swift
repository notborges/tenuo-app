import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import os

@MainActor
final class TenuoController {
    private let log = Logger(subsystem: "app.tenuo", category: "controller")

    let preferences: AppPreferences
    let profileStore: ProfileStore
    let sync: ProfileSyncController
    let actionAvailability: any ActionAvailability
    let license: LicenseManager
    let accessibility = AccessibilityManager()
    let launchAtLogin = LaunchAtLoginManager()

    private let remapper = CapsLockRemapper()
    private let systemEvents = SystemEventObserver()
    private let profileSelection: ProfileSelectionSource
    private var applicationObserver: NSObjectProtocol?
    private var profileObserver: UUID?
    private var licenseObserver: AnyCancellable?
    private let actionRunner: MacActionRunner
    private let actionFeedback = ActionFeedbackController()
    private var monitor: KeyboardMonitor

    var onStateChanged: (() -> Void)?
    var onPermissionMissing: (() -> Void)?
    var onPermissionGranted: (() -> Void)?
    var onActiveLayersChanged: (([LayerActivity]) -> Void)?

    var isTrusted: Bool { monitor.isRunning || accessibility.isTrusted }

    var isRunning: Bool { monitor.isRunning }

    var isActive: Bool {
        guard monitor.isRunning && preferences.isEnabled else { return false }
        return !requiresCapsLockRemap || capsLockRemapReady
    }

    var problem: TenuoProblem? {
        TenuoProblem.current(
            isTrusted: isTrusted,
            isEnabled: preferences.isEnabled,
            isRunning: monitor.isRunning,
            capsLockFailingFor: capsLockFailingSince.map { Date().timeIntervalSince($0) },
            isSecureInputOn: IsSecureEventInputEnabled())
    }

    private var retryTimer: Timer?
    private var remapRetryTimer: Timer?
    private var remapGeneration = 0
    private var capsLockRemapReady = true
    /// When the Caps Lock bridge started failing, while it is still failing.
    private var capsLockFailingSince: Date?
    private static let retryInterval: TimeInterval = 1.0

    init(
        preferences: AppPreferences = AppPreferences(),
        profileStore: ProfileStore? = nil,
        profileSelection: ProfileSelectionSource? = nil,
        actionAvailability: (any ActionAvailability)? = nil,
        license: LicenseManager? = nil
    ) {
        self.preferences = preferences
        let license = license ?? LicenseManager()
        self.license = license
        self.actionAvailability = actionAvailability ?? license.entitlement
        actionRunner = MacActionRunner(availability: self.actionAvailability)
        let store = profileStore ?? Self.openProfileStore()
        self.profileStore = store
        sync = ProfileSyncController(
            store: store as? SQLiteProfileStore, hasPro: { license.hasProAccess })
        let selection = profileSelection ?? ManualProfileSelectionSource(store: store)
        self.profileSelection = selection
        monitor = KeyboardMonitor(
            profile: selection.current.profile,
            isEnabled: preferences.isEnabled,
            actionAvailability: self.actionAvailability)
    }

    /// Two running copies would overwrite each other's profiles, so the newest
    /// one takes over. A copy that does not quit in time is force quit.
    private static func quitOlderCopies() {
        let current = NSRunningApplication.current
        guard let identifier = Bundle.main.bundleIdentifier, let launched = current.launchDate
        else { return }
        for copy in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) {
            guard let date = copy.launchDate, date < launched else { continue }
            copy.terminate()
            let deadline = Date().addingTimeInterval(5)
            while kill(copy.processIdentifier, 0) == 0, Date() < deadline { usleep(50_000) }
            copy.forceTerminate()
        }
    }

    private static func openProfileStore() -> ProfileStore {
        quitOlderCopies()
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true
            )
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.tenuo", isDirectory: true)
            return try SQLiteProfileStore(url: directory.appendingPathComponent("profiles.sqlite"))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Your profiles could not be opened"
            alert.informativeText =
                "Tenuo has kept your existing data and will not start keyboard remapping. \(error.localizedDescription)"
            alert.addButton(withTitle: "Quit")
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }

    func start() {
        sync.canApply = { [weak self] in self?.monitor.isQuiescent == true }
        monitor.onIdle = { [weak self] in
            Task { @MainActor [weak self] in self?.sync.applyWaitingChanges() }
        }
        monitor.onCapsLockReleased = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !preferences.isEnabled || !requiresCapsLockRemap else { return }
                reconcileRemap()
            }
        }
        monitor.onStopped = { [weak self] in
            Task { @MainActor [weak self] in self?.onStateChanged?() }
        }
        sync.start()
        profileObserver = profileStore.addObserver { [weak self] change in
            if change.previous.manualProfile == change.current.manualProfile {
                self?.onStateChanged?()
            }
        }
        actionRunner.onFailure = { [weak self] message in self?.actionFeedback.show(message) }
        monitor.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self, isActive else { return }
                actionRunner.run(action)
            }
        }
        applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshApplication() }
        }
        licenseObserver = license.$state.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.sync.entitlementChanged()
            self?.refreshApplication()
        }
        refreshApplication()
        license.start()
        preferences.onChange = { [weak self] in self?.applySettings() }
        profileSelection.onChange = { [weak self] selection in
            self?.applyEffectiveProfile(selection.profile)
        }

        accessibility.onChange = { [weak self] trusted in
            guard let self, !trusted, monitor.isRunning else { return }
            log.info("Accessibility revoked")
            deactivate(immediately: true)
            reportMissingPermission()
            startRetrying()
            onStateChanged?()
        }
        accessibility.startMonitoring()

        systemEvents.onFocusChanged = { [weak self] in self?.monitor.focusDidChange() }
        systemEvents.onShouldResetState = { [weak self] in self?.monitor.recoverPhysicalState() }
        systemEvents.onShouldReapplyRemap = { [weak self] in
            self?.monitor.restartTrackpad()
            self?.reconcileRemap()
        }
        systemEvents.start()

        monitor.onKeyboardTypeChanged = { type in
            // Keep layout translation and view updates outside the event-tap callback.
            Task { @MainActor in KeyboardPresentation.shared.observeKeyboardType(type) }
        }

        monitor.onActiveLayersChanged = { [weak self] states in
            self?.onActiveLayersChanged?(states)
        }

        monitor.onTapInvalidated = { [weak self] in
            guard let self else { return }
            if !accessibility.isTrusted {
                deactivate(immediately: true)
                reportMissingPermission()
                startRetrying()
            }
            onStateChanged?()
        }

        profileSelection.start()

        if preferences.isEnabled, !activate() {
            reportMissingPermission()
            startRetrying()
        }
        onStateChanged?()
    }

    private func refreshApplication() {
        if !actionAvailability.canUse(.macAction) { actionRunner.cancelAll() }
        monitor.updateApplication(
            license.hasProAccess
                ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil)
        onStateChanged?()
    }

    func shutDown() {
        sync.stop()
        if let profileObserver { profileStore.removeObserver(profileObserver) }
        profileObserver = nil
        if let applicationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver)
        }
        applicationObserver = nil
        licenseObserver = nil
        actionRunner.cancelAll()
        license.stop()
        stopRetrying()
        stopRemapRetrying()
        profileSelection.stop()
        profileSelection.onChange = nil
        remapGeneration += 1
        monitor.onStopped = nil
        monitor.onCapsLockReleased = nil
        monitor.stop(immediately: true)
        remapper.revert(waitUntilFinished: true)
        accessibility.stopMonitoring()
    }

    @discardableResult
    private func activate() -> Bool {
        guard preferences.isEnabled else { return false }

        monitor.update(isEnabled: true)
        guard monitor.start() else { return false }
        reconcileRemap()
        return true
    }

    /// After a restart, macOS can briefly report missing access that Tenuo has.
    private func reportMissingPermission() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, preferences.isEnabled, !isTrusted else { return }
            onPermissionMissing?()
        }
    }

    private func startRetrying() {
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.preferences.isEnabled else { return }
                guard self.activate() else { return }

                self.log.info("Accessibility granted; tap started without a relaunch")
                self.stopRetrying()
                self.onPermissionGranted?()
                self.onStateChanged?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func stopRetrying() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    private func startRemapRetrying() {
        guard remapRetryTimer == nil else { return }
        let timer = Timer(timeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reconcileRemap()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        remapRetryTimer = timer
    }

    private func stopRemapRetrying() {
        remapRetryTimer?.invalidate()
        remapRetryTimer = nil
    }

    private func deactivate(immediately: Bool = false) {
        actionRunner.cancelAll()
        remapGeneration += 1
        capsLockRemapReady = false
        monitor.stop(waitingForRemap: !immediately, immediately: immediately)
        reconcileRemap()
    }

    private var requiresCapsLockRemap: Bool {
        profileSelection.current.profile.requiresCapsLockRemap
    }

    private func reconcileRemap() {
        remapGeneration += 1
        let generation = remapGeneration

        guard preferences.isEnabled, monitor.isRunning else {
            capsLockRemapReady = false
            capsLockFailingSince = nil
            stopRemapRetrying()
            revertRemapWhenReleased()
            onStateChanged?()
            return
        }

        guard requiresCapsLockRemap else {
            capsLockRemapReady = true
            capsLockFailingSince = nil
            stopRemapRetrying()
            revertRemapWhenReleased()
            onStateChanged?()
            return
        }

        capsLockRemapReady = false
        remapper.ensureApplied { [weak self] success in
            guard let self else { return }
            // Hardware state follows completed queue operations, even when
            // a newer profile makes this readiness callback obsolete.
            if success { monitor.capsLockRemapIsInstalled = true }
            guard generation == remapGeneration else { return }
            guard preferences.isEnabled, monitor.isRunning, requiresCapsLockRemap else { return }

            capsLockRemapReady = success
            if success {
                capsLockFailingSince = nil
                stopRemapRetrying()
                log.info("Caps Lock mapping is ready")
            } else {
                log.error("Caps Lock mapping is unavailable; retrying")
                if capsLockFailingSince == nil { capsLockFailingSince = Date() }
                startRemapRetrying()
            }
            onStateChanged?()
        }
    }

    private func revertRemapWhenReleased() {
        // F18 is the release identity of a bridged Caps Lock. Removing the
        // bridge during that press can turn its key-up into a Caps Lock event.
        guard !monitor.isCapsLockHeld else { return }
        let generation = remapGeneration
        remapper.revert(deferWhileCapsLockHeld: monitor.isRunning) { [weak self] success in
            guard let self else { return }
            if success { monitor.remapWasRemoved() }
            guard generation == remapGeneration else { return }
            if success {
                stopRemapRetrying()
            } else {
                startRemapRetrying()
            }
        }
    }

    private func applySettings() {
        monitor.update(isEnabled: preferences.isEnabled)

        if preferences.isEnabled {
            if activate() {
                stopRetrying()
            } else {
                startRetrying()
            }
        } else {
            stopRetrying()
            stopRemapRetrying()
            deactivate()
        }
        onStateChanged?()
    }

    private func applyEffectiveProfile(_ profile: Profile) {
        monitor.update(profile: profile)
        reconcileRemap()
        onStateChanged?()
    }

    func toggleEnabled() {
        preferences.isEnabled.toggle()
    }

    func toggleLaunchAtLogin() {
        launchAtLogin.setEnabled(!launchAtLogin.isRegistered)
        onStateChanged?()
    }

    func openAccessibilitySettings() {
        accessibility.openSystemSettings()
    }

    deinit {
        retryTimer?.invalidate()
        remapRetryTimer?.invalidate()
    }
}
