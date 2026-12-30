import Foundation
import Testing
import RoomsmithCore
@testable import Roomsmith

@MainActor
@Suite struct WallOverlapSyncTests {
    @Test func movingAWallAwayGivesTheUnchangedNeighbourItsFacesBack() throws {
        let model = AppModel()
        var a = UUID(), b = UUID()
        model.perform("Walls") { p in
            a = try p.addWall(levelId: model.activeLevelId, start: P2(0, 100), end: P2(5000, 100), thickness: 200, height: 2600)
            b = try p.addWall(levelId: model.activeLevelId, start: P2(100, 0), end: P2(100, 4000), thickness: 200, height: 2600)
        }
        let scene = SceneRenderer(model: model, interactive: true)
        scene.start()
        defer { scene.teardown() }
        #expect(scene.wallNodes[b]?.signature.cover.isEmpty == false)
        model.perform("Move A away") { try $0.updateWall(a, start: P2(0, 9000), end: P2(5000, 9000)) }
        #expect(scene.wallNodes[b]?.signature.cover.isEmpty == true)
    }

    @Test func anOpeningInTheCoveringWallGivesTheNeighbourItsFaceBack() throws {
        let model = AppModel()
        var a = UUID(), b = UUID()
        model.perform("Walls") { p in
            a = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(5000, 0), thickness: 200, height: 2600)
            b = try p.addWall(levelId: model.activeLevelId, start: P2(1000, 0), end: P2(3000, 0), thickness: 200, height: 2600)
        }
        let scene = SceneRenderer(model: model, interactive: true)
        scene.start()
        defer { scene.teardown() }
        let before = scene.wallNodes[b]?.signature
        model.perform("Window") { _ = try $0.addOpening(wallId: a, kind: .window, offset: 2000, width: 1000, height: 1000, sill: 900) }
        #expect(before != nil)
        #expect(scene.wallNodes[b]?.signature != before)
    }

    @Test func aDuplicateWallKeepsANodeAndDraggingDrawsWallsWhole() throws {
        let model = AppModel()
        var a = UUID(), b = UUID()
        model.perform("Walls") { p in
            a = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(5000, 0), thickness: 200, height: 2600)
            b = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(5000, 0), thickness: 200, height: 2600)
        }
        let scene = SceneRenderer(model: model, interactive: true)
        scene.start()
        defer { scene.teardown() }
        #expect(scene.wallNodes[a] != nil)
        #expect(scene.wallNodes[b] != nil)
        #expect(scene.wallNodes[b]?.used.isEmpty == true)
        scene.drawWholeWalls(true)
        #expect(scene.wallNodes[b]?.used.isEmpty == false)
        scene.drawWholeWalls(false)
        #expect(scene.wallNodes[b]?.used.isEmpty == true)
        model.perform("Delete") { _ = try $0.deleteObjects([b]) }
        #expect(scene.wallNodes[b] == nil)
        #expect(scene.wallNodes[a]?.signature.cover.isEmpty == true)
    }
}
