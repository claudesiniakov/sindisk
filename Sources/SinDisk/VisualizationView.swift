import SwiftUI
import SinDiskCore

enum MapMode: String, CaseIterable, Identifiable {
    case sunburst, treemap, list
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sunburst: return "Кольца"
        case .treemap: return "Плитки"
        case .list: return "Список"
        }
    }
    var icon: String {
        switch self {
        case .sunburst: return "chart.pie"
        case .treemap: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum ColorMode: String, CaseIterable, Identifiable {
    case type, age
    var id: String { rawValue }
    var title: String { self == .type ? "По типу" : "По возрасту" }
}

/// Что сейчас под курсором на карте.
struct HoverTarget: Equatable {
    let node: FileNode
    let otherCount: Int

    static func == (a: HoverTarget, b: HoverTarget) -> Bool {
        a.node === b.node && a.otherCount == b.otherCount
    }
}

struct VisualizationView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("mapMode") private var mode: MapMode = .treemap
    @AppStorage("colorMode") private var colorMode: ColorMode = .type
    @State private var hovered: HoverTarget?
    @State private var hoverPoint: CGPoint = .zero
    @State private var selectedNode: FileNode?

    var body: some View {
        if let root = model.root {
            let focus = model.focus ?? root
            HSplitView {
                VStack(spacing: 0) {
                    MapHeader(focus: focus, mode: $mode, colorMode: $colorMode)
                    Divider()
                    if model.highlightPaths != nil {
                        HighlightBanner()
                    }
                    ZStack(alignment: .topLeading) {
                        switch mode {
                        case .sunburst:
                            SunburstView(focus: focus, colorMode: colorMode, version: model.treeVersion,
                                         hovered: $hovered, hoverPoint: $hoverPoint, selection: $selectedNode)
                        case .treemap:
                            TreemapView(focus: focus, colorMode: colorMode, version: model.treeVersion,
                                        hovered: $hovered, hoverPoint: $hoverPoint, selection: $selectedNode)
                        case .list:
                            NodeListView(focus: focus, selection: $selectedNode)
                        }
                        if mode != .list, let h = hovered {
                            GeometryReader { geo in
                                HoverCard(target: h, root: root)
                                    .fixedSize()
                                    .offset(x: min(hoverPoint.x + 16, max(0, geo.size.width - 260)),
                                            y: min(hoverPoint.y + 16, max(0, geo.size.height - 130)))
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contextMenu { mapContextMenu }
                    Divider()
                    MapSelectionBar(node: selectedNode ?? focus, focus: focus)
                    if mode != .list {
                        Divider()
                        MapLegend(colorMode: colorMode)
                    }
                }
                .frame(minWidth: 560)
                // Лоток появляется, когда в нём что-то есть: пустой он только отнимает место у карты.
                if !model.tray.isEmpty {
                    CleanupTrayView()
                        .frame(minWidth: 240, idealWidth: 290, maxWidth: 380)
                }
            }
            .navigationTitle("Карта диска")
            .onChange(of: focus.id) { _, _ in clearSelection() }
            .onChange(of: mode) { _, _ in clearSelection() }
            .onChange(of: model.treeVersion) { _, _ in clearSelection() }
        } else {
            EmptyScanView()
        }
    }

    private func clearSelection() {
        selectedNode = nil
        hovered = nil
    }

    @ViewBuilder private var mapContextMenu: some View {
        if let h = hovered {
            let node = h.node
            Text(h.otherCount > 0 ? "Мелкие элементы в «\(node.displayName)»" : node.displayName)
            Button("Показать в Finder") { model.reveal([node.path]) }
            Button("Открыть") { model.openItem(node.path) }
            if h.otherCount == 0 {
                Button("Добавить в лоток очистки") { model.addToTray(node) }
                if node.isDirectory {
                    Button("Открыть на карте") { model.open(node) }
                }
            }
        }
    }
}

private struct MapSelectionBar: View {
    @Environment(AppModel.self) private var model
    let node: FileNode
    let focus: FileNode

    var body: some View {
        let verdict = model.safety.check(node.path)
        let inTray = model.tray.contains { $0.path == node.path }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: node.kind.symbol).foregroundStyle(node.kind.color)
                    Text(node.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(ByteFormat.string(node.size))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(node.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(node.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(node.isDirectory ? "Открыть папку" : "Открыть файл") {
                if node.isDirectory, node !== focus {
                    model.open(node)
                } else {
                    model.openItem(node.path)
                }
            }
            .fixedSize()
            Button {
                model.reveal([node.path])
            } label: {
                Label("Показать в Finder", systemImage: "folder")
            }
            .labelStyle(.iconOnly)
            .help("Показать в Finder")
            Button {
                model.addToTray(node)
            } label: {
                Label(inTray ? "В лотке" : "В лоток", systemImage: inTray ? "checkmark" : "tray.and.arrow.down")
            }
            .fixedSize()
            .disabled(inTray || !verdict.isAllowed || node.identity == nil)
            .help(verdict.reason ?? (node.identity == nil ? "Для выбора просканируйте папку снова." : "Добавить в лоток очистки"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

// MARK: - Заголовок: хлебные крошки и режимы

private struct MapHeader: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode
    @Binding var mode: MapMode
    @Binding var colorMode: ColorMode

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.goUp()
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(focus.parent == nil)
            .help("На уровень вверх (⌘↑)")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(focus.ancestry, id: \.id) { node in
                        if node !== focus.ancestry.first {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button(node.displayName) { model.focus = node }
                            .buttonStyle(.plain)
                            .foregroundStyle(node === focus ? .primary : .secondary)
                            .fontWeight(node === focus ? .semibold : .regular)
                    }
                }
            }
            Spacer(minLength: 8)
            Text(ByteFormat.string(focus.size))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Picker("Цвет", selection: $colorMode) {
                ForEach(ColorMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
            Picker("Вид", selection: $mode) {
                ForEach(MapMode.allCases) { m in
                    Label(m.title, systemImage: m.icon).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 230)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct HighlightBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Image(systemName: "highlighter")
            Text("Подсвечены результаты поиска: \(model.highlightPaths?.count ?? 0)")
            Spacer()
            Button("Сбросить подсветку") { model.clearHighlight() }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.1))
    }
}

private struct MapLegend: View {
    let colorMode: ColorMode
    static let ages: [(days: Double, title: String)] = [
        (0, "сегодня"), (30, "месяц"), (365, "год"), (1825, "5 лет и старше"),
    ]

    var body: some View {
        HStack(spacing: 12) {
            // Сетка сама переносит элементы на вторую строку в узком окне — ничего не обрезается.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12, alignment: .leading)],
                      alignment: .leading, spacing: 4) {
                Group {
                    if colorMode == .type {
                        ForEach(FileKind.allCases.filter { $0 != .folder && $0 != .other }) { k in
                            item(k.title, k.color)
                        }
                        item("Папки", branchColor(0, sub: -1, depth: 1), gradient: true)
                    } else {
                        Text("Изменено:").foregroundStyle(.secondary).fixedSize()
                        ForEach(0..<Self.ages.count, id: \.self) { i in
                            item(Self.ages[i].title, ageColor(Date().addingTimeInterval(-Self.ages[i].days * 86_400)))
                        }
                    }
                }
            }
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .help("Клик — открыть папку · клик в центре колец или ⌘↑ — вверх · правый клик — действия с элементом")
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func item(_ title: String, _ color: Color, gradient: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(gradient
                      ? AnyShapeStyle(LinearGradient(colors: [branchColor(0, sub: -1, depth: 1), branchColor(0, sub: 2, depth: 2), branchColor(1, sub: -1, depth: 1)],
                                                     startPoint: .leading, endPoint: .trailing))
                      : AnyShapeStyle(color))
                .frame(width: 12, height: 10)
            Text(title).lineLimit(1)
        }
        .fixedSize()
    }
}

private struct HoverCard: View {
    let target: HoverTarget
    let root: FileNode

    var body: some View {
        let n = target.node
        VStack(alignment: .leading, spacing: 3) {
            if target.otherCount > 0 {
                Text("Мелкие элементы: \(target.otherCount)").font(.headline)
                Text("в папке «\(n.displayName)»").foregroundStyle(.secondary)
            } else {
                Text(n.displayName).font(.headline).lineLimit(1)
                Text(ByteFormat.string(n.size)).font(.title3.weight(.semibold)).monospacedDigit()
                if let p = n.parent, p.size > 0 {
                    Text("\(percent(n.size, p.size)) от «\(p.displayName)» · \(percent(n.size, root.size)) от всего")
                        .foregroundStyle(.secondary)
                }
                if n.isDirectory {
                    Text("\(Plural.count(n.fileCount, "файл", "файла", "файлов"))").foregroundStyle(.secondary)
                }
                if let m = n.modified {
                    Text("Изменён \(m.shortString)").foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: 280, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }

    private func percent(_ a: Int64, _ b: Int64) -> String {
        let v = Double(a) / Double(max(b, 1))
        return v < 0.001 ? "<0,1 %" : v.formatted(.percent.precision(.fractionLength(1)))
    }
}

// MARK: - Раскраска

struct HighlightSet {
    let exact: Set<ObjectIdentifier>
    let all: Set<ObjectIdentifier>

    func contains(_ node: FileNode) -> Bool {
        if all.contains(node.id) { return true }
        var cur = node.parent
        while let n = cur {
            if exact.contains(n.id) { return true }
            cur = n.parent
        }
        return false
    }
}

extension AppModel {
    var highlightSet: HighlightSet? {
        highlightPaths == nil ? nil : HighlightSet(exact: highlightExact, all: highlightAll)
    }
}

/// Хорошо различимые оттенки для веток (шаг золотого сечения), глубже — чуть темнее.
func branchColor(_ branch: Int, sub: Int, depth: Int) -> Color {
    // Ветка задаёт базовый тон, подветка второго уровня сдвигает его — иначе одна большая
    // папка (например, Library) закрашивает всю карту одним цветом.
    let shift = sub >= 0 ? Double(sub + 1) * 0.085 : 0
    let hue = (0.58 + Double(branch) * 0.618_034 + shift).truncatingRemainder(dividingBy: 1)
    return Color(hue: hue, saturation: 0.36 + 0.04 * Double(min(depth, 4)),
                 brightness: max(0.68, 0.93 - 0.05 * Double(depth)))
}

/// Светлее на `amount` (для объёмной заливки плиток).
func lighter(_ color: Color, by amount: CGFloat = 0.35) -> Color {
    let ns = NSColor(color).usingColorSpace(.deviceRGB) ?? NSColor(color)
    return Color(nsColor: ns.blended(withFraction: amount, of: .white) ?? ns)
}

func mapColor(for node: FileNode, branch: Int, sub: Int, depth: Int, colorMode: ColorMode, highlight: HighlightSet?) -> Color {
    var color: Color
    switch colorMode {
    case .type:
        if node.isDirectory, node.kind == .folder {
            color = branchColor(branch, sub: sub, depth: depth)
        } else {
            color = node.kind.color
        }
    case .age:
        color = ageColor(node.modified)
    }
    if let highlight, !highlight.contains(node) {
        color = color.opacity(0.15)
    }
    return color
}

// MARK: - Кольцевая диаграмма

struct SunburstView: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode
    let colorMode: ColorMode
    let version: Int
    @Binding var hovered: HoverTarget?
    @Binding var hoverPoint: CGPoint
    @Binding var selection: FileNode?

    static let rings = 6

    var body: some View {
        let arcs = Sunburst.layout(root: focus, maxDepth: Self.rings)
        let highlight = model.highlightSet
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = max(40, min(geo.size.width, geo.size.height) / 2 - 16)
            let inner = radius * 0.22
            let ring = (radius - inner) / CGFloat(Self.rings)

            Canvas { ctx, _ in
                let separator = Color(nsColor: .windowBackgroundColor)
                for arc in arcs {
                    let r0 = inner + ring * CGFloat(arc.depth - 1)
                    let r1 = r0 + ring - 1
                    var path = Path()
                    path.addArc(center: center, radius: r1, startAngle: .radians(arc.start - .pi / 2),
                                endAngle: .radians(arc.end - .pi / 2), clockwise: false)
                    path.addArc(center: center, radius: r0, startAngle: .radians(arc.end - .pi / 2),
                                endAngle: .radians(arc.start - .pi / 2), clockwise: true)
                    path.closeSubpath()
                    let fill: Color = arc.isOther
                        ? Color.gray.opacity(0.25)
                        : mapColor(for: arc.node, branch: arc.branch, sub: arc.sub, depth: arc.depth, colorMode: colorMode, highlight: highlight)
                    ctx.fill(path, with: .color(fill))
                    ctx.stroke(path, with: .color(separator), lineWidth: 0.6)
                    if !arc.isOther, selection === arc.node {
                        ctx.stroke(path, with: .color(.accentColor), lineWidth: 3)
                    } else if let h = hovered, h.node === arc.node, h.otherCount == arc.otherCount {
                        ctx.stroke(path, with: .color(.primary), lineWidth: 2)
                    }
                }
                // Подписи на крупных сегментах: текст идёт вдоль дуги и не переворачивается.
                for arc in arcs where !arc.isOther && arc.depth <= 4 && ring > 15 {
                    let rMid = inner + ring * (CGFloat(arc.depth) - 0.5)
                    let arcLength = CGFloat(arc.end - arc.start) * rMid
                    let maxChars = Int((arcLength - 10) / 6.2)
                    guard maxChars >= 4 else { continue }
                    let name = arc.node.name
                    let label = name.count > maxChars ? String(name.prefix(maxChars - 1)) + "…" : name
                    let mid = (arc.start + arc.end) / 2
                    var layer = ctx
                    layer.translateBy(x: center.x + rMid * CGFloat(cos(mid - .pi / 2)),
                                      y: center.y + rMid * CGFloat(sin(mid - .pi / 2)))
                    layer.rotate(by: .radians(mid > .pi / 2 && mid < 1.5 * .pi ? mid + .pi : mid))
                    layer.draw(Text(label).font(.caption2.weight(.medium)).foregroundStyle(Color.black.opacity(0.78)),
                               at: .zero)
                }
                let centerCircle = Path(ellipseIn: CGRect(x: center.x - inner + 3, y: center.y - inner + 3,
                                                          width: (inner - 3) * 2, height: (inner - 3) * 2))
                ctx.fill(centerCircle, with: .color(.secondary.opacity(0.1)))
                ctx.draw(Text(focus.displayName).font(.headline), at: CGPoint(x: center.x, y: center.y - 10))
                ctx.draw(Text(ByteFormat.string(focus.size)).font(.title3.monospacedDigit()),
                         at: CGPoint(x: center.x, y: center.y + 12))
                if focus.parent != nil {
                    ctx.draw(Text("↑ вверх").font(.caption).foregroundStyle(.secondary),
                             at: CGPoint(x: center.x, y: center.y + 34))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    hoverPoint = point
                    hovered = target(at: point, center: center, inner: inner, ring: ring, arcs: arcs)
                case .ended:
                    hovered = nil
                }
            }
            .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { event in
                switch event {
                case .first(let value):
                    if hypot(value.location.x - center.x, value.location.y - center.y) < inner {
                        model.goUp()
                    } else if let t = target(at: value.location, center: center, inner: inner, ring: ring, arcs: arcs),
                              t.otherCount == 0 {
                        if t.node.isDirectory { model.open(t.node) } else { model.openItem(t.node.path) }
                    }
                case .second(let value):
                    if hypot(value.location.x - center.x, value.location.y - center.y) < inner {
                        model.goUp()
                    } else {
                        let hit = target(at: value.location, center: center, inner: inner, ring: ring, arcs: arcs)
                        selection = hit?.otherCount == 0 ? hit?.node : nil
                    }
                }
                hovered = nil
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Кольцевая диаграмма папки \(focus.displayName), \(ByteFormat.string(focus.size)). Для чтения с VoiceOver используйте режим «Список».")
    }

    private func target(at p: CGPoint, center: CGPoint, inner: CGFloat, ring: CGFloat, arcs: [SunburstArc]) -> HoverTarget? {
        let dx = Double(p.x - center.x), dy = Double(p.y - center.y)
        let d = hypot(dx, dy)
        guard d >= Double(inner) else { return nil }
        let depth = Int((d - Double(inner)) / Double(ring)) + 1
        guard depth <= Self.rings else { return nil }
        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        guard let arc = Sunburst.hit(arcs, depth: depth, angle: angle) else { return nil }
        return HoverTarget(node: arc.node, otherCount: arc.otherCount)
    }
}

// MARK: - Плитки (treemap)

struct TreemapView: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode
    let colorMode: ColorMode
    let version: Int
    @Binding var hovered: HoverTarget?
    @Binding var hoverPoint: CGPoint
    @Binding var selection: FileNode?

    var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size).insetBy(dx: 6, dy: 6)
            let tiles = Treemap.tiles(for: focus, in: bounds)
            let highlight = model.highlightSet
            Canvas { ctx, _ in
                let ink = Color.black.opacity(0.82)
                let inkSoft = Color.black.opacity(0.55)
                for tile in tiles {
                    let r = tile.rect.insetBy(dx: 1, dy: 1)
                    guard r.width > 1, r.height > 1 else { continue }
                    let base = mapColor(for: tile.node, branch: tile.branch, sub: tile.sub, depth: tile.level,
                                        colorMode: colorMode, highlight: highlight)
                    let shape = Path(roundedRect: r, cornerRadius: tile.isContainer ? 6 : 4)
                    if tile.isContainer {
                        // Рамка папки: светлая подложка и заголовок «имя · размер».
                        ctx.fill(shape, with: .color(base.opacity(0.22)))
                        ctx.stroke(shape, with: .color(base.opacity(0.9)), lineWidth: 1)
                        let headerRect = CGRect(x: r.minX + 6, y: r.minY + 3, width: r.width - 12, height: 15)
                        let sizeText = Text(ByteFormat.string(tile.node.size)).font(.caption2.monospacedDigit())
                        let showSize = r.width > 150
                        ctx.draw(Text(tile.node.name).font(.caption.weight(.semibold)).foregroundStyle(.primary),
                                 in: CGRect(x: headerRect.minX, y: headerRect.minY,
                                            width: headerRect.width - (showSize ? 70 : 0), height: headerRect.height))
                        if showSize {
                            ctx.draw(sizeText.foregroundStyle(.secondary),
                                     at: CGPoint(x: headerRect.maxX, y: headerRect.midY), anchor: .trailing)
                        }
                    } else {
                        // Лист: объёмная заливка сверху вниз.
                        ctx.fill(shape, with: .linearGradient(
                            Gradient(colors: [lighter(base), base]),
                            startPoint: CGPoint(x: r.minX, y: r.minY),
                            endPoint: CGPoint(x: r.minX, y: r.maxY)))
                        ctx.stroke(shape, with: .color(.black.opacity(0.08)), lineWidth: 0.5)
                        if r.width > 48, r.height > 18 {
                            ctx.draw(Text(tile.node.name).font(.caption.weight(.medium)).foregroundStyle(ink),
                                     in: CGRect(x: r.minX + 5, y: r.minY + 3, width: r.width - 10, height: 15))
                        }
                        if r.width > 60, r.height > 36 {
                            ctx.draw(Text(ByteFormat.string(tile.node.size)).font(.caption2.monospacedDigit())
                                        .foregroundStyle(inkSoft),
                                     in: CGRect(x: r.minX + 5, y: r.minY + 18, width: r.width - 10, height: 14))
                        }
                    }
                }
                if let selected = tiles.last(where: { $0.node === selection }) {
                    let r = selected.rect.insetBy(dx: 1, dy: 1)
                    ctx.stroke(Path(roundedRect: r, cornerRadius: selected.isContainer ? 6 : 4),
                               with: .color(.accentColor), lineWidth: 3)
                }
                if let h = hovered, h.node !== selection,
                   let tile = tiles.last(where: { $0.node === h.node }) {
                    let r = tile.rect.insetBy(dx: 1, dy: 1)
                    ctx.stroke(Path(roundedRect: r, cornerRadius: tile.isContainer ? 6 : 4),
                               with: .color(.primary), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    hoverPoint = point
                    hovered = tiles.last(where: { $0.rect.contains(point) }).map { HoverTarget(node: $0.node, otherCount: 0) }
                case .ended:
                    hovered = nil
                }
            }
            .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { event in
                switch event {
                case .first(let value):
                    if let node = tiles.last(where: { $0.rect.contains(value.location) })?.node {
                        if node.isDirectory { model.open(node) } else { model.openItem(node.path) }
                    }
                case .second(let value):
                    selection = tiles.last(where: { $0.rect.contains(value.location) })?.node
                }
                hovered = nil
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Плиточная карта папки \(focus.displayName). Для VoiceOver используйте режим «Список».")
    }
}

// MARK: - Список

struct NodeListView: View {
    @Environment(AppModel.self) private var model
    let focus: FileNode
    @Binding var selection: FileNode?

    var body: some View {
        let items = Array(focus.children.prefix(1000))
        let total = Double(max(focus.size, 1))
        let selectedID = Binding<ObjectIdentifier?>(
            get: { selection?.id },
            set: { id in selection = items.first { $0.id == id } }
        )
        return List(items, id: \.id, selection: selectedID) { node in
            let share = Double(node.size) / total
            HStack(spacing: 12) {
                Image(systemName: node.kind.symbol)
                    .foregroundStyle(node.kind.color)
                    .frame(width: 18)
                Text(node.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SizeBar(fraction: share, color: node.kind.color)
                    .frame(width: 100)
                    .accessibilityHidden(true)
                Text(share.formatted(.percent.precision(.fractionLength(0...1))))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                    .help("Доля объёма папки «\(focus.displayName)»")
                    .accessibilityLabel("Доля текущей папки \(share.formatted(.percent.precision(.fractionLength(0...1))))")
                Text(ByteFormat.string(node.size))
                    .monospacedDigit()
                    .frame(width: 80, alignment: .trailing)
                // Место под стрелку есть у всех строк — колонки не «прыгают» между файлами и папками.
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
                    .opacity(node.isDirectory ? 1 : 0)
            }
            .contentShape(Rectangle())
            .tag(node.id)
            .onTapGesture(count: 2) {
                if node.isDirectory { model.open(node) } else { model.openItem(node.path) }
            }
            .contextMenu {
                Button("Показать в Finder") { model.reveal([node.path]) }
                Button("Открыть") { model.openItem(node.path) }
                Button("Добавить в лоток очистки") { model.addToTray(node) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(node.isDirectory ? "Двойной щелчок открывает папку" : "Двойной щелчок открывает файл")
        }
    }
}

// MARK: - Лоток очистки

struct CleanupTrayView: View {
    @Environment(AppModel.self) private var model
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Лоток очистки").font(.headline)
                Text(model.tray.isEmpty ? "Объекты для удаления"
                                        : "\(Plural.count(model.tray.count, "объект", "объекта", "объектов")) · \(ByteFormat.string(model.trayTotal))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            if model.tray.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Лоток пуст").font(.headline).foregroundStyle(.secondary)
                    Text("Правый клик по плитке или кольцу → «Добавить в лоток очистки». Здесь соберётся всё, что вы решили удалить.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
            List {
                ForEach(model.tray) { item in
                    HStack {
                        FileRowLabel(name: item.name, path: model.displayPath(item.path),
                                     kind: item.isDirectory ? .folder : FileKind(extension: (item.path as NSString).pathExtension))
                        Spacer()
                        Text(ByteFormat.string(item.size)).font(.caption).monospacedDigit()
                        RowActions(path: item.path, showMap: false)
                        Button {
                            model.tray.removeAll { $0.path == item.path }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            }
            Divider()
            HStack {
                Button("Очистить список") { model.tray.removeAll() }
                    .disabled(model.tray.isEmpty)
                Spacer()
                Button("В Корзину") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.tray.isEmpty || model.cleaning)
            }
            .padding(12)
        }
        .confirmationDialog("Переместить в Корзину \(Plural.count(model.tray.count, "объект", "объекта", "объектов")) (\(ByteFormat.string(model.trayTotal)))?",
                            isPresented: $confirm) {
            Button("Переместить в Корзину", role: .destructive) { model.cleanTray() }
        } message: {
            Text("Защищённые системные и личные папки будут пропущены. Отменить можно в «Истории».")
        }
    }
}
