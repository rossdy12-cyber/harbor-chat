import SwiftUI

/// Gothic vampire palette: oxblood on near-black, crimson DeepAI accent, regal violet Antigravity accent.
enum Theme {
    static let bg      = Color(red: 0.039, green: 0.020, blue: 0.020)   // #0A0505
    static let panel   = Color(red: 0.078, green: 0.039, blue: 0.039)   // #140A0A
    static let line    = Color(red: 0.200, green: 0.090, blue: 0.090)   // #331717
    static let ink     = Color(red: 0.941, green: 0.863, blue: 0.847)   // #F0DCD8
    static let dim     = Color(red: 0.627, green: 0.502, blue: 0.502)   // #A08080
    static let red     = Color(red: 0.843, green: 0.149, blue: 0.239)   // #D7263D
    static let oxblood = Color(red: 0.545, green: 0.000, blue: 0.000)   // #8B0000
    static let agy     = Color(red: 0.655, green: 0.510, blue: 1.000)   // #A782FF
    static let ok      = Color(red: 0.239, green: 0.863, blue: 0.518)
    static let warn    = Color(red: 1.000, green: 0.776, blue: 0.361)
    static let err     = Color(red: 1.000, green: 0.361, blue: 0.361)

    static func typeIcon(_ kind: String) -> String {
        switch kind {
        case "user":      return "person.fill"
        case "assistant": return "sparkles"
        case "error":     return "exclamationmark.triangle"
        case "tool":      return "wrench.and.screwdriver"
        default:          return "circle.fill"
        }
    }

    static func tint(_ kind: String) -> Color {
        switch kind {
        case "user":      return Color(red: 1.0, green: 0.851, blue: 0.627)
        case "assistant": return ink
        case "error":     return err
        case "tool":      return Color(red: 0.624, green: 0.831, blue: 1.0)
        default:          return dim
        }
    }
}

struct HairlineRule: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1)
    }
}

struct BloodBackground: View {
    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.oxblood.opacity(0.28), .clear],
                           center: .topLeading, startRadius: 8, endRadius: 420)
            RadialGradient(colors: [Theme.red.opacity(0.10), .clear],
                           center: .bottomTrailing, startRadius: 8, endRadius: 320)
        }
        .ignoresSafeArea()
    }
}
