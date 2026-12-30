import AppKit
import Testing
import RoomsmithCore
@testable import Roomsmith

@MainActor
struct PlanDragTests {
    /// A model with one sofa and a plan view in an off-screen window.
    private func setup() throws -> (AppModel, PlanNSView, UUID) {
        var p = AppModel.starterProject()
        let level = try #require(p.levels.first).id
        let def = try #require(BuiltinCatalog.definition("sofa.3seat.2100"))
        p.addDefinition(def)
        let id = try p.addInstance(definitionId: def.id, levelId: level, position: P3(3000, 3000, 0))
        let model = AppModel(project: p)
        let view = PlanNSView(model: model)
        let window = QuietWindows.make(width: 800, height: 600, styleMask: [.titled])
        window.contentView = view
        view.setFrameSize(NSSize(width: 800, height: 600))
        view.fit(selectionOnly: false)
        return (model, view, id)
    }

    private func event(_ type: NSEvent.EventType, _ view: PlanNSView, at pt: CGPoint) -> NSEvent {
        let w = view.convert(pt, to: nil)
        return NSEvent.mouseEvent(with: type, location: w, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func draggingFurnitureInThePlanMovesIt() throws {
        let (model, view, id) = try setup()
        let before = try #require(model.project.instance(id)).position
        let start = view.vp.screen(V2(3000, 3000))
        view.mouseDown(with: event(.leftMouseDown, view, at: start))
        for i in 1...10 {
            view.mouseDragged(with: event(.leftMouseDragged, view, at: CGPoint(x: start.x + Double(i) * 8, y: start.y)))
        }
        view.mouseUp(with: event(.leftMouseUp, view, at: CGPoint(x: start.x + 80, y: start.y)))
        let after = try #require(model.project.instance(id)).position
        #expect(after.x > before.x, "furniture did not move: \(before) -> \(after), error: \(model.lastError ?? "none")")
    }

    /// Drags from one model point by 80 points to the right.
    private func drag(_ view: PlanNSView, from m: V2) {
        let start = view.vp.screen(m)
        view.mouseDown(with: event(.leftMouseDown, view, at: start))
        for i in 1...10 {
            view.mouseDragged(with: event(.leftMouseDragged, view, at: CGPoint(x: start.x + Double(i) * 8, y: start.y)))
        }
        view.mouseUp(with: event(.leftMouseUp, view, at: CGPoint(x: start.x + 80, y: start.y)))
    }

    @Test func lockedBuildingStaysPutWhileFurnitureMoves() throws {
        let (model, view, sofa) = try setup()
        let level = try #require(model.project.levels.first).id
        var room = UUID()
        model.perform("Room") { p in
            p.rooms = []; p.walls = []; p.openings = []
            room = try p.addRoom(levelId: level, name: "R", points: [P2(0, 0), P2(6000, 0), P2(6000, 6000), P2(0, 6000)])
        }
        view.fit(selectionOnly: false)
        model.setBuildingLocked(true)
        #expect(model.buildingLocked)
        let before = try #require(model.project.room(room)).points
        drag(view, from: V2(500, 500))
        #expect(model.project.room(room)?.points == before)
        #expect(model.lastError == nil, "no error, the drag simply does not take the floor")
        model.selection = [room, sofa]
        let x = try #require(model.project.instance(sofa)).position.x
        drag(view, from: V2(3000, 3000))
        #expect(try #require(model.project.instance(sofa)).position.x > x, "\(model.lastError ?? "none")")
        #expect(model.project.room(room)?.points == before)
        model.selectAllOnLevel()
        #expect(model.selection == [sofa])
        #expect(!EditorTool.wall.isAvailable(in: .plan, buildingLocked: true))
        #expect(EditorTool.dimension.isAvailable(in: .plan, buildingLocked: true))
        model.selection = [room]
        #expect(!model.deleteUnlocked([room]))
        #expect(model.lastError?.contains("building is locked") == true)
        model.setBuildingLocked(false)
        drag(view, from: V2(500, 500))
        #expect(model.project.room(room)?.points != before)
    }
}
