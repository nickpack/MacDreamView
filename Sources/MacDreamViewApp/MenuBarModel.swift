import AppKit
import CaptureKit
import ColourEngine
import GoveeKit
import Observation
import OSLog
import ServiceManagement
import SyncEngine

/// Remembers a display by UUID when it is unique, with a session-only fallback
/// for displays that macOS cannot distinguish by UUID.
struct MonitorChoice: Codable {
    let persistentID: String?
    let name: String
    private(set) var sessionID: CGDirectDisplayID?

    private enum CodingKeys: String, CodingKey { case persistentID, name }

    init(_ display: CaptureDisplay, among displays: [CaptureDisplay]) {
        let uniqueID = displays.filter { $0.persistentID == display.persistentID }.count == 1
        persistentID = uniqueID ? display.persistentID : nil
        name = display.name
        sessionID = display.id
    }

    func resolve(in displays: [CaptureDisplay]) -> CaptureDisplay? {
        if let persistentID {
            let matching = displays.filter { $0.persistentID == persistentID }
            if matching.count == 1 { return matching.first }
            return matching.first { $0.id == sessionID }
        }
        return displays.first { $0.id == sessionID && $0.name == name }
    }
}

/// A saved light selection. Discovered devices keep their identity when their IP changes.
struct DeviceChoice: Codable, Equatable, Identifiable {
    let id: String
    let ip: String
    let isManual: Bool
    let model: DreamViewModel

    private enum CodingKeys: String, CodingKey { case id, ip, isManual, model }

    init?(_ device: GoveeDevice) {
        guard let model = DreamViewModel(rawValue: device.sku.uppercased()) else { return nil }
        id = device.id
        ip = device.ip
        isManual = false
        self.model = model
    }

    init(ip: String, model: DreamViewModel) {
        // Keep saved orientation settings attached to manual H6056 devices from older versions.
        id = model == .h6056 ? "manual:\(ip)" : "manual:\(model.rawValue):\(ip)"
        self.ip = ip
        isManual = true
        self.model = model
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        ip = try values.decode(String.self, forKey: .ip)
        isManual = try values.decode(Bool.self, forKey: .isManual)
        // Older versions could only save H6056 devices.
        model = try values.decodeIfPresent(DreamViewModel.self, forKey: .model) ?? .h6056
    }

    var label: String {
        let status = model.isPreview ? " · Preview" : ""
        return "\(model.rawValue) (\(ip))\(status)"
    }
}

@MainActor
@Observable
final class MenuBarModel {
    // Tests can replace these system calls without showing a permission prompt or using a real light.
    struct Services {
        let connectedDisplays: @MainActor () -> [CaptureDisplay]
        let isRecordingGranted: @MainActor () -> Bool
        let requestRecording: @MainActor () -> Bool
        /// Takes the last known addresses of the selected lights.
        let discover: @Sendable ([String]) async throws -> [GoveeDevice]
        /// Reports a problem with a device by IP, or nil once it has recovered.
        let sync: @Sendable ([SyncConfiguration], @escaping @Sendable (String, String?) -> Void) async throws -> Void
        var statuses: @Sendable ([String]) async -> [String: GoveeStatus] = { _ in [:] }
        var restore: @Sendable (String, GoveeStatus) async -> Void = { _, _ in }
        var powerOff: @Sendable (String) async -> Void = { _ in }
        var isLoginItem: @MainActor () -> Bool = { false }
        var setLoginItem: @MainActor (Bool) throws -> Void = { _ in }

        static let live = Services(
            connectedDisplays: CaptureDisplays.connected,
            isRecordingGranted: { ScreenRecordingPermission.isGranted },
            requestRecording: ScreenRecordingPermission.request,
            discover: { try await GoveeClient().discover(knownAddresses: $0) },
            sync: { configurations, report in
                try await ScreenLightingSync(configurations: configurations, keepsRetrying: true).runGroup(observe: { ip, event in
                    switch event {
                    case .retry(let attempt, let delay, let reason) where attempt > 3:
                        report(ip, """
                            \(reason) Trying again every \(delay) seconds. Check that the light has power and that \
                            MacDreamView is allowed in System Settings > Privacy & Security > Local Network.
                            """)
                    case .recovered:
                        report(ip, nil)
                    default:
                        break
                    }
                }, onDeviceFailure: { report($0, $1) })
            },
            statuses: { (try? await GoveeClient().statuses(ips: $0)) ?? [:] },
            restore: { ip, status in try? await GoveeClient().restore(ip: ip, status: status) },
            powerOff: { ip in try? await GoveeClient().powerOffAfterStream(ip: ip) },
            isLoginItem: { SMAppService.mainApp.status == .enabled },
            setLoginItem: { enabled in
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                if enabled, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        )
    }

    struct Timing {
        /// Waits between attempts to restart a failed capture. The last one repeats.
        var captureRetries: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30)]
        /// Waits between scans while a selected light is missing. The last one repeats.
        var rescans: [Duration] = [.seconds(5), .seconds(15), .seconds(30), .seconds(60)]
        /// A capture that ran this long starts again from the shortest wait.
        var healthyRun: Duration = .seconds(60)
    }

    /// Reasons the display is not being watched.
    enum Suspension: Hashable {
        case displaySleep, systemSleep, screenLock, inactiveSession
    }

    private struct Target: Equatable {
        let displayID: CGDirectDisplayID
        let displaySize: CGSize
        let devices: [DeviceTarget]
        let settings: LightingSettings
    }

    private struct DeviceTarget: Equatable {
        let ip: String
        let model: DreamViewModel
        let orientation: DreamViewOrientation
    }

    /// How a light looked before sync took it over.
    private struct SavedLight {
        let deviceID: String?
        /// Nil if the light did not report its status.
        let status: GoveeStatus?
    }

    private let defaults: UserDefaults
    private let services: Services
    private let timing: Timing
    private let logger = Logger(subsystem: "org.macdreamview.app", category: "Sync")

    private(set) var displays: [CaptureDisplay] = []
    private(set) var devices: [DeviceChoice] = []
    private(set) var monitor: MonitorChoice?
    private(set) var selectedDevices: [DeviceChoice] = []
    private(set) var discovering = false
    private(set) var discoveryIssue: String?
    private(set) var permissionNeeded = false
    private(set) var syncing = false
    private(set) var syncIssue: String?
    private(set) var deviceIssues: [String: String] = [:]
    private(set) var isPaused: Bool
    private(set) var settings = LightingSettings()
    private(set) var restoresLights: Bool
    private(set) var turnsOffOnSleep: Bool
    private(set) var launchesAtLogin = false
    private var orientations: [String: DreamViewOrientation] = [:]

    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    // Check saved discovery addresses again after a relaunch, in case DHCP reassigned one.
    private var knownDeviceIDs: Set<String> = []
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    // The selection can change while the last sync task is releasing its devices.
    @ObservationIgnored private var desired: Target?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var suspensions: Set<Suspension> = []
    @ObservationIgnored private var savedLights: [String: SavedLight] = [:]
    // Discovery and status queries listen on the same port, so each waits for the other.
    @ObservationIgnored private var statusTask: Task<[String: GoveeStatus], Never>?
    @ObservationIgnored private var captureRetryTask: Task<Void, Never>?
    @ObservationIgnored private var captureFailures = 0
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var rescans = 0

    init(defaults: UserDefaults = .standard, services: Services = .live, timing: Timing = .init()) {
        self.defaults = defaults
        self.services = services
        self.timing = timing
        isPaused = defaults.bool(forKey: "paused")
        restoresLights = defaults.object(forKey: "restoresLights") as? Bool ?? true
        turnsOffOnSleep = defaults.object(forKey: "turnsOffOnSleep") as? Bool ?? true
        if let data = defaults.data(forKey: "lighting") {
            settings = (try? JSONDecoder().decode(LightingSettings.self, from: data)) ?? .init()
        }
        if let data = defaults.data(forKey: "monitor") {
            monitor = try? JSONDecoder().decode(MonitorChoice.self, from: data)
        }
        if let data = defaults.data(forKey: "selectedDevices"),
           let choices = try? JSONDecoder().decode([DeviceChoice].self, from: data) {
            selectedDevices = choices
        } else if let data = defaults.data(forKey: "device"),
                  let previous = try? JSONDecoder().decode(DeviceChoice.self, from: data) {
            selectedDevices = [previous]
        }
        if let data = defaults.data(forKey: "orientations") {
            orientations = (try? JSONDecoder().decode([String: DreamViewOrientation].self, from: data)) ?? [:]
        }
    }

    var selectedDisplay: CaptureDisplay? { monitor?.resolve(in: displays) }

    var deviceOptions: [DeviceChoice] {
        // Keep selected lights visible even when a scan misses them.
        let manualAddresses = Set(selectedDevices.filter(\.isManual).map(\.ip))
        let visible = devices.filter { !manualAddresses.contains($0.ip) }
        let missing = selectedDevices.filter { choice in !visible.contains { $0.id == choice.id } }
        return (visible + missing).sorted { $0.label < $1.label }
    }

    func isSelected(_ choice: DeviceChoice) -> Bool {
        selectedDevices.contains { $0.id == choice.id }
    }

    func hasAddress(_ choice: DeviceChoice) -> Bool {
        if choice.isManual { return true }
        return knownDeviceIDs.contains(choice.id) && !devices.contains { $0.ip == choice.ip && $0.id != choice.id }
    }

    func orientation(for choice: DeviceChoice) -> DreamViewOrientation {
        orientations[choice.id] ?? .init()
    }

    func setOrientation(_ orientation: DreamViewOrientation, for choice: DeviceChoice) {
        guard isSelected(choice) else { return }
        orientations[choice.id] = orientation
        save(orientations, key: "orientations")
        reconcile()
    }

    func refreshDisplays() {
        displays = services.connectedDisplays()
        reconcile()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        defaults.set(paused, forKey: "paused")
        reconcile(prompt: !paused, restartFailed: !paused)
    }

    func setSettings(_ settings: LightingSettings) {
        self.settings = settings
        save(settings, key: "lighting")
        reconcile()
    }

    func setRestoresLights(_ enabled: Bool) {
        restoresLights = enabled
        defaults.set(enabled, forKey: "restoresLights")
    }

    func setTurnsOffOnSleep(_ enabled: Bool) {
        turnsOffOnSleep = enabled
        defaults.set(enabled, forKey: "turnsOffOnSleep")
    }

    func refreshLoginItem() {
        launchesAtLogin = services.isLoginItem()
    }

    func setLaunchesAtLogin(_ enabled: Bool) throws {
        defer { refreshLoginItem() }
        try services.setLoginItem(enabled)
    }

    /// Releases the lights while nobody can see the display.
    func suspend(_ reason: Suspension) {
        suspensions.insert(reason)
        reconcile()
    }

    /// Starts again once every reason for suspending has ended.
    func resume(_ reasons: Suspension...) {
        guard !suspensions.isEmpty else { return }
        suspensions.subtract(reasons)
        guard suspensions.isEmpty, !quitting else { return }
        captureFailures = 0
        rescans = 0
        displays = services.connectedDisplays()
        reconcile(restartFailed: true)
        scheduleRescan()
    }

    func discover() {
        guard !discovering, !quitting else { return }
        discovering = true
        discoveryIssue = nil
        rescanTask?.cancel()
        rescanTask = nil
        let addresses = Array(Set(selectedDevices.map(\.ip).filter(GoveeLAN.isUnicastIPv4))).sorted()
        discoveryTask = Task { [weak self, statusTask, discover = services.discover] in
            _ = await statusTask?.value
            let found: [GoveeDevice]
            do {
                found = try await discover(addresses)
            } catch {
                guard let self, !quitting else { return }
                discovering = false
                discoveryTask = nil
                if !(error is CancellationError) { discoveryIssue = error.localizedDescription }
                scheduleRescan()
                return
            }

            guard let self, !quitting else { return }
            devices = found.compactMap(DeviceChoice.init).sorted { $0.label < $1.label }
            let refreshed = selectedDevices.map { choice in
                guard !choice.isManual, let found = devices.first(where: { $0.id == choice.id }) else {
                    return choice
                }
                knownDeviceIDs.insert(found.id)
                return found
            }
            if refreshed != selectedDevices {
                selectedDevices = refreshed
                save(selectedDevices, key: "selectedDevices")
            }
            discovering = false
            discoveryTask = nil
            reconcile()
            scheduleRescan()
        }
    }

    /// Looks again later if a selected light has not been found, or has stopped
    /// responding and may have moved to a new address.
    private func scheduleRescan() {
        let isMissing = selectedDevices.contains { !$0.isManual && (!hasAddress($0) || deviceIssues[$0.ip] != nil) }
        guard isMissing else {
            rescans = 0
            return
        }
        guard rescanTask == nil, !discovering, !quitting, suspensions.isEmpty,
              let delay = timing.rescans.isEmpty ? nil : timing.rescans[min(rescans, timing.rescans.count - 1)] else { return }
        rescans += 1
        rescanTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, !Task.isCancelled else { return }
            rescanTask = nil
            if suspensions.isEmpty { discover() }
        }
    }

    func select(_ display: CaptureDisplay?) {
        monitor = display.map { MonitorChoice($0, among: displays) }
        // A session ID alone cannot identify a monitor across login sessions.
        save(monitor?.persistentID != nil ? monitor : nil, key: "monitor")
        reconcile(prompt: true, restartFailed: true)
    }

    func toggle(_ choice: DeviceChoice) {
        if isSelected(choice) {
            selectedDevices.removeAll { $0.id == choice.id }
            applyDeviceSelection()
        } else {
            add(choice)
        }
    }

    func add(_ choice: DeviceChoice) {
        let resolved = devices.first { $0.ip == choice.ip && $0.model == choice.model } ?? choice
        if !resolved.isManual { knownDeviceIDs.insert(resolved.id) }
        selectedDevices.removeAll { $0.id == resolved.id || $0.ip == resolved.ip }
        selectedDevices.append(resolved)
        applyDeviceSelection()
    }

    func clearDevices() {
        selectedDevices.removeAll()
        applyDeviceSelection()
    }

    private func applyDeviceSelection() {
        save(selectedDevices, key: "selectedDevices")
        reconcile(prompt: true)
    }

    func requestPermission() {
        _ = services.requestRecording()
        reconcile(restartFailed: true)
    }

    func retry() {
        reconcile(prompt: true, restartFailed: true)
    }

    /// Returns the task AppKit should wait for before allowing the process to quit.
    func beginTermination() -> Task<Void, Never>? {
        quitting = true
        captureRetryTask?.cancel()
        rescanTask?.cancel()
        discoveryTask?.cancel()
        syncTask?.cancel()
        return syncTask
    }

    private func save<Value: Encodable>(_ value: Value?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func reconcile(prompt: Bool = false, restartFailed: Bool = false) {
        guard !quitting else { return }
        if prompt {
            // Someone is using the menu, so a missed wake or unlock notification must not hold sync back.
            suspensions.removeAll()
            captureFailures = 0
        }
        let display = selectedDisplay
        var addresses: Set<String> = []
        // A discovered device takes precedence over a saved manual alias.
        let resolved = selectedDevices.sorted {
            if $0.isManual != $1.isManual { return !$0.isManual }
            return $0.id < $1.id
        }.compactMap { choice -> DeviceTarget? in
            guard hasAddress(choice), addresses.insert(choice.ip).inserted else { return nil }
            return DeviceTarget(ip: choice.ip, model: choice.model, orientation: orientation(for: choice))
        }
        let haveSelection = display != nil && !resolved.isEmpty
        if prompt, haveSelection, !isPaused, !services.isRecordingGranted() {
            _ = services.requestRecording()
        }
        permissionNeeded = haveSelection && !services.isRecordingGranted()

        let target: Target?
        if let display, !resolved.isEmpty, !permissionNeeded, !isPaused, suspensions.isEmpty {
            target = Target(displayID: display.id, displaySize: display.bounds.size, devices: resolved, settings: settings)
        } else {
            target = nil
        }
        let retry = restartFailed && target != nil && (syncTask == nil || !deviceIssues.isEmpty)
        guard desired != target || retry else { return }
        captureRetryTask?.cancel()
        captureRetryTask = nil
        desired = target
        generation += 1
        syncIssue = nil
        deviceIssues.removeAll()
        if let syncTask {
            syncTask.cancel()
        } else {
            startDesired()
        }
    }

    private func startDesired() {
        guard let target = desired, !quitting else { return }
        let revision = generation
        syncing = true
        syncTask = Task { [weak self, sync = services.sync] in
            var failure: (any Error)?
            var started: ContinuousClock.Instant?
            do {
                await self?.saveLights(for: target)
                try Task.checkCancellation()
                started = .now
                let capture = try DisplayCaptureConfiguration()
                let adjustments = try target.settings.adjustments()
                let configurations = try target.devices.map { device in
                    let variant = device.model.primaryVariant
                    return try SyncConfiguration(displayID: target.displayID, deviceIP: device.ip, capture: capture,
                                                 layout: variant.samplingLayout(depth: target.settings.edgeDepth),
                                                 adjustments: adjustments,
                                                 ignoresBlackBars: target.settings.ignoresBlackBars,
                                                 profile: variant.capability(),
                                                 mapping: variant.mapping(orientation: device.orientation))
                }
                try await sync(configurations) { [weak self] ip, reason in
                    Task { @MainActor [weak self] in
                        // A late callback from the previous selection belongs to that run.
                        guard let self, revision == generation, !quitting else { return }
                        deviceIssues[ip] = reason
                        if let reason {
                            logger.error("Device \(ip, privacy: .private): \(reason, privacy: .public)")
                        }
                        scheduleRescan()
                    }
                }
            } catch is CancellationError {
                // Selection changes and application quit cancel after stream release.
            } catch {
                failure = error
            }
            guard let self else { return }
            await releaseLights(after: target)
            syncTask = nil
            syncing = false
            if let failure {
                logger.error("\(failure.localizedDescription, privacy: .public)")
                if revision == generation {
                    syncIssue = failure.localizedDescription
                    if let started, started.duration(to: .now) >= timing.healthyRun { captureFailures = 0 }
                    scheduleCaptureRetry(after: failure)
                }
            }
            // A newer selection can only start after the previous group has been released.
            if revision != generation { startDesired() }
        }
    }

    /// Restarts capture after a failure that may be temporary, such as a display change.
    private func scheduleCaptureRetry(after failure: any Error) {
        // Trying again cannot fix a bad configuration, and stopping the capture in macOS is a choice.
        guard !quitting, !(failure is SyncError), !DisplayCapture.wasStoppedByUser(failure),
              !timing.captureRetries.isEmpty else { return }
        let delay = timing.captureRetries[min(captureFailures, timing.captureRetries.count - 1)]
        captureFailures += 1
        captureRetryTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, !Task.isCancelled else { return }
            captureRetryTask = nil
            reconcile(restartFailed: true)
        }
    }

    /// Records how each light looked, once, before sync first changes it.
    private func saveLights(for target: Target) async {
        let unsaved = target.devices.map(\.ip).filter { savedLights[$0] == nil }
        guard restoresLights, !unsaved.isEmpty else { return }
        while let discoveryTask, !Task.isCancelled { await discoveryTask.value }
        guard !Task.isCancelled else { return }
        let task = Task { [statuses = services.statuses] in await statuses(unsaved) }
        statusTask = task
        let found = await task.value
        statusTask = nil
        // If the run was cancelled here, sync never touched these lights.
        guard !Task.isCancelled else { return }
        for ip in unsaved {
            savedLights[ip] = SavedLight(deviceID: selectedDevices.first { $0.ip == ip }?.id, status: found[ip])
        }
    }

    /// Finishes with lights that the next run will not use. Lights that are only
    /// restarting keep their saved state, so changing a setting does not flash them.
    private func releaseLights(after target: Target) async {
        let next = Set(quitting ? [] : desired?.devices.map(\.ip) ?? [])
        let released = Set(target.devices.map(\.ip)).union(savedLights.keys).subtracting(next)
        let turnOff = !quitting && !suspensions.isEmpty && turnsOffOnSleep
        // Cleanup has to finish even though the sync task has been cancelled.
        var work: [Task<Void, Never>] = []
        for ip in released {
            // Another light may have taken over this address since sync started.
            let owner = devices.first { $0.ip == ip }?.id
            let saved = savedLights[ip]
            if let owner, let saved, let deviceID = saved.deviceID, !deviceID.hasPrefix("manual:"), owner != deviceID {
                savedLights[ip] = nil
            } else if turnOff {
                // Keep the saved state for when sync stops after waking.
                work.append(Task { [powerOff = services.powerOff] in await powerOff(ip) })
            } else {
                savedLights[ip] = nil
                if restoresLights, let status = saved?.status {
                    work.append(Task { [restore = services.restore] in await restore(ip, status) })
                }
            }
        }
        for task in work { await task.value }
    }
}
