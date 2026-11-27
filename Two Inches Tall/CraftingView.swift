//
//  CraftingView.swift
//  Two Inches Tall
//
//  Crafting bench sheet: material inventory and recipes. The game keeps
//  running behind it, so craft fast.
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
                    }
                    .frame(maxWidth: .infinity)
                }

                Section("Recipes") {
                    ForEach(Recipe.all, id: \.id) { recipe in
                        recipeRow(recipe)
                    }
                }

                Section {
                    Text("Materials glow around the arena — walk over them to collect. Enemies drop more when defeated.")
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
        let owned = (recipe.id == .swatter && (engine.hasSwatter || engine.hasElectricSwatter))
            || (recipe.id == .electricSwatter && engine.hasElectricSwatter)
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
}
