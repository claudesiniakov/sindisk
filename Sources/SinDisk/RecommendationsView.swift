import SwiftUI
import SinDiskCore

struct RecommendationsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirm = false
    @State private var pending: [Candidate] = []
    @State private var expanded: Set<CleanupCategory> = []

    var body: some View {
        Group {
            if model.root == nil, model.categories.isEmpty {
                EmptyScanView()
            } else if model.analyzing, model.categories.isEmpty {
                ProgressView("Анализ…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.categories.isEmpty {
                ContentUnavailableView("Чисто", systemImage: "checkmark.seal",
                                       description: Text("Ничего лишнего не найдено."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.categories) { result in
                            CategoryCard(result: result, expanded: Binding(
                                get: { expanded.contains(result.category) },
                                set: { if $0 { expanded.insert(result.category) } else { expanded.remove(result.category) } }
                            ))
                        }
                        DevToolsPanel()
                            .padding(.top, 6)
                    }
                    .padding(20)
                }
                .safeAreaInset(edge: .top, spacing: 0) { selectionBar }
                .safeAreaInset(edge: .bottom) { bottomBar }
            }
        }
        .navigationTitle("Рекомендации")
        .confirmationDialog(confirmTitle, isPresented: $confirm, presenting: pending) { items in
            Button(CleanupSelection(items).action, role: .destructive) { model.cleanRecommendations(items) }
        } message: { items in
            Text(confirmMessage(items))
        }
    }

    /// Итог найденного и массовый выбор.
    private var selectionBar: some View {
        let allExpanded = model.categories.allSatisfy { expanded.contains($0.category) }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Найдено \(ByteFormat.string(model.foundTotal)) в \(Plural.count(model.categories.count, "категории", "категориях", "категориях"))")
                    .font(.headline)
                    .monospacedDigit()
                if model.recommendedTotal > 0 {
                    Text("Рекомендовано в Корзину · \(ByteFormat.string(model.recommendedTotal))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(allExpanded ? "Свернуть все" : "Развернуть все") {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expanded = allExpanded ? [] : Set(model.categories.map(\.category))
                }
            }
            Menu {
                Button("Рекомендуемые") { model.selectRecommended() }
                Button("Только низкий риск") { model.selectAll(maxRisk: .low) }
                Button("Всё, кроме высокого риска") { model.selectAll(maxRisk: .medium) }
                    .keyboardShortcut("a")
                Button("Все с переносом в Корзину") { model.selectAll(maxRisk: .high) }
            } label: {
                Label("Выбрать", systemImage: "checklist")
            }
            .fixedSize()
            Button("Снять выбор") { model.selected.removeAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.selected.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var bottomBar: some View {
        let items = model.selectedCandidates
        let summary = CleanupSelection(items)
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(items.isEmpty ? "Ничего не выбрано" : "Выбрано \(Plural.count(items.count, "объект", "объекта", "объектов"))")
                    .font(.headline)
                    .monospacedDigit()
                if let line = summary.trashLine {
                    Label(line, systemImage: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let line = summary.permanentLine {
                    Label(line, systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
            }
            .help("Вложенные выбранные объекты учтены в объёме родительской папки.")
            Spacer()
            if model.cleaning { ProgressView().controlSize(.small) }
            Button(items.isEmpty ? "Очистить выбранное" : summary.action + "…") {
                pending = items
                confirm = !pending.isEmpty
            }
            .buttonStyle(.borderedProminent)
            .tint(summary.permanentCount > 0 ? .red : .accentColor)
            .controlSize(.large)
            .disabled(items.isEmpty || model.cleaning || model.phase == .scanning)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var confirmTitle: String {
        "Очистить \(Plural.count(pending.count, "объект", "объекта", "объектов"))?"
    }

    private func confirmMessage(_ items: [Candidate]) -> String {
        let summary = CleanupSelection(items)
        var lines = [summary.trashLine, summary.permanentLine].compactMap { $0 }
        if summary.trashCount > 0 { lines.append("Перемещение в Корзину можно отменить через «Историю».") }
        if summary.permanentCount > 0 { lines.append("Окончательное удаление нельзя отменить.") }
        if items.contains(where: { $0.category.risk == .high && !$0.category.deletesPermanently }) {
            lines.append("В списке есть файлы высокого риска. Проверьте их перед очисткой.")
        }
        return lines.joined(separator: "\n")
    }
}

private struct CleanupSelection {
    let trashCount: Int
    let permanentCount: Int
    let trashBytes: Int64
    let permanentBytes: Int64

    init(_ items: [Candidate]) {
        let permanent = items.filter { $0.category.deletesPermanently }
        let trash = items.filter { !$0.category.deletesPermanently }
        permanentCount = permanent.count
        permanentBytes = permanent.reduce(0) { $0 + $1.size }
        trashCount = trash.count
        trashBytes = trash.reduce(0) { $0 + $1.size }
    }

    var trashLine: String? { trashCount > 0 ? "В Корзину · \(ByteFormat.string(trashBytes))" : nil }
    var permanentLine: String? {
        permanentCount > 0 ? "Удалится окончательно · \(ByteFormat.string(permanentBytes))" : nil
    }

    var action: String {
        if permanentCount == 0 { return "Переместить в Корзину" }
        if trashCount == 0 { return "Удалить окончательно" }
        return "Очистить выбранное"
    }
}

private struct CategoryCard: View {
    @Environment(AppModel.self) private var model
    let result: CategoryResult
    @Binding var expanded: Bool
    @State private var shown = 50

    var body: some View {
        let available = result.items.filter(\.canConfirm)
        let paths = available.map(\.path)
        let marked = available.filter { model.selected.contains($0.path) }
        let selectedCount = marked.count
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 14)

                Button {
                    if selectedCount == paths.count {
                        model.selected.subtract(paths)
                    } else {
                        model.selected.formUnion(paths)
                    }
                } label: {
                    Image(systemName: selectedCount == 0 ? "square"
                          : selectedCount == paths.count ? "checkmark.square.fill" : "minus.square.fill")
                        .font(.title2)
                        .foregroundStyle(selectedCount == 0 ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(paths.isEmpty)
                .accessibilityLabel(selectedCount == paths.count ? "Снять выбор" : "Выбрать всё")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(result.category.title).font(.headline)
                        RiskBadge(category: result.category)
                    }
                    Text(result.category.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(selectedCount > 0
                         ? "Выбрано \(ByteFormat.string(marked.reduce(0) { $0 + $1.size }))"
                         : "Всего \(ByteFormat.string(result.total))")
                        .font(.headline)
                        .monospacedDigit()
                    Text(selectedCount > 0 ? "\(selectedCount) из \(result.items.count) · всего \(ByteFormat.string(result.total))"
                                           : Plural.count(result.items.count, "объект", "объекта", "объектов"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            }

            if expanded {
                Divider()
                LazyVStack(spacing: 0) {
                    ForEach(Array(result.items.prefix(shown).enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.leading, 70) }
                        CandidateRow(item: item)
                            .padding(.leading, 42)
                            .padding(.trailing, 16)
                            .padding(.vertical, 6)
                    }
                    if result.items.count > shown {
                        Divider()
                        Button("Показать ещё \(min(100, result.items.count - shown)) из \(result.items.count - shown)") {
                            shown += 100
                        }
                        .buttonStyle(.link)
                        .padding(10)
                    }
                }
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.12)))
    }
}

private struct CandidateRow: View {
    @Environment(AppModel.self) private var model
    let item: Candidate

    /// Путь и пояснение; пояснение не повторяет путь.
    private var subtitle: String {
        let path = model.displayPath(item.path)
        guard let note = item.note, note != path else { return path }
        return path + " · " + note
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { model.selected.contains(item.path) },
                set: { on in
                    if on { model.selected.insert(item.path) } else { model.selected.remove(item.path) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!item.canConfirm)
            .help(item.canConfirm ? "Выбрать объект" : "Для выбора нужен полный снимок объекта. Просканируйте папку снова.")
            FileRowLabel(
                name: item.name,
                path: subtitle,
                kind: item.isDirectory ? .folder : FileKind(extension: (item.name as NSString).pathExtension)
            )
            Spacer()
            if let m = item.modified {
                Text(m.shortString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(ByteFormat.string(item.size))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
            RowActions(path: item.path)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.reveal([item.path]) }
        .contextMenu { FileContextMenu(path: item.path) }
        .help("Двойной клик — показать в Finder")
    }
}
