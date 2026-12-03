//
//  CraftingView.swift
//  Two Inches Tall
//
//  Crafting bench sheet: material inventory, recipes, the weapon lab
//  (scrap upgrades and fusions), and the defense shop.
//

import SwiftUI

struct CraftingView: View {
    let engine: GameEngine
    @Environment(\.dismiss) private var dismiss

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
                } header: {
                    Text("Weapon Lab · scrap")
                } footer: {
                    Text("Upgrades add +30% damage per level. Fusions consume both weapons and forge something stronger.")
                }

                Section {
                    shopRow(.turret, detail: "A second heat turret, deployed in front of you.")
                    shopRow(.steam, detail: "Another scalding steam zone to slow the horde.")
                    shopRow(.tripwire, detail: "An extra shock tripwire for a new chokepoint.")
                } header: {
                    Text("Defense Shop · scrap")
                } footer: {
                    Text("Bought defenses drop right in front of you — pick them up to reposition, and aim at any deployed defense to upgrade it with scrap.")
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

    private func recipeRow(_ recipe: Recipe) -> some View {
        let craftable = engine.canCraft(recipe)
        let owned: Bool
        switch recipe.id {
        case .swatter: owned = engine.hasSwatter || engine.hasElectricSwatter
        case .electricSwatter: owned = engine.hasElectricSwatter
        case .crossbow: owned = engine.hasCrossbow
        case .magnet: owned = engine.hasMagnet
        default: owned = false
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(recipe.name)
                    .font(.subheadline.weight(.bold))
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
                Button("CRAFT") {
                    engine.craft(recipe)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(!craftable)
            }
        }
    }

    private func weaponUpgradeRow(_ weapon: WeaponType) -> some View {
        let level = engine.weaponLevel(weapon)
        let cost = engine.weaponUpgradeCost(weapon)
        return HStack(spacing: 12) {
            Image(systemName: weapon.symbol)
                .frame(width: 26)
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
            Image(systemName: combo.result.symbol)
                .frame(width: 26)
                .foregroundStyle(.cyan)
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

    private func shopRow(_ kind: DefenseDevice.Kind, detail: String) -> some View {
        let price = GameEngine.defensePrice(kind)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.subheadline.weight(.bold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                engine.buyDefense(kind)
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
