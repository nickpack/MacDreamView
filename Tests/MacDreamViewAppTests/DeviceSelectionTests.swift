import Foundation
import Testing
@testable import MacDreamViewApp

@MainActor
struct DeviceSelectionTests {
    @Test func upgradesSingleSelectionAndPersistsTheWholeGroup() throws {
        let key = "org.macdreamview.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let old = Data(#"{"id":"manual:192.0.2.1","ip":"192.0.2.1","isManual":true}"#.utf8)
        defaults.set(old, forKey: "device")

        let model = MenuBarModel(defaults: defaults)
        let first = try #require(model.selectedDevices.first)
        let second = DeviceChoice(ip: "192.0.2.2", model: .h6609)
        #expect(first.model == .h6056)
        model.toggle(second)
        #expect(model.selectedDevices == [first, second])
        #expect(MenuBarModel(defaults: defaults).selectedDevices == [first, second])

        model.toggle(first)
        #expect(MenuBarModel(defaults: defaults).selectedDevices == [second])
        model.clearDevices()
        #expect(MenuBarModel(defaults: defaults).selectedDevices.isEmpty)
    }

    @Test func replacingAnAddressKeepsOneDeviceOutputAndItsOwnOrientation() throws {
        let key = "org.macdreamview.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let model = MenuBarModel(defaults: defaults)

        let first = DeviceChoice(ip: "192.0.2.1", model: .h6056)
        let anotherModel = DeviceChoice(ip: "192.0.2.1", model: .h6047)
        let second = DeviceChoice(ip: "192.0.2.2", model: .h6047)
        model.add(first)
        model.add(second)
        var orientation = model.orientation(for: second)
        orientation.swapBars = true
        model.setOrientation(orientation, for: second)
        model.add(anotherModel)
        #expect(model.selectedDevices == [second, anotherModel])
        #expect(model.orientation(for: second).swapBars)
        #expect(!model.orientation(for: anotherModel).swapBars)
    }
}
