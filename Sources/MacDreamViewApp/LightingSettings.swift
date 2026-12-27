import ColourEngine
import Foundation

/// Colour options from the menu. They apply to every selected light.
struct LightingSettings: Codable, Equatable {
    static let brightnessOptions = [25, 50, 75, 100, 125, 150]
    static let saturationOptions = [50, 75, 100, 125, 150, 200]
    static let smoothingOptions = [0, 50, 100, 250, 500]
    static let edgeDepthOptions = [5, 8, 12, 20, 30]

    var brightnessPercent = 100
    var saturationPercent = 100
    var smoothingMilliseconds = 100
    var edgeDepthPercent = 12
    var ignoresBlackBars = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case brightnessPercent, saturationPercent, smoothingMilliseconds, edgeDepthPercent, ignoresBlackBars
    }

    /// Falls back to the default for anything missing or no longer on the menu.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func option(_ key: CodingKeys, from options: [Int], default fallback: Int) -> Int {
            guard let value = try? values.decode(Int.self, forKey: key), options.contains(value) else { return fallback }
            return value
        }
        brightnessPercent = option(.brightnessPercent, from: Self.brightnessOptions, default: brightnessPercent)
        saturationPercent = option(.saturationPercent, from: Self.saturationOptions, default: saturationPercent)
        smoothingMilliseconds = option(.smoothingMilliseconds, from: Self.smoothingOptions, default: smoothingMilliseconds)
        edgeDepthPercent = option(.edgeDepthPercent, from: Self.edgeDepthOptions, default: edgeDepthPercent)
        ignoresBlackBars = (try? values.decode(Bool.self, forKey: .ignoresBlackBars)) ?? ignoresBlackBars
    }

    var edgeDepth: Double { Double(edgeDepthPercent) / 100 }

    func adjustments() throws -> ColourAdjustments {
        try ColourAdjustments(brightness: Float(brightnessPercent) / 100, saturation: Float(saturationPercent) / 100,
                              smoothingSeconds: Double(smoothingMilliseconds) / 1000)
    }
}
