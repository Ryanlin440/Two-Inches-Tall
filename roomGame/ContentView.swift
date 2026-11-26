//
//  ContentView.swift
//  Two Inches Tall
//
//  Created by Ryan Lin on 11/25/26.
//

import SwiftUI

struct ContentView: View {
    @State private var engine = GameEngine()

    var body: some View {
        GameScreen(engine: engine)
            .preferredColorScheme(.dark)
    }
}

#Preview {
    ContentView()
}
