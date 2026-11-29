import SwiftUI

/// Liquid Glass where the system has it (macOS 26 and later), with a plain
/// material fallback so the app still runs on macOS 14 and 15.
extension View {

    /// A rounded glass panel. Used for the cards that hold each screen's content.
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = 18, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0.opacity(0.18)) } ?? .regular,
                             in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(tint.opacity(0.10))
                        }
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6))
            }
        }
    }

    /// A glass button, or a bordered one before macOS 26.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// One block of content on a screen: an optional heading, then the content on a
/// glass panel.
struct Card<Content: View>: View {
    let title: String?
    let systemImage: String?
    var tint: Color? = nil
    @ViewBuilder let content: Content

    init(_ title: String? = nil,
         systemImage: String? = nil,
         tint: Color? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                        .font(.headline)
                        .labelStyle(CardHeadingLabelStyle())
                } else {
                    Text(title).font(.headline)
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(tint: tint)
    }
}

private struct CardHeadingLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .foregroundStyle(.tint)
                .frame(width: 20)
            configuration.title
        }
    }
}

/// Groups glass shapes so they blend into each other instead of stacking as
/// separate panes. A plain container before macOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// The soft wash behind every detail screen. Glass needs something behind it to
/// pick up colour, and a flat window background leaves it looking grey.
struct PaneBackground: View {
    var tint: Color = .accentColor

    var body: some View {
        LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.04), .clear],
                       startPoint: .top, endPoint: .center)
            .ignoresSafeArea()
    }
}

/// The shared layout for a detail screen: a large title, an optional subtitle,
/// then the content in a centred column.
struct Screen<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var tint: Color = .accentColor
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.largeTitle.weight(.bold))
                    if let subtitle {
                        Text(subtitle)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 4)

                content
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { PaneBackground(tint: tint) }
    }
}
