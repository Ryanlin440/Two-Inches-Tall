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
    // The beacon slowly self-repairs once it's had a breather.
    static let beaconRegenDelay: Double = 8
    static let beaconRegenRate: Double = 1.5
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
    static let staplerCost = 50
    static let staplerRange: Float = 16
    static let staplerDamage: Double = 26
    static let staplerInterval: Double = 1.1
    static let tapeCost = 35
    static let glueRadius: Float = 6
    static let glueSlowFactor: Float = 0.25
}

enum WeaponType: String, CaseIterable, Codable {
    case rapier
    case slingshot
    case dualSticks       // scavenged pen + pencil, unlocked by picking both up
    case swatter          // crafted fly swatter
    case electricSwatter  // crafted upgrade: stuns and chains
    case crossbow         // crafted paperclip crossbow: piercing bolts
    case sprayGun         // the all-purpose spray, wielded as a weapon (uses charges)
    case needleBlaster    // fusion: rapier + slingshot
    case stormSticks      // fusion: dual sticks + a swatter
    case needleBallista   // fusion: crossbow + needle blaster

    var displayName: String {
        switch self {
        case .rapier: return "Toothpick Rapier"
        case .slingshot: return "Rubber-Band Slingshot"
        case .dualSticks: return "Dual Pen & Pencil"
        case .swatter: return "Fly Swatter"
        case .electricSwatter: return "Electric Swatter"
        case .crossbow: return "Paperclip Crossbow"
        case .sprayGun: return "All-Purpose Spray"
        case .needleBlaster: return "Needle Blaster"
        case .stormSticks: return "Storm Sticks"
        case .needleBallista: return "Needle Ballista"
        }
    }

    var symbol: String {
        switch self {
        case .rapier: return "line.diagonal.arrow"
        case .slingshot: return "scope"
        case .dualSticks: return "pencil.and.outline"
        case .swatter: return "circle.grid.3x3.fill"
        case .electricSwatter: return "bolt.circle.fill"
        case .crossbow: return "arrow.up.forward"
        case .sprayGun: return "aqi.medium"
        case .needleBlaster: return "wand.and.rays"
        case .stormSticks: return "bolt.badge.clock.fill"
        case .needleBallista: return "arrow.up.forward.circle.fill"
        }
    }

    var cooldown: Double {
        switch self {
        case .rapier: return 0.35
        case .slingshot: return 0.9
        // Dual-wield sticks have no real delay — swing as fast as you can tap.
        case .dualSticks: return 0.05
        case .swatter: return 0.6
        case .electricSwatter: return 0.65
        case .crossbow: return 1.1
        case .sprayGun: return 0.8
        case .needleBlaster: return 0.5
        case .stormSticks: return 0.05
        case .needleBallista: return 0.5
        }
    }

    var damage: Double {
        switch self {
        case .rapier: return 35
        case .slingshot: return 50
        case .dualSticks: return 22
        case .swatter: return 45
        case .electricSwatter: return 60
        case .crossbow: return 75
        case .sprayGun: return 40
        case .needleBlaster: return 48
        case .stormSticks: return 28
        case .needleBallista: return 90
        }
    }

    /// Weapons whose attack is a shot rather than a melee swing (HUD label).
    var isRanged: Bool {
        switch self {
        case .slingshot, .crossbow, .needleBlaster, .needleBallista: return true
        default: return false
        }
    }
}

enum EnemyKind {
    case crawler    // wind-up toy: slow, tough, chews on the beacon
    case glider     // paper airplane: flies in and kamikazes the beacon
    case swarmer    // dust-bunny mite: fast, fragile, harasses the player
    case wasp       // toy wasp: flies straight at the player and stings
    case toyCar     // wind-up racer: fast, armored, rams the beacon
    case queen      // queen ant: huge, tanky, births swarmers as she marches
    case roach      // cockroach: fast, skittering mid-tier bruiser
    case worm       // earthworm: burrows into the desk — untouchable underground
    case spider     // spider boss: huge, webs the player to slow them down
    case waspHive   // boss structure: stationary spawner that births wasps
    case antNest    // boss structure: stationary spawner that births ants

    var maxHP: Double {
        switch self {
        case .crawler: return 60
        case .glider: return 30
        case .swarmer: return 15
        case .wasp: return 45
        case .toyCar: return 130
        case .queen: return 420
        case .roach: return 80
        case .worm: return 70
        case .spider: return 650
        case .waspHive: return 900
        case .antNest: return 900
        }
    }

    var speed: Float {
        switch self {
        case .crawler: return 2.2
        case .glider: return 3.4
        case .swarmer: return 4.4
        case .wasp: return 3.9
        case .toyCar: return 5.0
        case .queen: return 1.4
        case .roach: return 4.8
        case .worm: return 2.0
        case .spider: return 2.1
        case .waspHive, .antNest: return 0
        }
    }

    var radius: Float {
        switch self {
        case .crawler: return 0.8
        case .glider: return 0.7
        case .swarmer: return 0.4
        case .wasp: return 0.5
        case .toyCar: return 1.0
        case .queen: return 1.4
        case .roach: return 0.9
        case .worm: return 0.7
        case .spider: return 1.6
        case .waspHive, .antNest: return 1.8
        }
    }

    /// Height of the visual center above the feet position.
    var centerLift: Float {
        switch self {
        case .crawler: return 0.6
        case .glider: return 0
        case .swarmer: return 0.45
        case .wasp: return 0.5
        case .toyCar: return 0.6
        case .queen: return 1.1
        case .roach: return 0.5
        case .worm: return 0.35
        case .spider: return 1.2
        case .waspHive: return 1.5
        case .antNest: return 1.1
        }
    }

    var flies: Bool { self == .glider || self == .wasp }

    /// Stationary spawner structures: they never move, and the heat turret
    /// and staple turret can't damage them — the player has to do it.
    var isStructure: Bool { self == .waspHive || self == .antNest }

    var scrapValue: Int {
        switch self {
        case .crawler: return 8
        case .glider: return 10
        case .swarmer: return 4
        case .wasp: return 12
        case .toyCar: return 16
        case .queen: return 45
        case .roach: return 12
        case .worm: return 14
        case .spider: return 70
        case .waspHive, .antNest: return 80
        }
    }

    var beaconDPS: Double {
        switch self {
        case .crawler: return 6
        case .glider: return 0   // gliders explode instead (12 burst damage)
        case .swarmer: return 4
        case .wasp: return 0     // wasps hunt the player instead
        case .toyCar: return 10
        case .queen: return 15
        case .roach: return 8
        case .worm: return 10
        case .spider: return 20
        case .waspHive, .antNest: return 0
        }
    }

    var playerDPS: Double {
        switch self {
        case .crawler: return 12
        case .glider: return 0
        case .swarmer: return 8
        case .wasp: return 14
        case .toyCar: return 16
        case .queen: return 22
        case .roach: return 10
        case .worm: return 8
        case .spider: return 25
        case .waspHive, .antNest: return 0
        }
    }
}

struct WaveSpec {
    let crawlers: Int
    let gliders: Int
    let swarmers: Int
    // Late-game specials — default to none so the basic tables stay terse.
    var wasps = 0
    var cars = 0
    var queens = 0
    var roaches = 0
    var worms = 0
    var spiders = 0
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
    /// Wave table used for player-scanned rooms.
    static let scanned: [WaveSpec] = [
        WaveSpec(crawlers: 6, gliders: 0, swarmers: 0),
        WaveSpec(crawlers: 8, gliders: 3, swarmers: 2),
        WaveSpec(crawlers: 10, gliders: 5, swarmers: 6),
        WaveSpec(crawlers: 12, gliders: 7, swarmers: 10),
    ]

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

// MARK: - Materials & crafting

enum MaterialKind: String, CaseIterable, Hashable {
    case metal      // staple shavings
    case rubber     // band offcuts
    case fluff      // dust-bunny cotton
    case battery    // button cell
    case droplet    // water bead
    case match      // match head

    var displayName: String {
        switch self {
        case .metal: return "Metal"
        case .rubber: return "Rubber"
        case .fluff: return "Fluff"
        case .battery: return "Battery"
        case .droplet: return "Droplet"
        case .match: return "Match"
        }
    }

    var symbol: String {
        switch self {
        case .metal: return "paperclip"
        case .rubber: return "circle.dotted"
        case .fluff: return "cloud.fill"
        case .battery: return "battery.100"
        case .droplet: return "drop.fill"
        case .match: return "flame.fill"
        }
    }
}

enum UsableKind: String, CaseIterable, Hashable {
    case spray
    case shoe
    case decoy
    case trap

    var displayName: String {
        switch self {
        case .spray: return "All-Purpose Spray"
        case .shoe: return "The Shoe"
        case .decoy: return "Fake Beacon"
        case .trap: return "Poison Trap"
        }
    }

    var symbol: String {
        switch self {
        case .spray: return "aqi.medium"
        case .shoe: return "shoe.fill"
        case .decoy: return "lightbulb.max.fill"
        case .trap: return "xmark.octagon.fill"
        }
    }
}

enum CraftableID: String, CaseIterable, Hashable {
    case swatter
    case electricSwatter
    case crossbow
    case magnet
    case spray
    case shoe
    case decoy
    case trap
    case scrapPress
    case ascensionShard
}

/// Short "what it does" tag shown on each crafting-bench row.
enum CraftCategory: String {
    case weapon = "WEAPON"
    case passive = "PASSIVE"
    case tapToUse = "TAP TO USE"
    case placeable = "PLACEABLE"
    case economy = "ECONOMY"
    case prestige = "PRESTIGE"
}

struct Recipe {
    let id: CraftableID
    let name: String
    let detail: String
    let costs: [MaterialKind: Int]
    /// Charges granted per craft for usables (0 for weapons).
    let uses: Int

    /// Recipes you can craft repeatedly (consumables, the press, shards) —
    /// these get a MAX buy button on the bench.
    var isStackable: Bool {
        switch id {
        case .spray, .shoe, .decoy, .trap, .scrapPress, .ascensionShard: return true
        default: return false
        }
    }

    /// Icon shown on the crafting bench.
    var symbol: String {
        switch id {
        case .swatter: return "circle.grid.3x3.fill"
        case .electricSwatter: return "bolt.circle.fill"
        case .crossbow: return "arrow.up.forward"
        case .magnet: return "arrow.triangle.merge"
        case .spray: return "aqi.medium"
        case .shoe: return "shoe.fill"
        case .decoy: return "lightbulb.max.fill"
        case .trap: return "xmark.octagon.fill"
        case .scrapPress: return "gearshape.2.fill"
        case .ascensionShard: return "sparkles"
        }
    }

    var category: CraftCategory {
        switch id {
        case .swatter, .electricSwatter, .crossbow, .spray: return .weapon
        case .magnet: return .passive
        case .shoe: return .tapToUse
        case .decoy, .trap: return .placeable
        case .scrapPress: return .economy
        case .ascensionShard: return .prestige
        }
    }

    static let all: [Recipe] = [
        Recipe(id: .swatter, name: "Fly Swatter",
               detail: "Wide-arc melee weapon. Huge knockback.",
               costs: [.metal: 2, .rubber: 2], uses: 0),
        Recipe(id: .electricSwatter, name: "Electric Swatter",
               detail: "Upgraded swatter: stuns and chains lightning. Requires the Fly Swatter.",
               costs: [.battery: 1, .metal: 1], uses: 0),
        Recipe(id: .crossbow, name: "Paperclip Crossbow",
               detail: "Bent-paperclip crossbow. Fires piercing staple bolts straight through enemy lines.",
               costs: [.metal: 3, .rubber: 2], uses: 0),
        Recipe(id: .magnet, name: "Scrap Magnet",
               detail: "A pocket magnet you keep on you — nearby crafting materials fly into your hands automatically.",
               costs: [.metal: 2, .battery: 1], uses: 0),
        Recipe(id: .spray, name: "All-Purpose Spray",
               detail: "A weapon for your hotbar: poison mist for bugs, instant soak for paper airplanes. 6 sprays per craft.",
               costs: [.droplet: 2, .fluff: 1, .rubber: 1], uses: 6),
        Recipe(id: .shoe, name: "The Shoe",
               detail: "One devastating stomp around you. Single use.",
               costs: [.metal: 3, .rubber: 2, .fluff: 2], uses: 1),
        Recipe(id: .decoy, name: "Fake Beacon",
               detail: "Placeable decoy that taunts enemies for 20 seconds.",
               costs: [.battery: 1, .fluff: 2], uses: 1),
        Recipe(id: .trap, name: "Poison Trap",
               detail: "Placeable zone that poisons ants for 25 seconds. 2 traps.",
               costs: [.droplet: 1, .match: 1, .fluff: 1], uses: 2),
        Recipe(id: .scrapPress, name: "Scrap Press",
               detail: "Crush spare materials into +20 scrap. Repeatable — late-game loot is never wasted.",
               costs: [.metal: 1, .rubber: 1, .fluff: 1], uses: 0),
        Recipe(id: .ascensionShard, name: "Ascension Shard",
               detail: "Condense materials into prestige: every shard forged this run cuts the Ascend price at the bench by 75 scrap. Repeatable.",
               costs: [.metal: 2, .fluff: 2, .battery: 1, .droplet: 1], uses: 0),
    ]
}

// MARK: - Saved run

/// Mid-run progress snapshot, saved manually from settings and autosaved
/// after every cleared wave. Captures stats, inventory, converted objects,
/// and deployed defenses; the wave restarts from its countdown (live enemies
/// are not preserved).
struct RunSave: Codable {
    /// A deployed defense device, so redeployments and upgrades survive a
    /// save/resume cycle.
    struct SavedDefense: Codable {
        var kind: String
        var level: Int
        var x: Float
        var y: Float
        var z: Float
        // Tripwire endpoints (XZ; y matches the device position).
        var ax: Float
        var az: Float
        var bx: Float
        var bz: Float
    }

    var levelRaw: String
    var roomName: String?
    var arMode: Bool
    var endless: Bool
    var wave: Int
    var scrap: Int
    var playerHP: Double
    var beaconHP: Double
    var materials: [String: Int]
    var stock: [String: Int]
    var hasSwatter: Bool
    var hasElectricSwatter: Bool
    var hasCrossbow: Bool
    var hasMagnet: Bool
    var hasNeedleBlaster: Bool
    var hasStormSticks: Bool
    var dualUnlocked: Bool
    var weaponLevels: [String: Int]
    // Added after launch — optional so pre-update saves still decode.
    var hasAutoHitter: Bool?
    var hasScatter: Bool?
    var converted: [String]?
    var defenses: [SavedDefense]?
    var hasNeedleBallista: Bool?
    var ascensionShards: Int?
    /// Indices (into the scene's pickup list, which is deterministic per
    /// level) of objects thrown off the desk or otherwise consumed, so they
    /// stay gone across a save/resume cycle.
    var discardedPickups: [Int]?

    static let defaultsKey = "savedRun"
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
