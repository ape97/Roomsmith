import Foundation
import simd
import Testing
@testable import RoomsmithCore

/// Furniture respects skirting boards: it docks at their front, is pushed out of them and collides with them.
struct SkirtingDockingTests {
    /// Room 4000 x 3000 (inner faces) with 200 mm walls, boards of 20 x 50 mm at the south and the west wall. The
    /// south board leaves a gap from x 2500 to 3500.
    private func flat(boxAt at: P3) throws -> (p: Project, level: UUID, box: UUID, south: UUID) {
        var p = Project(name: "Flat")
        let level = p.addLevel(name: "Ground")
        let c = [P2(-100, -100), P2(4100, -100), P2(4100, 3100), P2(-100, 3100)]
        for i in 0..<4 { _ = try p.addWall(levelId: level, start: c[i], end: c[(i + 1) % 4], thickness: 200) }
        let south = try p.addSkirting(levelId: level, start: P2(0, 0), end: P2(2500, 0), depth: 20, height: 50)
        _ = try p.addSkirting(levelId: level, start: P2(3500, 0), end: P2(4000, 0), depth: 20, height: 50)
        _ = try p.addSkirting(levelId: level, start: P2(0, 3000), end: P2(0, 20), depth: 20, height: 50)
        let size = Size3(600, 400, 700)
        let def = FurnitureDefinition(name: "Box", category: "t", size: size,
                                      components: [Component(name: "c", shape: .box, position: P3(0, 0, 350), size: size)])
        p.addDefinition(def)
        let box = try p.addInstance(definitionId: def.id, levelId: level, position: at)
        return (p, level, box, south)
    }

    private func drag(_ f: (p: Project, level: UUID, box: UUID, south: UUID), _ raw: V2, axis: V2? = nil) -> V2 {
        MoveContact.resolve(moving: MoveContact.bodies(project: f.p, levelId: f.level, ids: [f.box]), raw: raw,
                            obstacles: MoveContact.obstacles(project: f.p, levelId: f.level, excluding: [f.box]),
                            tolerance: 40, slide: axis == nil, constrainedTo: axis).delta
    }

    private func snap(_ f: (p: Project, level: UUID, box: UUID, south: UUID), to q: P2) throws -> P2 {
        let inst = try #require(f.p.instance(f.box))
        let def = try #require(f.p.definition(inst.definitionId))
        return SnapEngine.snapFurniture(inst, definition: def, proposed: q,
                                        context: .make(project: f.p, levelId: f.level, exclude: [f.box]),
                                        tolerance: 40, alignRotation: false).position
    }

    @Test func floorPieceStopsAtTheBoard() throws {
        let f = try flat(boxAt: P3(1200, 1500, 0))
        #expect(drag(f, V2(0, -1300)) == V2(0, -1280))
        #expect(drag(f, V2(0, -1260)) == V2(0, -1280), "pulled onto the board")
        #expect(drag(f, V2(0, -1501)) == V2(0, -1501), "a hard push goes through board and wall together")
        #expect(drag(f, V2(0, -1490)) == V2(0, -1280), "never through the board alone")
    }

    @Test func hungPieceStillReachesTheWall() throws {
        let f = try flat(boxAt: P3(1200, 1500, 50))
        #expect(drag(f, V2(0, -1320)) == V2(0, -1300))
        #expect(try snap(f, to: P2(1200, 210)) == P2(1200, 200))
    }

    @Test func pieceFlushAtTheWallIsPushedOutOnTheFirstMove() throws {
        let f = try flat(boxAt: P3(1200, 200, 0))
        #expect(drag(f, V2(300, 0)) == V2(300, 20))
        #expect(drag(f, V2(0, 0)) == V2(0, 0), "nothing moves without a drag")
        #expect(drag(f, V2(300, 0), axis: V2(1, 0)) == V2(300, 0), "the gizmo axis is never left")
        #expect(drag(f, V2(0, 500)) == V2(0, 500))
    }

    @Test func cornerPieceIsPushedOutOfBothBoards() throws {
        let f = try flat(boxAt: P3(300, 200, 0))
        #expect(drag(f, V2(-3, -3)) == V2(20, 20))
        let g = try flat(boxAt: P3(1200, 1500, 0))
        #expect(drag(g, V2(-950, -1330)) == V2(-880, -1280))
    }

    @Test func snappingDocksAtTheBoardAndInAGapAtTheWall() throws {
        let f = try flat(boxAt: P3(1200, 1500, 0))
        #expect(try snap(f, to: P2(1200, 235)) == P2(1200, 220))
        #expect(try snap(f, to: P2(1200, 200)) == P2(1200, 220))
        #expect(try snap(f, to: P2(3000, 215)) == P2(3000, 200), "no board between the door sides")
        #expect(try snap(f, to: P2(330, 230)) == P2(320, 220))
    }

    @Test func overlapWithABoardIsACollision() throws {
        let f = try flat(boxAt: P3(1200, 200, 0))
        let all = CollisionChecker.check(f.p, levelId: f.level)
        #expect(all.map(\.b) == [f.south] && all.first?.kind == .furnitureWall && all.first?.depth == 20)
        #expect(CollisionChecker.check(f.p, levelId: f.level, only: [f.box]) == all)
        #expect(CollisionChecker.check(f.p, levelId: f.level, only: [f.south]) == all)
        for z in [MM(0), 50] {
            let g = try flat(boxAt: P3(1200, z == 0 ? 220 : 200, z))
            #expect(CollisionChecker.check(g.p, levelId: g.level).isEmpty)
        }
    }
}
