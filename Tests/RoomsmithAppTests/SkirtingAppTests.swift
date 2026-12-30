import AppKit
import Foundation
import RoomsmithCore
import Testing
@testable import Roomsmith

@MainActor
@Suite struct SkirtingAppTests {
    /// A 4 x 3 m room without walls.
    private func fixture() throws -> (AppModel, room: UUID) {
        let model = AppModel()
        var room = UUID()
        model.perform("Room") { p in
            room = try p.addRoom(levelId: model.activeLevelId, name: "Room",
                                 points: [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)])
        }
        return (model, room)
    }

    private func planView(_ model: AppModel) -> PlanNSView {
        let view = PlanNSView(model: model)
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.vp.size = view.bounds.size
        return view
    }

    @Test func roomButtonAddsAndSelectsBoardsInOneUndoStep() throws {
        let (model, room) = try fixture()
        model.addSkirtingBoards(room: room)
        #expect(model.project.skirtings.count == 4)
        #expect(model.selection == Set(model.project.skirtings.map(\.id)))
        try model.store.undo()
        #expect(model.project.skirtings.isEmpty)
    }

    @Test func planHitPrefersFurnitureThenSkirtingThenRoom() throws {
        let (model, room) = try fixture()
        model.addSkirtingBoards(room: room)
        var sofa = UUID()
        model.perform("Box") { p in
            let body = Component(name: "Body", shape: .box, position: P3(0, 0, 200), size: Size3(600, 400, 400))
            let def = FurnitureDefinition(name: "Box", category: "Test", size: Size3(600, 400, 400), components: [body])
            sofa = try p.addInstance(definitionId: p.addDefinition(def), levelId: model.activeLevelId, position: P3(2000, 200, 0))
        }
        let view = planView(model)
        func hit(_ x: Double, _ y: Double) -> UUID? { view.hitObject(at: view.vp.screen(V2(x, y))) }
        let bottom = try #require(model.project.skirtings.first { $0.start.y == 0 && $0.end.y == 0 })
        #expect(hit(1000, 10) == bottom.id)
        #expect(hit(2000, 10) == sofa)
        #expect(hit(1000, 1500) == room)
    }

    @Test func lockedBuildingKeepsSkirtingPutAndOutOfTheRectangle() throws {
        let (model, room) = try fixture()
        model.addSkirtingBoards(room: room)
        let ids = Set(model.project.skirtings.map(\.id))
        let view = planView(model)
        #expect(ids.isSubset(of: Set(view.objects(inLo: V2(-100, -100), hi: V2(4100, 3100)))))
        model.setBuildingLocked(true)
        #expect(ids.allSatisfy { !model.isMovable($0) })
        #expect(view.objects(inLo: V2(-100, -100), hi: V2(4100, 3100)).isEmpty)
        model.selectAllOnLevel()
        #expect(model.selection.isDisjoint(with: ids))
    }

    @Test func sidebarListsBoardsAfterRooms() throws {
        let (model, room) = try fixture()
        model.addSkirtingBoards(room: room)
        let sections = ObjectTree.build(model.project, levelId: model.activeLevelId, search: "", collapsed: [])
        #expect(sections.map(\.0) == [.rooms, .skirtings])
        #expect(sections.last?.1.count == 4)
    }

    @Test func sceneNodeFollowsTheBoard() throws {
        let (model, room) = try fixture()
        let scene = SceneRenderer(model: model, interactive: true)
        scene.start()
        defer { scene.teardown() }
        model.addSkirtingBoards(room: room)
        let id = try #require(model.project.skirtings.first?.id)
        let first = try #require(scene.skirtingNodes[id])
        #expect(scene.skirtingNodes.count == 4)
        model.perform("Rename") { $0.name = "Other" }
        #expect(scene.skirtingNodes[id] === first)
        model.perform("Height") { try $0.updateSkirting(id, height: 80) }
        #expect(scene.skirtingNodes[id] !== first)
        #expect(scene.bounds(of: id)?.hi.z == 80)
        model.perform("Delete") { _ = try $0.deleteObjects([id]) }
        #expect(scene.skirtingNodes[id] == nil)
    }
}
