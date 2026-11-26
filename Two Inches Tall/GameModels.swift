//
//  GameModels.swift
//  Two Inches Tall
//
//  Core data types and tuning values for Two Inches Tall.
//
//  World scale convention: 1 unit ≈ 1 meter *at player scale*. The player is
//  "2 inches tall", so desk objects are modeled at roughly 34x their real-world
//  size — a coffee mug becomes a 3.3-unit tower, the desk a 44x24 arena.
//

import Foundation
import simd

enum Config {
    // Player body
    static let eyeHeight: Float = 1.6
    static let playerRadius: Float = 0.45
    static let playerHeight: Float = 1.8
    static let walkSpeed: Float = 4.6
    static let sprintSpeed: Float = 8.0
    static let jumpVelocity: Float = 8.5
    static let gravity: Float = -22
    static let stepHeight: Float = 1.3
    static let lookSensitivity: Float = 0.006
    static let maxPitch: Float = 1.35

    // Vitals and economy
    static let playerMaxHP: Double = 100
    static let beaconMaxHP: Double = 100
    static let startingScrap = 30
    static let regenDelay: Double = 4
    static let regenRate: Double = 6
    static let waveClearBonus = 20
    static let fallDamage: Double = 25

    // Desk arena footprint (half extents of the walkable surface, y = 0)
    static let deskHalfX: Float = 22
    static let deskHalfZ: Float = 12

    // AR tabletop mode: real-world meters per arena unit. 0.022 makes the
    // 44-unit arena ≈ 97 cm wide — sized for a real desk, and it means
    // physically lowering the phone to ~4 cm above the desk puts your eye
    // at exactly 2-inch-person height.
    static let arWorldScale: Float = 0.022

    // Defenses
    static let lampCost = 40
    static let lampRange: Float = 22
    static let lampDPS: Double = 25
    static let mugCost = 25
    static let mugRadius: Float = 5.5
    static let mugDPS: Double = 10
    static let mugSlowFactor: Float = 0.45
    static let cableCost = 30
    static let cableDamage: Double = 40
    static let cableStun: Double = 1.2
    static let cableRearmTime: Double = 2.0
}

enum WeaponType: CaseIterable {
    case rapier
    case slingshot
    case dualSticks   // scavenged pen + pencil, unlocked by picking both up

    var displayName: String {
        switch self {
        case .rapier: return "Toothpick Rapier"
        case .slingshot: return "Rubber-Band Slingshot"
        case .dualSticks: return "Dual Pen & Pencil"
        }
    }

    var symbol: String {
        switch self {
        case .rapier: return "line.diagonal.arrow"
        case .slingshot: return "scope"
        case .dualSticks: return "pencil.and.outline"
        }
    }

    var cooldown: Double {
        switch self {
        case .rapier: return 0.35
        case .slingshot: return 0.9
        case .dualSticks: return 0.18
        }
    }

    var damage: Double {
        switch self {
        case .rapier: return 35
        case .slingshot: return 50
        case .dualSticks: return 22
        }
    }
}

enum EnemyKind {
    case crawler    // wind-up toy: slow, tough, chews on the beacon
    case glider     // paper airplane: flies in and kamikazes the beacon
    case swarmer    // dust-bunny mite: fast, fragile, harasses the player

    var maxHP: Double {
        switch self {
        case .crawler: return 60
        case .glider: return 30
        case .swarmer: return 15
        }
    }

    var speed: Float {
        switch self {
        case .crawler: return 2.2
        case .glider: return 3.4
        case .swarmer: return 4.4
        }
    }

    var radius: Float {
        switch self {
        case .crawler: return 0.8
        case .glider: return 0.7
        case .swarmer: return 0.4
        }
    }

    /// Height of the visual center above the feet position.
    var centerLift: Float {
        switch self {
        case .crawler: return 0.6
        case .glider: return 0
        case .swarmer: return 0.45
        }
    }

    var flies: Bool { self == .glider }

    var scrapValue: Int {
        switch self {
        case .crawler: return 8
        case .glider: return 10
        case .swarmer: return 4
        }
    }

    var beaconDPS: Double {
        switch self {
        case .crawler: return 6
        case .glider: return 0   // gliders explode instead (12 burst damage)
        case .swarmer: return 4
        }
    }

    var playerDPS: Double {
        switch self {
        case .crawler: return 12
        case .glider: return 0
        case .swarmer: return 8
        }
    }
}

struct WaveSpec {
    let crawlers: Int
    let gliders: Int
    let swarmers: Int
}

// MARK: - Levels

enum LevelID: String, CaseIterable {
    case desk
    case bookshelf
    case nightstand

    var displayName: String {
        switch self {
        case .desk: return "Cluttered Desk"
        case .bookshelf: return "Bookshelf Ledge"
        case .nightstand: return "Nightstand"
        }
    }

    var subtitle: String {
        switch self {
        case .desk: return "The classic battlefield"
        case .bookshelf: return "A long, narrow ledge — watch your step"
        case .nightstand: return "Tiny arena, endless swarm"
        }
    }

    var symbol: String {
        switch self {
        case .desk: return "keyboard"
        case .bookshelf: return "books.vertical.fill"
        case .nightstand: return "lamp.table.fill"
        }
    }

    var bestWaveKey: String { "bestWave.\(rawValue)" }
}

enum Waves {
    static func table(for level: LevelID) -> [WaveSpec] {
        switch level {
        case .desk:
            return [
                WaveSpec(crawlers: 5, gliders: 0, swarmers: 0),
                WaveSpec(crawlers: 6, gliders: 3, swarmers: 0),
                WaveSpec(crawlers: 8, gliders: 4, swarmers: 6),
            ]
        case .bookshelf:
            return [
                WaveSpec(crawlers: 6, gliders: 0, swarmers: 0),
                WaveSpec(crawlers: 6, gliders: 3, swarmers: 0),
                WaveSpec(crawlers: 8, gliders: 4, swarmers: 4),
                WaveSpec(crawlers: 10, gliders: 5, swarmers: 8),
            ]
        case .nightstand:
            return [
                WaveSpec(crawlers: 6, gliders: 0, swarmers: 2),
                WaveSpec(crawlers: 8, gliders: 3, swarmers: 4),
                WaveSpec(crawlers: 8, gliders: 5, swarmers: 6),
                WaveSpec(crawlers: 10, gliders: 6, swarmers: 8),
                WaveSpec(crawlers: 12, gliders: 8, swarmers: 10),
            ]
        }
    }
}

// MARK: - Minimap

/// Lightweight per-frame snapshot of positions for the 2D overhead map.
/// Read by the HUD via TimelineView, so it's intentionally not observable.
struct MapSnapshot {
    struct Dot {
        var x: Float
        var z: Float
        var flies: Bool
        var small: Bool
    }

    var playerX: Float = 0
    var playerZ: Float = 9
    var playerYaw: Float = 0
    var enemies: [Dot] = []
    var pins: [SIMD2<Float>] = []
    var beacon = SIMD2<Float>(0, 2)
}

// MARK: - Collision

/// Axis-aligned box used for desk-object collision. Gameplay rule: a box whose
/// top is within `stepHeight` of an actor's feet is walkable terrain, anything
/// taller is a solid wall.
struct BoxCollider {
    var minPt: SIMD3<Float>
    var maxPt: SIMD3<Float>

    init(center: SIMD3<Float>, size: SIMD3<Float>) {
        minPt = center - size / 2
        maxPt = center + size / 2
    }

    func overlapsXZ(x: Float, z: Float, radius: Float) -> Bool {
        x + radius > minPt.x && x - radius < maxPt.x &&
        z + radius > minPt.z && z - radius < maxPt.z
    }

    func contains(_ p: SIMD3<Float>) -> Bool {
        p.x > minPt.x && p.x < maxPt.x &&
        p.y > minPt.y && p.y < maxPt.y &&
        p.z > minPt.z && p.z < maxPt.z
    }
}

// MARK: - Math helpers

/// Ray/sphere intersection. Returns the distance along the ray, or nil on miss.
func raySphereDistance(origin: SIMD3<Float>, direction: SIMD3<Float>,
                       center: SIMD3<Float>, radius: Float) -> Float? {
    let oc = origin - center
    let b = simd_dot(oc, direction)
    let c = simd_dot(oc, oc) - radius * radius
    let disc = b * b - c
    guard disc >= 0 else { return nil }
    let t = -b - sqrt(disc)
    return t >= 0 ? t : nil
}

/// Distance from a point to a line segment, measured in the XZ plane.
func pointToSegmentDistanceXZ(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    let p2 = SIMD2<Float>(p.x, p.z)
    let a2 = SIMD2<Float>(a.x, a.z)
    let b2 = SIMD2<Float>(b.x, b.z)
    let ab = b2 - a2
    let lenSq = simd_dot(ab, ab)
    guard lenSq > 0.0001 else { return simd_distance(p2, a2) }
    let t = max(0, min(1, simd_dot(p2 - a2, ab) / lenSq))
    return simd_distance(p2, a2 + ab * t)
}

func flatDistance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    let dx = a.x - b.x
    let dz = a.z - b.z
    return sqrt(dx * dx + dz * dz)
}
