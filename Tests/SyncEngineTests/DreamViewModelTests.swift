import Foundation
import GoveeKit
import Testing
@testable import SyncEngine

struct DreamViewModelTests {
    @Test(arguments: DreamViewModel.allCases)
    func declaredZonesHaveMatchingRegionsAndPackets(_ model: DreamViewModel) throws {
        #expect(try GoveeCapabilityProfile.candidate(forSKU: model.rawValue.lowercased()) == model.diagnosticVariant.capability())
        #expect(Set(model.variants.map(\.segmentCount)).count == model.variants.count)
        for variant in model.variants {
            let profile = try variant.capability()
            let layout = try variant.samplingLayout()
            let mapping = try variant.mapping()
            #expect(layout.regions.count == profile.segmentCount)
            #expect(mapping.packetOrder.sorted() == Array(1...profile.segmentCount))
            let frame = RazerPacket.colours(Array(repeating: .black, count: profile.segmentCount), mode: profile.mode)
            let packet = try frame.encode(format: profile.format)
            #expect(try RazerPacket.decode(packet, format: profile.format) == frame)
        }
    }

    @Test func registryUsesUniqueSKUsAndPreservesStoredValues() throws {
        #expect(Set(DreamViewModel.allCases.map(\.rawValue)).count == DreamViewModel.allCases.count)
        for model in DreamViewModel.allCases {
            let saved = Data("\"\(model.rawValue)\"".utf8)
            #expect(try JSONDecoder().decode(DreamViewModel.self, from: saved) == model)
            #expect(try JSONEncoder().encode(model) == saved)
        }
        #expect(GoveeCapabilityProfile.candidate(forSKU: "H0000") == nil)
    }

    @Test func variantsCanDescribeOtherLayoutsAndFrameFormats() throws {
        let variant = DreamViewVariant(segmentCount: 14, topology: .perimeter(horizontalZones: 5),
                                       format: .legacy0E, mode: .stretch)
        let profile = try variant.capability()
        let layout = try variant.samplingLayout()
        #expect(profile.format == .legacy0E)
        #expect(profile.mode == .stretch)
        #expect(layout.regions.map(\.name) == ["top-1", "top-2", "top-3", "top-4", "top-5", "right-1", "right-2",
                                               "bottom-5", "bottom-4", "bottom-3", "bottom-2", "bottom-1", "left-2", "left-1"])
        #expect(try variant.mapping().packetOrder == Array(1...14))
        let invalid = DreamViewVariant(segmentCount: 14, topology: .perimeter(horizontalZones: 7))
        #expect(throws: SyncError.self) { try invalid.samplingLayout() }
        #expect(throws: SyncError.self) { try invalid.mapping() }
    }

    @Test func confirmedH6056DefaultsSurviveMigrationToTheCatalog() throws {
        let model = DreamViewModel.h6056
        #expect(!model.isPreview)
        #expect(try model.capability() == .h6056Native)
        #expect(try model.mapping().packetOrder == SegmentMapping.h6056Native.packetOrder)
        #expect(try model.capability(legacyH6056: true) == .h6056)
        #expect(try model.mapping(legacyH6056: true).packetOrder == SegmentMapping.h6056Reference.packetOrder)
        #expect(try model.samplingLayout(legacyH6056: true).regions.count == 6)
    }

    @Test(arguments: [DreamViewModel.h6046, .h6047])
    func previewBarPairsCanSwapAndFlipIndependently(_ model: DreamViewModel) throws {
        #expect(try model.mapping().packetOrder == Array((1...10).reversed()) + Array((11...20).reversed()))
        var orientation = DreamViewOrientation()
        orientation.swapBars = true
        orientation.flipLeft = true
        #expect(try model.mapping(orientation: orientation).packetOrder == Array((11...20).reversed()) + Array(1...10))
    }

    @Test func stripOrderStartsAtTopLeftAndCanRotateInEitherDirection() throws {
        let model = DreamViewModel.h6609
        let names = try model.samplingLayout().regions.map(\.name)
        #expect(names == ["top-1", "top-2", "top-3", "top-4", "right",
                          "bottom-4", "bottom-3", "bottom-2", "bottom-1", "left"])
        #expect(try model.mapping().packetOrder == Array(1...10))
        var orientation = DreamViewOrientation()
        orientation.stripStart = 5
        #expect(try model.mapping(orientation: orientation).packetOrder == [5, 6, 7, 8, 9, 10, 1, 2, 3, 4])
        orientation.reverseStrip = true
        #expect(try model.mapping(orientation: orientation).packetOrder == [5, 4, 3, 2, 1, 10, 9, 8, 7, 6])
    }
}
