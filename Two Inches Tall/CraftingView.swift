//
//  CraftingView.swift
//  Two Inches Tall
//
//  Crafting bench sheet: material inventory, recipes, the weapon lab
//  (scrap upgrades, fusions, and gadgets), and the defense shop.
//  Every row leads with an icon tile and a category tag so it's clear
//  at a glance what each item does.
//

import SwiftUI

struct CraftingView: View {
    let engine: GameEngine
    @Environment(\.dismiss) private var dismiss
    /// Defense shop: deploy level for purchased defenses (price scales).
    @State private var buyDefenseLevel = 1
    /// Ascension bulk-buy: 10-level jumps unlock at ascension 10.
    @State private var ascendByTen = false

    var body: some View {
        NavigationStack {
            List {
                Section("Materials") {
                    HStack(spacing: 14) {
                        ForEach(MaterialKind.allCases, id: \.self) { kind in
                            VStack(spacing: 2) {
                                Image(systemName: kind.symbol)
                                    .font(.subheadline)
                                Text("\(engine.materials[kind, default: 0])")
                                    .font(.caption.weight(.bold))
                                Text(kind.displayName)
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(engine.materials[kind, default: 0] > 0 ? .primary : .tertiary)
                        }
                        Spacer()
                        VStack(spacing: 2) {
                            Image(systemName: "gearshape.2.fill")
                                .font(.subheadline)
                                .foregroundStyle(.yellow)
                            Text("\(engine.scrap)")
                                .font(.caption.weight(.bold))
                            Text("Scrap")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                Section("Recipes") {
                    ForEach(Recipe.all, id: \.id) { recipe in
                        recipeRow(recipe)
                    }
                }

                Section {
                    ForEach(engine.availableWeapons, id: \.self) { weapon in
                        weaponUpgradeRow(weapon)
                    }
                    ForEach(engine.availableCombos) { combo in
                        comboRow(combo)
                    }
                    gadgetRow(title: "Scatter Bands", symbol: "arrow.triangle.branch",
                              owned: engine.hasScatter, cost: GameEngine.scatterCost,
                              detail: "Shotgun mod for the slingshot family — every shot splits into a 3-pellet spread.") {
                        engine.buyScatterBands()
                    }
                    gadgetRow(title: "Auto-Basher Drone", symbol: "atom",
                              owned: engine.hasAutoHitter, cost: GameEngine.autoHitterCost,
                              detail: "An orbiting drone that automatically bonks the nearest enemy — it keeps fighting while you run, build, and loot.") {
                        engine.buyAutoHitter()
                    }
                } header: {
                    Text("Weapon Lab · scrap")
                } footer: {
                    Text("Upgrades add +30% damage per level. Fusions consume both weapons and forge something stronger. Gadgets are one-time buys that last the whole run.")
                }

                Section {
                    Stepper(value: $buyDefenseLevel, in: 1...DefenseDevice.maxLevel) {
                        HStack(spacing: 8) {
                            Text("Deploy at level")
                                .font(.subheadline.weight(.bold))
                            Text("LV \(buyDefenseLevel)")
                                .font(.subheadline.weight(.heavy))
                                .foregroundStyle(.orange)
                        }
                    }
                    shopRow(.turret, detail: "A second heat turret, deployed in front of you.")
                    shopRow(.stapler, detail: "A staple turret that snipes crawlers with staple bolts.")
                    shopRow(.steam, detail: "Another scalding steam zone to slow the horde.")
                    shopRow(.glue, detail: "A sticky glue trap — enemies wading through nearly stop.")
                    shopRow(.tripwire, detail: "An extra shock tripwire for a new chokepoint.")
                } header: {
                    Text("Defense Shop · scrap")
                } footer: {
                    Text("Pick a deploy level to buy defenses pre-upgraded — same total cost as upgrading by hand, none of the aiming. Bought defenses drop right in front of you; pick them up to reposition.")
                }

                Section {
                    if engine.canTranscend {
                        transcendRow
                    } else {
                        if engine.ascensionLevel >= 10 {
                            Picker("Ascend by", selection: $ascendByTen) {
                                Text("+1 level").tag(false)
                                Text("+10 levels").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        ascendRow
                    }
                } header: {
                    Text("Ascension · scrap")
                } footer: {
                    Text("Ascension is permanent for this game mode — standard runs, endless runs, and scanned desks each climb their own ladder (cap: \(GameEngine.ascensionCap), then Transcendence unlocks). Winning a run also lets you ascend for free. There's no ascending once the beacon falls, so bank it while you're ahead.")
                }

                Section {
                    Text("Materials glow around the arena — walk over them to collect. Enemies drop more when defeated, and fresh loot scatters after every wave.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Craft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Shared row pieces

    private func categoryColor(_ category: CraftCategory) -> Color {
        switch category {
        case .weapon: return .cyan
        case .passive: return .green
        case .tapToUse: return .orange
        case .placeable: return .purple
        case .economy: return .mint
        case .prestige: return .yellow
        }
    }

    /// Icon tile leading each row, tinted by what the item does.
    private func iconTile(_ symbol: String, tint: Color) -> some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(tint.opacity(0.22))
            .frame(width: 42, height: 42)
            .overlay(
                Image(systemName: symbol)
                    .font(.headline)
                    .foregroundStyle(tint)
            )
    }

    private func categoryTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.18), in: Capsule())
    }

    // MARK: - Rows

    /// Ascend row, respecting the +1/+10 adjuster and the level cap.
    private var ascendRow: some View {
        let steps = min(ascendByTen && engine.ascensionLevel >= 10 ? 10 : 1,
                        GameEngine.ascensionCap - engine.ascensionLevel)
        let price = engine.ascensionPrice(increment: steps)
        return HStack(spacing: 12) {
            iconTile("sparkles", tint: .yellow)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("ASCEND → LEVEL \(engine.ascensionLevel + steps)")
                        .font(.subheadline.weight(.bold))
                    categoryTag("PRESTIGE", tint: .yellow)
                }
                Text("Ends this run on your terms. Permanently +10% damage and +15 starting scrap per level. Shards forged this run: \(engine.ascensionShards) (−75 scrap each).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                dismiss()
                engine.buyAscension(increment: steps)
            } label: {
                Label("\(price)", systemImage: "gearshape.2.fill")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .disabled(engine.scrap < price || steps <= 0)
        }
    }

    /// Shown at the ascension cap: trade all 100 levels for a permanent 2×
    /// difficulty cut in this mode.
    private var transcendRow: some View {
        HStack(spacing: 12) {
            iconTile("crown.fill", tint: .yellow)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("TRANSCEND → ×\(engine.transcensionLevel + 1)")
                        .font(.subheadline.weight(.bold))
                    categoryTag("TRANSCEND", tint: .yellow)
                }
                Text("You've hit ascension \(GameEngine.ascensionCap). Trade all of it to restart the ladder — and make every future run in this mode permanently TWICE as easy (enemies at half strength). Stacks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("TRANSCEND") {
                dismiss()
                engine.transcend()
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
        }
    }

    private func recipeRow(_ recipe: Recipe) -> some View {
        let craftable = engine.canCraft(recipe)
        let tint = categoryColor(recipe.category)
        let owned: Bool
        switch recipe.id {
        case .swatter: owned = engine.hasSwatter || engine.hasElectricSwatter
        case .electricSwatter: owned = engine.hasElectricSwatter
        case .crossbow: owned = engine.hasCrossbow
        case .magnet: owned = engine.hasMagnet
        default: owned = false
        }
        return HStack(spacing: 12) {
            iconTile(recipe.symbol, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(recipe.name)
                        .font(.subheadline.weight(.bold))
                    categoryTag(recipe.category.rawValue, tint: tint)
                }
                Text(recipe.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(recipe.costs.sorted(by: { $0.key.rawValue < $1.key.rawValue }), id: \.key) { kind, needed in
                        let have = engine.materials[kind, default: 0]
                        Label("\(have)/\(needed)", systemImage: kind.symbol)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(have >= needed ? .green : .red)
                    }
                }
            }
            Spacer()
            if owned {
                Text("OWNED")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.green)
            } else {
                VStack(spacing: 6) {
                    Button("CRAFT") {
                        engine.craft(recipe)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(!craftable)
                    // Stackables get a MAX buy: craft everything the current
                    // materials can afford in one tap.
                    if recipe.isStackable {
                        let maxCount = engine.maxCraftCount(recipe)
                        Button("MAX ×\(maxCount)") {
                            engine.craftMax(recipe)
                        }
                        .font(.caption.weight(.bold))
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .disabled(maxCount < 1)
                    }
                }
            }
        }
    }

    private func weaponUpgradeRow(_ weapon: WeaponType) -> some View {
        let level = engine.weaponLevel(weapon)
        let cost = engine.weaponUpgradeCost(weapon)
        return HStack(spacing: 12) {
            iconTile(weapon.symbol, tint: .cyan)
            VStack(alignment: .leading, spacing: 2) {
                Text(weapon.displayName)
                    .font(.subheadline.weight(.bold))
                Text("Lv \(level) · \(Int(engine.weaponDamage(weapon))) dmg")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let cost {
                Button {
                    engine.upgradeWeapon(weapon)
                } label: {
                    Label("\(cost)", systemImage: "gearshape.2.fill")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.yellow)
                .disabled(engine.scrap < cost)
            } else {
                Text("MAX")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.green)
            }
        }
    }

    private func comboRow(_ combo: GameEngine.WeaponCombo) -> some View {
        HStack(spacing: 12) {
            iconTile(combo.result.symbol, tint: .cyan)
            VStack(alignment: .leading, spacing: 2) {
                Text("FUSE → \(combo.result.displayName)")
                    .font(.subheadline.weight(.bold))
                Text(combo.parts.map { $0.displayName }.joined(separator: " + "))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.cyan.opacity(0.8))
                Text(combo.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                engine.combineWeapons(combo)
            } label: {
                Label("\(combo.cost)", systemImage: "gearshape.2.fill")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .disabled(engine.scrap < combo.cost)
        }
    }

    /// One-time scrap purchases (Scatter Bands, Auto-Basher drone).
    private func gadgetRow(title: String, symbol: String, owned: Bool, cost: Int,
                           detail: String, buy: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            iconTile(symbol, tint: .green)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                    categoryTag("GADGET", tint: .green)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if owned {
                Text("OWNED")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.green)
            } else {
                Button {
                    buy()
                } label: {
                    Label("\(cost)", systemImage: "gearshape.2.fill")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(engine.scrap < cost)
            }
        }
    }

    private func shopRow(_ kind: DefenseDevice.Kind, detail: String) -> some View {
        let price = GameEngine.defensePrice(kind, level: buyDefenseLevel)
        return HStack(spacing: 12) {
            iconTile(kind.symbol, tint: .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(kind.title)\(buyDefenseLevel > 1 ? " · LV \(buyDefenseLevel)" : "")")
                    .font(.subheadline.weight(.bold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                engine.buyDefense(kind, level: buyDefenseLevel)
            } label: {
                Label("\(price)", systemImage: "gearshape.2.fill")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(engine.scrap < price)
        }
    }
}
