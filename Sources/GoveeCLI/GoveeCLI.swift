import Darwin
import DiagnosticSupport
import Foundation
import GoveeKit

@main
struct GoveeCLI {
    static func main() async {
        let status = await run(
            arguments: Array(CommandLine.arguments.dropFirst()),
            makeClient: { verbose in GoveeClient(log: verbose ? stderr : nil) },
            output: { print($0) },
            errorOutput: stderr
        )
        if status != 0 { exit(status) }
    }

    static func run(
        arguments: [String], makeClient: @Sendable (Bool) -> GoveeClient,
        output: @escaping @Sendable (String) -> Void, errorOutput: @Sendable (String) -> Void
    ) async -> Int32 {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
            output(Options.help)
            return 0
        }
        do {
            let options = try Options(arguments: arguments)
            let client = makeClient(options.verbose)
            if let interrupted = try await withInterrupts(operation: {
                try await execute(options, client: client, output: output)
            }) {
                if options.command.streams {
                    errorOutput("Interrupted. Stream cleanup finished.")
                } else {
                    errorOutput("Interrupted.")
                }
                return 128 + interrupted
            }
            return 0
        } catch {
            errorOutput("govee: \(error.localizedDescription)")
            return error is UsageError ? 2 : 1
        }
    }

    static func execute(_ options: Options, client: GoveeClient, output: @escaping @Sendable (String) -> Void) async throws {
        if options.command == .discover {
            let devices = try await client.discover(ip: options.ip, timeout: options.timeout)
            if devices.isEmpty { output("No Govee scan replies received.") }
            for device in devices { printDevice(device, output: output) }
            return
        }

        guard let ip = options.ip else { throw UsageError("--ip is required.") }
        switch options.command {
        case .discover:
            break
        case .info:
            let info = try await client.info(ip: ip, timeout: options.timeout)
            if let device = info.device { printDevice(device, output: output) } else { output("No scan metadata for \(ip).") }
            if let status = info.status {
                let rgb = status.colour
                let hex = String(format: "%02X%02X%02X", rgb.r, rgb.g, rgb.b)
                output("Power \(status.isOn ? "on" : "off"), brightness \(status.brightness)%, RGB \(hex), white \(status.colourTemperatureKelvin) K")
            } else {
                output("No devStatus reply for \(ip).")
            }
        case .power:
            guard let on = options.power else { throw UsageError("Expected 'on' or 'off'.") }
            try client.power(ip: ip, on: on)
            output("Sent power \(on ? "on" : "off") to \(ip).")
        case .colour:
            guard let rgb = options.rgb else { throw UsageError("--rgb is required.") }
            try client.colour(ip: ip, colour: rgb)
            output("Sent whole-device colour to \(ip).")
        case .stop:
            try client.stop(ip: ip)
            output("Sent stream disable to \(ip).")
        case .segments, .identify, .rainbow:
            guard let profile = options.profile else { throw UsageError("Expected a stream profile.") }
            let session = try client.streamingSession(ip: ip, profile: profile)
            try await session.run { session in
                try await Patterns.run(options: options, session: session, count: profile.segmentCount, output: output)
            }
            output("Sent stream disable to \(ip).")
        }
    }

    private static func printDevice(_ device: GoveeDevice, output: (String) -> Void) {
        output("\(device.ip)  \(device.sku)  \(device.id)")
        if let hardware = device.wifiHardware { output("  Wi-Fi hardware \(hardware)") }
        if let firmware = device.wifiFirmware { output("  Wi-Fi firmware \(firmware)") }
        if let hardware = device.bleHardware { output("  BLE hardware \(hardware)") }
        if let firmware = device.bleFirmware { output("  BLE firmware \(firmware)") }
    }

    private static func stderr(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}
