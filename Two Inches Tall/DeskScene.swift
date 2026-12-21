//
//  DeskScene.swift
//  Two Inches Tall
//
//  Procedurally builds the cluttered-desk arena, the player camera rig,
//  the handheld weapon models, and the enemy models — all from RealityKit
//  primitives so the prototype needs no external assets.
//

import Foundation
import RealityKit
import UIKit
import simd

/// A household object the player can aim at and convert into a defense.
final class Interactable {
    enum Kind: String { case lamp, mug, cable, stapler, tape }

    let kind: Kind
    let title: String
    let cost: Int
    let aimCenter: SIMD3<Float>
    let aimRadius: Float
    /// Root entity of the original object — removed from view once converted.
    let entity: Entity?
    /// Solid footprint of the original object. Dropped from the collision
    /// world when converted, since the object itself disappears.
    let colliders: [BoxCollider]
    var converted = false
    /// Floating "convert me" pin hovering over the object.
    var marker: Entity?
    var markerBaseY: Float = 0

    init(kind: Kind, title: String, cost: Int, aimCenter: SIMD3<Float>, aimRadius: Float,
         entity: Entity? = nil, colliders: [BoxCollider] = []) {
        self.kind = kind
        self.title = title
        self.cost = cost
        self.aimCenter = aimCenter
        self.aimRadius = aimRadius
        self.entity = entity
        self.colliders = colliders
    }
}

/// A small desk object the player can pick up: pens/pencils become weapons,
/// everything else can be carried and placed as cover or barricades.
final class PickupObject {
    enum Kind {
        case pencil, pen, eraser, die, book, keyboard

        /// Pens and pencils are scavenged as dual-wield weapon parts.
        var isWeaponStick: Bool { self == .pencil || self == .pen }

        var title: String {
            switch self {
            case .pencil: return "Pencil"
            case .pen: return "Pen"
            case .eraser: return "Eraser"
            case .die: return "Die"
            case .book: return "Book"
            case .keyboard: return "Keyboard"
            }
        }

        /// Default collider footprint when placed in the world. Books pass an
        /// explicit per-instance size since they vary. The keyboard's stays
        /// low enough to remain walkable terrain, like it always was.
        var colliderSize: SIMD3<Float> {
            switch self {
            case .pencil: return [10, 0.6, 0.7]
            case .pen: return [9, 0.6, 0.7]
            case .eraser: return [2.6, 1.7, 1.6]   // tall enough to wall off ants
            case .die: return [1.2, 1.2, 1.2]
            case .book: return [7, 1.1, 5]
            case .keyboard: return [15.6, 0.9, 5.2]
            }
        }

        /// Extra shrink while riding the carry mount, so the keyboard doesn't
        /// fill the whole screen in your hands.
        var carryScale: Float { self == .keyboard ? 0.22 : 1 }

        /// Aim-sphere radius for the pick-up prompt — big objects get a
        /// proportionally bigger target.
        var aimRadius: Float { self == .keyboard ? 4.5 : 2.4 }
    }

    let kind: Kind
    let entity: Entity
    let homePosition: SIMD3<Float>
    let homeOrientation: simd_quatf
    /// Footprint used for collision and placement — defaults to the kind's
    /// size, but books supply their own since every book is a different size.
    let colliderSize: SIMD3<Float>
    var collider: BoxCollider?
    /// True while in the player's hands or consumed as a weapon part.
    var heldOrConsumed = false

    init(kind: Kind, entity: Entity, position: SIMD3<Float>, colliderSize: SIMD3<Float>? = nil) {
        self.kind = kind
        self.entity = entity
        self.homePosition = position
        self.homeOrientation = entity.orientation
        let size = colliderSize ?? kind.colliderSize
        self.colliderSize = size
        self.collider = BoxCollider(center: position + SIMD3<Float>(0, size.y / 2, 0), size: size)
    }
}

/// Everything the engine needs to reference after the scene is built.
struct SceneRefs {
    let root: Entity
    /// Parent for everything spawned at runtime (enemies, projectiles, conversion FX).
    let dynamicRoot: Entity
    let player: Entity
    let pitch: Entity
    let camera: PerspectiveCamera
    let rapier: Entity
    let slingshot: Entity
    let dualSticks: Entity
    let swatter: Entity
    let electricSwatter: Entity
    /// Handheld models for the crafted/fused weapons (crossbow, spray can,
    /// needle blaster, storm sticks), keyed by weapon type.
    let extraWeapons: [WeaponType: Entity]
    /// Attachment point in front of the camera for carried objects.
    let carryMount: Entity
    let pickups: [PickupObject]
    let beaconOrb: ModelEntity
    let lampHead: Entity
    let lampBulb: ModelEntity
    /// Root entities of the three convertibles, so the engine can ghost the
    /// original object (make it translucent) once it's been repurposed.
    let mugEntity: Entity
    let lampEntity: Entity
    let cableEntity: Entity
    let colliders: [BoxCollider]
    let spawnPoints: [SIMD3<Float>]
    let interactables: [Interactable]
    let beaconPos: SIMD3<Float>
    let mugPos: SIMD3<Float>
    let cableA: SIMD3<Float>
    let cableB: SIMD3<Float>
}

enum DeskScene {

    /// Per-level arena description. All builders read from `layout`, so a new
    /// level is just a new set of positions.
    struct Layout {
        var halfX: Float
        var halfZ: Float
        var playerSpawn: SIMD3<Float>
        var beaconPos: SIMD3<Float>
        var mugPos: SIMD3<Float>
        var lampBasePos: SIMD3<Float>
        var lampHeadPos: SIMD3<Float>
        var staplerPos: SIMD3<Float>
        var tapePos: SIMD3<Float>
        var cablePoints: [SIMD3<Float>]
        var hasKeyboard: Bool
        var keyboardCenter: SIMD3<Float>
        /// (position, size, yaw) per book.
        var books: [(SIMD3<Float>, SIMD3<Float>, Float)]
        var pickupSpots: [(PickupObject.Kind, SIMD3<Float>)]
        /// Generic scanned-furniture blocks: (center-bottom position, size).
        var extraBlocks: [(SIMD3<Float>, SIMD3<Float>)] = []

        var cableA: SIMD3<Float> { cablePoints.first ?? .zero }
        var cableB: SIMD3<Float> { cablePoints.last ?? .zero }

        /// Converts a saved room scan into a playable arena: the largest
        /// horizontal surface becomes the battlefield, other surfaces become
        /// terrain blocks, and the convertible props are placed at sensible
        /// relative spots.
        static func make(scanned room: ScannedRoom) -> Layout {
            let scale: Float = 34   // real meters → arena units at 2-inch-player scale
            let horizontals = room.surfaces.filter { !$0.vertical }
            let floor = horizontals.max { $0.width * $0.length < $1.width * $1.length }
            let halfX = min(max((floor?.width ?? 1.2) * scale / 2, 12), 45)
            let halfZ = min(max((floor?.length ?? 0.7) * scale / 2, 9), 30)
            let floorPos = floor.map { SIMD3<Float>($0.x, $0.y, $0.z) } ?? .zero

            var blocks: [(SIMD3<Float>, SIMD3<Float>)] = []
            for surface in room.surfaces where surface.id != floor?.id {
                let rel = (SIMD3<Float>(surface.x, surface.y, surface.z) - floorPos) * scale
                let px = min(max(rel.x, -halfX + 2), halfX - 2)
                let pz = min(max(rel.z, -halfZ + 2), halfZ - 2)
                if surface.vertical {
                    let height = min(max(surface.length * scale, 4), 22)
                    let width = min(max(surface.width * scale, 3), halfX * 1.2)
                    blocks.append(([px, 0, pz], [width, height, 1.2]))
                } else {
                    // Raised surface (shelf, book, box) → climbable plateau.
                    let height = min(max(rel.y, 1.0), 12)
                    let width = min(max(surface.width * scale, 2.5), 18)
                    let length = min(max(surface.length * scale, 2.5), 14)
                    blocks.append(([px, 0, pz], [width, height, length]))
                }
            }

            let lampBase = SIMD3<Float>(halfX * 0.7, 0, -halfZ * 0.6)
            return Layout(
                halfX: halfX, halfZ: halfZ,
                playerSpawn: [0, 0, halfZ - 3],
                beaconPos: [0, 0, 0],
                mugPos: [halfX * 0.35, 0, halfZ * 0.35],
                lampBasePos: lampBase,
                lampHeadPos: lampBase + SIMD3<Float>(-2.5, 10, 1.5),
                staplerPos: [-halfX * 0.55, 0, -halfZ * 0.2],
                tapePos: [halfX * 0.2, 0, -halfZ * 0.55],
                cablePoints: [
                    [-halfX * 0.45, 0, -halfZ + 2],
                    [-halfX * 0.2, 0, -halfZ + 1.6],
                    [halfX * 0.05, 0, -halfZ + 2.2],
                    [halfX * 0.3, 0, -halfZ + 1.8],
                ],
                hasKeyboard: false,
                keyboardCenter: .zero,
                books: [
                    ([-halfX * 0.45, 0.55, halfZ * 0.3], [7.0, 1.1, 4.8], 0.1),
                    ([-halfX * 0.45 + 0.6, 1.65, halfZ * 0.3 + 0.4], [6.4, 1.1, 4.4], -0.08),
                ],
                pickupSpots: [
                    (.pencil, [halfX * 0.55, 0, halfZ * 0.6]),
                    (.pen, [-halfX * 0.6, 0, -halfZ * 0.3]),
                    (.eraser, [halfX * 0.15, 0, halfZ * 0.7]),
                    (.die, [-halfX * 0.2, 0, -halfZ * 0.6]),
                ],
                extraBlocks: blocks)
        }

        static func make(for level: LevelID) -> Layout {
            switch level {
            case .desk:
                return Layout(
                    halfX: 22, halfZ: 12,
                    playerSpawn: [0, 0, 9],
                    beaconPos: [0, 0, 2],
                    mugPos: [8, 0, -4],
                    lampBasePos: [16, 0, -8],
                    lampHeadPos: [13.5, 10, -6.5],
                    staplerPos: [4, 0, -7],
                    tapePos: [-8, 0, 2],
                    cablePoints: [[-2, 0, -9.3], [1, 0, -9.7], [4, 0, -10.0], [7, 0, -9.8], [10, 0, -10.2]],
                    hasKeyboard: true,
                    keyboardCenter: [-6, 0.45, 7],
                    books: [
                        ([-13.0, 0.55, -5.0], [8.5, 1.1, 6.0], 0.10),
                        ([-12.2, 1.65, -4.4], [8.0, 1.1, 5.6], -0.08),
                        ([-11.5, 2.75, -3.8], [7.4, 1.1, 5.2], 0.14),
                    ],
                    pickupSpots: [
                        (.pencil, [14, 0, 6]), (.pen, [-16, 0, -2]),
                        (.eraser, [-17, 0, 3]), (.eraser, [5, 0, 8.5]), (.die, [12, 0, 2]),
                    ])
            case .bookshelf:
                return Layout(
                    halfX: 26, halfZ: 7,
                    playerSpawn: [21, 0, 3],
                    beaconPos: [0, 0, 0],
                    mugPos: [-14, 0, 2],
                    lampBasePos: [20, 0, -3.5],
                    lampHeadPos: [17.5, 10, -2],
                    staplerPos: [15, 0, 1.5],
                    tapePos: [-10, 0, 1],
                    cablePoints: [[-22, 0, 4.5], [-18, 0, 5.0], [-14, 0, 5.2], [-10, 0, 4.8]],
                    hasKeyboard: false,
                    keyboardCenter: .zero,
                    books: [
                        ([-5, 0.55, -3.5], [7.5, 1.1, 5.0], 0.05),
                        ([-4.4, 1.65, -3.2], [7.0, 1.1, 4.6], -0.1),
                        ([7, 0.55, 3.5], [7.5, 1.1, 5.0], -0.06),
                        ([7.6, 1.65, 3.1], [6.8, 1.1, 4.6], 0.1),
                        ([12, 0.55, -3.5], [6.5, 1.1, 4.6], 0.08),
                    ],
                    pickupSpots: [
                        (.pencil, [16, 0, 4]), (.pen, [-19, 0, -2.5]),
                        (.eraser, [2, 0, 4.5]), (.eraser, [-9, 0, -4]), (.die, [11, 0, 0]),
                    ])
            case .nightstand:
                return Layout(
                    halfX: 11, halfZ: 9,
                    playerSpawn: [0, 0, 7],
                    beaconPos: [0, 0, 1.5],
                    mugPos: [6, 0, 4],
                    lampBasePos: [0, 0, -5],
                    lampHeadPos: [-2, 10, -3.5],
                    staplerPos: [-5, 0, -2],
                    tapePos: [5, 0, -4],
                    cablePoints: [[-8, 0, -6], [-4, 0, -6.8], [0, 0, -7.2], [4, 0, -6.8]],
                    hasKeyboard: false,
                    keyboardCenter: .zero,
                    books: [
                        ([-6.5, 0.55, 3], [6.5, 1.1, 4.6], 0.12),
                        ([-6.0, 1.65, 3.4], [6.0, 1.1, 4.2], -0.1),
                    ],
                    pickupSpots: [
                        (.pencil, [7.5, 0, -2]), (.pen, [-8, 0, 0]),
                        (.eraser, [4, 0, 7]), (.die, [8, 0, 6.5]),
                    ])
            }
        }
    }

    /// Active layout — set by build(level:) before any geometry is created.
    static private(set) var layout = Layout.make(for: .desk)

    // Convenience accessors so gameplay code reads naturally.
    static var beaconPos: SIMD3<Float> { layout.beaconPos }
    static var mugPos: SIMD3<Float> { layout.mugPos }
    static var lampBasePos: SIMD3<Float> { layout.lampBasePos }
    static var lampHeadPos: SIMD3<Float> { layout.lampHeadPos }
    static var cableA: SIMD3<Float> { layout.cableA }
    static var cableB: SIMD3<Float> { layout.cableB }
    static var playerSpawn: SIMD3<Float> { layout.playerSpawn }

    // MARK: - Material helpers

    static func matte(_ color: UIColor, roughness: Float = 0.85) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: MaterialScalarParameter(floatLiteral: roughness), isMetallic: false)
    }

    static func metal(_ color: UIColor) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: 0.35, isMetallic: true)
    }

    static func glow(_ color: UIColor) -> UnlitMaterial {
        UnlitMaterial(color: color)
    }

    // MARK: - Primitive helpers

    static func box(_ size: SIMD3<Float>, _ material: RealityKit.Material,
                    at position: SIMD3<Float>, yaw: Float = 0) -> ModelEntity {
        let e = ModelEntity(mesh: .generateBox(width: size.x, height: size.y, depth: size.z),
                            materials: [material])
        e.position = position
        if yaw != 0 { e.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) }
        return e
    }

    static func cylinder(height: Float, radius: Float, _ material: RealityKit.Material,
                         at position: SIMD3<Float>) -> ModelEntity {
        let e = ModelEntity(mesh: .generateCylinder(height: height, radius: radius),
                            materials: [material])
        e.position = position
        return e
    }

    static func sphere(radius: Float, _ material: RealityKit.Material,
                       at position: SIMD3<Float>) -> ModelEntity {
        let e = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        e.position = position
        return e
    }

    // MARK: - Scene assembly

    /// Builds the arena for a level. With `includeEnvironment: false` (AR
    /// tabletop mode) the virtual room, desk slab, and sun lighting are
    /// omitted — the real desk seen through the camera takes their place.
    static func build(level: LevelID = .desk, scanned: ScannedRoom? = nil,
                      includeEnvironment: Bool = true) -> SceneRefs {
        layout = scanned.map { Layout.make(scanned: $0) } ?? Layout.make(for: level)

        let root = Entity()
        let dynamicRoot = Entity()
        root.addChild(dynamicRoot)

        var colliders: [BoxCollider] = []

        if includeEnvironment {
            buildRoomBackdrop(root)
            buildDeskSurface(root)
        } else {
            buildArMat(root)
        }
        // Convertible objects own their colliders, so the engine can drop a
        // converted object's footprint along with its model.
        let (mugEntity, mugColliders) = buildMug(root)
        let (lampEntity, lampHead, lampBulb, lampColliders) = buildLamp(root)
        let cableEntity = buildCable(root)
        let (staplerEntity, staplerColliders) = buildStapler(root)
        let (tapeEntity, tapeColliders) = buildTape(root)
        buildExtraBlocks(root, colliders: &colliders)
        let beaconOrb = buildBeacon(root, colliders: &colliders)
        if includeEnvironment {
            buildLighting(root)
        }
        let pickups = buildPickups(root)

        let rig = buildPlayerRig(root)

        // Generous aim spheres — converting should feel easy, not precise.
        let interactables = [
            Interactable(kind: .lamp, title: "Desk Lamp → Heat Turret", cost: Config.lampCost,
                         aimCenter: lampHeadPos, aimRadius: 5,
                         entity: lampEntity, colliders: lampColliders),
            Interactable(kind: .mug, title: "Coffee Mug → Steam Hazard", cost: Config.mugCost,
                         aimCenter: mugPos + SIMD3<Float>(0, 1.8, 0), aimRadius: 4.5,
                         entity: mugEntity, colliders: mugColliders),
            Interactable(kind: .cable, title: "Charging Cable → Shock Tripwire", cost: Config.cableCost,
                         aimCenter: (cableA + cableB) / 2 + SIMD3<Float>(0, 0.4, 0), aimRadius: 5,
                         entity: cableEntity),
            Interactable(kind: .stapler, title: "Stapler → Staple Turret", cost: Config.staplerCost,
                         aimCenter: layout.staplerPos + SIMD3<Float>(0, 1.2, 0), aimRadius: 4.5,
                         entity: staplerEntity, colliders: staplerColliders),
            Interactable(kind: .tape, title: "Tape Dispenser → Glue Trap", cost: Config.tapeCost,
                         aimCenter: layout.tapePos + SIMD3<Float>(0, 1.4, 0), aimRadius: 4.5,
                         entity: tapeEntity, colliders: tapeColliders),
        ]

        // Floating pins that show players what can be converted.
        let markerHeights: [Interactable.Kind: Float] = [.lamp: lampHeadPos.y + 4.2, .mug: 6.0,
                                                         .cable: 3.0, .stapler: 4.5, .tape: 5.0]
        for interactable in interactables {
            let baseY = markerHeights[interactable.kind] ?? 5
            let marker = makeConvertMarker()
            marker.position = SIMD3<Float>(interactable.aimCenter.x, baseY, interactable.aimCenter.z)
            root.addChild(marker)
            interactable.marker = marker
            interactable.markerBaseY = baseY
        }

        // Enemy entry points: corners and mid-edges of the arena.
        let ex = layout.halfX - 1
        let ez = layout.halfZ - 1
        let spawnPoints: [SIMD3<Float>] = [
            [-ex, 0, -ez], [0, 0, -ez], [ex, 0, -ez],
            [-ex, 0, ez], [0, 0, ez], [ex, 0, ez],
            [-ex, 0, 0], [ex, 0, 0],
        ]

        return SceneRefs(root: root, dynamicRoot: dynamicRoot,
                         player: rig.player, pitch: rig.pitch, camera: rig.camera,
                         rapier: rig.rapier, slingshot: rig.slingshot,
                         dualSticks: rig.dualSticks,
                         swatter: rig.swatter, electricSwatter: rig.electricSwatter,
                         extraWeapons: rig.extraWeapons,
                         carryMount: rig.carryMount, pickups: pickups,
                         beaconOrb: beaconOrb, lampHead: lampHead, lampBulb: lampBulb,
                         mugEntity: mugEntity, lampEntity: lampEntity, cableEntity: cableEntity,
                         colliders: colliders, spawnPoints: spawnPoints,
                         interactables: interactables,
                         beaconPos: beaconPos + SIMD3<Float>(0, 1.8, 0),
                         mugPos: mugPos, cableA: cableA, cableB: cableB)
    }

    // MARK: - Environment

    private static func buildRoomBackdrop(_ root: Entity) {
        // The desk floats in a dim bedroom: distant floor and wall slabs give a
        // sense of towering height when the player looks over the desk edge.
        let floorMat = matte(UIColor(red: 0.16, green: 0.13, blue: 0.12, alpha: 1))
        let wallMat = matte(UIColor(red: 0.13, green: 0.14, blue: 0.19, alpha: 1))
        root.addChild(box([400, 1, 400], floorMat, at: [0, -26, 0]))
        root.addChild(box([400, 200, 1], wallMat, at: [0, 60, -90]))
        root.addChild(box([400, 200, 1], wallMat, at: [0, 60, 110]))
        root.addChild(box([1, 200, 400], wallMat, at: [-110, 60, 0]))
        root.addChild(box([1, 200, 400], wallMat, at: [110, 60, 0]))
        root.addChild(box([400, 1, 400], wallMat, at: [0, 140, 0]))
    }

    /// Thin translucent play mat that marks the arena bounds on the real desk.
    private static func buildArMat(_ root: Entity) {
        var mat = UnlitMaterial(color: UIColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.25))
        let slab = ModelEntity(mesh: .generateBox(width: layout.halfX * 2, height: 0.06,
                                                  depth: layout.halfZ * 2),
                               materials: [mat])
        slab.position = [0, -0.03, 0]
        root.addChild(slab)
    }

    private static func buildDeskSurface(_ root: Entity) {
        let wood = matte(UIColor(red: 0.45, green: 0.31, blue: 0.19, alpha: 1), roughness: 0.7)
        let legMat = matte(UIColor(red: 0.32, green: 0.22, blue: 0.14, alpha: 1))
        // Desk top surface sits at y = 0.
        root.addChild(box([layout.halfX * 2, 2, layout.halfZ * 2], wood, at: [0, -1, 0]))
        for sx: Float in [-1, 1] {
            for sz: Float in [-1, 1] {
                root.addChild(box([2.5, 24, 2.5], legMat,
                                  at: [sx * (layout.halfX - 2), -14, sz * (layout.halfZ - 2)]))
            }
        }
    }

    /// Keyboard model with its origin at the bottom-center, so it can be
    /// picked up, carried, and dropped (or hurled off the desk) like the
    /// other pickups. The keycaps stay low enough to walk across.
    private static func makeKeyboardModel() -> Entity {
        let parent = Entity()
        let baseSize = SIMD3<Float>(15.6, 0.9, 5.2)
        parent.addChild(box(baseSize, matte(UIColor(white: 0.22, alpha: 1), roughness: 0.6),
                            at: [0, 0.45, 0]))
        let capMat = matte(UIColor(white: 0.35, alpha: 1), roughness: 0.5)
        for row in 0..<4 {
            for col in 0..<10 {
                let x = -6.3 + Float(col) * 1.4
                let z = -1.65 + Float(row) * 1.1
                parent.addChild(box([1.1, 0.35, 0.85], capMat, at: [x, 1.05, z]))
            }
        }
        return parent
    }

    private static func buildMug(_ root: Entity) -> (Entity, [BoxCollider]) {
        let mugRoot = Entity()
        let ceramic = matte(UIColor(red: 0.85, green: 0.3, blue: 0.25, alpha: 1), roughness: 0.4)
        mugRoot.addChild(cylinder(height: 3.3, radius: 1.4, ceramic, at: mugPos + SIMD3<Float>(0, 1.65, 0)))
        // Coffee surface
        mugRoot.addChild(cylinder(height: 0.08, radius: 1.25,
                               matte(UIColor(red: 0.24, green: 0.15, blue: 0.08, alpha: 1), roughness: 0.3),
                               at: mugPos + SIMD3<Float>(0, 3.32, 0)))
        // Handle built from three small boxes forming a C on the +x side.
        let handleParent = Entity()
        handleParent.position = mugPos + SIMD3<Float>(1.75, 1.65, 0)
        handleParent.addChild(box([0.9, 0.3, 0.3], ceramic, at: [0.15, 0.8, 0]))
        handleParent.addChild(box([0.9, 0.3, 0.3], ceramic, at: [0.15, -0.8, 0]))
        handleParent.addChild(box([0.3, 1.9, 0.3], ceramic, at: [0.55, 0, 0]))
        mugRoot.addChild(handleParent)
        root.addChild(mugRoot)

        return (mugRoot, [BoxCollider(center: mugPos + SIMD3<Float>(0, 1.65, 0), size: [3.0, 3.3, 3.0])])
    }

    /// Shared book palette, used by the carriable book pickups.
    static let bookPalette: [UIColor] = [
        UIColor(red: 0.2, green: 0.35, blue: 0.55, alpha: 1),
        UIColor(red: 0.5, green: 0.2, blue: 0.2, alpha: 1),
        UIColor(red: 0.22, green: 0.42, blue: 0.25, alpha: 1),
        UIColor(red: 0.5, green: 0.4, blue: 0.2, alpha: 1),
        UIColor(red: 0.35, green: 0.25, blue: 0.45, alpha: 1),
    ]

    /// A single book model with its origin at the bottom-center so it drops
    /// onto surfaces cleanly like the other pickups.
    private static func makeBookModel(size: SIMD3<Float>, color: UIColor) -> Entity {
        let parent = Entity()
        let body = box(size, matte(color, roughness: 0.75), at: [0, size.y / 2, 0])
        // Pages: a slightly inset white band.
        body.addChild(box([size.x * 0.96, size.y * 0.7, size.z * 0.98],
                          matte(UIColor(white: 0.9, alpha: 1), roughness: 0.9),
                          at: [0.1, 0, 0]))
        parent.addChild(body)
        return parent
    }

    private static func buildLamp(_ root: Entity) -> (Entity, Entity, ModelEntity, [BoxCollider]) {
        let lampRoot = Entity()
        var colliders: [BoxCollider] = []
        let bodyMat = metal(UIColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 1))
        // Base (walkable low disc) and pole (solid wall).
        lampRoot.addChild(cylinder(height: 0.5, radius: 2.6, bodyMat, at: lampBasePos + SIMD3<Float>(0, 0.25, 0)))
        colliders.append(BoxCollider(center: lampBasePos + SIMD3<Float>(0, 0.25, 0), size: [4.4, 0.5, 4.4]))
        lampRoot.addChild(cylinder(height: 9, radius: 0.35, bodyMat, at: lampBasePos + SIMD3<Float>(0, 5.0, 0)))
        colliders.append(BoxCollider(center: lampBasePos + SIMD3<Float>(0, 4.75, 0), size: [0.9, 9, 0.9]))

        // Angled arm from pole top toward the head.
        let poleTop = lampBasePos + SIMD3<Float>(0, 9.5, 0)
        let armVec = lampHeadPos - poleTop
        let armLen = simd_length(armVec)
        let arm = ModelEntity(mesh: .generateCylinder(height: armLen, radius: 0.25), materials: [bodyMat])
        arm.position = poleTop + armVec / 2
        arm.orientation = simd_quatf(from: [0, 1, 0], to: armVec / armLen)
        lampRoot.addChild(arm)

        // Shade (cone, opening downward) with the bulb underneath.
        let head = Entity()
        head.position = lampHeadPos
        let shade = ModelEntity(mesh: .generateCone(height: 2.6, radius: 2.0), materials: [bodyMat])
        shade.position = [0, 0.4, 0]
        head.addChild(shade)
        let bulb = sphere(radius: 0.7, matte(UIColor(white: 0.85, alpha: 1), roughness: 0.3), at: [0, -0.7, 0])
        head.addChild(bulb)
        lampRoot.addChild(head)
        root.addChild(lampRoot)
        return (lampRoot, head, bulb, colliders)
    }

    /// Office stapler: chunky base, metal anvil, and a sprung top arm.
    /// Convertible into a staple turret.
    private static func buildStapler(_ root: Entity) -> (Entity, [BoxCollider]) {
        let staplerRoot = Entity()
        let pos = layout.staplerPos
        let dark = matte(UIColor(white: 0.18, alpha: 1), roughness: 0.5)
        let red = matte(UIColor(red: 0.75, green: 0.15, blue: 0.15, alpha: 1), roughness: 0.4)
        staplerRoot.addChild(box([4.4, 0.5, 1.5], dark, at: pos + SIMD3<Float>(0, 0.25, 0)))
        staplerRoot.addChild(box([4.0, 0.3, 1.1], metal(UIColor(white: 0.7, alpha: 1)),
                                 at: pos + SIMD3<Float>(0, 0.65, 0)))
        // Top arm hinged at the back, mouth raised.
        let arm = box([4.4, 0.6, 1.3], red, at: pos + SIMD3<Float>(-0.1, 1.45, 0))
        arm.orientation = simd_quatf(angle: -0.14, axis: [0, 0, 1])
        staplerRoot.addChild(arm)
        root.addChild(staplerRoot)
        return (staplerRoot, [BoxCollider(center: pos + SIMD3<Float>(0, 0.95, 0), size: [4.6, 1.9, 1.7])])
    }

    /// Tape dispenser: weighted body with a big tape roll on a spindle.
    /// Convertible into a sticky glue trap.
    private static func buildTape(_ root: Entity) -> (Entity, [BoxCollider]) {
        let tapeRoot = Entity()
        let pos = layout.tapePos
        let shell = matte(UIColor(red: 0.2, green: 0.22, blue: 0.28, alpha: 1), roughness: 0.5)
        tapeRoot.addChild(box([3.0, 0.9, 1.3], shell, at: pos + SIMD3<Float>(0, 0.45, 0)))
        // Tape roll and hub, axis sideways.
        let roll = ModelEntity(mesh: .generateCylinder(height: 0.6, radius: 1.1),
                               materials: [matte(UIColor(white: 0.9, alpha: 1), roughness: 0.3)])
        roll.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        roll.position = pos + SIMD3<Float>(-0.4, 1.7, 0)
        tapeRoot.addChild(roll)
        let hub = ModelEntity(mesh: .generateCylinder(height: 0.62, radius: 0.45), materials: [shell])
        hub.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        hub.position = roll.position
        tapeRoot.addChild(hub)
        // Serrated cutting blade at the nose.
        tapeRoot.addChild(box([0.5, 0.25, 1.0], metal(UIColor.lightGray),
                              at: pos + SIMD3<Float>(1.4, 0.95, 0)))
        root.addChild(tapeRoot)
        return (tapeRoot, [BoxCollider(center: pos + SIMD3<Float>(0, 1.2, 0), size: [3.2, 2.6, 1.5])])
    }

    /// Scanned-furniture stand-ins: plain slabs that read as "your stuff".
    private static func buildExtraBlocks(_ root: Entity, colliders: inout [BoxCollider]) {
        let mat = matte(UIColor(red: 0.45, green: 0.45, blue: 0.5, alpha: 1), roughness: 0.8)
        for (pos, size) in layout.extraBlocks {
            let center = pos + SIMD3<Float>(0, size.y / 2, 0)
            root.addChild(box(size, mat, at: center))
            colliders.append(BoxCollider(center: center, size: size))
        }
    }

    private static func buildCable(_ root: Entity) -> Entity {
        let cableRoot = Entity()
        // A charging cable snaking along one edge of the arena.
        let rubber = matte(UIColor(white: 0.92, alpha: 1), roughness: 0.6)
        let pts = layout.cablePoints
        for i in 0..<(pts.count - 1) {
            let a = pts[i] + SIMD3<Float>(0, 0.22, 0)
            let b = pts[i + 1] + SIMD3<Float>(0, 0.22, 0)
            let d = b - a
            let len = simd_length(d)
            let seg = ModelEntity(mesh: .generateCylinder(height: len, radius: 0.22), materials: [rubber])
            seg.position = (a + b) / 2
            seg.orientation = simd_quatf(from: [0, 1, 0], to: d / len)
            cableRoot.addChild(seg)
        }
        // Connector plug at one end.
        cableRoot.addChild(box([1.0, 0.5, 0.6], matte(UIColor(white: 0.8, alpha: 1), roughness: 0.4),
                          at: cableB + SIMD3<Float>(0.6, 0.25, -0.1)))
        root.addChild(cableRoot)
        return cableRoot
    }

    /// Loose desk objects the player can pick up, carry, and repurpose.
    private static func buildPickups(_ root: Entity) -> [PickupObject] {
        var pickups: [PickupObject] = []

        func register(_ kind: PickupObject.Kind, _ entity: Entity, at position: SIMD3<Float>) {
            entity.position = position
            root.addChild(entity)
            pickups.append(PickupObject(kind: kind, entity: entity, position: position))
        }

        for (kind, spot) in layout.pickupSpots {
            let model: Entity
            switch kind {
            case .pencil: model = makePencilModel()
            case .pen: model = makePenModel()
            case .eraser: model = makeEraserModel()
            case .die: model = makeDieModel()
            case .book, .keyboard: continue   // books come from layout.books; the keyboard from hasKeyboard
            }
            register(kind, model, at: spot)
        }

        // The keyboard is carriable too — heavy cover you can reposition or
        // shove right off the desk edge.
        if layout.hasKeyboard {
            let center = layout.keyboardCenter
            register(.keyboard, makeKeyboardModel(), at: [center.x, 0, center.z])
        }

        // Books are carriable too: stacked staircases you can pick up, move,
        // and restack as cover. Each keeps its own footprint for collision.
        for (index, book) in layout.books.enumerated() {
            let (center, size, yawAngle) = book
            let color = bookPalette[index % bookPalette.count]
            let model = makeBookModel(size: size, color: color)
            let base = SIMD3<Float>(center.x, center.y - size.y / 2, center.z)
            model.position = base
            model.orientation = simd_quatf(angle: yawAngle, axis: [0, 1, 0])
            root.addChild(model)
            pickups.append(PickupObject(kind: .book, entity: model, position: base, colliderSize: size))
        }
        return pickups
    }

    /// Pencil lying flat along the X axis; entity origin at bottom-center.
    private static func makePencilModel() -> Entity {
        let parent = Entity()
        let body = ModelEntity(mesh: .generateCylinder(height: 10, radius: 0.3),
                               materials: [matte(UIColor(red: 0.95, green: 0.72, blue: 0.2, alpha: 1))])
        body.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        body.position = [0, 0.3, 0]
        parent.addChild(body)
        let tip = ModelEntity(mesh: .generateCone(height: 0.9, radius: 0.3),
                              materials: [matte(UIColor(red: 0.85, green: 0.62, blue: 0.4, alpha: 1))])
        tip.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        tip.position = [-5.45, 0.3, 0]
        parent.addChild(tip)
        return parent
    }

    private static func makePenModel() -> Entity {
        let parent = Entity()
        let body = ModelEntity(mesh: .generateCylinder(height: 9, radius: 0.28),
                               materials: [matte(UIColor(red: 0.15, green: 0.3, blue: 0.75, alpha: 1), roughness: 0.4)])
        body.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        body.position = [0, 0.28, 0]
        parent.addChild(body)
        let clip = box([1.6, 0.12, 0.25], metal(UIColor.lightGray), at: [2.6, 0.62, 0])
        parent.addChild(clip)
        return parent
    }

    private static func makeEraserModel() -> Entity {
        let parent = Entity()
        let body = box([2.6, 1.7, 1.6], matte(UIColor(red: 0.92, green: 0.5, blue: 0.56, alpha: 1), roughness: 0.95),
                       at: [0, 0.85, 0])
        parent.addChild(body)
        let sleeve = box([1.3, 1.74, 1.64], matte(UIColor(red: 0.25, green: 0.45, blue: 0.6, alpha: 1), roughness: 0.7),
                         at: [0.6, 0.85, 0])
        parent.addChild(sleeve)
        return parent
    }

    private static func makeDieModel() -> Entity {
        let parent = Entity()
        let body = ModelEntity(mesh: .generateBox(size: [1.2, 1.2, 1.2], cornerRadius: 0.15),
                               materials: [matte(UIColor(white: 0.95, alpha: 1), roughness: 0.4)])
        body.position = [0, 0.6, 0]
        parent.addChild(body)
        let pip = matte(UIColor(white: 0.1, alpha: 1))
        parent.addChild(sphere(radius: 0.1, pip, at: [0, 1.22, 0]))
        for sx: Float in [-0.3, 0.3] {
            for sz: Float in [-0.3, 0.3] {
                parent.addChild(sphere(radius: 0.1, pip, at: [sx, 0.6, -0.62 + (sz > 0 ? 1.24 : 0)]))
            }
        }
        return parent
    }

    private static func buildBeacon(_ root: Entity, colliders: inout [BoxCollider]) -> ModelEntity {
        let base = cylinder(height: 0.4, radius: 1.2, metal(UIColor(white: 0.6, alpha: 1)),
                            at: beaconPos + SIMD3<Float>(0, 0.2, 0))
        root.addChild(base)
        colliders.append(BoxCollider(center: beaconPos + SIMD3<Float>(0, 0.2, 0), size: [2.2, 0.4, 2.2]))
        let post = cylinder(height: 1.4, radius: 0.18, metal(UIColor(white: 0.5, alpha: 1)),
                            at: beaconPos + SIMD3<Float>(0, 1.1, 0))
        root.addChild(post)
        let orb = sphere(radius: 0.8, glow(UIColor.cyan), at: beaconPos + SIMD3<Float>(0, 2.2, 0))
        root.addChild(orb)
        // A faint glow light so the beacon reads as the objective.
        let orbLight = Entity()
        orbLight.position = beaconPos + SIMD3<Float>(0, 2.2, 0)
        orbLight.components.set(PointLightComponent(color: .cyan, intensity: 3000, attenuationRadius: 12))
        root.addChild(orbLight)
        return orb
    }

    private static func buildLighting(_ root: Entity) {
        let sun = Entity()
        sun.components.set(DirectionalLightComponent(color: UIColor(red: 1, green: 0.95, blue: 0.85, alpha: 1),
                                                     intensity: 3500))
        sun.look(at: [0, 0, 0], from: [30, 50, 25], relativeTo: nil)
        root.addChild(sun)

        let fill = Entity()
        fill.position = [0, 30, 10]
        fill.components.set(PointLightComponent(color: UIColor(red: 0.8, green: 0.85, blue: 1, alpha: 1),
                                                intensity: 60000, attenuationRadius: 150))
        root.addChild(fill)
    }

    // MARK: - Player rig and handheld weapons

    struct PlayerRig {
        let player: Entity
        let pitch: Entity
        let camera: PerspectiveCamera
        let rapier: Entity
        let slingshot: Entity
        let dualSticks: Entity
        let swatter: Entity
        let electricSwatter: Entity
        let extraWeapons: [WeaponType: Entity]
        let carryMount: Entity
    }

    private static func buildPlayerRig(_ root: Entity) -> PlayerRig {
        let player = Entity()
        player.position = playerSpawn
        root.addChild(player)

        let pitchNode = Entity()
        pitchNode.position = [0, Config.eyeHeight, 0]
        player.addChild(pitchNode)

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 75
        pitchNode.addChild(camera)

        let rapier = buildRapier()
        pitchNode.addChild(rapier)
        let slingshot = buildSlingshot()
        slingshot.isEnabled = false
        pitchNode.addChild(slingshot)
        let dualSticks = buildDualSticks()
        dualSticks.isEnabled = false
        pitchNode.addChild(dualSticks)
        let swatter = buildSwatter(electric: false)
        swatter.isEnabled = false
        pitchNode.addChild(swatter)
        let electricSwatter = buildSwatter(electric: true)
        electricSwatter.isEnabled = false
        pitchNode.addChild(electricSwatter)

        let extraWeapons: [WeaponType: Entity] = [
            .crossbow: buildCrossbow(),
            .sprayGun: buildSprayCan(),
            .needleBlaster: buildNeedleBlaster(),
            .stormSticks: buildStormSticks(),
            .needleBallista: buildNeedleBallista(),
        ]
        for (_, weapon) in extraWeapons {
            weapon.isEnabled = false
            pitchNode.addChild(weapon)
        }

        let carryMount = Entity()
        carryMount.position = [0, -0.55, -1.6]
        carryMount.scale = SIMD3<Float>(repeating: 0.35)
        pitchNode.addChild(carryMount)

        return PlayerRig(player: player, pitch: pitchNode, camera: camera,
                         rapier: rapier, slingshot: slingshot, dualSticks: dualSticks,
                         swatter: swatter, electricSwatter: electricSwatter,
                         extraWeapons: extraWeapons,
                         carryMount: carryMount)
    }

    /// Fly swatter: wire handle and a flat mesh head. The electric variant
    /// glows yellow at the edges.
    private static func buildSwatter(electric: Bool) -> Entity {
        let parent = Entity()
        parent.position = [0.4, -0.35, -0.5]
        let handleMat = electric ? metal(UIColor(red: 0.9, green: 0.75, blue: 0.2, alpha: 1))
                                 : metal(UIColor(white: 0.6, alpha: 1))
        let handle = ModelEntity(mesh: .generateCylinder(height: 1.1, radius: 0.05), materials: [handleMat])
        handle.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        handle.position = [0, 0, -0.55]
        parent.addChild(handle)
        let headMat = electric ? matte(UIColor(red: 0.95, green: 0.85, blue: 0.3, alpha: 1), roughness: 0.4)
                               : matte(UIColor(red: 0.85, green: 0.3, blue: 0.3, alpha: 1), roughness: 0.6)
        let head = box([0.9, 0.08, 1.1], headMat, at: [0, 0, -1.7])
        parent.addChild(head)
        if electric {
            let rim = box([1.0, 0.04, 1.2], glow(UIColor.yellow), at: [0, -0.03, -1.7])
            parent.addChild(rim)
        }
        return parent
    }

    // MARK: - Crafting world objects

    static func materialColor(_ kind: MaterialKind) -> UIColor {
        switch kind {
        case .metal: return UIColor(white: 0.8, alpha: 1)
        case .rubber: return UIColor(red: 0.8, green: 0.55, blue: 0.25, alpha: 1)
        case .fluff: return UIColor(white: 0.97, alpha: 1)
        case .battery: return UIColor(red: 0.4, green: 0.9, blue: 0.4, alpha: 1)
        case .droplet: return UIColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 1)
        case .match: return UIColor(red: 1.0, green: 0.45, blue: 0.2, alpha: 1)
        }
    }

    /// Collectible crafting token shaped like the real item it represents,
    /// wrapped in a soft tinted halo so it still reads as loot.
    static func makeMaterialOrb(_ kind: MaterialKind) -> Entity {
        let parent = Entity()
        switch kind {
        case .metal:
            // Staple shavings: a few crossed metal slivers.
            let silver = metal(UIColor(white: 0.8, alpha: 1))
            parent.addChild(box([0.65, 0.07, 0.11], silver, at: [-0.1, 0.3, 0.05], yaw: 0.4))
            parent.addChild(box([0.6, 0.07, 0.11], silver, at: [0.1, 0.4, -0.04], yaw: -0.7))
            parent.addChild(box([0.5, 0.07, 0.11], silver, at: [0, 0.5, 0.06], yaw: 1.2))
        case .rubber:
            // Rubber band offcut: a broken loop of short arcs.
            let band = matte(UIColor(red: 0.8, green: 0.55, blue: 0.25, alpha: 1), roughness: 0.9)
            for i in 0..<5 {
                let angle = Float(i) * 0.95
                parent.addChild(box([0.34, 0.1, 0.1], band,
                                    at: [cosf(angle) * 0.3, 0.3, sinf(angle) * 0.3], yaw: -angle))
            }
        case .fluff:
            // Dust-bunny cotton: a puffy cluster of white spheres.
            let cotton = matte(UIColor(white: 0.97, alpha: 1), roughness: 1.0)
            parent.addChild(sphere(radius: 0.28, cotton, at: [0, 0.32, 0]))
            parent.addChild(sphere(radius: 0.19, cotton, at: [0.22, 0.44, 0.08]))
            parent.addChild(sphere(radius: 0.17, cotton, at: [-0.2, 0.42, -0.1]))
            parent.addChild(sphere(radius: 0.14, cotton, at: [0.02, 0.56, -0.16]))
        case .battery:
            // Button cell: a flat silver coin with a + mark on top.
            parent.addChild(cylinder(height: 0.24, radius: 0.34, metal(UIColor(white: 0.78, alpha: 1)),
                                     at: [0, 0.32, 0]))
            let plus = matte(UIColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1), roughness: 0.4)
            parent.addChild(box([0.32, 0.05, 0.09], plus, at: [0, 0.46, 0]))
            parent.addChild(box([0.09, 0.05, 0.32], plus, at: [0, 0.46, 0]))
        case .droplet:
            // Water bead: a shiny blue drop tapering to a point.
            let water = SimpleMaterial(color: UIColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 1),
                                       roughness: 0.1, isMetallic: false)
            parent.addChild(sphere(radius: 0.3, water, at: [0, 0.34, 0]))
            let tip = ModelEntity(mesh: .generateCone(height: 0.35, radius: 0.18), materials: [water])
            tip.position = [0, 0.72, 0]
            parent.addChild(tip)
        case .match:
            // Match: wooden stick with a red head, leaning upright.
            let stick = ModelEntity(mesh: .generateCylinder(height: 0.85, radius: 0.07),
                                    materials: [matte(UIColor(red: 0.85, green: 0.72, blue: 0.5, alpha: 1))])
            stick.position = [0, 0.45, 0]
            stick.orientation = simd_quatf(angle: 0.25, axis: [0, 0, 1])
            parent.addChild(stick)
            parent.addChild(sphere(radius: 0.14, glow(UIColor(red: 0.9, green: 0.25, blue: 0.2, alpha: 1)),
                                   at: [-0.1, 0.88, 0]))
        }
        // Tinted halo so tokens pop against the desk from across the arena.
        var haloMat = UnlitMaterial(color: materialColor(kind))
        haloMat.blending = .transparent(opacity: .init(floatLiteral: 0.3))
        let halo = ModelEntity(mesh: .generateSphere(radius: 0.55), materials: [haloMat])
        halo.position = [0, 0.45, 0]
        parent.addChild(halo)
        return parent
    }

    /// Fake beacon decoy: a cheap knock-off of the real thing in orange.
    static func makeDecoy() -> Entity {
        let parent = Entity()
        let base = cylinder(height: 0.3, radius: 0.9, metal(UIColor(white: 0.5, alpha: 1)), at: [0, 0.15, 0])
        parent.addChild(base)
        let orb = sphere(radius: 0.65, glow(UIColor.orange), at: [0, 1.4, 0])
        parent.addChild(orb)
        return parent
    }

    /// Poison trap: a sickly green puddle disc.
    static func makeTrapDisc() -> Entity {
        let parent = Entity()
        var mat = UnlitMaterial(color: UIColor(red: 0.4, green: 0.9, blue: 0.2, alpha: 1))
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.35))
        let disc = ModelEntity(mesh: .generateCylinder(height: 0.08, radius: 4), materials: [mat])
        disc.position = [0, 0.06, 0]
        parent.addChild(disc)
        let core = sphere(radius: 0.3, glow(UIColor.green), at: [0, 0.3, 0])
        parent.addChild(core)
        return parent
    }

    /// Short-lived spray cone flash for bug/water spray.
    static func makeSprayCone(color: UIColor) -> ModelEntity {
        var mat = UnlitMaterial(color: color)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.4))
        return ModelEntity(mesh: .generateCone(height: 1, radius: 0.45), materials: [mat])
    }

    /// Giant shoe sole slamming down for The Shoe.
    static func makeShoeStomp() -> ModelEntity {
        ModelEntity(mesh: .generateBox(width: 7, height: 2.5, depth: 14, cornerRadius: 1.2),
                    materials: [matte(UIColor(red: 0.35, green: 0.22, blue: 0.12, alpha: 1), roughness: 0.7)])
    }

    /// Dual-wielded pen (left) and pencil (right), held like daggers.
    private static func buildDualSticks() -> Entity {
        let parent = Entity()
        parent.position = [0, -0.35, -0.5]
        let pencilMat = matte(UIColor(red: 0.95, green: 0.72, blue: 0.2, alpha: 1))
        let penMat = matte(UIColor(red: 0.15, green: 0.3, blue: 0.75, alpha: 1), roughness: 0.4)
        for (side, mat) in [(Float(-0.4), penMat), (Float(0.4), pencilMat)] {
            let blade = ModelEntity(mesh: .generateCylinder(height: 1.3, radius: 0.05), materials: [mat])
            blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            blade.position = [side, 0, -0.6]
            parent.addChild(blade)
            let tip = ModelEntity(mesh: .generateCone(height: 0.16, radius: 0.05), materials: [mat])
            tip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            tip.position = [side, 0, -1.3]
            parent.addChild(tip)
        }
        return parent
    }

    private static func buildRapier() -> Entity {
        let parent = Entity()
        parent.position = [0.38, -0.35, -0.55]
        let woodMat = matte(UIColor(red: 0.85, green: 0.72, blue: 0.5, alpha: 1), roughness: 0.5)
        let blade = ModelEntity(mesh: .generateCylinder(height: 1.5, radius: 0.045), materials: [woodMat])
        blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        blade.position = [0, 0, -0.75]
        parent.addChild(blade)
        let tip = ModelEntity(mesh: .generateCone(height: 0.18, radius: 0.045), materials: [woodMat])
        tip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        tip.position = [0, 0, -1.55]
        parent.addChild(tip)
        // Guard: a bent paperclip loop, abstracted as a small metal sphere.
        parent.addChild(sphere(radius: 0.09, metal(UIColor.lightGray), at: [0, 0, 0.02]))
        let grip = ModelEntity(mesh: .generateCylinder(height: 0.28, radius: 0.06),
                               materials: [matte(UIColor(red: 0.3, green: 0.2, blue: 0.15, alpha: 1))])
        grip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        grip.position = [0, 0, 0.17]
        parent.addChild(grip)
        return parent
    }

    private static func buildSlingshot() -> Entity {
        let parent = Entity()
        parent.position = [0.35, -0.38, -0.6]
        let wood = matte(UIColor(red: 0.6, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.6)
        let handle = ModelEntity(mesh: .generateCylinder(height: 0.45, radius: 0.055), materials: [wood])
        handle.position = [0, -0.12, 0]
        parent.addChild(handle)
        for side: Float in [-1, 1] {
            let prong = ModelEntity(mesh: .generateCylinder(height: 0.38, radius: 0.04), materials: [wood])
            prong.position = [side * 0.12, 0.22, 0]
            prong.orientation = simd_quatf(angle: side * 0.45, axis: [0, 0, 1])
            parent.addChild(prong)
        }
        // Rubber band stretched between the prong tips.
        let band = ModelEntity(mesh: .generateBox(width: 0.42, height: 0.035, depth: 0.035),
                               materials: [matte(UIColor(red: 0.75, green: 0.6, blue: 0.2, alpha: 1), roughness: 0.9)])
        band.position = [0, 0.4, 0]
        parent.addChild(band)
        return parent
    }

    /// Paperclip crossbow: a bent-wire bow mounted across a wooden stock,
    /// loaded with a staple bolt.
    private static func buildCrossbow() -> Entity {
        let parent = Entity()
        parent.position = [0.36, -0.38, -0.6]
        let wood = matte(UIColor(red: 0.6, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.6)
        let wire = metal(UIColor(white: 0.75, alpha: 1))
        let stock = ModelEntity(mesh: .generateBox(width: 0.08, height: 0.08, depth: 1.0), materials: [wood])
        stock.position = [0, 0, -0.4]
        parent.addChild(stock)
        // Bow limbs: two angled wire arms near the muzzle.
        for side: Float in [-1, 1] {
            let limb = ModelEntity(mesh: .generateCylinder(height: 0.55, radius: 0.03), materials: [wire])
            limb.position = [side * 0.22, 0, -0.82]
            limb.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
                * simd_quatf(angle: side * 0.35, axis: [1, 0, 0])
            parent.addChild(limb)
        }
        // Bowstring and the loaded staple bolt.
        let string = ModelEntity(mesh: .generateBox(width: 0.86, height: 0.025, depth: 0.025),
                                 materials: [matte(UIColor(white: 0.9, alpha: 1), roughness: 0.9)])
        string.position = [0, 0, -0.68]
        parent.addChild(string)
        let bolt = ModelEntity(mesh: .generateCylinder(height: 0.7, radius: 0.025), materials: [wire])
        bolt.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        bolt.position = [0, 0.05, -0.75]
        parent.addChild(bolt)
        return parent
    }

    /// Handheld spray can: the all-purpose spray as a wieldable weapon.
    private static func buildSprayCan() -> Entity {
        let parent = Entity()
        parent.position = [0.38, -0.42, -0.55]
        let can = ModelEntity(mesh: .generateCylinder(height: 0.55, radius: 0.14),
                              materials: [matte(UIColor(red: 0.2, green: 0.75, blue: 0.6, alpha: 1), roughness: 0.35)])
        can.position = [0, 0, 0]
        parent.addChild(can)
        let label = ModelEntity(mesh: .generateCylinder(height: 0.26, radius: 0.142),
                                materials: [matte(UIColor(white: 0.95, alpha: 1), roughness: 0.6)])
        parent.addChild(label)
        let nozzle = ModelEntity(mesh: .generateBox(width: 0.08, height: 0.1, depth: 0.14),
                                 materials: [matte(UIColor(white: 0.25, alpha: 1), roughness: 0.5)])
        nozzle.position = [0, 0.33, -0.04]
        parent.addChild(nozzle)
        return parent
    }

    /// Needle blaster: rapier blade fused between slingshot prongs — stabs
    /// up close and launches piercing needles.
    private static func buildNeedleBlaster() -> Entity {
        let parent = Entity()
        parent.position = [0.38, -0.35, -0.55]
        let wood = matte(UIColor(red: 0.6, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.6)
        let needleMat = matte(UIColor(red: 0.85, green: 0.72, blue: 0.5, alpha: 1), roughness: 0.5)
        let handle = ModelEntity(mesh: .generateCylinder(height: 0.4, radius: 0.055), materials: [wood])
        handle.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        handle.position = [0, 0, 0.1]
        parent.addChild(handle)
        for side: Float in [-1, 1] {
            let prong = ModelEntity(mesh: .generateCylinder(height: 0.4, radius: 0.04), materials: [wood])
            prong.position = [side * 0.14, 0, -0.25]
            prong.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
                * simd_quatf(angle: side * 0.3, axis: [0, 0, 1])
            parent.addChild(prong)
        }
        let blade = ModelEntity(mesh: .generateCylinder(height: 1.4, radius: 0.045), materials: [needleMat])
        blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        blade.position = [0, 0, -0.8]
        parent.addChild(blade)
        let tip = ModelEntity(mesh: .generateCone(height: 0.18, radius: 0.045), materials: [needleMat])
        tip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        tip.position = [0, 0, -1.55]
        parent.addChild(tip)
        // Band stretched between the prongs behind the blade.
        let band = ModelEntity(mesh: .generateBox(width: 0.34, height: 0.035, depth: 0.035),
                               materials: [matte(UIColor(red: 0.75, green: 0.6, blue: 0.2, alpha: 1), roughness: 0.9)])
        band.position = [0, 0, -0.1]
        parent.addChild(band)
        return parent
    }

    /// Needle ballista: the crossbow's bent-wire bow mounted around the needle
    /// blaster's long blade — a siege weapon at desk scale.
    private static func buildNeedleBallista() -> Entity {
        let parent = Entity()
        parent.position = [0.36, -0.38, -0.6]
        let wood = matte(UIColor(red: 0.6, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.6)
        let wire = metal(UIColor(white: 0.75, alpha: 1))
        let needleMat = matte(UIColor(red: 0.85, green: 0.72, blue: 0.5, alpha: 1), roughness: 0.5)
        // Heavy stock.
        let stock = ModelEntity(mesh: .generateBox(width: 0.1, height: 0.1, depth: 1.1), materials: [wood])
        stock.position = [0, 0, -0.35]
        parent.addChild(stock)
        // Twin bow limbs near the muzzle, larger than the crossbow's.
        for side: Float in [-1, 1] {
            let limb = ModelEntity(mesh: .generateCylinder(height: 0.7, radius: 0.035), materials: [wire])
            limb.position = [side * 0.26, 0, -0.85]
            limb.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
                * simd_quatf(angle: side * 0.35, axis: [1, 0, 0])
            parent.addChild(limb)
        }
        let string = ModelEntity(mesh: .generateBox(width: 1.0, height: 0.025, depth: 0.025),
                                 materials: [matte(UIColor(white: 0.9, alpha: 1), roughness: 0.9)])
        string.position = [0, 0, -0.68]
        parent.addChild(string)
        // The long needle blade loaded down the middle.
        let blade = ModelEntity(mesh: .generateCylinder(height: 1.5, radius: 0.05), materials: [needleMat])
        blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        blade.position = [0, 0.05, -0.85]
        parent.addChild(blade)
        let tip = ModelEntity(mesh: .generateCone(height: 0.2, radius: 0.05), materials: [needleMat])
        tip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        tip.position = [0, 0.05, -1.65]
        parent.addChild(tip)
        return parent
    }

    /// Storm sticks: the dual pen & pencil crackling with swatter electricity.
    private static func buildStormSticks() -> Entity {
        let parent = Entity()
        parent.position = [0, -0.35, -0.5]
        let pencilMat = matte(UIColor(red: 0.95, green: 0.72, blue: 0.2, alpha: 1))
        let penMat = matte(UIColor(red: 0.15, green: 0.3, blue: 0.75, alpha: 1), roughness: 0.4)
        for (side, mat) in [(Float(-0.4), penMat), (Float(0.4), pencilMat)] {
            let blade = ModelEntity(mesh: .generateCylinder(height: 1.3, radius: 0.05), materials: [mat])
            blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            blade.position = [side, 0, -0.6]
            parent.addChild(blade)
            // Glowing electric tip instead of a plain cone.
            let tip = ModelEntity(mesh: .generateSphere(radius: 0.07), materials: [glow(UIColor.yellow)])
            tip.position = [side, 0, -1.3]
            parent.addChild(tip)
        }
        // Arcing spark between the two tips.
        let arc = ModelEntity(mesh: .generateBox(width: 0.78, height: 0.02, depth: 0.02),
                              materials: [glow(UIColor.cyan)])
        arc.position = [0, 0, -1.3]
        parent.addChild(arc)
        return parent
    }

    // MARK: - Spawnable models

    static func makeEnemy(_ kind: EnemyKind) -> Entity {
        switch kind {
        case .crawler: return makeCrawler()
        case .glider: return makeGlider()
        case .swarmer: return makeSwarmer()
        case .wasp: return makeWasp()
        case .toyCar: return makeToyCar()
        case .queen: return makeQueen()
        case .roach: return makeRoach()
        case .worm: return makeWorm()
        case .spider: return makeSpider()
        case .waspHive: return makeWaspHive()
        case .antNest: return makeAntNest()
        }
    }

    /// Wasp hive boss structure: a papery grey teardrop of stacked bulbs with
    /// a dark entrance hole. Stationary — it pumps out wasps until destroyed.
    private static func makeWaspHive() -> Entity {
        let e = Entity()
        let paper = matte(UIColor(red: 0.72, green: 0.68, blue: 0.6, alpha: 1), roughness: 0.95)
        let band = matte(UIColor(red: 0.6, green: 0.56, blue: 0.48, alpha: 1), roughness: 0.95)
        // Stacked squashed bulbs, widest in the middle.
        let bulbs: [(Float, Float)] = [(0.9, 0.6), (1.3, 1.4), (1.05, 2.3), (0.6, 3.0)]
        for (i, bulb) in bulbs.enumerated() {
            let layer = ModelEntity(mesh: .generateSphere(radius: bulb.0),
                                    materials: [i % 2 == 0 ? paper : band])
            layer.position = [0, bulb.1, 0]
            layer.scale = [1, 0.75, 1]
            e.addChild(layer)
        }
        // Dark entrance hole near the bottom front.
        e.addChild(sphere(radius: 0.34, matte(UIColor(white: 0.05, alpha: 1)), at: [0, 0.75, -0.85]))
        // Angry glow from within.
        e.addChild(sphere(radius: 0.14, glow(UIColor.orange), at: [0, 0.75, -1.0]))
        return e
    }

    /// Ant nest boss structure: a dirt mound with a cratered entrance.
    /// Stationary — it births ants until destroyed.
    private static func makeAntNest() -> Entity {
        let e = Entity()
        let dirt = matte(UIColor(red: 0.42, green: 0.3, blue: 0.18, alpha: 1), roughness: 1.0)
        let darkDirt = matte(UIColor(red: 0.3, green: 0.21, blue: 0.12, alpha: 1), roughness: 1.0)
        let mound = ModelEntity(mesh: .generateCone(height: 2.2, radius: 2.1), materials: [dirt])
        mound.position = [0, 1.1, 0]
        e.addChild(mound)
        // Crater rim and dark entrance at the top.
        e.addChild(cylinder(height: 0.25, radius: 0.55, darkDirt, at: [0, 2.1, 0]))
        e.addChild(cylinder(height: 0.1, radius: 0.4, matte(UIColor(white: 0.05, alpha: 1)),
                            at: [0, 2.24, 0]))
        // Scattered dirt clods around the base.
        for i in 0..<6 {
            let angle = Float(i) / 6 * 2 * .pi
            e.addChild(sphere(radius: 0.22, darkDirt, at: [cosf(angle) * 1.9, 0.15, sinf(angle) * 1.9]))
        }
        return e
    }

    /// Cockroach: a low, glossy brown skitterer with swept-back antennae.
    /// Faces -Z like the ants.
    private static func makeRoach() -> Entity {
        let e = Entity()
        let shell = matte(UIColor(red: 0.45, green: 0.26, blue: 0.1, alpha: 1), roughness: 0.35)
        let dark = matte(UIColor(white: 0.15, alpha: 1), roughness: 0.6)
        // Flat oval body.
        let body = ModelEntity(mesh: .generateSphere(radius: 0.55), materials: [shell])
        body.position = [0, 0.5, 0.1]
        body.scale = [0.85, 0.45, 1.5]
        e.addChild(body)
        let head = sphere(radius: 0.26, dark, at: [0, 0.45, -0.8])
        e.addChild(head)
        // Long antennae swept back over the body.
        for side: Float in [-1, 1] {
            let antenna = ModelEntity(mesh: .generateCylinder(height: 1.1, radius: 0.03), materials: [dark])
            antenna.position = [side * 0.18, 0.75, -0.3]
            antenna.orientation = simd_quatf(angle: side * 0.25, axis: [0, 0, 1])
                * simd_quatf(angle: 1.2, axis: [1, 0, 0])
            e.addChild(antenna)
        }
        // Six short splayed legs.
        for side: Float in [-1, 1] {
            for zOff: Float in [-0.45, 0, 0.45] {
                let leg = ModelEntity(mesh: .generateCylinder(height: 0.6, radius: 0.04), materials: [dark])
                leg.position = [side * 0.5, 0.3, zOff]
                leg.orientation = simd_quatf(angle: side * 1.1, axis: [0, 0, 1])
                e.addChild(leg)
            }
        }
        // Beady glow eyes.
        for side: Float in [-1, 1] {
            e.addChild(sphere(radius: 0.06, glow(UIColor.orange), at: [side * 0.12, 0.52, -1.0]))
        }
        return e
    }

    /// Earthworm: a segmented pink crawler. The engine sinks and squashes it
    /// while burrowed.
    private static func makeWorm() -> Entity {
        let e = Entity()
        let skin = matte(UIColor(red: 0.85, green: 0.55, blue: 0.55, alpha: 1), roughness: 0.7)
        let band = matte(UIColor(red: 0.75, green: 0.42, blue: 0.45, alpha: 1), roughness: 0.7)
        // Segments arching front (-z) to back, head slightly raised.
        for i in 0..<5 {
            let t = Float(i)
            let seg = sphere(radius: 0.32 - t * 0.02, i == 1 ? band : skin,
                             at: [0, 0.38 + sinf(t * 1.4) * 0.08, -0.6 + t * 0.33])
            e.addChild(seg)
        }
        // Dark little eyes on the head segment.
        for side: Float in [-1, 1] {
            e.addChild(sphere(radius: 0.05, matte(UIColor(white: 0.1, alpha: 1)),
                              at: [side * 0.12, 0.5, -0.82]))
        }
        return e
    }

    /// Spider boss: a hulking dark widow with eight arched legs, glowing red
    /// eyes, and fangs. Webs the player to slow them. Faces -Z.
    private static func makeSpider() -> Entity {
        let e = Entity()
        let body = matte(UIColor(red: 0.16, green: 0.12, blue: 0.2, alpha: 1), roughness: 0.45)
        let dark = matte(UIColor(white: 0.1, alpha: 1), roughness: 0.6)
        // Cephalothorax (front) and bulbous abdomen (rear).
        e.addChild(sphere(radius: 0.75, body, at: [0, 1.1, -0.5]))
        let abdomen = ModelEntity(mesh: .generateSphere(radius: 1.1), materials: [body])
        abdomen.position = [0, 1.35, 0.8]
        abdomen.scale = [1, 0.95, 1.15]
        e.addChild(abdomen)
        // Red hourglass mark on the abdomen.
        e.addChild(sphere(radius: 0.22, glow(UIColor.red), at: [0, 1.0, 1.75]))
        // Eight long arched legs, four per side.
        for side: Float in [-1, 1] {
            for (i, zOff) in [-1.0, -0.55, -0.1, 0.4].enumerated() {
                let upper = ModelEntity(mesh: .generateCylinder(height: 1.6, radius: 0.07), materials: [dark])
                upper.position = [side * 1.0, 1.15, Float(zOff)]
                upper.orientation = simd_quatf(angle: side * 1.15, axis: [0, 0, 1])
                    * simd_quatf(angle: Float(i - 2) * 0.22, axis: [1, 0, 0])
                e.addChild(upper)
                let lower = ModelEntity(mesh: .generateCylinder(height: 1.2, radius: 0.055), materials: [dark])
                lower.position = [side * 1.75, 0.55, Float(zOff)]
                lower.orientation = simd_quatf(angle: side * 0.35, axis: [0, 0, 1])
                e.addChild(lower)
            }
        }
        // Clustered glowing eyes and fangs.
        for (x, y) in [(-0.22, 1.3), (0.22, 1.3), (-0.1, 1.42), (0.1, 1.42)] {
            e.addChild(sphere(radius: 0.08, glow(UIColor.red), at: [Float(x), Float(y), -1.15]))
        }
        for side: Float in [-1, 1] {
            let fang = ModelEntity(mesh: .generateCone(height: 0.4, radius: 0.1), materials: [dark])
            fang.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
            fang.position = [side * 0.2, 0.75, -1.1]
            e.addChild(fang)
        }
        return e
    }

    /// Segmented ant body: head (front, -z), thorax, abdomen, six splayed
    /// legs, antennae, and glowing eyes. The model faces -Z to match the
    /// engine's facing math.
    private static func makeAnt(scale s: Float, bodyColor: UIColor, eyeColor: UIColor) -> Entity {
        let e = Entity()
        let shell = matte(bodyColor, roughness: 0.55)
        let dark = matte(UIColor(white: 0.12, alpha: 1), roughness: 0.6)

        // Body segments.
        let head = sphere(radius: 0.42 * s, shell, at: [0, 0.62 * s, -0.78 * s])
        e.addChild(head)
        e.addChild(sphere(radius: 0.36 * s, shell, at: [0, 0.6 * s, -0.1 * s]))      // thorax
        let abdomen = ModelEntity(mesh: .generateSphere(radius: 0.55 * s), materials: [shell])
        abdomen.position = [0, 0.62 * s, 0.75 * s]
        abdomen.scale = [1, 0.9, 1.3]
        e.addChild(abdomen)

        // Six legs splayed from the thorax down to the ground.
        for side: Float in [-1, 1] {
            for (i, zOff) in [-0.45, -0.05, 0.4].enumerated() {
                let leg = ModelEntity(mesh: .generateCylinder(height: 0.95 * s, radius: 0.045 * s),
                                      materials: [dark])
                leg.position = [side * 0.5 * s, 0.38 * s, Float(zOff) * s]
                // Lean out to the side, fanned front-to-back.
                let splay = simd_quatf(angle: side * 1.0, axis: [0, 0, 1])
                let fan = simd_quatf(angle: Float(i - 1) * 0.35, axis: [1, 0, 0])
                leg.orientation = splay * fan
                e.addChild(leg)
            }
        }

        // Antennae.
        for side: Float in [-1, 1] {
            let antenna = ModelEntity(mesh: .generateCylinder(height: 0.55 * s, radius: 0.03 * s),
                                      materials: [dark])
            antenna.position = [side * 0.16 * s, 1.05 * s, -1.0 * s]
            antenna.orientation = simd_quatf(angle: side * 0.5, axis: [0, 0, 1])
                * simd_quatf(angle: -0.6, axis: [1, 0, 0])
            e.addChild(antenna)
        }

        // Mandibles (on named pivots so the engine can animate chewing)
        // and glowing eyes.
        for side: Float in [-1, 1] {
            let pivot = Entity()
            pivot.name = side < 0 ? "mandibleL" : "mandibleR"
            pivot.position = [side * 0.16 * s, 0.45 * s, -1.15 * s]
            let mandible = ModelEntity(mesh: .generateCone(height: 0.28 * s, radius: 0.07 * s),
                                       materials: [dark])
            mandible.orientation = simd_quatf(angle: .pi * 0.6, axis: [1, 0, 0])
            pivot.addChild(mandible)
            e.addChild(pivot)
            e.addChild(sphere(radius: 0.09 * s, glow(eyeColor), at: [side * 0.2 * s, 0.72 * s, -1.08 * s]))
        }
        return e
    }

    private static func makeCrawler() -> Entity {
        // Soldier ant with a wind-up key — a toy ant on the march.
        let ant = makeAnt(scale: 1.0,
                          bodyColor: UIColor(red: 0.55, green: 0.17, blue: 0.1, alpha: 1),
                          eyeColor: UIColor.yellow)
        let keyStem = ModelEntity(mesh: .generateCylinder(height: 0.4, radius: 0.07),
                                  materials: [metal(UIColor.lightGray)])
        keyStem.position = [0, 1.25, 0.75]
        ant.addChild(keyStem)
        ant.addChild(box([0.6, 0.35, 0.06], metal(UIColor.lightGray), at: [0, 1.5, 0.75]))
        return ant
    }

    private static func makeGlider() -> Entity {
        let e = Entity()
        let paper = matte(UIColor(white: 0.95, alpha: 1), roughness: 0.9)
        for side: Float in [-1, 1] {
            let wing = box([1.3, 0.06, 2.2], paper, at: [side * 0.6, 0.15, 0.2])
            wing.orientation = simd_quatf(angle: side * 0.45, axis: [0, 0, 1])
            e.addChild(wing)
        }
        let spine = box([0.12, 0.5, 2.3], paper, at: [0, -0.1, 0.25])
        e.addChild(spine)
        return e
    }

    private static func makeSwarmer() -> Entity {
        // Tiny fast worker ant.
        makeAnt(scale: 0.55,
                bodyColor: UIColor(red: 0.25, green: 0.18, blue: 0.3, alpha: 1),
                eyeColor: UIColor.red)
    }

    /// Toy wasp: striped body, translucent wings, and a stinger. Hunts the
    /// player rather than the beacon. Faces -Z like the ants.
    private static func makeWasp() -> Entity {
        let e = Entity()
        let yellow = matte(UIColor(red: 0.95, green: 0.8, blue: 0.2, alpha: 1), roughness: 0.5)
        let black = matte(UIColor(white: 0.1, alpha: 1), roughness: 0.6)

        let head = sphere(radius: 0.26, black, at: [0, 0.5, -0.55])
        e.addChild(head)
        e.addChild(sphere(radius: 0.3, yellow, at: [0, 0.5, -0.1]))
        // Striped abdomen: alternating yellow/black bands.
        for (i, mat) in [yellow, black, yellow].enumerated() {
            let band = ModelEntity(mesh: .generateSphere(radius: 0.3 - Float(i) * 0.05), materials: [mat])
            band.position = [0, 0.5, 0.3 + Float(i) * 0.22]
            e.addChild(band)
        }
        // Stinger.
        let stinger = ModelEntity(mesh: .generateCone(height: 0.3, radius: 0.08), materials: [black])
        stinger.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        stinger.position = [0, 0.5, 0.95]
        e.addChild(stinger)
        // Translucent wings.
        var wingMat = UnlitMaterial(color: UIColor(white: 0.9, alpha: 1))
        wingMat.blending = .transparent(opacity: .init(floatLiteral: 0.4))
        for side: Float in [-1, 1] {
            let wing = ModelEntity(mesh: .generatePlane(width: 0.7, depth: 0.35), materials: [wingMat])
            wing.position = [side * 0.42, 0.72, 0]
            wing.orientation = simd_quatf(angle: side * 0.35, axis: [0, 0, 1])
            e.addChild(wing)
        }
        // Angry red eyes.
        for side: Float in [-1, 1] {
            e.addChild(sphere(radius: 0.07, glow(UIColor.red), at: [side * 0.13, 0.58, -0.72]))
        }
        return e
    }

    /// Wind-up toy race car: fast, armored, rams the beacon.
    private static func makeToyCar() -> Entity {
        let e = Entity()
        let shell = matte(UIColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1), roughness: 0.3)
        let dark = matte(UIColor(white: 0.12, alpha: 1), roughness: 0.6)
        // Body and cabin, nose toward -Z.
        let body = ModelEntity(mesh: .generateBox(width: 1.1, height: 0.5, depth: 2.0, cornerRadius: 0.18),
                               materials: [shell])
        body.position = [0, 0.45, 0]
        e.addChild(body)
        let cabin = ModelEntity(mesh: .generateBox(width: 0.85, height: 0.4, depth: 0.9, cornerRadius: 0.15),
                                materials: [matte(UIColor(white: 0.85, alpha: 1), roughness: 0.2)])
        cabin.position = [0, 0.85, 0.15]
        e.addChild(cabin)
        // Four wheels.
        for side: Float in [-1, 1] {
            for zOff: Float in [-0.65, 0.65] {
                let wheel = ModelEntity(mesh: .generateCylinder(height: 0.18, radius: 0.3), materials: [dark])
                wheel.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
                wheel.position = [side * 0.62, 0.3, zOff]
                e.addChild(wheel)
            }
        }
        // Wind-up key on the back.
        let keyStem = ModelEntity(mesh: .generateCylinder(height: 0.35, radius: 0.06),
                                  materials: [metal(UIColor.lightGray)])
        keyStem.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        keyStem.position = [0, 0.5, 1.1]
        e.addChild(keyStem)
        e.addChild(box([0.5, 0.3, 0.05], metal(UIColor.lightGray), at: [0, 0.5, 1.3]))
        // Headlight eyes.
        for side: Float in [-1, 1] {
            e.addChild(sphere(radius: 0.09, glow(UIColor.yellow), at: [side * 0.3, 0.5, -1.0]))
        }
        return e
    }

    /// Queen ant: a towering royal with a golden crown. Slow, massive, and
    /// she births swarmers as she marches.
    private static func makeQueen() -> Entity {
        let ant = makeAnt(scale: 1.9,
                          bodyColor: UIColor(red: 0.4, green: 0.12, blue: 0.4, alpha: 1),
                          eyeColor: UIColor.orange)
        // Crown: a gold ring of tiny spikes on the head.
        let gold = metal(UIColor(red: 0.95, green: 0.8, blue: 0.25, alpha: 1))
        let crown = Entity()
        crown.position = [0, 1.55, -1.48]   // atop the head (head sits at 0.62*s, -0.78*s with s=1.9)
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.12, radius: 0.4), materials: [gold])
        crown.addChild(ring)
        for i in 0..<5 {
            let angle = Float(i) / 5 * 2 * .pi
            let spike = ModelEntity(mesh: .generateCone(height: 0.3, radius: 0.08), materials: [gold])
            spike.position = [cosf(angle) * 0.34, 0.2, sinf(angle) * 0.34]
            crown.addChild(spike)
        }
        ant.addChild(crown)
        return ant
    }

    static func makeProjectile() -> Entity {
        ModelEntity(mesh: .generateSphere(radius: 0.22), materials: [metal(UIColor(white: 0.75, alpha: 1))])
    }

    /// Billboard health bar: dark backing plate with a green fill the engine
    /// scales from the left edge. Hidden until the enemy takes damage.
    static func makeHealthBar() -> (Entity, ModelEntity) {
        let parent = Entity()
        let backing = ModelEntity(mesh: .generatePlane(width: 1.3, height: 0.2),
                                  materials: [glow(UIColor(white: 0.08, alpha: 1))])
        parent.addChild(backing)
        let fill = ModelEntity(mesh: .generatePlane(width: 1.26, height: 0.15),
                               materials: [glow(UIColor.green)])
        fill.position = [0, 0, 0.01]
        parent.addChild(fill)
        parent.isEnabled = false
        return (parent, fill)
    }

    /// Floating yellow pin (downward cone + bolt orb) marking a convertible
    /// object. The engine bobs, spins, and scales it.
    static func makeConvertMarker() -> Entity {
        let parent = Entity()
        let pin = ModelEntity(mesh: .generateCone(height: 1.0, radius: 0.5),
                              materials: [glow(UIColor.systemYellow)])
        pin.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])   // point down at the object
        pin.position = [0, 0.5, 0]
        parent.addChild(pin)
        let orb = sphere(radius: 0.28, glow(UIColor.white), at: [0, 1.25, 0])
        parent.addChild(orb)
        return parent
    }

    // MARK: - Conversion FX

    /// Orange beam cylinder for the lamp turret; unit height so the engine can
    /// stretch it between the lamp head and its target each frame.
    static func makeLampBeam() -> ModelEntity {
        var mat = UnlitMaterial(color: UIColor.orange)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.45))
        let beam = ModelEntity(mesh: .generateCylinder(height: 1, radius: 0.3), materials: [mat])
        beam.isEnabled = false
        return beam
    }

    /// Portable heat turret scavenged from the desk lamp: mini base, pole,
    /// and a glowing head the beam fires from (head sits at y ≈ 2.8).
    static func makeTurretDevice() -> Entity {
        let parent = Entity()
        let bodyMat = metal(UIColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 1))
        parent.addChild(cylinder(height: 0.4, radius: 1.1, bodyMat, at: [0, 0.2, 0]))
        parent.addChild(cylinder(height: 2.4, radius: 0.16, bodyMat, at: [0, 1.6, 0]))
        let shade = ModelEntity(mesh: .generateCone(height: 1.2, radius: 0.9), materials: [bodyMat])
        shade.position = [0, 3.2, 0]
        parent.addChild(shade)
        parent.addChild(sphere(radius: 0.4, glow(UIColor.orange), at: [0, 2.8, 0]))
        return parent
    }

    /// Portable staple turret scavenged from the stapler: a mini stapler jaw
    /// angled skyward that spits staple bolts (muzzle at y ≈ 1.3).
    static func makeStaplerTurret() -> Entity {
        let parent = Entity()
        let dark = matte(UIColor(white: 0.18, alpha: 1), roughness: 0.5)
        let red = matte(UIColor(red: 0.75, green: 0.15, blue: 0.15, alpha: 1), roughness: 0.4)
        parent.addChild(cylinder(height: 0.3, radius: 0.9, dark, at: [0, 0.15, 0]))
        parent.addChild(box([2.0, 0.45, 0.8], dark, at: [0, 0.55, 0]))
        let arm = box([2.0, 0.4, 0.7], red, at: [-0.1, 1.0, 0])
        arm.orientation = simd_quatf(angle: -0.35, axis: [0, 0, 1])
        parent.addChild(arm)
        parent.addChild(sphere(radius: 0.22, glow(UIColor.orange), at: [0.9, 1.3, 0]))
        return parent
    }

    /// Translucent sticky glue puddle for the converted tape dispenser. Built
    /// at the origin; the engine positions it and scales it with upgrades.
    static func makeGlueZone() -> Entity {
        let parent = Entity()
        var mat = UnlitMaterial(color: UIColor(red: 0.95, green: 0.93, blue: 0.7, alpha: 1))
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.3))
        let disc = ModelEntity(mesh: .generateCylinder(height: 0.08, radius: Config.glueRadius),
                               materials: [mat])
        disc.position = [0, 0.05, 0]
        parent.addChild(disc)
        // Sticky blobs so it reads as glue, not water.
        let blob = matte(UIColor(red: 0.98, green: 0.96, blue: 0.82, alpha: 1), roughness: 0.25)
        for i in 0..<5 {
            let angle = Float(i) / 5 * 2 * .pi
            parent.addChild(sphere(radius: 0.3, blob,
                                   at: [cosf(angle) * Config.glueRadius * 0.55, 0.15,
                                        sinf(angle) * Config.glueRadius * 0.55]))
        }
        return parent
    }

    /// Auto-Basher drone: a glowing orb with a stabilizer ring and a tiny
    /// swatter paddle, orbiting the player and bonking nearby enemies.
    static func makeAutoDrone() -> Entity {
        let parent = Entity()
        parent.addChild(sphere(radius: 0.35, glow(UIColor.cyan), at: .zero))
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.55),
                               materials: [metal(UIColor(white: 0.7, alpha: 1))])
        parent.addChild(ring)
        parent.addChild(box([0.35, 0.06, 0.45],
                            matte(UIColor(red: 0.85, green: 0.3, blue: 0.3, alpha: 1), roughness: 0.6),
                            at: [0.6, 0, 0]))
        return parent
    }

    /// Expanding shock ring flashed on the ground where a swatter swing lands,
    /// showing its area of effect. The engine scales it up and expires it.
    static func makeSwatShock(electric: Bool) -> Entity {
        let parent = Entity()
        let color = electric ? UIColor.yellow : UIColor(red: 0.95, green: 0.4, blue: 0.3, alpha: 1)
        var discMat = UnlitMaterial(color: color)
        discMat.blending = .transparent(opacity: .init(floatLiteral: 0.28))
        let disc = ModelEntity(mesh: .generateCylinder(height: 0.07, radius: 4.6), materials: [discMat])
        disc.position = [0, 0.04, 0]
        parent.addChild(disc)
        var flashMat = UnlitMaterial(color: UIColor.white)
        flashMat.blending = .transparent(opacity: .init(floatLiteral: 0.5))
        let flash = ModelEntity(mesh: .generateSphere(radius: 0.6), materials: [flashMat])
        flash.position = [0, 0.4, 0]
        parent.addChild(flash)
        return parent
    }

    /// Translucent steam/spill disc for the converted mug. Built at the
    /// origin; the engine positions (and repositions) it.
    static func makeSteamZone() -> Entity {
        let parent = Entity()
        var mat = UnlitMaterial(color: UIColor.cyan)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.22))
        let disc = ModelEntity(mesh: .generateCylinder(height: 0.1, radius: Config.mugRadius), materials: [mat])
        disc.position = [0, 0.08, 0]
        parent.addChild(disc)
        var ringMat = UnlitMaterial(color: UIColor.white)
        ringMat.blending = .transparent(opacity: .init(floatLiteral: 0.5))
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.16, radius: Config.mugRadius * 0.98), materials: [ringMat])
        ring.position = [0, 0.05, 0]
        parent.addChild(ring)
        return parent
    }

    /// Glowing electrified wire stretched between two ground anchor points.
    static func makeTripwire(from a0: SIMD3<Float>, to b0: SIMD3<Float>) -> Entity {
        let parent = Entity()
        let a = a0 + SIMD3<Float>(0, 0.45, 0)
        let b = b0 + SIMD3<Float>(0, 0.45, 0)
        let d = b - a
        let len = simd_length(d)
        let wire = ModelEntity(mesh: .generateCylinder(height: len, radius: 0.1),
                               materials: [glow(UIColor.yellow)])
        wire.position = (a + b) / 2
        wire.orientation = simd_quatf(from: [0, 1, 0], to: d / len)
        parent.addChild(wire)
        for p in [a, b] {
            let post = ModelEntity(mesh: .generateCylinder(height: 0.9, radius: 0.12),
                                   materials: [glow(UIColor.systemYellow)])
            post.position = p
            parent.addChild(post)
        }
        return parent
    }
}
