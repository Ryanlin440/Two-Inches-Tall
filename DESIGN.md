# Two Inches Tall — Game Design Document

*(working title during development: Roomscale Siege)*

A first-person mixed-reality action-defense game where you are shrunk to **2 inches tall** inside your own scanned bedroom or desk, defending a miniature **Home Beacon** against waves of toy-scale invaders using weapons improvised from household junk.

---

## 1. Vision

Everyday clutter becomes epic architecture. A coffee mug is a watchtower, a keyboard is a plateau, a charging cable is a fortification line. The core fantasy is **"Honey I Shrunk the Kids" meets tower defense meets FPS**: you don't just place defenses — you *live inside* the battlefield at bug scale, sprinting across keycaps and rappelling off book cliffs while your converted desk lamp lays down covering fire.

**World scale:** the player is 2 in (≈5 cm) tall — a ~34× scale factor. Internally, 1 world unit = 1 meter *at player scale*, so a real 9.5 cm mug becomes a 3.3-unit tower and a desk becomes a 44 × 24 unit arena. This keeps all FPS tuning (move speed, jump height, gravity) in familiar human-scale numbers.

## 2. Core gameplay loop

1. **Scout** — between waves, explore the terrain: find chokepoints, climbable stacks, sniper perches.
2. **Convert** — spend scrap to transform scanned household objects into turrets, hazards, and traps.
3. **Defend** — fight 3+ escalating waves with personal weapons while defenses hold the lanes.
4. **Harvest** — kills drop scrap; clearing a wave pays a bonus; reinvest and reposition.

Lose if the **Home Beacon** (100 HP) or the player (100 HP, regen after 4 s out of combat) falls.

## 3. Movement (first-person, micro-scale)

| Mechanic | Design |
| --- | --- |
| Walk / Sprint | 4.6 / 8.0 u/s. Sprint is hold-to-run; at bug scale everything feels fast and vertiginous. |
| Jump | 8.5 u/s impulse; gravity tuned slightly floaty (−22) for toy-like hangtime. |
| Climbing | Step-up collision: any surface within 1.3 u of foot level is walkable terrain, so stacked books become staircases and keyboards become ramps. Full wall-climb (table legs, book spines) is a ledge-grab system in the full game. |
| Grappling hook | **Dental-floss + paperclip.** Aim at a marked anchor (shelf lip, lamp arm, monitor edge), fire, swing on a pendulum, release with inherited momentum. Prototype: stretch goal (anchors and rope rendering specced, not yet implemented). |
| Falling | Desk edges are real cliffs. Falling off costs 25 HP and a respawn ("you climb back up the charging cable"). |

## 4. Personal loadout

| Weapon | Role | Stats (prototype) |
| --- | --- | --- |
| **Toothpick Rapier** (paperclip guard) | Fast melee poke | 35 dmg, 3.6 u reach, 0.35 s cooldown |
| **Rubber-Band Slingshot** | Ranged, arcing pellet | 50 dmg, 42 u/s projectile with drop, 0.9 s cooldown |

One-tap swap. Full game adds a **staple gun** (slow, piercing), **match-head bombs**, and ammo scavenging (staples, beads, cereal).

## 5. Room-to-Weapon conversion

Aim the crosshair at a recognized household object and pay scrap to convert it:

| Object | Becomes | Prototype behavior |
| --- | --- | --- |
| **Desk Lamp** (40⚙) | High-heat spotlight turret | Auto-tracks nearest enemy within 22 u; visible orange beam + real spotlight; 25 dps burn. |
| **Coffee Mug** (25⚙) | Steam/spill hazard | Scalding puddle, radius 5.5 u: ground enemies slowed to 45 % speed and take 10 dps. |
| **Charging Cable** (30⚙) | Electrified tripwire | Crossing enemies take 40 dmg + 1.2 s stun; rearms every 2 s. |
| **Ruler / Books** (full game) | Sniper perch / springboard | Books already serve as climbable high ground in the prototype; ruler spring-launcher is specced for the vertical-combat update. |

Economy: start with 30⚙ (enough for the mug immediately — the tutorial conversion), crawlers drop 8⚙, gliders 10⚙, swarmers 4⚙, +20⚙ per wave cleared. All three conversions are affordable by wave 3 if you fight well.

## 6. Enemy roster

| Enemy | Fantasy | Behavior |
| --- | --- | --- |
| **Wind-up Crawler** | Tin toy beetle | Slow (2.2 u/s), tough (60 HP). Marches at the beacon, climbs over low terrain, gnaws 6 dps. Contact damage to player. |
| **Paper-Airplane Glider** | Folded dart | Flies in over the desk edge at altitude, immune to ground hazards, dives and **kamikazes the beacon for 12**. Slingshot/lamp priority target. |
| **Dust Swarmer** | Fuzzy mite | Fast (4.4 u/s), fragile (15 HP), swarms *the player* when within 8 u — forces repositioning while crawlers slip past. |

Full game: **table-leg climbers** that invade from below the desk rim, magnet mites that disable turrets, and a wind-up **boss tank** that must be flipped via springboard.

## 7. Wave structure (prototype)

| Wave | Composition | Teaches |
| --- | --- | --- |
| 1 | 5 crawlers | Movement, both weapons, first conversion (mug). |
| 2 | 6 crawlers + 3 gliders | Air threat → slingshot + lamp turret. |
| 3 | 8 crawlers + 4 gliders + 6 swarmers | Full pressure; tripwire + kiting. |

Spawns stagger every 0.8 s from 8 desk-edge points; 4–8 s intermission with countdown.

## 8. Mixed-reality roadmap

The prototype runs as a fully virtual simulated desk so the loop is testable anywhere (including the Simulator). The MR layers slot in without changing gameplay code, because the engine consumes only `BoxCollider` terrain + `Interactable` anchors:

1. **iOS AR tabletop mode — ✅ implemented in the prototype:** `RealityView` runs with `.camera = .spatialTracking` and a `SpatialTrackingSession`; ARKit plane detection anchors the miniature arena (×0.022 scale) to a real flat surface with camera passthrough. The physical device *is* the player — an `AnchorEntity(.camera)` feeds the device pose into the game loop as the player position, the handheld weapons ride in front of the lens, and physically lowering the phone to ~4 cm above the desk puts your eye at exactly 2-inch-person height. Swarmers chase the phone; melee means leaning in.
2. **Room scanning:** RoomPlan / ARKit scene reconstruction meshes the real desk; detected objects (RoomPlan object categories + Vision classification for mug/lamp/keyboard) generate `BoxCollider`s and `Interactable`s from *your actual stuff*.
3. **visionOS (true MR):** the shrunk-player perspective becomes a portal/diorama on the real desk, or full immersion with the scanned room rebuilt at 34×. Hand-tracked slingshot pull and rapier thrust.

## 9. Prototype architecture (this repo)

| File | Responsibility |
| --- | --- |
| `GameModels.swift` | Tuning constants, weapon/enemy/wave specs, `BoxCollider`, math helpers. |
| `DeskScene.swift` | Procedural desk arena (keyboard, mug, book stairs, lamp, cable, beacon), player camera rig, handheld weapon models, enemy models, conversion FX — all RealityKit primitives, zero assets. |
| `GameEngine.swift` | `@Observable` game loop driven by `SceneEvents.Update`: FPS movement with step-up collision, weapons, projectiles, enemy AI, defenses, wave director, economy, win/lose. |
| `GameView.swift` | `RealityView` host (virtual camera) + touch layer: left-half joystick, right-half look. |
| `HUDView.swift` | HUD (vitals, wave, scrap, crosshair, convert prompt, buttons) + menu/end overlays. |

Design decisions worth noting:
- **Custom kinematics over physics engine** — deterministic step-up collision ("top within 1.3 u = walkable") gives tight FPS feel and makes *every* clutter object automatically climbable terrain.
- **Primitives-only art** — the whole arena is generated boxes/cylinders/cones, so iteration on layout is a one-line position change.
- **HUD state split** — only HUD-visible values are observable; per-frame simulation state is `@ObservationIgnored` so SwiftUI isn't invalidated by the 60 Hz loop.
