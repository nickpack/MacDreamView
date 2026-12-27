import CaptureKit
@testable import ColourEngine
import Darwin
import Foundation
@testable import GoveeKit
import os
@testable import SyncEngine
import Testing

struct SyncLifecycleTests {
    @Test func mapsSharedSampleAndReleasesEachActiveDeviceAfterFailure() async throws {
        let healthy = try configuration(ip: "192.0.2.1", order: [3, 2, 1, 6, 5, 4])
        let retrying = try configuration(ip: "192.0.2.2", order: [1, 2, 3, 4, 5, 6])
        let failed = try configuration(ip: "192.0.2.3", order: [1, 2, 3, 4, 5, 6])
        let (frames, receivedFrame) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let transport = SyncTransport(retryIP: retrying.deviceIP, failedIP: failed.deviceIP, onFrame: {
            receivedFrame.yield($0)
        })
        let client = GoveeClient(makeSocket: { _ in transport })
        let sync = try ScreenLightingSync(configurations: [healthy, retrying, failed], client: client)
        let failures = OSAllocatedUnfairLock(initialState: [String]())
        let retries = OSAllocatedUnfairLock(initialState: [String]())
        let sentCounts = OSAllocatedUnfairLock(initialState: [String: Int]())
        let settings = ScreenLightingSync.samplingSettings(for: healthy)

        try await sync.coordinate(observe: { ip, event in
            switch event {
            case .retry(let attempt, let delay, _):
                #expect(attempt == 1)
                #expect(delay == 1)
                retries.withLock { $0.append(ip) }
            case .metrics(let metrics, _, true):
                sentCounts.withLock { $0[ip] = metrics.sentFrames }
            default: break
            }
        }, onDeviceFailure: { ip, _ in
            failures.withLock { $0.append(ip) }
        }, produceSamples: { publish, isActive in
            #expect(isActive(settings))
            let colours = (1...6).map { SampledRGB(r: UInt8($0), g: 0, b: 0) }
            try publish(settings, ColourSample(colours: colours, gpuSeconds: 0.001, wallSeconds: 0.002), .now)
            var delivered: Set<String> = []
            for await ip in frames {
                delivered.insert(ip)
                if delivered == [healthy.deviceIP, retrying.deviceIP] { return }
            }
        })

        let sent = transport.sent.withLock { $0 }
        #expect(failures.withLock { $0 } == [failed.deviceIP])
        #expect(retries.withLock { $0 } == [retrying.deviceIP])
        #expect(sentCounts.withLock { $0 } == [healthy.deviceIP: 1, retrying.deviceIP: 1, failed.deviceIP: 0])
        #expect(sent[healthy.deviceIP] == [
            .streaming(true), .colours([3, 2, 1, 6, 5, 4].map { RGB($0, 0, 0) }, mode: .discrete), .streaming(false)
        ])
        #expect(sent[retrying.deviceIP] == [
            .streaming(true), .streaming(false), .streaming(true),
            .colours([1, 2, 3, 4, 5, 6].map { RGB($0, 0, 0) }, mode: .discrete), .streaming(false)
        ])
        #expect(sent[failed.deviceIP] == [.streaming(true), .streaming(false)])
    }

    @Test func captureEndingBeforeFirstSampleDoesNotActivateLights() async throws {
        let configuration = try configuration(ip: "192.0.2.1", order: [1, 2, 3, 4, 5, 6])
        let sync = ScreenLightingSync(configuration: configuration, client: GoveeClient(makeSocket: { _ in
            Issue.record("Opened a socket before a sample was available")
            throw GoveeError.invalidTimeout
        }))
        try await sync.coordinate(observe: { _, _ in }, onDeviceFailure: { _, _ in
            Issue.record("Unexpected device failure")
        }, produceSamples: { _, _ in })
    }

    @Test func refreshesAStaticDisplayWithoutWaitingForMetricsOrPoweringOnAgain() async throws {
        let configuration = try configuration(ip: "192.0.2.1", order: Array(1...6))
        let transport = SyncTransport()
        let sync = ScreenLightingSync(configuration: configuration, client: GoveeClient(makeSocket: { _ in transport }))
        let settings = ScreenLightingSync.samplingSettings(for: configuration)
        let (refreshes, refreshed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let final = OSAllocatedUnfairLock<SyncMetrics?>(initialState: nil)

        try await sync.coordinate(observe: { _, event in
            switch event {
            case .streamRefreshed:
                refreshed.yield(())
            case .metrics(let metrics, _, true):
                final.withLock { $0 = metrics }
            default:
                break
            }
        }, onDeviceFailure: { _, reason in
            Issue.record("Unexpected device failure: \(reason)")
        }, timing: .init(refreshInterval: .milliseconds(250), reportInterval: .seconds(30)), produceSamples: { publish, _ in
            try publish(settings, solidSample(), .now)
            var count = 0
            for await _ in refreshes {
                count += 1
                if count == 2 { break }
            }
        })

        let sent = try #require(transport.sent.withLock { $0[configuration.deviceIP] })
        let colours = RazerPacket.colours(Array(repeating: RGB(18, 52, 86), count: 6), mode: .discrete)
        #expect(Array(sent.prefix(6)) == [.streaming(true), colours, .streaming(true), colours, .streaming(true), colours])
        #expect(sent.last == .streaming(false))
        #expect(transport.powered.withLock { $0 } == [configuration.deviceIP])
        let metrics = try #require(final.withLock { $0 })
        #expect(metrics.sampledFrames == 1)
        #expect(metrics.replayedFrames >= 2)
        #expect(metrics.sentFrames == metrics.replayedFrames + 1)
    }

    @Test func displayLossReleasesTheStreamBeforePropagatingTheError() async throws {
        let configuration = try configuration(ip: "192.0.2.1", order: Array(1...6))
        let (frames, received) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let transport = SyncTransport(onFrame: { received.yield($0) })
        let sync = ScreenLightingSync(configuration: configuration, client: GoveeClient(makeSocket: { _ in transport }))
        let settings = ScreenLightingSync.samplingSettings(for: configuration)

        await #expect(throws: DisplayCaptureError.self) {
            try await sync.coordinate(observe: { _, _ in }, onDeviceFailure: { _, reason in
                Issue.record("Unexpected device failure: \(reason)")
            }, produceSamples: { publish, _ in
                try publish(settings, solidSample(), .now)
                for await _ in frames { throw DisplayCaptureError.displayDisconnected(configuration.displayID) }
            })
        }
        let sent = try #require(transport.sent.withLock { $0[configuration.deviceIP] })
        #expect(sent == [.streaming(true), .colours(Array(repeating: RGB(18, 52, 86), count: 6), mode: .discrete), .streaming(false)])
    }

    @Test func endsTheGroupWhenItsLastOutputFails() async throws {
        let configuration = try configuration(ip: "192.0.2.1", order: Array(1...6))
        let transport = SyncTransport(failedIP: configuration.deviceIP)
        let sync = try ScreenLightingSync(configurations: [configuration], client: GoveeClient(makeSocket: { _ in transport }))
        let settings = ScreenLightingSync.samplingSettings(for: configuration)
        let failures = OSAllocatedUnfairLock(initialState: [String]())

        await #expect(throws: GoveeError.self) {
            try await sync.coordinate(observe: { _, _ in }, onDeviceFailure: { ip, _ in
                failures.withLock { $0.append(ip) }
            }, produceSamples: { publish, _ in
                try publish(settings, solidSample(), .now)
                try await Task.sleep(for: .seconds(30))
            })
        }
        #expect(failures.withLock { $0 } == [configuration.deviceIP])
        #expect(transport.sent.withLock { $0[configuration.deviceIP] } == [.streaming(true), .streaming(false)])
    }

    @Test func keepsRetryingAndReportsRecoveryWhenAsked() async throws {
        let configuration = try configuration(ip: "192.0.2.1", order: Array(1...6))
        let transport = SyncTransport(outageFrames: 3)
        let sync = try ScreenLightingSync(configurations: [configuration], client: GoveeClient(makeSocket: { _ in transport }),
                                          keepsRetrying: true)
        let settings = ScreenLightingSync.samplingSettings(for: configuration)
        let delays = OSAllocatedUnfairLock(initialState: [Int]())
        let (recoveries, recovered) = AsyncStream<Void>.makeStream()

        try await sync.coordinate(observe: { _, event in
            switch event {
            case .retry(_, let delay, _): delays.withLock { $0.append(delay) }
            case .recovered: recovered.yield(())
            default: break
            }
        }, onDeviceFailure: { _, reason in
            Issue.record("Unexpected device failure: \(reason)")
        }, timing: .init(retryDelays: [0], slowRetryDelay: 0, stableAfter: .zero), produceSamples: { publish, _ in
            try publish(settings, solidSample(), .now)
            for await _ in recoveries { break }
        })
        #expect(delays.withLock { $0.count } == 3)
    }

    @Test func sendSlotsKeepUpWithCaptureWhenTimersRunLate() {
        // Work the schedule out on paper so a busy machine cannot affect the result.
        let interval = Duration.milliseconds(33)
        let overshoot = Duration.milliseconds(3)
        let start = ContinuousClock.now
        var slot = start
        for frame in 0..<300 {
            let captured = start + interval * frame
            // A slot after the next frame would mean this one gets replaced unsent.
            #expect(slot <= captured)
            slot = ScreenLightingSync.nextSlot(after: slot, sentAt: captured + overshoot, interval: interval)
        }
    }

    @Test func sendSlotsDoNotBurstAfterADelay() {
        let interval = Duration.milliseconds(32)
        let start = ContinuousClock.now
        let late = start + .seconds(5)
        let slot = ScreenLightingSync.nextSlot(after: start, sentAt: late, interval: interval)
        #expect(slot == late + .milliseconds(16))
        #expect(ScreenLightingSync.nextSlot(after: slot, sentAt: slot, interval: interval) == slot + interval)
    }

    @Test func settlesAfterTheLastFrameAndStopsOnceSettled() async throws {
        let (frames, input) = AsyncThrowingStream<Int, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let log = OSAllocatedUnfairLock(initialState: [String]())
        input.yield(1)
        let task = Task {
            try await ScreenLightingSync.driveSampling(frames: frames, settleInterval: .milliseconds(5), sample: { frame in
                log.withLock { $0.append("frame \(frame)") }
                return false
            }, settle: { elapsed in
                #expect(elapsed > 0)
                return log.withLock { log in
                    log.append("settle")
                    return log.filter { $0 == "settle" }.count >= 3
                }
            })
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while log.withLock({ $0.count }) < 4, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // Allow time for an unwanted extra step.
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.withLock { $0 } == ["frame 1", "settle", "settle", "settle"])
        input.finish(throwing: DisplayCaptureError.displayDisconnected(5))
        await #expect(throws: DisplayCaptureError.self) { try await task.value }
    }

    private func solidSample() -> ColourSample {
        ColourSample(colours: Array(repeating: SampledRGB(r: 18, g: 52, b: 86), count: 6),
                     gpuSeconds: nil, wallSeconds: 0.001)
    }

    private func configuration(ip: String, order: [Int]) throws -> SyncConfiguration {
        let model = DreamViewModel.h6056
        return try SyncConfiguration(
            displayID: 5, deviceIP: ip, capture: .init(), layout: model.samplingLayout(legacyH6056: true),
            adjustments: .init(), profile: model.capability(legacyH6056: true),
            mapping: .init(packetOrder: order), duration: .seconds(5)
        )
    }
}

private final class SyncTransport: DatagramSocket {
    let sent = OSAllocatedUnfairLock(initialState: [String: [RazerPacket]]())
    let powered = OSAllocatedUnfairLock(initialState: [String]())
    private let failedOnce = OSAllocatedUnfairLock(initialState: false)
    private let retryIP: String?
    private let failedIP: String?
    private let onFrame: @Sendable (String) -> Void

    private let outage: OSAllocatedUnfairLock<Int>

    init(retryIP: String? = nil, failedIP: String? = nil, outageFrames: Int = 0,
         onFrame: @escaping @Sendable (String) -> Void = { _ in }) {
        outage = OSAllocatedUnfairLock(initialState: outageFrames)
        self.retryIP = retryIP
        self.failedIP = failedIP
        self.onFrame = onFrame
    }

    func send(_ data: Data, to endpoint: IPv4Endpoint) throws {
        if data == GoveeLAN.power(true) {
            powered.withLock { $0.append(endpoint.ip) }
            return
        }
        guard let binary = try? GoveeLAN.razerPayload(from: data) else { return }
        let packet = try RazerPacket.decode(binary, format: .dreamview)
        if case .colours = packet {
            if outage.withLock({ remaining in
                defer { remaining = max(0, remaining - 1) }
                return remaining > 0
            }) {
                throw GoveeError.socket(operation: "Send", code: EHOSTDOWN)
            }
            if endpoint.ip == failedIP {
                throw GoveeError.socket(operation: "Send", code: EACCES)
            }
            if endpoint.ip == retryIP, failedOnce.withLock({ failed in
                guard !failed else { return false }
                failed = true
                return true
            }) {
                throw GoveeError.socket(operation: "Send", code: ENETDOWN)
            }
            sent.withLock { $0[endpoint.ip, default: []].append(packet) }
            onFrame(endpoint.ip)
        } else {
            sent.withLock { sent in
                // The release is repeated in case a packet is lost. Record it once.
                if packet == .streaming(false), sent[endpoint.ip]?.last == packet { return }
                sent[endpoint.ip, default: []].append(packet)
            }
        }
    }

    func receive(into buffer: inout [UInt8]) throws -> (data: Data, sender: IPv4Endpoint)? { nil }
}
