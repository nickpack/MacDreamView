import ColourEngine
import Foundation
import GoveeKit
import SyncEngine

struct SamplingOptions: Sendable {
    static let flags = ["--edge-depth", "--smoothing", "--brightness", "--saturation", "--gamma", "--black-level"]

    let layout: SamplingLayout
    let adjustments: ColourAdjustments

    init(values: [String: String], variant: DreamViewVariant = DreamViewModel.h6056.diagnosticVariant) throws {
        func value(_ option: String, default fallback: Double) throws -> Double {
            guard let raw = values[option] else { return fallback }
            guard let number = Double(raw), number.isFinite else {
                throw ColourEngineError.invalidAdjustment("\(option) requires a finite number.")
            }
            return number
        }

        layout = try variant.samplingLayout(depth: value("--edge-depth", default: 0.12))
        adjustments = try ColourAdjustments(brightness: Float(value("--brightness", default: 1)),
                                            saturation: Float(value("--saturation", default: 1)),
                                            gamma: Float(value("--gamma", default: 1)),
                                            blackLevel: Float(value("--black-level", default: 0)),
                                            smoothingSeconds: value("--smoothing", default: 0.1))
    }
}

// The total belongs to the full run. Colour and timing data belong to one reporting interval.
struct CaptureStatistics {
    private var total = 0
    private var sampling: SamplingInterval?

    mutating func record(_ sample: ColourSample?) -> Bool {
        total += 1
        if let sample {
            if sampling == nil { sampling = SamplingInterval() }
            sampling?.record(sample)
        }
        return total == 1
    }

    mutating func finishInterval() -> (total: Int, sampling: SamplingInterval?) {
        let result = (total, sampling)
        sampling = nil
        return result
    }
}

struct SamplingInterval {
    private var colours: [SampledRGB] = []
    private var count = 0
    private var wallSeconds = 0.0
    private var gpuCount = 0
    private var gpuSeconds = 0.0

    mutating func record(_ sample: ColourSample) {
        colours = sample.colours
        count += 1
        wallSeconds += sample.wallSeconds
        if let gpu = sample.gpuSeconds {
            gpuCount += 1
            gpuSeconds += gpu
        }
    }

    func description(names: [String]) -> String {
        let palette = zip(names, colours).map { name, colour in
            "\(name)=#\(String(format: "%02X%02X%02X", colour.r, colour.g, colour.b))"
        }.joined(separator: "  ")
        let wall = String(format: "%.3f ms average wall", 1000 * wallSeconds / Double(count))
        let gpu = gpuCount > 0 ? String(format: "%.3f ms average GPU", 1000 * gpuSeconds / Double(gpuCount)) : "GPU timing unavailable"
        return "  \(palette)\n  \(wall), \(gpu) (\(count) samples)"
    }
}
