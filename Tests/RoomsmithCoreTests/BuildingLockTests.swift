import Foundation
import Testing
@testable import RoomsmithCore

/// Locks of rooms and openings, and the master lock that protects the whole building while furniture stays free.
struct BuildingLockTests {
    private struct Flat {
        var p: Project
        let level, wall, room, door, sofa: UUID
    }

    private func flat() throws -> Flat {
        var p = Project(name: "Flat")
        let level = p.addLevel(name: "Ground")
        let wall = try p.addWall(levelId: level, start: P2(0, 0), end: P2(4000, 0))
        let room = try p.addRoom(levelId: level, name: "Room", points: [P2(0, 0), P2(4000, 0), P2(4000, 3000), P2(0, 3000)])
        let door = try p.addOpening(wallId: wall, kind: .door, width: 900, height: 2000)
        let def = try #require(BuiltinCatalog.definition("sofa.3seat.2100"))
        p.addDefinition(def)
        let sofa = try p.addInstance(definitionId: def.id, levelId: level, position: P3(2000, 1500, 0))
        return Flat(p: p, level: level, wall: wall, room: room, door: door, sofa: sofa)
    }

    private func locked(_ p: Project, _ what: String, _ edit: (inout Project) throws -> Void) {
        var trial = p
        do {
            try edit(&trial)
            Issue.record("\(what) went through")
        } catch let e as CommandError {
            #expect(e.code == .locked, "\(what): \(e)")
        } catch {
            Issue.record("\(what): \(error)")
        }
    }

    @Test func roomsAndOpeningsLockOneByOne() throws {
        var f = try flat()
        try f.p.setLocked([f.room, f.door], true)
        #expect(f.p.isLocked(f.room) && f.p.isLocked(f.door) && !f.p.isLocked(f.wall))
        locked(f.p, "move room") { try $0.moveObjects([f.room], by: P3(10, 0, 0)) }
        locked(f.p, "floor material") { try $0.setMaterial([f.room], slot: .roomFloor, materialId: nil) }
        locked(f.p, "resize door") { try $0.updateOpening(f.door, width: 800) }
        locked(f.p, "delete wall with locked door") { try $0.deleteObjects([f.wall]) }
        try f.p.moveObjects([f.sofa], by: P3(10, 0, 0))
        let copy = try #require(try f.p.duplicateObjects([f.room])[f.room])
        #expect(f.p.room(copy)?.locked == false)
        try f.p.setLocked([f.room, f.door], false)
        try f.p.moveObjects([f.room], by: P3(10, 0, 0))
        try f.p.deleteObjects([f.wall])
    }

    @Test func buildingLockStopsEveryBuildingEdit() throws {
        var f = try flat()
        f.p.updateSettings { $0.buildingLocked = true }
        for id in [f.wall, f.room, f.door] {
            #expect(f.p.isLocked(id))
            locked(f.p, "move") { try $0.moveObjects([id], by: P3(10, 0, 0)) }
            locked(f.p, "rotate") { try $0.rotateObjects([id], by: 90, pivot: P2(0, 0)) }
            locked(f.p, "delete") { try $0.deleteObjects([id]) }
        }
        locked(f.p, "add wall") { try $0.addWall(levelId: f.level, start: P2(0, 0), end: P2(0, 3000)) }
        locked(f.p, "add room") { try $0.addRoom(levelId: f.level, name: "B", points: [P2(0, 0), P2(1, 0), P2(0, 1)]) }
        locked(f.p, "add window") { try $0.addOpening(wallId: f.wall, kind: .window, offset: 3500, width: 500, height: 500) }
        locked(f.p, "split wall") { _ = try $0.splitWall(f.wall, at: P2(500, 0)) }
        locked(f.p, "duplicate wall") { try $0.duplicateObjects([f.wall]) }
        locked(f.p, "duplicate room") { try $0.duplicateObjects([f.room]) }
        locked(f.p, "level height") { try $0.updateLevel(f.level, height: 2700) }
        locked(f.p, "raise level") { try $0.moveObjects([f.level], by: P3(0, 0, 100)) }
        locked(f.p, "delete level") { p in
            p.addLevel(name: "Upper")
            try p.deleteObjects([f.level])
        }
    }

    @Test func buildingLockLeavesFurnitureFree() throws {
        var f = try flat()
        f.p.updateSettings { $0.buildingLocked = true }
        try f.p.moveObjects([f.sofa], by: P3(100, 0, 0))
        try f.p.rotateObjects([f.sofa], by: 90)
        let copy = try #require(try f.p.duplicateObjects([f.sofa])[f.sofa])
        try f.p.deleteObjects([copy])
        try f.p.updateLevel(f.level, visible: false)
        #expect(f.p.instance(f.sofa)?.position.x == 2100)
        // Unlocking gives everything back exactly as it was: no own lock was set on the way.
        f.p.updateSettings { $0.buildingLocked = false }
        #expect(!f.p.isLocked(f.wall) && !f.p.isLocked(f.room) && !f.p.isLocked(f.door))
    }

    @Test func filesFromBeforeTheLocksLoadUnlocked() throws {
        var f = try flat()
        try f.p.setLocked([f.room, f.door], true)
        f.p.updateSettings { $0.buildingLocked = true }
        var section = "", column: Int?
        var out: [String] = []
        for line in RoomsmithMarkdown.encode(f.p).components(separatedBy: "\n") {
            if line.contains("buildingLocked") { continue }
            if line.hasPrefix("## ") { section = line; column = nil }
            guard line.hasPrefix("|"), section.contains("Rooms") || section.contains("Openings") else { out.append(line); continue }
            var cells = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
            if column == nil { column = cells.firstIndex(of: "locked") }
            if let c = column { cells.remove(at: c) }
            out.append("| " + cells.joined(separator: " | ") + " |")
        }
        let (old, warnings) = try RoomsmithMarkdown.decode(out.joined(separator: "\n"))
        #expect(warnings.isEmpty, "\(warnings)")
        #expect(old.rooms.count == 1 && old.openings.count == 1)
        #expect(!old.settings.buildingLocked && !old.isLocked(f.room) && !old.isLocked(f.door))
    }
}
