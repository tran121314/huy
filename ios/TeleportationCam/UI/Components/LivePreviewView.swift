import SwiftUI

public struct LivePreviewView: View {
    public let image: CGImage?
    public let emptyText: String
    public let gestureProgress: Double
    public let isPrivacyLocked: Bool

    public init(image: CGImage?, emptyText: String = "Bật camera để bắt đầu", gestureProgress: Double = 0, isPrivacyLocked: Bool = false) {
        self.image = image
        self.emptyText = emptyText
        self.gestureProgress = gestureProgress
        self.isPrivacyLocked = isPrivacyLocked
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black)

            if let image {
                Image(decorative: image, scale: 1.0, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                VStack(spacing: 10) {
                    Image(systemName: isPrivacyLocked ? "lock.shield.fill" : "video.slash")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundColor(AppTheme.textSecondary)
                    Text(emptyText)
                        .font(.subheadline)
                        .foregroundColor(AppTheme.textSecondary)
                }
            }

            if gestureProgress > 0.02 && !isPrivacyLocked {
                VStack {
                    Spacer()
                    ProgressView(value: min(max(gestureProgress, 0), 1))
                        .tint(AppTheme.accent)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isPrivacyLocked ? AppTheme.warning.opacity(0.6) : AppTheme.border, lineWidth: 1)
        )
    }
}