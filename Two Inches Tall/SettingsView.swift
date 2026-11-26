//
//  SettingsView.swift
//  Two Inches Tall
//
//  Player-facing settings, persisted via AppStorage.
//

import SwiftUI

enum GameSettings {
    static let joystickFixedKey = "joystickFixed"
    static let walkBobKey = "walkBob"
    static let damageEffectsKey = "damageEffects"
}

struct SettingsView: View {
    @AppStorage(GameSettings.joystickFixedKey) private var joystickFixed = false
    @AppStorage(GameSettings.walkBobKey) private var walkBob = true
    @AppStorage(GameSettings.damageEffectsKey) private var damageEffects = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Joystick", selection: $joystickFixed) {
                        Text("Free-floating").tag(false)
                        Text("Fixed position").tag(true)
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text("Movement Controls")
                } footer: {
                    Text("Free-floating: the joystick appears wherever your thumb touches on the left half of the screen. Fixed: the joystick stays anchored at the bottom-left corner.")
                }

                Section {
                    Toggle("Walking head bob", isOn: $walkBob)
                    Toggle("Damage shake & red flash", isOn: $damageEffects)
                } header: {
                    Text("Camera Feel")
                } footer: {
                    Text("Head bob sways the camera realistically while moving. Damage effects shake the camera and flash the screen edges red when you get hurt.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    SettingsView()
}
