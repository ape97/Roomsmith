import Testing
import Foundation
import simd
@testable import RoomsmithCore

/// `FurnitureInstance.allowsDoorOverlap`: room doors may swing over the piece, open furniture doors are ignored.
@Suite("Door overlap") struct DoorOverlapTests {
    /// A wall with a door swinging towards +y, and a low box at `y`.
    private func doorway(boxAt y: MM) -> (Project, UUID) {
        var p = Project.empty(name: "T")
        let lvl = p.levels[0].id
        let wall = Wall(levelId: lvl, start: P2(0, 0), end: P2(4000, 0), thickness: 100, height: 2500)
        p.walls = [wall]
        p.openings = [Opening(wallId: wall.id, kind: .door, offset: 2000, width: 900, height: 2100, sill: 0)]
        let size = Size3(500, 300, 800)
        let d = FurnitureDefinition(name: "Box", category: "t", size: size,
                                    components: [Component(name: "c", shape: .box, position: P3(0, 0, 400), size: size)])
        p.definitions = [d]
        p.instances = [FurnitureInstance(definitionId: d.id, levelId: lvl, name: "b", position: P3(2000, y, 0))]
        return (p, lvl)
    }

    /// Wardrobes of the catalog, each in the named state.
    private func wardrobes(_ pieces: [(position: P3, state: String)]) throws -> (Project, UUID) {
        let d = try #require(BuiltinCatalog.definition("wardrobe.1000"))
        var p = Project.empty(name: "T")
        let lvl = p.levels[0].id
        p.definitions.append(d)
        for piece in pieces {
            var i = FurnitureInstance(definitionId: d.id, levelId: lvl, name: "w", position: piece.position)
            i.stateId = d.states.first { $0.name == piece.state }?.id
            p.instances.append(i)
        }
        return (p, lvl)
    }

    @Test func defaultsToFalseAndRoundTrips() throws {
        var (p, _) = doorway(boxAt: 500)
        #expect(!p.instances[0].allowsDoorOverlap)
        let off = RoomsmithMarkdown.encode(p)
        #expect(!off.contains("allowsDoorOverlap"))
        #expect(try !RoomsmithMarkdown.decode(off).project.instances[0].allowsDoorOverlap)
        let offJSON = try JSONEncoder().encode(p.instances[0])
        #expect(!String(decoding: offJSON, as: UTF8.self).contains("allowsDoorOverlap"))
        #expect(try JSONDecoder().decode(FurnitureInstance.self, from: offJSON) == p.instances[0])

        p.instances[0].allowsDoorOverlap = true
        let on = RoomsmithMarkdown.encode(p)
        #expect(try RoomsmithMarkdown.decode(on).project.instances == p.instances)
        #expect(try JSONDecoder().decode(FurnitureInstance.self, from: JSONEncoder().encode(p.instances[0])) == p.instances[0])
    }

    @Test func roomDoorMaySwingOverAFlaggedPieceButNotBlockThePassage() {
        var (p, lvl) = doorway(boxAt: 500)
        func swingFindings() -> [ClearanceFinding] { ClearanceCheck.run(p).filter { $0.kind == .doorSwing || $0.kind == .doorApproach } }
        #expect(CollisionChecker.check(p, levelId: lvl).map(\.kind) == [.blocksOpening])
        #expect(swingFindings().map(\.kind) == [.doorSwing])
        p.instances[0].allowsDoorOverlap = true
        #expect(CollisionChecker.check(p, levelId: lvl).isEmpty)
        #expect(swingFindings().isEmpty)
        p.instances[0].position = P3(2000, 0, 0) // in the door hole
        #expect(CollisionChecker.check(p, levelId: lvl).map(\.kind) == [.blocksOpening])
    }

    @Test func draggingAFlaggedPiecePassesTheSwingOfARoomDoor() {
        var (p, lvl) = doorway(boxAt: 1500)
        func dragged() -> V2 {
            let id = p.instances[0].id
            return MoveContact.resolve(moving: MoveContact.bodies(project: p, levelId: lvl, ids: [id]), raw: V2(0, -1000),
                                       obstacles: MoveContact.obstacles(project: p, levelId: lvl, excluding: [id]),
                                       tolerance: 0, breakThrough: 5000, slide: false).delta
        }
        #expect(dragged().y > -1000)
        p.instances[0].allowsDoorOverlap = true
        #expect(dragged() == V2(0, -1000))
    }

    @Test func openFurnitureDoorsAreIgnoredForAFlaggedPairOnly() throws {
        // The second wardrobe stands in the swing of the first one's left door, clear of its carcass.
        var (p, lvl) = try wardrobes([(P3(0, 0, 0), "open"), (P3(-600, -700, 0), "closed")])
        func overlaps() -> Bool { CollisionChecker.check(p, levelId: lvl).contains { $0.kind == .furnitureOverlap } }
        #expect(overlaps())
        for k in p.instances.indices {
            for i in p.instances.indices { p.instances[i].allowsDoorOverlap = i == k }
            #expect(!overlaps(), "flag on piece \(k)")
        }
    }

    @Test func closedBodiesStillCollideWithTheFlag() throws {
        var (p, lvl) = try wardrobes([(P3(0, 0, 0), "open"), (P3(400, 0, 0), "open")])
        p.instances[0].allowsDoorOverlap = true
        #expect(CollisionChecker.check(p, levelId: lvl).contains { $0.kind == .furnitureOverlap })
    }

    @Test func draggingPassesOpenDoorsOfAFlaggedPair() throws {
        var (p, lvl) = try wardrobes([(P3(0, 0, 0), "open"), (P3(-2500, -700, 0), "closed")])
        func dragged() -> V2 {
            let id = p.instances[1].id
            return MoveContact.resolve(moving: MoveContact.bodies(project: p, levelId: lvl, ids: [id]), raw: V2(1900, 0),
                                       obstacles: MoveContact.obstacles(project: p, levelId: lvl, excluding: [id]),
                                       tolerance: 0, breakThrough: 5000, slide: false).delta
        }
        #expect(dragged().x < 1900)
        p.instances[1].allowsDoorOverlap = true
        #expect(dragged() == V2(1900, 0))
        p.instances[1].allowsDoorOverlap = false
        p.instances[0].allowsDoorOverlap = true
        #expect(dragged() == V2(1900, 0), "the flag of the standing piece counts as well")
    }

    /// `first` with a state that gives its component the size and position of `pose`, and a plain box, both 800 high.
    private func movable(size: Size3, pose: ComponentPose, at a: P3, box: Size3, at b: P3) -> (Project, UUID) {
        var p = Project.empty(name: "T")
        let lvl = p.levels[0].id
        let c = Component(name: "top", shape: .box, position: P3(0, 0, size.height / 2), size: size)
        let state = FurnitureState(name: "out", poses: [c.id: pose])
        var d = FurnitureDefinition(name: "Movable", category: "t", size: size, components: [c])
        d.states = [state]
        let e = FurnitureDefinition(name: "Box", category: "t", size: box,
                                    components: [Component(name: "c", shape: .box, position: P3(0, 0, box.height / 2), size: box)])
        p.definitions = [d, e]
        var i = FurnitureInstance(definitionId: d.id, levelId: lvl, name: "m", position: a)
        i.stateId = state.id
        p.instances = [i, FurnitureInstance(definitionId: e.id, levelId: lvl, name: "b", position: b)]
        return (p, lvl)
    }

    private func drag(_ p: Project, _ lvl: UUID, _ k: Int, by raw: V2) -> V2 {
        let id = p.instances[k].id
        return MoveContact.resolve(moving: MoveContact.bodies(project: p, levelId: lvl, ids: [id]), raw: raw,
                                   obstacles: MoveContact.obstacles(project: p, levelId: lvl, excluding: [id]),
                                   tolerance: 0, breakThrough: 5000, slide: false).delta
    }

    /// A table top that grows from 1200 to 1600 mm is a moving part as a whole; its closed 1200 mm still collide.
    @Test func theClosedPartOfAGrowingTopStillCollides() {
        let size = Size3(1200, 800, 800)
        var (p, lvl) = movable(size: size, pose: ComponentPose(size: Size3(1600, 800, 800)), at: P3(0, 0, 0),
                               box: Size3(300, 300, 800), at: P3(400, 0, 0))
        p.instances[1].allowsDoorOverlap = true
        func overlaps() -> Bool { CollisionChecker.check(p, levelId: lvl).contains { $0.kind == .furnitureOverlap } }
        #expect(overlaps())
        p.instances[1].position = P3(1500, 0, 0)
        #expect(drag(p, lvl, 1, by: V2(-1500, 0)) == V2(-750, 0), "stops at the closed outline")
        p.instances[1].position = P3(750, 0, 0) // only the pulled out part reaches it
        #expect(!overlaps())
        p.instances[1].allowsDoorOverlap = false
        #expect(overlaps())
    }

    /// The state moves the whole piece away from its closed place: check and drag agree on the closed outline, also
    /// outside the open one, and pairs without the flag keep using the open pose.
    @Test func checkAndDragAgreeWhenTheStateMovesThePieceAway() {
        let size = Size3(600, 600, 800)
        var (p, lvl) = movable(size: size, pose: ComponentPose(position: P3(0, 1000, 400)), at: P3(0, 0, 0),
                               box: Size3(300, 300, 800), at: P3(0, 0, 0))
        func overlaps() -> Bool { CollisionChecker.check(p, levelId: lvl).contains { $0.kind == .furnitureOverlap } }
        #expect(!overlaps())
        p.instances[1].allowsDoorOverlap = true
        #expect(overlaps())
        #expect(CollisionChecker.check(p, levelId: lvl, only: [p.instances[1].id]).contains { $0.kind == .furnitureOverlap })
        p.instances[1].position = P3(1000, 0, 0)
        #expect(drag(p, lvl, 1, by: V2(-1000, 0)) == V2(-550, 0))
        p.instances[1].allowsDoorOverlap = false
        #expect(drag(p, lvl, 1, by: V2(-1000, 0)) == V2(-1000, 0))
    }

    /// The closed outline never meets walls or room doors, also when another piece of the project has the flag.
    @Test func theClosedOutlineDoesNotStopAtADoorSwing() {
        let size = Size3(600, 600, 800)
        var (p, lvl) = movable(size: size, pose: ComponentPose(position: P3(0, 400, 400)), at: P3(2000, 1500, 0),
                               box: Size3(300, 300, 800), at: P3(3500, 3000, 0))
        let wall = Wall(levelId: lvl, start: P2(0, 0), end: P2(4000, 0), thickness: 100, height: 2500)
        p.walls = [wall]
        p.openings = [Opening(wallId: wall.id, kind: .door, offset: 2000, width: 900, height: 2100, sill: 0)]
        let raw = V2(0, -400)
        #expect(drag(p, lvl, 0, by: raw) == raw)
        p.instances[1].allowsDoorOverlap = true
        #expect(drag(p, lvl, 0, by: raw) == raw)
    }

    /// The state moved the piece off its closed place, so only the open pose counts at a wall and at a skirting board.
    @Test func theClosedOutlineDoesNotStopAtWallsAndSkirtings() {
        let size = Size3(600, 600, 800)
        var (p, lvl) = movable(size: size, pose: ComponentPose(position: P3(0, 1000, 400)), at: P3(2000, 1500, 0),
                               box: Size3(300, 300, 800), at: P3(3500, 3000, 0))
        p.walls = [Wall(levelId: lvl, start: P2(0, 0), end: P2(4000, 0), thickness: 100, height: 2500)]
        p.skirtings = [Skirting(levelId: lvl, start: P2(4000, 50), end: P2(0, 50))]
        p.instances[1].allowsDoorOverlap = true
        let raw = V2(0, -1300) // the closed outline would reach into the wall
        #expect(drag(p, lvl, 0, by: raw) == raw)
        p.instances[0].stateId = nil
        #expect(drag(p, lvl, 0, by: raw).y > -1300, "closed, the same way is blocked")
    }

    /// A piece on a shelf stays a resting piece when only its open drawer sticks out over the edge.
    @Test func anOpenDrawerOverTheEdgeOfTheCarrierIsNoOverlap() {
        let size = Size3(400, 300, 400)
        var (p, lvl) = movable(size: size, pose: ComponentPose(position: P3(0, -300, 200)), at: P3(0, 0, 800),
                               box: Size3(1000, 400, 800), at: P3(0, 0, 0))
        // A second part keeps the body in place while the first one is pulled out.
        p.definitions[0].components.append(Component(name: "body", shape: .box, position: P3(0, 0, 200), size: size))
        p.instances[0].position.z = 799 // within the resting tolerance, so the height ranges touch
        func overlaps() -> Bool { CollisionChecker.check(p, levelId: lvl).contains { $0.kind == .furnitureOverlap } }
        #expect(overlaps())
        p.instances[0].allowsDoorOverlap = true
        #expect(!overlaps())
    }

    @MainActor @Test func mixedTableAndCopyBetweenProjectsKeepTheFlag() throws {
        var (p, _) = try wardrobes([(P3(0, 0, 0), "open"), (P3(2000, 0, 0), "closed")])
        p.instances[1].allowsDoorOverlap = true
        #expect(try RoomsmithMarkdown.decode(RoomsmithMarkdown.encode(p)).project.instances.map(\.allowsDoorOverlap) == [false, true])
        let transfer = try FurnitureTransfer.make(from: p, ids: p.instances.map(\.id), packageURL: nil)
        let target = DocumentStore(project: .empty(name: "Target"))
        let level = target.project.levels[0].id
        try FurnitureTransferService.importTransfer(transfer, into: target, targetPackage: nil, levelId: level)
        #expect(target.project.instances.map(\.allowsDoorOverlap) == [false, true])
    }
}
