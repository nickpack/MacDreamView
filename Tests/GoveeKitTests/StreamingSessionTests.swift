import Foundation
import os
import Testing
@testable import GoveeKit

struct StreamingSessionTests {
    @Test func finishesAndReleases() async throws {
        let fixture = try Fixture()
        try await fixture.session.run { session in
            try await session.sendColours([.black])
        }
        #expect(try fixture.packets() == [.streaming(true), .colours([.black], mode: .discrete), .streaming(false)])
        #expect(fixture.sent.withLock { $0.first } == GoveeLAN.power(true))
    }

    @Test func repeatsReleaseAndToleratesOneFailedSend() async throws {
        let releases = OSAllocatedUnfairLock(initialState: 0)
        let fixture = try Fixture(releaseAttempts: 3, onSend: { data in
            guard let payload = try? GoveeLAN.razerPayload(from: data),
                  try RazerPacket.decode(payload) == .streaming(false) else { return }
            if releases.withLock({ $0 += 1; return $0 }) == 1 { throw GoveeError.socket(operation: "Send", code: 55) }
        })
        try await fixture.session.run { _ in }
        #expect(releases.withLock { $0 } == 3)
    }

    @Test func releasesOnOperationError() async throws {
        let fixture = try Fixture()
        await #expect(throws: GoveeError.self) {
            try await fixture.session.run { session in try await session.sendColours([]) }
        }
        #expect(try fixture.packets() == [.streaming(true), .streaming(false)])
    }

    @Test func refreshSendsEnableImmediatelyBeforeColoursWithoutTogglingPower() async throws {
        let fixture = try Fixture()
        try await fixture.session.run { session in
            try await session.sendColours([.black])
            try await session.sendColours([.black], refreshStreamingMode: true)
        }
        let messages = fixture.sent.withLock { $0 }
        let enable = try GoveeLAN.razer(RazerPacket.streaming(true).encode())
        let frame = try GoveeLAN.razer(RazerPacket.colours([.black], mode: .discrete).encode())
        let disable = try GoveeLAN.razer(RazerPacket.streaming(false).encode())
        #expect(messages == [GoveeLAN.power(true), enable, frame, enable, frame, disable])
    }

    @Test func releasesOnCancellation() async throws {
        let fixture = try Fixture()
        let (started, start) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await fixture.session.run { _ in
                start.yield(())
                try await Task.sleep(for: .seconds(60))
            }
        }
        defer {
            task.cancel()
            start.finish()
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try fixture.packets() == [.streaming(true), .streaming(false)])
    }

    @Test func releasesOnEnableSendError() async throws {
        struct SendFailure: Error {}
        let fixture = try Fixture(onSend: { data in
            if let payload = try? GoveeLAN.razerPayload(from: data),
               try RazerPacket.decode(payload) == .streaming(true) {
                throw SendFailure()
            }
        })
        await #expect(throws: SendFailure.self) {
            try await fixture.session.run { _ in Issue.record("Unexpected operation after enable failure") }
        }
        #expect(try fixture.packets() == [.streaming(true), .streaming(false)])
    }

    @Test func rejectsAnOutOfScopeFrameAndAnOverlappingRun() async throws {
        let fixture = try Fixture()
        let inactive = await #expect(throws: GoveeError.self) {
            try await fixture.session.sendColours([.black])
        }
        #expect(inactive?.localizedDescription == GoveeError.sessionInactive.localizedDescription)
        #expect(fixture.sent.withLock { $0.isEmpty })

        try await fixture.session.run { session in
            let busy = await #expect(throws: GoveeError.self) {
                try await session.run { _ in Issue.record("Unexpected overlapping operation") }
            }
            #expect(busy?.localizedDescription == GoveeError.sessionBusy.localizedDescription)
            try await session.sendColours([.black])
        }
        #expect(try fixture.packets() == [.streaming(true), .colours([.black], mode: .discrete), .streaming(false)])
    }

    @Test func keepaliveRefreshesOnTheNextFrame() async throws {
        let fixture = try Fixture(keepalive: .milliseconds(1))
        try await fixture.session.run { session in
            try await Task.sleep(for: .milliseconds(10))
            try await session.sendColours([.black])
        }
        #expect(try fixture.packets() == [
            .streaming(true), .streaming(true), .colours([.black], mode: .discrete), .streaming(false)
        ])
    }

    @Test func cleanupReportsTheOperationAndDisableErrorsTogether() async throws {
        let fixture = try Fixture(onSend: { data in
            if let payload = try? GoveeLAN.razerPayload(from: data),
               try RazerPacket.decode(payload) == .streaming(false) {
                throw GoveeError.socket(operation: "Send disable", code: 13)
            }
        })
        let failure = await #expect(throws: GoveeError.self) {
            try await fixture.session.run { session in try await session.sendColours([]) }
        }
        guard case .cleanup(let failedFrame, let failedDisable) = failure else {
            Issue.record("Expected both the frame and disable errors")
            return
        }
        #expect(failedFrame == GoveeError.wrongSegmentCount(expected: 1, actual: 0).localizedDescription)
        #expect(failedDisable == GoveeError.socket(operation: "Send disable", code: 13).localizedDescription)
        #expect(try fixture.packets() == [.streaming(true), .streaming(false)])
    }

    private struct Fixture {
        let sent: OSAllocatedUnfairLock<[Data]>
        let session: GoveeStreamingSession

        init(keepalive: Duration? = nil, releaseAttempts: Int = 1, onSend: @escaping @Sendable (Data) throws -> Void = { _ in }) throws {
            let sent = OSAllocatedUnfairLock(initialState: [Data]())
            self.sent = sent
            session = try GoveeStreamingSession(profile: .init(segmentCount: 1), keepalive: keepalive, startupDelay: .zero,
                                                releaseAttempts: releaseAttempts) { data in
                sent.withLock { $0.append(data) }
                try onSend(data)
            }
        }

        func packets() throws -> [RazerPacket] {
            try sent.withLock { $0 }.dropFirst().map {
                try RazerPacket.decode(GoveeLAN.razerPayload(from: $0))
            }
        }
    }
}
