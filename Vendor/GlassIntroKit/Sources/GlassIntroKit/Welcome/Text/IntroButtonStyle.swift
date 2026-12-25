// Modified by Beam: the prominent button is solid white rather than tinted glass.
//===--- IntroButtonStyle.swift - GlassIntroKit -----------------------------===//
//
// This source file is part of the GlassIntroKit open source project
//
// Copyright (c) 2026 Jiaxu Li
// Licensed under the Apache License, Version 2.0
//
// See LICENSE for license information
//
//===----------------------------------------------------------------------===//

import SwiftUI

extension View {
    /// The intro's buttons: Liquid Glass, or with Reduce Transparency on,
    /// opaque bordered buttons that stay legible over any picture.
    @ViewBuilder
    func introButtonStyle(prominent: Bool, reducesTransparency: Bool) -> some View {
        switch (prominent, reducesTransparency) {
        case (true, _):
            buttonStyle(IntroProminentButtonStyle())
        case (false, false):
            buttonStyle(.glass)
        case (false, true):
            buttonStyle(.bordered)
        }
    }
}

/// White with dark text: it reads the same over every page's light, which
/// goes from blue to orange, and needs no colour of its own.
private struct IntroProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 24)
            .frame(minWidth: 220, minHeight: WelcomeBottom.buttonHeight)
            .background(.white, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
