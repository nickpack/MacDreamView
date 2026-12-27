import AppKit
import Foundation
@testable import MacDreamViewApp
import Testing

@MainActor
struct AppPresentationTests {
    @Test func aboutReadsVersionAttributionAndLicenceFromTheAppBundle() throws {
        let licence = "MIT License\nSample text for the bundle fixture."
        try withBundle(info: [
            "CFBundleShortVersionString": "0.4.1",
            "CFBundleVersion": "17",
            "NSHumanReadableCopyright": "© 2026 Nikki James Pack"
        ], licence: licence) { bundle in
            let about = AboutView(bundle: bundle)
            #expect(about.version == "Version 0.4.1 (17)")
            #expect(about.licence == licence)
            #expect(about.attribution == "© 2026 Nikki James Pack")
        }
    }

    @Test func aboutHandlesDevelopmentBundlesAndMissingResourceFiles() throws {
        try withBundle(info: ["CFBundleShortVersionString": "0.4.1"]) { bundle in
            let about = AboutView(bundle: bundle)
            #expect(about.version == "Version 0.4.1")
            #expect(about.attribution == "Nikki James Pack")
            #expect(about.licence == nil)
        }
        try withBundle(info: [:]) { bundle in
            #expect(AboutView(bundle: bundle).version == "Development build")
        }
    }

    @Test func menuBarMarkKeepsItsMonitorAndLightsUpBothBarsWhenActive() throws {
        let inactive = MenuBarMark.inactive
        let active = MenuBarMark.active
        #expect(inactive.isTemplate)
        #expect(active.isTemplate)
        #expect(inactive.size == CGSize(width: 21, height: 16))
        #expect(active.size == inactive.size)
        let off = try opacityByColumn(inactive)
        let on = try opacityByColumn(active)
        #expect(on[1...2].reduce(0, +) > off[1...2].reduce(0, +))
        #expect(on[18...19].reduce(0, +) > off[18...19].reduce(0, +))
        #expect(on[4...16].reduce(0, +) > 0)
        #expect(on[4...16] == off[4...16])
    }

    private func opacityByColumn(_ image: NSImage) throws -> [Int] {
        let width = Int(image.size.width)
        let height = Int(image.size.height)
        let stride = width * 4
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<width).map { x in
            (0..<height).reduce(0) { sum, y in sum + Int(pixels[y * stride + x * 4 + 3]) }
        }
    }

    private func withBundle(
        info: [String: String], licence: String? = nil, check: (Bundle) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacDreamViewTests-\(UUID().uuidString).app", isDirectory: true)
        let resources = directory.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var plist = info
        plist["CFBundleIdentifier"] = "org.macdreamview.tests.\(UUID().uuidString)"
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: directory.appendingPathComponent("Contents/Info.plist"))
        if let licence { try Data(licence.utf8).write(to: resources.appendingPathComponent("LICENSE")) }
        try check(#require(Bundle(url: directory)))
    }
}
