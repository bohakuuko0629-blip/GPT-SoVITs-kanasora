import SwiftUI

enum FabricTheme {
    static let windowBg = Color(red: 0.968, green: 0.973, blue: 0.982)
    static let cardBg = Color.white
    static let pillBg = Color(red: 0.932, green: 0.941, blue: 0.958)
    static let fieldBg = Color(red: 0.976, green: 0.980, blue: 0.988)
    static let selectedRowBg = Color(red: 0.906, green: 0.950, blue: 1.0)
    static let hoverRowBg = Color(red: 0.948, green: 0.965, blue: 0.992)

    static let ink = Color(red: 0.11, green: 0.14, blue: 0.20)
    static let muted = Color(red: 0.44, green: 0.49, blue: 0.57)
    static let subtle = Color(red: 0.62, green: 0.67, blue: 0.74)

    static let blue = Color(red: 0.19, green: 0.50, blue: 0.96)
    static let blueHover = Color(red: 0.13, green: 0.44, blue: 0.92)
    static let softBlue = Color(red: 0.42, green: 0.66, blue: 0.98)
    static let indigo = Color(red: 0.42, green: 0.45, blue: 0.82)

    static let border = Color(red: 0.885, green: 0.900, blue: 0.925)
    static let borderHover = Color(red: 0.76, green: 0.82, blue: 0.91)
    static let borderFocus = Color(red: 0.19, green: 0.50, blue: 0.96).opacity(0.45)

    static let success = Color(red: 0.12, green: 0.67, blue: 0.46)
    static let warning = Color(red: 0.89, green: 0.58, blue: 0.12)
    static let danger = Color(red: 0.88, green: 0.27, blue: 0.30)

    static var logoGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.55, green: 0.56, blue: 0.88), Color(red: 0.25, green: 0.50, blue: 0.95)],
            startPoint: .topTrailing,
            endPoint: .bottomLeading
        )
    }

    static var tabSpring: Animation {
        .spring(response: 0.28, dampingFraction: 0.84)
    }
}

/// Flowing ribbon emblem for GPT-SoVITS カナソラ
struct KanasoraLogoMark: View {
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle()
                .fill(FabricTheme.logoGradient.opacity(0.14))
                .frame(width: size * 1.18, height: size * 1.18)
            Image(systemName: "wind")
                .font(.system(size: size * 0.68, weight: .semibold))
                .foregroundStyle(FabricTheme.logoGradient)
                .rotationEffect(.degrees(-18))
        }
        .frame(width: size * 1.18, height: size * 1.18)
    }
}

struct FabricCard<Content: View>: View {
    var padding: CGFloat = 16
    var radius: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(FabricTheme.cardBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(FabricTheme.border, lineWidth: 1)
            )
    }
}

/// Primary button with full-bounds hit area, smooth hover tint, and tactile spring press
struct FabricPrimaryButtonStyle: ButtonStyle {
    var enabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, enabled: enabled)
    }

    private struct PrimaryButtonBody: View {
        let configuration: Configuration
        let enabled: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .frame(minHeight: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            !enabled
                                ? FabricTheme.softBlue.opacity(0.55)
                                : (hovered ? FabricTheme.blueHover : FabricTheme.blue)
                        )
                        .shadow(
                            color: enabled && hovered ? FabricTheme.blue.opacity(0.24) : .clear,
                            radius: 6,
                            y: 2
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.easeOut(duration: 0.16), value: hovered)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
                .onHover { hovered = $0 }
        }
    }
}

/// Outline button with full-bounds hit area, smooth hover highlight, and tactile spring press
struct FabricOutlineButtonStyle: ButtonStyle {
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        OutlineButtonBody(configuration: configuration, destructive: destructive)
    }

    private struct OutlineButtonBody: View {
        let configuration: Configuration
        let destructive: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(destructive ? FabricTheme.danger : FabricTheme.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .frame(minHeight: 31)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            hovered
                                ? (destructive ? FabricTheme.danger.opacity(0.08) : FabricTheme.hoverRowBg)
                                : Color.white
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            destructive
                                ? FabricTheme.danger.opacity(hovered ? 0.55 : 0.35)
                                : (hovered ? FabricTheme.borderHover : FabricTheme.border),
                            lineWidth: 1
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.easeOut(duration: 0.15), value: hovered)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
                .onHover { hovered = $0 }
        }
    }
}

/// Smooth full-hit-area pill segment button with sliding active capsule
struct SlidingPillButton: View {
    var title: String
    var active: Bool
    var showCheck: Bool = false
    var namespace: Namespace.ID
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                if showCheck {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FabricTheme.success)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: showCheck)
            .foregroundStyle(active ? FabricTheme.ink : (hovered ? FabricTheme.ink.opacity(0.85) : FabricTheme.muted))
            .padding(.horizontal, 15)
            .padding(.vertical, 7)
            .frame(minHeight: 30)
            .background {
                if active {
                    Capsule()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.07), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "activePill", in: namespace)
                } else if hovered {
                    Capsule()
                        .fill(Color.white.opacity(0.55))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
    }
}

struct SoftTag: View {
    var text: String
    var color: Color = FabricTheme.blue

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.10))
            .clipShape(Capsule())
    }
}
