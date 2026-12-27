import AppKit
import CaptureKit
import GoveeKit
import SwiftUI
import SyncEngine

@main
struct MacDreamViewApp: App {
    @NSApplicationDelegateAdaptor(MenuBarDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            SelectionMenu(model: delegate.model, showAbout: delegate.showAbout)
        } label: {
            Image(nsImage: delegate.model.syncing ? MenuBarMark.active : MenuBarMark.inactive)
                .accessibilityLabel("MacDreamView")
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
private final class MenuBarDelegate: NSObject, NSApplicationDelegate {
    let model = MenuBarModel()
    private var waitingForTermination = false
    private var terminationFinished = false
    private var aboutWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        observeSleep()
        model.refreshLoginItem()
        model.refreshDisplays()
        model.discover()
    }

    private func observeSleep() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        for (center, name, action) in [
            (workspace, NSWorkspace.screensDidSleepNotification, #selector(displaysDidSleep)),
            (workspace, NSWorkspace.screensDidWakeNotification, #selector(displaysDidWake)),
            (workspace, NSWorkspace.willSleepNotification, #selector(systemWillSleep)),
            (workspace, NSWorkspace.didWakeNotification, #selector(systemDidWake)),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, #selector(sessionDidResign)),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, #selector(sessionDidBecomeActive)),
            // macOS has no public notification for the lock screen. These names are long-standing.
            (distributed, Notification.Name("com.apple.screenIsLocked"), #selector(screenDidLock)),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), #selector(screenDidUnlock))
        ] {
            center.addObserver(self, selector: action, name: name, object: nil)
        }
    }

    @objc private func displaysDidSleep() { model.suspend(.displaySleep) }
    @objc private func displaysDidWake() { model.resume(.displaySleep) }
    @objc private func systemWillSleep() { model.suspend(.systemSleep) }
    @objc private func systemDidWake() { model.resume(.systemSleep) }
    @objc private func sessionDidResign() { model.suspend(.inactiveSession) }
    @objc private func sessionDidBecomeActive() { model.resume(.inactiveSession) }
    @objc private func screenDidLock() { model.suspend(.screenLock) }
    // Unlocking takes an awake display and an active session, so clear anything left behind.
    @objc private func screenDidUnlock() {
        model.resume(.screenLock, .displaySleep, .systemSleep, .inactiveSession)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        model.refreshDisplays()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshDisplays()
    }

    func showAbout() {
        if aboutWindow == nil {
            let controller = NSHostingController(rootView: AboutView())
            let window = NSWindow(contentViewController: controller)
            window.title = "About MacDreamView"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setContentSize(controller.view.fittingSize)
            window.center()
            aboutWindow = window
        }
        NSApp.activate()
        aboutWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForTermination { return .terminateLater }
        guard let work = model.beginTermination() else { return .terminateNow }
        waitingForTermination = true
        // Keep the process alive so the sync engine can send the disable packets.
        Task {
            await work.value
            finishTermination()
        }
        // Do not let a stuck capture or network call block logging out.
        Task {
            try? await Task.sleep(for: .seconds(3))
            finishTermination()
        }
        return .terminateLater
    }

    private func finishTermination() {
        guard !terminationFinished else { return }
        terminationFinished = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}

private struct SelectionMenu: View {
    let model: MenuBarModel
    let showAbout: () -> Void

    var body: some View {
        monitorMenu
        deviceMenu
        settingsMenu

        Divider()
        Button(model.isPaused ? "Resume Sync" : "Pause Sync") { model.setPaused(!model.isPaused) }
        Divider()
        Button("About MacDreamView…", action: showAbout)
        Button("Quit MacDreamView") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var monitorMenu: some View {
        Menu {
            if model.displays.isEmpty { Text("No monitors available") }
            ForEach(model.displays) { display in
                selection(displayLabel(display), selected: model.selectedDisplay?.id == display.id) {
                    model.select(display)
                }
            }
            if let monitor = model.monitor, model.selectedDisplay == nil {
                Text("\(monitor.name) is disconnected")
            }
            Divider()
            selection("No Monitor", selected: model.monitor == nil) { model.select(nil as CaptureDisplay?) }
            if model.permissionNeeded {
                Button("Allow Screen Recording…") { model.requestPermission() }
            }
        } label: {
            Label("Monitor", systemImage: "display")
        }
    }

    private var deviceMenu: some View {
        Menu {
            ForEach(model.deviceOptions) { device in
                let selected = model.isSelected(device)
                let unavailable = selected && !model.discovering && !model.hasAddress(device)
                let title = unavailable ? "\(device.label) · Unavailable" : device.label
                Toggle(title, isOn: Binding(
                    get: { model.isSelected(device) },
                    set: { enabled in
                        if enabled != model.isSelected(device) { model.toggle(device) }
                    }
                ))
            }
            if model.discovering {
                Text("Searching the local network…")
            } else if model.deviceOptions.isEmpty, model.discoveryIssue == nil {
                Text("No supported devices found")
            }
            Divider()
            selection("No Devices", selected: model.selectedDevices.isEmpty) { model.clearDevices() }
            Divider()
            Button("Refresh Devices") { model.discover() }
                .disabled(model.discovering)
            Button("Connect by IP Address…") { enterAddress() }
            if !model.selectedDevices.isEmpty {
                Menu("Zone Layout") {
                    if model.selectedDevices.count == 1, let device = model.selectedDevices.first {
                        layoutOptions(for: device)
                    } else {
                        ForEach(model.selectedDevices) { device in
                            Menu(device.label) { layoutOptions(for: device) }
                        }
                    }
                }
            }
            if let issue = model.discoveryIssue {
                Button("Discovery Error…") { show(title: "Device Discovery", detail: issue) }
            }
            if !model.deviceIssues.isEmpty {
                Button("Device Errors…") {
                    let messages = model.deviceIssues.keys.sorted().compactMap { ip in
                        model.deviceIssues[ip].map { "\(ip)\n\($0)" }
                    }
                    show(title: "Device Errors", detail: messages.joined(separator: "\n\n"))
                }
            } else if let issue = model.syncIssue {
                Button("Sync Error…") { show(title: "Synchronisation", detail: issue) }
            }
            if model.syncIssue != nil || !model.deviceIssues.isEmpty {
                Button("Retry Sync") { model.retry() }
            }
        } label: {
            Label("Govee Device", systemImage: "lightbulb.led")
        }
    }

    private var settingsMenu: some View {
        Menu {
            Picker("Brightness", selection: setting(\.brightnessPercent)) {
                ForEach(LightingSettings.brightnessOptions, id: \.self) { Text("\($0)%").tag($0) }
            }
            Picker("Saturation", selection: setting(\.saturationPercent)) {
                ForEach(LightingSettings.saturationOptions, id: \.self) { Text("\($0)%").tag($0) }
            }
            Picker("Smoothing", selection: setting(\.smoothingMilliseconds)) {
                ForEach(LightingSettings.smoothingOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) ms").tag($0) }
            }
            Picker("Edge Depth", selection: setting(\.edgeDepthPercent)) {
                ForEach(LightingSettings.edgeDepthOptions, id: \.self) { Text("\($0)%").tag($0) }
            }
            Toggle("Ignore Black Bars", isOn: setting(\.ignoresBlackBars))
            Button("Reset Colour Settings") { model.setSettings(.init()) }
            Divider()
            Toggle("Turn Off Lights When Display Sleeps", isOn: Binding(
                get: { model.turnsOffOnSleep }, set: { model.setTurnsOffOnSleep($0) }
            ))
            Toggle("Restore Lights When Sync Stops", isOn: Binding(
                get: { model.restoresLights }, set: { model.setRestoresLights($0) }
            ))
            Toggle("Launch at Login", isOn: Binding(get: { model.launchesAtLogin }, set: { enabled in
                do {
                    try model.setLaunchesAtLogin(enabled)
                } catch {
                    show(title: "Launch at Login", detail: error.localizedDescription)
                }
            }))
        } label: {
            Label("Settings", systemImage: "slider.horizontal.3")
        }
    }

    private func setting<Value>(_ field: WritableKeyPath<LightingSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: field] }, set: { value in
            var settings = model.settings
            settings[keyPath: field] = value
            model.setSettings(settings)
        })
    }

    private func selection(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func displayLabel(_ display: CaptureDisplay) -> String {
        let duplicates = model.displays.filter { $0.name == display.name }
        return duplicates.count > 1 ? "\(display.name) (ID \(display.id))" : display.name
    }

    @ViewBuilder
    private func layoutOptions(for device: DeviceChoice) -> some View {
        if device.model.isStrip {
            Toggle("Reverse Strip Direction", isOn: orientationBinding(\.reverseStrip, for: device))
            if let layout = try? device.model.samplingLayout() {
                Picker("First Screen Zone", selection: orientationBinding(\.stripStart, for: device)) {
                    ForEach(Array(layout.regions.enumerated()), id: \.offset) { index, region in
                        Text(region.name.replacingOccurrences(of: "-", with: " ").capitalized).tag(index + 1)
                    }
                }
            }
        } else {
            Toggle("Swap Left and Right Bars", isOn: orientationBinding(\.swapBars, for: device))
            Toggle("Flip Left Bar", isOn: orientationBinding(\.flipLeft, for: device))
            Toggle("Flip Right Bar", isOn: orientationBinding(\.flipRight, for: device))
        }
        Divider()
        Button("Reset Layout") { model.setOrientation(.init(), for: device) }
    }

    private func orientationBinding<Value>(
        _ field: WritableKeyPath<DreamViewOrientation, Value>, for device: DeviceChoice
    ) -> Binding<Value> {
        Binding(get: { model.orientation(for: device)[keyPath: field] }, set: { value in
            var orientation = model.orientation(for: device)
            orientation[keyPath: field] = value
            model.setOrientation(orientation, for: device)
        })
    }

    private func enterAddress() {
        let alert = NSAlert()
        alert.messageText = "Connect to a Govee Device"
        let input = NSTextField(string: "")
        input.placeholderString = "192.168.1.50"
        let models = DreamViewModel.allCases
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        for device in models {
            let status = device.isPreview ? " · Preview" : ""
            picker.addItem(withTitle: "\(device.rawValue) \(device.name)\(status)")
        }
        picker.selectItem(at: models.firstIndex(of: model.selectedDevices.last?.model ?? .h6056) ?? 0)
        let fields = NSStackView(views: [picker, input])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 8
        input.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        fields.frame.size = fields.fittingSize
        alert.accessoryView = fields
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let ip = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GoveeLAN.isUnicastIPv4(ip) else {
            show(title: "Invalid Address", detail: "Enter the device’s IPv4 address, such as 192.168.1.50.")
            return
        }
        guard models.indices.contains(picker.indexOfSelectedItem) else { return }
        model.add(DeviceChoice(ip: ip, model: models[picker.indexOfSelectedItem]))
    }

    private func show(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
