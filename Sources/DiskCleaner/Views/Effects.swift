import SwiftUI

// Эффекты окна очистки. Всё рисуется в Canvas по времени (TimelineView), без таймеров и без влияния на раскладку,
// и выключается при «Уменьшить движение».

/// Мягкий цветной фон окна: два размытых пятна, цвет меняется с этапом (синий → красный → зелёный).
struct SheetBackdrop: View {
    let color: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let o = scheme == .dark ? 0.30 : 0.16
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [color.opacity(o), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color.purple.opacity(o * 0.7), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 460)
        }
        .animation(.easeInOut(duration: 0.8), value: color)
        .ignoresSafeArea()
    }
}

/// Искры, которые отлетают от кольца, пока идёт очистка.
struct SparkleField: View {
    var color: Color
    var radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion { Color.clear } else {
            TimelineView(.animation) { tl in
                Canvas { ctx, size in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let n = 34
                    for i in 0..<n {
                        let seed = Double(i) * 2.399963 // золотой угол — равномерный разброс
                        let speed = 0.18 + 0.22 * (sin(Double(i) * 12.9898) * 0.5 + 0.5)
                        let life = (t * speed + Double(i) / Double(n)).truncatingRemainder(dividingBy: 1)
                        let angle = seed + t * 0.15
                        let dist = Double(radius) * (0.95 + 0.55 * life)
                        let p = CGPoint(x: c.x + cos(angle) * dist, y: c.y + sin(angle) * dist - life * 18)
                        let s = 1.5 + 3.5 * (1 - life)
                        ctx.opacity = sin(life * .pi) * 0.85
                        let rect = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
                        ctx.fill(Path(ellipseIn: rect), with: .color(i % 3 == 0 ? .white : color))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Салют из конфетти при завершении: один раз, около 1.8 с.
struct ConfettiBurst: View {
    let start: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let colors: [Color] = [.green, .mint, .blue, .yellow, .pink, .purple, .orange]

    var body: some View {
        if reduceMotion { Color.clear } else {
            TimelineView(.animation) { tl in
                Canvas { ctx, size in
                    let e = tl.date.timeIntervalSince(start)
                    guard e >= 0, e < 1.9 else { return }
                    let c = CGPoint(x: size.width / 2, y: size.height * 0.42)
                    for i in 0..<70 {
                        let a = Double(i) * 2.399963
                        let v = 260 + 220 * (sin(Double(i) * 7.13) * 0.5 + 0.5)
                        let x = c.x + cos(a) * v * e
                        let y = c.y + sin(a) * v * e * 0.8 + 380 * e * e // гравитация
                        let rot = Angle.radians(e * 9 + Double(i))
                        ctx.opacity = max(0, 1 - e / 1.9)
                        var piece = ctx
                        piece.translateBy(x: x, y: y)
                        piece.rotate(by: rot)
                        let w = i % 2 == 0 ? 8.0 : 5.0, h = i % 2 == 0 ? 4.0 : 5.0
                        piece.fill(Path(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: 1.5),
                                   with: .color(Self.colors[i % Self.colors.count]))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Галочка, которая прорисовывается штрихом.
struct CheckmarkShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.27, y: r.minY + r.height * 0.53))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.43, y: r.minY + r.height * 0.69))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.75, y: r.minY + r.height * 0.35))
        return p
    }
}

/// Большое кольцо прогресса очистки: вращающийся градиент, свечение, искры; по завершении — зелёное с галочкой.
struct CleaningOrb<Center: View>: View {
    let progress: Double
    let done: Bool
    var color: Color = .accentColor
    var lineWidth: CGFloat = 16
    @ViewBuilder var center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double = 0
    @State private var check: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let tint = done ? Color.green : color
            ZStack {
                if !done { SparkleField(color: tint, radius: side / 2 - lineWidth) }
                Circle().stroke(Color.primary.opacity(0.07), lineWidth: lineWidth)
                TimelineView(.animation(paused: done || reduceMotion)) { tl in
                    let spin = reduceMotion || done ? 0 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3 * 360
                    Circle()
                        .trim(from: 0, to: max(0.002, shown))
                        .stroke(AngularGradient(colors: [tint.opacity(0.35), tint, tint.opacity(0.85), tint.opacity(0.35)],
                                                center: .center, angle: .degrees(spin)),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: tint.opacity(0.55), radius: done ? 18 : 12)
                }
                if done {
                    Circle().fill(Color.green.opacity(0.12)).padding(lineWidth * 1.6)
                    CheckmarkShape()
                        .trim(from: 0, to: check)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: lineWidth * 0.75, lineCap: .round, lineJoin: .round))
                        .padding(side * 0.18)
                        .shadow(color: .green.opacity(0.5), radius: 10)
                } else {
                    center
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { shown = progress }
            if done { finish() }
        }
        .onChange(of: progress) { _, v in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { shown = v } }
        .onChange(of: done) { _, d in if d { finish() } }
    }

    /// Кольцо дозаполняется, затем штрихом прорисовывается галочка.
    private func finish() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.8)) { shown = 1 }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.5).delay(0.3)) { check = 1 }
    }
}
