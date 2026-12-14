import SwiftUI

// MARK: - Токены дизайна

enum DS {
    static let corner: CGFloat = 22
    static let innerCorner: CGFloat = 14
    static let pad: CGFloat = 20
    static let gap: CGFloat = 16

    /// Быстрые микро-взаимодействия (наведение, нажатие) — 150–250 мс.
    static let snappy = Animation.snappy(duration: 0.22)
    /// Появление и смена состояний — мягкая пружина.
    static let spring = Animation.spring(response: 0.45, dampingFraction: 0.85)

    /// Цвет категории по её id — как цветные плитки в Системных настройках.
    static func color(for category: String) -> Color {
        switch category {
        case "caches": return .blue
        case "logs": return .gray
        case "browsers": return .cyan
        case "dev": return .orange
        case "simulators": return .indigo
        case "android": return .green
        case "vms": return .teal
        case "ai": return .purple
        case "downloads": return .pink
        default: return .accentColor
        }
    }

    /// Палитра treemap: системные цвета, с подобранным цветом текста для контраста 4.5:1.
    static let treemap: [(fill: Color, text: Color)] = [
        (.blue, .white), (.orange, .black), (.purple, .white), (.green, .black), (.pink, .white),
        (.teal, .black), (.indigo, .white), (.yellow, .black), (.red, .white), (.mint, .black),
    ]
}

// MARK: - Стекло

extension View {
    /// Стеклянная поверхность: Liquid Glass на macOS 26+, материал на более ранних системах.
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = DS.corner, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            let base: Glass = tint.map { Glass.regular.tint($0.opacity(0.18)) } ?? .regular
            self.glassEffect(interactive ? base.interactive() : base, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    /// Стекло в форме капсулы — для плавающих панелей и «хлебных крошек».
    @ViewBuilder
    func glassCapsule(interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            self.background(.thickMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        }
    }

    /// Карточка контента.
    func card(padding: CGFloat = DS.pad) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface()
    }

    @ViewBuilder
    func prominentGlassButton() -> some View {
        if #available(macOS 26, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent) }
    }

    @ViewBuilder
    func glassButton() -> some View {
        if #available(macOS 26, *) { self.buttonStyle(.glass) } else { self.buttonStyle(.bordered) }
    }

    /// Подъём при наведении (без сдвига соседей) — отключается при «Уменьшить движение».
    func hoverLift(_ enabled: Bool = true) -> some View { modifier(HoverLift(enabled: enabled)) }
}

private struct HoverLift: ViewModifier {
    let enabled: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(enabled && hovering && !reduceMotion ? 1.012 : 1)
            .brightness(enabled && hovering ? 0.02 : 0)
            .animation(DS.snappy, value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Фон

/// Спокойный «живой» фон: размытые цветные пятна медленно дрейфуют, давая стеклу глубину.
struct AuroraBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let o = scheme == .dark ? 0.45 : 0.30
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                blob(.blue, o, size: w * 0.7)
                    .offset(x: phase ? -w * 0.20 : -w * 0.30, y: phase ? -h * 0.30 : -h * 0.18)
                blob(.purple, o * 0.9, size: w * 0.6)
                    .offset(x: phase ? w * 0.32 : w * 0.22, y: phase ? -h * 0.12 : -h * 0.28)
                blob(.teal, o * 0.75, size: w * 0.65)
                    .offset(x: phase ? w * 0.05 : w * 0.18, y: phase ? h * 0.38 : h * 0.28)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { phase = true }
        }
        .accessibilityHidden(true)
    }

    private func blob(_ c: Color, _ opacity: Double, size: CGFloat) -> some View {
        Circle().fill(c.opacity(opacity)).frame(width: size, height: size).blur(radius: 120)
    }
}

// MARK: - Компоненты

/// Цветная плитка с символом — как в Системных настройках.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 36

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white))
            .shadow(color: color.opacity(0.35), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

/// Кольцевой индикатор с анимированным заполнением.
struct RingGauge: View {
    let fraction: Double
    var lineWidth: CGFloat = 18
    var color: Color = .accentColor
    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(AngularGradient(colors: [color.opacity(0.7), color], center: .center, startAngle: .degrees(0), endAngle: .degrees(360 * shown)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 1.1, dampingFraction: 0.8).delay(0.1)) { shown = fraction } }
        .onChange(of: fraction) { _, v in withAnimation(DS.spring) { shown = v } }
    }
}

/// Горизонтальная шкала заполнения.
struct CapacityBar: View {
    let fraction: Double
    var color: Color = .accentColor
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(color.gradient).frame(width: max(height, g.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
        .animation(DS.spring, value: fraction)
    }
}

/// Крупная цифра с плавной сменой значений.
struct BigNumber: View {
    let text: String
    var size: CGFloat = 34
    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(DS.spring, value: text)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 30, weight: .bold))
            Text(subtitle).font(.title3).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Pill: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Плавающая стеклянная панель действий внизу экрана (как в приложениях Apple).
struct FloatingActionBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 14) { content }
            .padding(.leading, 22).padding(.trailing, 8).padding(.vertical, 8)
            .glassCapsule()
            .padding(.bottom, 18)
            .padding(.horizontal, 24)
    }
}

/// Плейсхолдер с мерцанием на время загрузки.
struct Shimmer: View {
    var width: CGFloat = 80
    var height: CGFloat = 14
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2)
            .fill(Color.primary.opacity(on ? 0.14 : 0.06))
            .frame(width: width, height: height)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { on = true }
            }
            .accessibilityLabel(tr("Loading"))
    }
}
