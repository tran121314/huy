import SwiftUI

public enum AppTheme {
    public static let background = Color(red: 0.06, green: 0.07, blue: 0.09)
    public static let surface = Color(red: 0.11, green: 0.13, blue: 0.16)
    public static let surfaceElevated = Color(red: 0.15, green: 0.17, blue: 0.21)
    public static let border = Color.white.opacity(0.09)
    public static let textPrimary = Color(red: 0.95, green: 0.96, blue: 0.98)
    public static let textSecondary = Color(red: 0.64, green: 0.68, blue: 0.75)
    public static let accent = Color(red: 0.24, green: 0.68, blue: 0.98)
    public static let warning = Color(red: 0.96, green: 0.65, blue: 0.22)
    public static let danger = Color(red: 0.94, green: 0.30, blue: 0.32)
    public static let success = Color(red: 0.22, green: 0.80, blue: 0.52)
}

public struct StatusPill: View {
    public let text: String
    public let color: Color

    public init(text: String, color: Color) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.16))
            .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
            .clipShape(Capsule())
    }
}