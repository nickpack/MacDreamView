import Foundation
import GoveeKit

struct UsageError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}

struct Options: Sendable {
    enum Command: String, Sendable {
        case discover, info, power, colour, segments, identify, rainbow, stop

        var streams: Bool { self == .segments || self == .identify || self == .rainbow }
    }

    let command: Command
    let ip: String?
    let verbose: Bool
    let timeout: Duration
    let power: Bool?
    let rgb: RGB?
    let profile: GoveeCapabilityProfile?
    let fps: Int
    let seconds: Double?

    init(arguments: [String]) throws {
        var args = arguments.makeIterator()
        // Accept verbose before the command or alongside its options.
        var verbose = false
        var commandToken = args.next()
        if commandToken == "-v" || commandToken == "--verbose" {
            verbose = true
            commandToken = args.next()
        }
        guard let commandToken, let command = Command(rawValue: commandToken) else {
            throw UsageError("Expected a command. Run govee --help for usage.")
        }
        self.command = command

        var allowed: Set<String> = ["--ip"]
        switch command {
        case .discover, .info: allowed.insert("--timeout")
        case .colour: allowed.insert("--rgb")
        case .segments, .identify, .rainbow:
            allowed.formUnion(["--count", "--fps", "--seconds", "--format", "--mode"])
        case .power, .stop: break
        }

        var values: [String: String] = [:]
        var power: Bool?
        while let token = args.next() {
            switch token {
            case "--verbose", "-v":
                verbose = true
            case "on", "off":
                guard command == .power, power == nil else { throw UsageError("Unexpected argument '\(token)'.") }
                power = (token == "on")
            default:
                guard allowed.contains(token) else { throw UsageError("Unexpected argument '\(token)' for \(command.rawValue).") }
                guard values[token] == nil else { throw UsageError("Duplicate option \(token).") }
                guard let value = args.next(), !value.hasPrefix("-") else {
                    throw UsageError("Expected a value for \(token).")
                }
                values[token] = value
            }
        }

        ip = values["--ip"]
        if let ip {
            guard GoveeLAN.isUnicastIPv4(ip) else { throw GoveeError.invalidAddress(ip) }
        } else if command != .discover {
            throw UsageError("--ip is required.")
        }
        self.verbose = verbose
        self.power = power
        if command == .power, power == nil { throw UsageError("Expected 'on' or 'off'.") }

        timeout = .seconds(try Self.number(values["--timeout"] ?? "2", range: 0.1...60, option: "--timeout"))
        if command == .colour {
            guard let hex = values["--rgb"], hex.utf8.count == 6,
                  hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let colour = UInt32(hex, radix: 16) else {
                throw UsageError("--rgb requires exactly six hexadecimal digits, such as FF0000.")
            }
            rgb = RGB(UInt8(colour >> 16), UInt8(truncatingIfNeeded: colour >> 8), UInt8(truncatingIfNeeded: colour))
        } else {
            rgb = nil
        }

        if command.streams {
            let candidate = GoveeCapabilityProfile.h6056
            let count = try Self.integer(values["--count"] ?? String(candidate.segmentCount),
                                         range: RazerPacket.segmentCounts, option: "--count")
            let formatName = values["--format"] ?? candidate.format.rawValue
            guard let format = RazerFrameFormat(rawValue: formatName) else {
                throw UsageError("--format must be dreamview, legacy-fa, or legacy-0e.")
            }
            let mode: RazerColourMode
            switch values["--mode"] {
            case nil: mode = format == .legacy0E ? .stretch : candidate.mode
            case "discrete": mode = .discrete
            case "stretch": mode = .stretch
            default: throw UsageError("--mode must be discrete or stretch.")
            }
            profile = try GoveeCapabilityProfile(segmentCount: count, format: format, mode: mode)
            fps = try Self.integer(values["--fps"] ?? "30", range: 1...60, option: "--fps")
            seconds = try values["--seconds"].map { try Self.number($0, range: 0.1...86_400, option: "--seconds") }
        } else {
            profile = nil
            fps = 30
            seconds = nil
        }
    }

    private static func integer(_ value: String, range: ClosedRange<Int>, option: String) throws -> Int {
        guard let number = Int(value), range.contains(number) else {
            throw UsageError("\(option) requires an integer from \(range.lowerBound) through \(range.upperBound).")
        }
        return number
    }

    private static func number(_ value: String, range: ClosedRange<Double>, option: String) throws -> Double {
        guard let number = Double(value), range.contains(number) else {
            throw UsageError("\(option) requires a number from \(range.lowerBound) through \(range.upperBound).")
        }
        return number
    }

    static let help = """
        Usage: govee <command> [options]

          discover [--ip ADDRESS] [--timeout SECONDS]
          info      --ip ADDRESS  [--timeout SECONDS]
          power     --ip ADDRESS  on|off
          colour    --ip ADDRESS  --rgb RRGGBB
          segments  --ip ADDRESS  [stream options]
          identify  --ip ADDRESS  [stream options]
          rainbow   --ip ADDRESS  [stream options]
          stop      --ip ADDRESS

        -v, --verbose       Show UDP JSON and decoded Razer bytes.
        -h, --help          Show this usage.

        Stream options:
          --count N         Number of logical segments (default 6, range 1–255).
          --fps N           Target send rate (default 30, range 1–60).
          --seconds N       Hold time for segments (default 6), time per zone for
                            identify (default 1), or total time for rainbow (default unlimited).
          --format NAME     dreamview (default), legacy-fa, or legacy-0e.
          --mode NAME       discrete (default) or stretch (required for legacy-0e).

        Stop any active sync to the same device before a streaming diagnostic.
        Streaming powers the device on and releases streaming mode on exit.
        Use Ctrl-C to end a streaming test early.
        """
}
