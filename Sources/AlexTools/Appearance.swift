import AppKit
import SwiftUI

// Use the SwiftUI property wrapper with SDKs that also ship a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

enum Palette {
    static let violet = Color(nsColor: adaptive(light: 0x602EC5, dark: 0xB79AFF))
    static let action = Color(red: 0.40, green: 0.23, blue: 0.75)
    static let teal = Color(nsColor: adaptive(light: 0x087F74, dark: 0x54D8C3))
    static let sidebar = Color(nsColor: adaptive(light: 0xEEE8FA, dark: 0x242030))
    static let canvas = Color(nsColor: adaptive(light: 0xF8F7FB, dark: 0x191820))
    static let card = Color(nsColor: adaptive(light: 0xFFFFFF, dark: 0x23222B))
    static let line = Color.primary.opacity(0.10)

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
}
