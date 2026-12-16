import SwiftUI
import Charts
import SinDiskCore

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmUndo: CleanSession?

    var body: some View {
        Group {
            if model.sessions.isEmpty {
                ContentUnavailableView("История пуста", systemImage: "clock",
                                       description: Text("Здесь появятся все очистки за последние 90 дней."))
            } else {
                List {
                    if Set(model.sessions.map { Calendar.current.startOfDay(for: $0.date) }).count >= 3 {
                        Section {
                            FreedChart(sessions: model.sessions)
                                .frame(height: 140)
                                .padding(.vertical, 6)
                        }
                    }
                    Section("Сессии очистки") {
                        ForEach(model.sessions) { s in
                            SessionRow(session: s) { confirmUndo = s }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("История")
        .confirmationDialog("Вернуть файлы сессии на исходные места?",
                            isPresented: Binding(get: { confirmUndo != nil }, set: { if !$0 { confirmUndo = nil } }),
                            presenting: confirmUndo) { s in
            let pending = s.records.contains(where: \.canRetryRecovery)
            let count = Plural.count(s.records.filter(\.canRestore).count, "объект", "объекта", "объектов")
            Button(pending ? "Попробовать восстановить" : "Вернуть \(count)") {
                model.undo(s)
            }
        } message: { session in
            if session.records.contains(where: \.canRetryRecovery) {
                Text("Подключите исходный диск, чтобы SinDisk мог повторить поиск файлов в Корзине.")
            } else {
                Text("Файлы будут перемещены из Корзины на исходные места.")
            }
        }
    }
}

private struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: CleanSession
    let onUndo: () -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let error = session.journalError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            ForEach(session.records) { r in
                HStack {
                    Image(systemName: icon(r.status)).foregroundStyle(color(r.status))
                    VStack(alignment: .leading) {
                        Text(model.displayPath(r.originalPath)).lineLimit(1).truncationMode(.middle)
                        if let m = r.message {
                            Text(m).font(.caption).foregroundStyle(.secondary)
                        } else if r.hasUnverifiedTrash {
                            Text("Старая запись. Файл можно проверить и вернуть вручную в Корзине.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(ByteFormat.string(r.size)).font(.caption).monospacedDigit()
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.headline)
                    Text(session.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if session.undone && !session.canUndo {
                    Text("Отменено").font(.caption).foregroundStyle(.secondary)
                } else if !session.problems.isEmpty {
                    Text("Пропущено: \(session.problems.count)").font(.caption).foregroundStyle(.orange)
                }
                Text(session.freed > 0 ? "≈ \(ByteFormat.string(session.freed))" : "—")
                    .monospacedDigit()
                    .frame(width: 90, alignment: .trailing)
                    .help("Оценка объёма окончательно удалённых объектов")
                if session.canUndo {
                    Button("Отменить", action: onUndo)
                        .frame(width: 96)
                } else {
                    Text(session.undone ? "" : "без отмены")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 96)
                        .help(session.records.contains(where: \.hasUnverifiedTrash)
                              ? "Не удалось подтвердить объект в Корзине"
                              : "У сессии нет подтверждённых объектов для восстановления")
                }
            }
        }
    }

    private func icon(_ s: CleanRecord.Status) -> String {
        switch s {
        case .done: return "checkmark.circle"
        case .skipped: return "forward.circle"
        case .failed: return "xmark.octagon"
        case .restored: return "arrow.uturn.backward.circle"
        }
    }

    private func color(_ s: CleanRecord.Status) -> Color {
        switch s {
        case .done: return .green
        case .skipped: return .secondary
        case .failed: return .red
        case .restored: return .blue
        }
    }
}

/// Оценка объёма окончательно удалённых объектов по дням.
private struct FreedChart: View {
    let sessions: [CleanSession]

    struct Point: Identifiable {
        let day: Date
        let bytes: Int64
        var id: Date { day }
    }

    var body: some View {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: sessions.filter { $0.freed > 0 }) { cal.startOfDay(for: $0.date) }
        let points = grouped.map { Point(day: $0.key, bytes: $0.value.reduce(0) { $0 + $1.freed }) }
            .sorted { $0.day < $1.day }
        VStack(alignment: .leading, spacing: 6) {
            Text("Окончательно удалено по дням (оценка)").font(.headline)
            Chart(points) { p in
                BarMark(x: .value("День", p.day, unit: .day), y: .value("ГБ", Double(p.bytes) / 1e9))
                    .foregroundStyle(Color.accentColor)
            }
            .chartYAxisLabel("ГБ")
        }
    }
}
