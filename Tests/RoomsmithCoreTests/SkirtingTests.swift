import Foundation
import Testing
@testable import RoomsmithCore

@Suite struct SkirtingTests {
    private func project() throws -> (Project, UUID) {
        var p = Project(name: "Skirting")
        let level = try p.addLevel(name: "Ground", elevation: 0)
        return (p, level)
    }

    private func locked(_ p: inout Project, _ what: String, _ edit: (inout Project) throws -> Void) {
        do {
            try edit(&p)
            Issue.record("\(what) went through")
        } catch let e as CommandError {
            #expect(e.code == .locked, "\(what): \(e)")
        } catch { Issue.record("\(what): \(error)") }
    }

    private func overlapping(_ a: Skirting, _ b: Skirting) -> Bool {
        // Sample the interior of one footprint; boards that only touch share no sample.
        let q = a.polygon
        for i in 0 ..< 40 {
            for j in 0 ..< 8 {
                let u = (Double(i) + 0.5) / 40, v = (Double(j) + 0.5) / 8
                let pt = q[0] + (q[1] - q[0]) * u + (q[3] - q[0]) * v
                let r = b.polygon
                if (0 ..< 4).allSatisfy({ k in
                    let e = r[(k + 1) % 4] - r[k], d = pt - r[k]
                    return e.x * d.y - e.y * d.x > 0.01 * (abs(e.x) + abs(e.y))
                }) { return true }
            }
        }
        return false
    }

    private func covered(_ boards: [Skirting], _ x: Double, _ y: Double) -> Bool {
        boards.contains { b in
            let r = b.polygon
            return (0 ..< 4).allSatisfy { k in
                let e = r[(k + 1) % 4] - r[k], d = V2(x, y) - r[k]
                return e.x * d.y - e.y * d.x >= 0
            }
        }
    }

    @MainActor @Test func editMoveDuplicateDeleteAndUndo() throws {
        var (p, level) = try project()
        let id = try p.addSkirting(levelId: level, start: P2(0, 0), end: P2(2000, 0))
        #expect(p.kind(of: id) == .skirting)
        #expect(p.displayName(of: id) == "Skirting Board")
        #expect(p.skirting(id)?.polygon.map(\.y).max() == 20)
        try p.updateSkirting(id, depth: 15, height: 60)
        #expect(p.skirting(id)?.height == 60)
        try p.moveObjects([id], by: P3(100, 200, 0))
        #expect(p.skirting(id)?.start == P2(100, 200))
        let copies = try p.duplicateObjects([id], offset: P3(0, 500, 0))
        #expect(p.skirtings.count == 2 && copies.count == 1)
        try p.deleteObjects([id])
        #expect(p.skirtings.map(\.id) == Array(copies.values))

        let store = DocumentStore(project: p)
        _ = try store.apply("Add") { try $0.addSkirting(levelId: level, start: P2(0, 900), end: P2(900, 900)) }
        #expect(store.project.skirtings.count == 2)
        _ = try store.undo()
        #expect(store.project.skirtings == p.skirtings)
    }

    @Test func locksProtectBoards() throws {
        var (p, level) = try project()
        let id = try p.addSkirting(levelId: level, start: P2(0, 0), end: P2(2000, 0))
        try p.setLocked([id], true)
        locked(&p, "update") { try $0.updateSkirting(id, height: 80) }
        locked(&p, "move") { try $0.moveObjects([id], by: P3(100, 0, 0)) }
        locked(&p, "delete") { try $0.deleteObjects([id]) }
        try p.setLocked([id], false)
        p.settings.buildingLocked = true
        #expect(throws: CommandError.self) { try p.addSkirting(levelId: level, start: P2(0, 500), end: P2(900, 500)) }
        #expect(throws: CommandError.self) { try p.updateSkirting(id, height: 80) }
        #expect(throws: CommandError.self) { try p.deleteObjects([id]) }
        #expect(throws: CommandError.self) { try p.duplicateObjects([id], offset: P3(0, 500, 0)) }
        #expect(p.skirtings.count == 1 && p.skirting(id)?.height == 50)
    }

    @Test(arguments: [false, true])
    func roomOutlineClosesBothCornerKindsWithoutOverlap(clockwise: Bool) throws {
        var (p, level) = try project()
        // L-shaped room with one outer corner at (2000, 2000).
        let l = [P2(0, 0), P2(4000, 0), P2(4000, 2000), P2(2000, 2000), P2(2000, 4000), P2(0, 4000)]
        let room = try p.addRoom(levelId: level, name: "L", points: clockwise ? l.reversed() : l)
        try p.addSkirtings(room: room)
        let boards = p.skirtings
        #expect(boards.count == 6)
        for (i, a) in boards.enumerated() {
            for (j, b) in boards.enumerated() where i != j { #expect(!overlapping(a, b), "\(i) \(j)") }
        }
        // Every corner is filled: a point just inside the board band next to it is covered.
        for (x, y) in [(10.0, 10.0), (3990, 10), (3990, 1990), (2010, 1990), (1990, 2010), (1990, 1990), (1990, 3990), (10, 3990)] {
            #expect(covered(boards, x, y), "\(x) \(y)")
        }
        // The boards stay inside the room.
        for v in boards.flatMap(\.polygon) { #expect(v.x >= 0 && v.y >= 0 && !(v.x > 2000 && v.y > 2000)) }
        #expect(throws: CommandError.self) { try p.addSkirtings(room: room) }
        #expect(p.skirtings.count == 6)
    }

    @Test func roomOutlineLeavesDoorsFree() throws {
        var (p, level) = try project()
        let wall = try p.addWall(levelId: level, start: P2(-100, -100), end: P2(4100, -100), thickness: 200)
        _ = try p.addOpening(wallId: wall, kind: .door, offset: 2100, width: 900, height: 2100)
        _ = try p.addOpening(wallId: wall, kind: .window, offset: 3500, width: 600, height: 1200, sill: 900)
        let room = try p.addRoom(levelId: level, name: "R", points: [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)])
        try p.addSkirtings(room: room)
        // Door from x = 1550 to 2450; the window above the floor interrupts nothing.
        #expect(p.skirtings.count == 5)
        #expect(!covered(p.skirtings, 2000, 10))
        #expect(covered(p.skirtings, 1540, 10) && covered(p.skirtings, 2460, 10) && covered(p.skirtings, 3400, 10))
    }

    @Test func outlineOnTheWallAxesPutsBoardsOnTheFaces() throws {
        var (p, level) = try project()
        let c = [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)]
        for i in 0 ..< 4 { _ = try p.addWall(levelId: level, start: c[i], end: c[(i + 1) % 4], thickness: i == 0 ? 200 : 100) }
        _ = try p.addOpening(wallId: p.walls[0].id, kind: .door, offset: 2000, width: 900, height: 2100)
        let room = try p.addRoom(levelId: level, name: "R", points: c)
        try p.addSkirtings(room: room)
        // Inner faces: y 100, x 3950, y 2950, x 50; the door in the south wall keeps its gap.
        #expect(p.skirtings.count == 5)
        let xs = p.skirtings.flatMap(\.polygon).map(\.x), ys = p.skirtings.flatMap(\.polygon).map(\.y)
        #expect(xs.min() == 50 && xs.max() == 3950 && ys.min() == 100 && ys.max() == 2950)
        #expect(!covered(p.skirtings, 2000, 110) && covered(p.skirtings, 1540, 110))
    }

    @Test func outlineOnTheAxesFollowsThicknessStepsAndDoubledWalls() throws {
        var (p, level) = try project()
        // South wall: 200 thick up to x 2000, then 100 with a door. North wall: two leaves, 100 each.
        for (a, b, t) in [(P2(0, 0), P2(2000, 0), 200), (P2(2000, 0), P2(4000, 0), 100), (P2(4000, 0), P2(4000, 3000), 100),
                          (P2(4000, 3000), P2(0, 3000), 100), (P2(4000, 2900), P2(0, 2900), 100), (P2(0, 3000), P2(0, 0), 100)] {
            _ = try p.addWall(levelId: level, start: a, end: b, thickness: MM(t))
        }
        _ = try p.addOpening(wallId: p.walls[1].id, kind: .door, offset: 1000, width: 900, height: 2100)
        let room = try p.addRoom(levelId: level, name: "R", points: [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)])
        try p.addSkirtings(room: room)
        for s in p.skirtings { #expect(s.start.x == s.end.x || s.start.y == s.end.y, "slanted \(s.start) \(s.end)") }
        #expect(covered(p.skirtings, 1000, 110) && covered(p.skirtings, 2300, 60) && !covered(p.skirtings, 3000, 60))
        #expect(covered(p.skirtings, 2000, 2840) && p.skirtings.flatMap(\.polygon).map(\.y).max() == 2850)
        // Nothing sticks in a wall.
        #expect(!covered(p.skirtings, 1000, 90) && !covered(p.skirtings, 1990, 60))
    }

    @Test func aShortWallAlreadyOnItsFaceKeepsItsBoardThere() throws {
        var (p, level) = try project()
        // The edge lies on the face of a short 100 wall and inside the 240 wall that follows.
        for (a, b, t) in [(P2(0, 0), P2(200, 0), 100), (P2(200, 0), P2(4000, 0), 240)] {
            _ = try p.addWall(levelId: level, start: a, end: b, thickness: MM(t))
        }
        let room = try p.addRoom(levelId: level, name: "R", points: [P2(0, 50), P2(4000, 50), P2(4000, 3000), P2(0, 3000)])
        try p.addSkirtings(room: room)
        #expect(covered(p.skirtings, 100, 60) && !covered(p.skirtings, 100, 130) && covered(p.skirtings, 1000, 130))
    }

    @Test(arguments: [3950, 4000]) func outlineOnTheAxesWithAWallThatOnlyButtsAgainstTheNext(eastEnd: Int) throws {
        var (p, level) = try project()
        // The south wall starts at the inner face of the west wall; its other end butts or reaches the corner.
        for (a, b) in [(P2(50, 0), P2(MM(eastEnd), 0)), (P2(4000, 0), P2(4000, 3000)), (P2(4000, 3000), P2(0, 3000)), (P2(0, 3000), P2(0, 0))] {
            _ = try p.addWall(levelId: level, start: a, end: b, thickness: 100)
        }
        let room = try p.addRoom(levelId: level, name: "R", points: [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)])
        try p.addSkirtings(room: room)
        let xs = p.skirtings.flatMap(\.polygon).map(\.x), ys = p.skirtings.flatMap(\.polygon).map(\.y)
        #expect(p.skirtings.count == 4 && xs.min() == 50 && xs.max() == 3950 && ys.min() == 50 && ys.max() == 2950)
    }

    @Test func roundTripAndOlderFiles() throws {
        var (p, level) = try project()
        let without = RoomsmithMarkdown.encode(p)
        #expect(!without.contains("## Skirtings"))
        #expect(try RoomsmithMarkdown.decode(without).project.skirtings.isEmpty)
        let id = try p.addSkirting(levelId: level, start: P2(-10, 5), end: P2(2000, 5), depth: 18, height: 70)
        try p.setLocked([id], true)
        let back = try RoomsmithMarkdown.decode(RoomsmithMarkdown.encode(p)).project
        #expect(back.skirtings == p.skirtings)
    }

    @Test func levelAndMaterialDeletion() throws {
        var (p, level) = try project()
        let other = try p.addLevel(name: "Up", elevation: 2800)
        let material = p.addMaterial(Material(name: "Oak", color: RGBColor(10, 20, 30)))
        let id = try p.addSkirting(levelId: other, start: P2(0, 0), end: P2(900, 0), materialId: material)
        _ = level
        #expect(throws: CommandError.self) { try p.deleteUnusedCatalogEntry(material) }
        try p.deleteObjects([other])
        #expect(p.skirting(id) == nil)
    }
}
