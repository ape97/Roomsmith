import Foundation
import simd
import Testing
@testable import RoomsmithCore

/// A sliding door has two panels on two tracks inside the wall: nothing swings into a room, and opening it slides the
/// panel at the free side in front of the one at the hinge side.
@Suite struct SlidingDoorTests {
    /// Wall along x (0...6000, y = 0) with one sliding door around x = 3000.
    private func project(width: MM = 900, flipped: Bool = false, inward: Bool = true, elevation: MM = 0, thickness: MM = 100)
        throws -> (Project, level: UUID, wall: UUID, door: UUID) {
        var p = Project.empty(name: "Sliding")
        let level = p.levels[0].id
        p.levels[0].elevation = elevation
        let wall = try p.addWall(levelId: level, start: P2(0, 0), end: P2(6000, 0), thickness: thickness, height: 2600)
        let door = try p.addOpening(wallId: wall, kind: .door, offset: 3000, width: width, height: 2100, sill: 0, style: .sliding)
        try p.updateOpening(door, flipped: flipped, inward: inward)
        return (p, level, wall, door)
    }

    private func box(_ w: MM, _ d: MM, _ h: MM) -> FurnitureDefinition {
        FurnitureDefinition(name: "Box", category: "t", size: Size3(w, d, h),
                            components: [Component(name: "c", shape: .box, position: P3(0, 0, h / 2), size: Size3(w, d, h))])
    }

    @discardableResult
    private func place(_ p: inout Project, _ def: FurnitureDefinition, _ level: UUID, _ x: MM, _ y: MM) -> UUID {
        p.definitions.append(def)
        let inst = FurnitureInstance(definitionId: def.id, levelId: level, name: "Box", position: P3(x, y, 0))
        p.instances.append(inst)
        return inst.id
    }

    // MARK: warnings (red)

    @Test func furnitureBesideASlidingDoorIsNoCollision() throws {
        for inward in [true, false] {
            for flipped in [true, false] {
                var (p, level, _, door) = try project(flipped: flipped, inward: inward)
                place(&p, box(400, 400, 800), level, 3000, inward ? 400 : -400)
                let issues = CollisionChecker.check(p, levelId: level)
                #expect(issues.isEmpty, "flipped \(flipped) inward \(inward)")
                #expect(!CollisionChecker.warnedIds(issues, in: p).contains(door))
                #expect(!ClearanceCheck.run(p).contains { $0.kind == .doorSwing })
            }
        }
    }

    @Test func furnitureInTheOpeningStillBlocksTheSlidingDoor() throws {
        var (p, level, _, door) = try project()
        let id = place(&p, box(400, 400, 800), level, 3000, 0)
        #expect(CollisionChecker.warnedIds(CollisionChecker.check(p, levelId: level), in: p).isSuperset(of: [door, id]))
    }

    @Test func approachStripsStayOnBothSides() throws {
        var (p, level, _, door) = try project()
        let front = place(&p, box(400, 400, 800), level, 3000, 500), back = place(&p, box(400, 400, 800), level, 3000, -500)
        let f = ClearanceCheck.run(p).filter { $0.otherId == door }
        #expect(Set(f.map(\.instanceId)) == [front, back] && f.allSatisfy { $0.kind == .doorApproach })
    }

    @Test func draggedFurnitureDoesNotStopAtASwingThatIsNotThere() throws {
        let (p, level, _, _) = try project()
        let far = MoveContact.obstacles(project: p, levelId: level, excluding: []).flatMap(\.polygon).map { abs($0.y) }.max()
        #expect(try #require(far) <= 51)
    }

    // MARK: walking

    private func walk(_ c: WalkCollider, x: Double, from y0: Double = -1500, to y1: Double = 1500) -> V2 {
        var pos = V2(x, y0)
        let step = y1 > y0 ? 50.0 : -50.0
        for _ in 0..<80 { pos = c.move(from: pos, to: V2(pos.x, y1 > y0 ? min(pos.y + step, y1) : max(pos.y + step, y1))) }
        return pos
    }

    @Test func anOpenSlidingDoorIsWalkedThroughAtItsFreeSide() throws {
        for width: MM in [800, 900, 1800] {
            for flipped in [false, true] {
                for inward in [false, true] {
                    let (p, level, _, door) = try project(width: width, flipped: flipped, inward: inward)
                    let free = 3000 + (flipped ? -1.0 : 1.0) * Double(width) / 4
                    let closed = WalkCollider(project: p, levelId: level, eyeHeightMm: 1638)
                    let open = WalkCollider(project: p, levelId: level, eyeHeightMm: 1638, openDoors: [door])
                    #expect(walk(closed, x: free).y < 0)
                    #expect(walk(open, x: free).y > 1400, "width \(width) flipped \(flipped) inward \(inward)")
                    #expect(walk(open, x: free, from: 1500, to: -1500).y < -1400, "width \(width) flipped \(flipped) back")
                    // The two panels stand in the other half.
                    let stacked = 3000 - (flipped ? -1.0 : 1.0) * Double(width) * 0.4
                    #expect(walk(open, x: stacked).y < 0, "width \(width) flipped \(flipped) panels")
                }
            }
        }
    }

    @Test func noLeafStandsInTheRoomWhenASlidingDoorIsOpen() throws {
        for flipped in [false, true] {
            for side in [1.0, -1.0] {
                let (p, level, _, door) = try project(flipped: flipped, inward: side > 0)
                let c = WalkCollider(project: p, levelId: level, eyeHeightMm: 1638, openDoors: [door])
                // Along the wall, 500 mm in front of it, past both jambs.
                var pos = V2(1500, 500 * side)
                for _ in 0..<80 { pos = c.move(from: pos, to: V2(min(pos.x + 50, 4500), 500 * side)) }
                #expect(abs(pos.x - 4500) < 1 && abs(pos.y - 500 * side) < 1, "flipped \(flipped) side \(side): \(pos)")
            }
        }
    }

    // MARK: motion

    @Test func openingSlidesOnePanelOverTheOther() throws {
        for flipped in [false, true] {
            for elevation: MM in [0, 2800] {
                let (p, _, wallId, id) = try project(flipped: flipped, elevation: elevation)
                let wall = try #require(p.wall(wallId)), door = try #require(p.opening(id))
                let dir = flipped ? -1.0 : 1.0
                func hit(_ x: Double, _ progress: Double) -> Double? {
                    WalkAim.leafDistance(origin: SIMD3(x, -1000, Double(elevation) + 1200), dir: SIMD3(0, 1, 0), opening: door, wall: wall,
                                         baseZ: elevation, mode: .turn, progress: progress)
                }
                #expect(hit(3000 + dir * 200, 0) != nil && hit(3000 - dir * 200, 0) != nil)
                #expect(hit(3000 + dir * 200, 1) == nil, "the free half is clear, flipped \(flipped) level \(elevation)")
                #expect(hit(3000 - dir * 200, 1) != nil, "both panels stand in the other half")
            }
        }
    }

    /// The separate moving panel and the frame add up to the closed door, and the panel never leaves the opening.
    @Test func frameAndPanelMakeTheWholeDoor() throws {
        for flipped in [false, true] {
            for width: MM in [300, 900, 1800] {
                let (p, _, wallId, id) = try project(width: width, flipped: flipped)
                let wall = try #require(p.wall(wallId)), door = try #require(p.opening(id))
                let leaf = Meshes.doorLeaf(door, wall: wall, baseZ: 0)
                let rest = Meshes.openingFrame(door, wall: wall, baseZ: 0, includeLeaf: false)
                #expect(leaf.indices.count + rest.indices.count == Meshes.openingFrame(door, wall: wall, baseZ: 0).indices.count)
                let pl = try #require(Meshes.doorLeafPlacement(door, wall: wall, baseZ: 0))
                let dir = flipped ? -1.0 : 1.0
                for t in [0.0, 0.5, 1] {
                    let xs = leaf.positions.map { pl.hinge.x + pl.slide.x * t + dir * $0.x }
                    #expect(xs.min()! >= 3000 - Double(width) / 2 && xs.max()! <= 3000 + Double(width) / 2)
                }
            }
        }
    }

    @Test func clearWidthIsTheFreePartOfTheOpenDoor() throws {
        let (p, _, _, id) = try project() // 900 wide, frame 50: 800 inside, panels 430
        #expect(try WalkMeasure.doorClear(project: p, openingId: id).width.valueMm == 370)
        var turned = p
        try turned.updateOpening(id, style: .smooth)
        #expect(try WalkMeasure.doorClear(project: turned, openingId: id).width.valueMm == 800)
    }

    // MARK: drawings

    @Test func theExportedPlanShowsNoSwing() throws {
        let (p, level, _, _) = try project()
        var none = p
        none.openings = []
        // An arc is one polyline with 25 points; walls, titles and the scale bar have far fewer.
        func longest(_ q: Project) -> Int {
            PlanExport.svg(q, options: .init(levelId: level)).split(separator: "<")
                .filter { $0.hasPrefix("poly") || $0.hasPrefix("path") }
                .map { $0.filter { $0 == "," || $0 == "L" }.count }.max() ?? 0
        }
        #expect(longest(p) < 20, "\(longest(p)) (without door \(longest(none)))")
    }

    // MARK: wardrobes

    /// Fronts that slide sideways inside the body are no swinging parts.
    @Test func aWardrobeWithSlidingFrontsNeedsNoRoomInFront() throws {
        var p = Project.empty(name: "Wardrobe")
        let level = p.levels[0].id
        func part(_ n: String, _ x: MM, _ y: MM, _ w: MM, _ d: MM) -> Component {
            Component(name: n, shape: .box, position: P3(x, y, 1000), size: Size3(w, d, 2000))
        }
        let left = part("left", -500, -290, 1000, 20), right = part("right", 500, -265, 1000, 20)
        var d = FurnitureDefinition(name: "Wardrobe", category: "t", size: Size3(2000, 600, 2000),
                                    components: [part("body", 0, 25, 2000, 550), left, right])
        d.states = [FurnitureState(name: "closed"),
                    FurnitureState(name: "open", poses: [left.id: ComponentPose(position: P3(500, -290, 1000), size: left.size)])]
        place(&p, d, level, 0, 0)
        place(&p, box(1000, 400, 800), level, 0, -510) // 10 mm in front of the fronts
        #expect(CollisionChecker.check(p, levelId: level).filter { $0.kind == .furnitureOverlap }.isEmpty)
        p.instances[0].stateId = d.states[1].id
        #expect(CollisionChecker.check(p, levelId: level).filter { $0.kind == .furnitureOverlap }.isEmpty)
    }
}
