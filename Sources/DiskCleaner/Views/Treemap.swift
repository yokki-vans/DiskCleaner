import SwiftUI

/// Squarified treemap (Bruls, Huizing, van Wijk).
enum Squarify {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return values.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { $0 * scale }
        var result: [CGRect] = []
        var r = rect
        var i = 0
        func worst(_ row: [Double], _ w: Double) -> Double {
            let s = row.reduce(0, +)
            guard s > 0, let mx = row.max(), let mn = row.min(), mn > 0 else { return .infinity }
            return max(w * w * mx / (s * s), (s * s) / (w * w * mn))
        }
        while i < areas.count {
            let short = Double(min(r.width, r.height))
            var row = [areas[i]]
            var j = i + 1
            while j < areas.count, worst(row + [areas[j]], short) <= worst(row, short) {
                row.append(areas[j]); j += 1
            }
            let sum = row.reduce(0, +)
            let thick = short > 0 ? sum / short : 0
            if r.width >= r.height {
                var y = Double(r.minY)
                for a in row {
                    let h = thick > 0 ? a / thick : 0
                    result.append(CGRect(x: Double(r.minX), y: y, width: thick, height: h)); y += h
                }
                r = CGRect(x: r.minX + thick, y: r.minY, width: max(0, r.width - thick), height: r.height)
            } else {
                var x = Double(r.minX)
                for a in row {
                    let w = thick > 0 ? a / thick : 0
                    result.append(CGRect(x: x, y: Double(r.minY), width: w, height: thick)); x += w
                }
                r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: max(0, r.height - thick))
            }
            i = j
        }
        return result
    }
}

struct TreemapBlock: Identifiable {
    let id: String
    let node: SizeNode?
    let label: String
    let size: Int64
    let fill: Color
    let text: Color
    let symbol: String?
    var rect: CGRect = .zero
    var inner: [CGRect] = []
}

/// Карта занятого места. Клик по папке — переход внутрь с анимацией приближения.
struct TreemapView: View {
    let node: SizeNode
    var onOpen: (SizeNode) -> Void
    var menu: (SizeNode) -> AnyView
    @Binding var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func blocks(in rect: CGRect) -> [TreemapBlock] {
        let total = max(node.size, 1)
        var list: [TreemapBlock] = []
        var rest: Int64 = 0, restCount = 0, colorIndex = 0
        for (i, c) in node.children.enumerated() {
            if i < 48 && Double(c.size) / Double(total) > 0.003 {
                let pal = DS.treemap[colorIndex % DS.treemap.count]
                if c.isDir { colorIndex += 1 }
                list.append(TreemapBlock(id: c.url.path, node: c, label: c.name, size: c.size,
                                         fill: c.isDir ? pal.fill : Color.gray, text: c.isDir ? pal.text : .white,
                                         symbol: c.isDir ? nil : "doc.fill"))
            } else { rest += c.size; restCount += 1 }
        }
        if node.ownSize > 0 {
            list.append(TreemapBlock(id: "_files", node: nil, label: tr("Files in This Folder"), size: node.ownSize,
                                     fill: Color.secondary.opacity(0.5), text: .primary, symbol: "doc.on.doc"))
        }
        if rest > 0 {
            list.append(TreemapBlock(id: "_rest", node: nil, label: tr("%@ more", restCount), size: rest,
                                     fill: Color.secondary.opacity(0.35), text: .primary, symbol: "ellipsis"))
        }
        list.sort { $0.size > $1.size }
        let rects = Squarify.layout(list.map { Double(max($0.size, 1)) }, in: rect)
        for i in list.indices {
            list[i].rect = rects[i]
            if let n = list[i].node, n.isDir, !n.children.isEmpty, rects[i].width > 70, rects[i].height > 60 {
                let inset = CGRect(x: rects[i].minX + 4, y: rects[i].minY + 40, width: rects[i].width - 8, height: rects[i].height - 44)
                if inset.width > 20, inset.height > 20 {
                    list[i].inner = Squarify.layout(n.children.prefix(24).map { Double(max($0.size, 1)) }, in: inset)
                }
            }
        }
        return list
    }

    var body: some View {
        GeometryReader { geo in
            let bl = blocks(in: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                ForEach(Array(bl.enumerated()), id: \.element.id) { idx, b in
                    tile(b)
                        .frame(width: max(0, b.rect.width - 4), height: max(0, b.rect.height - 4))
                        .offset(x: b.rect.minX + 2, y: b.rect.minY + 2)
                        .opacity(appeared || reduceMotion ? 1 : 0)
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.92, anchor: .topLeading)
                        .animation(reduceMotion ? nil : DS.spring.delay(Double(min(idx, 12)) * 0.025), value: appeared)
                }
            }
        }
        .onAppear { appeared = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Disk usage map: %@", node.name))
    }

    @ViewBuilder
    private func tile(_ b: TreemapBlock) -> some View {
        let isHover = hovered == b.id
        let shape = RoundedRectangle(cornerRadius: min(12, b.rect.width / 6, b.rect.height / 6), style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(LinearGradient(colors: [b.fill.opacity(isHover ? 1 : 0.92), b.fill.opacity(isHover ? 0.85 : 0.72)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            ForEach(Array(b.inner.enumerated()), id: \.offset) { _, r in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5))
                    .frame(width: max(0, r.width - 2), height: max(0, r.height - 2))
                    .offset(x: r.minX - b.rect.minX + 1 - 2, y: r.minY - b.rect.minY + 1 - 2)
            }
            if b.rect.width > 64 && b.rect.height > 36 {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if let s = b.symbol { Image(systemName: s).font(.system(size: 10, weight: .semibold)) }
                        Text(b.label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    Text(Fmt.bytes(b.size)).font(.system(size: 11, weight: .medium, design: .rounded)).opacity(0.85)
                }
                .foregroundStyle(b.text)
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .overlay(shape.strokeBorder(Color.white.opacity(isHover ? 0.9 : 0.25), lineWidth: isHover ? 2 : 0.5))
        .shadow(color: .black.opacity(isHover ? 0.25 : 0), radius: 8, y: 3)
        .scaleEffect(isHover && !reduceMotion ? 1.008 : 1)
        .animation(DS.snappy, value: isHover)
        .contentShape(shape)
        .onHover { h in hovered = h ? b.id : (hovered == b.id ? nil : hovered) }
        .onTapGesture { if let n = b.node, n.isDir { onOpen(n) } }
        .contextMenu { if let n = b.node { menu(n) } }
        .help("\(b.label) — \(Fmt.bytes(b.size))\(b.node?.isDir == true ? tr("\nClick to open") : "")")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(b.label), \(Fmt.bytes(b.size))")
        .accessibilityAddTraits(b.node?.isDir == true ? .isButton : [])
    }
}
