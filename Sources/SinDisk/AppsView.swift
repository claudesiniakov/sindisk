import SwiftUI
import AppKit
import SinDiskCore

/// Деинсталлятор: приложение целиком вместе с кэшами, настройками и контейнерами.
struct AppsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let apps = model.apps
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Поиск приложения", text: Binding(get: { apps.filter }, set: { apps.filter = $0 }))
                        .textFieldStyle(.plain)
                    if apps.loading || apps.measuring { ProgressView().controlSize(.small) }
                    Button {
                        apps.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Обновить список")
                }
                .padding(10)
                Divider()
                List(apps.visibleApps, selection: Binding(get: { apps.selectedID }, set: { apps.select($0) })) { app in
                    AppRow(app: app)
                        .tag(app.id)
                }
                .overlay {
                    if apps.loading && apps.apps.isEmpty { ProgressView("Поиск приложений…") }
                }
                Divider()
                Text(apps.measuring ? "Подсчёт размеров…" : "\(Plural.count(apps.apps.count, "приложение", "приложения", "приложений")) · без встроенных приложений Apple")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 460)

            Group {
                if let app = apps.selected {
                    AppDetail(app: app)
                        .id(app.id)
                } else {
                    ContentUnavailableView("Выберите приложение", systemImage: "square.grid.3x3.square",
                                           description: Text("SinDisk покажет, сколько места оно занимает вместе с кэшами, настройками и данными, и удалит всё разом."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Приложения")
        .onAppear { apps.loadIfNeeded() }
    }
}

private struct AppIcon: View {
    let path: String
    var size: CGFloat = 28

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .frame(width: size, height: size)
    }
}

private struct AppRow: View {
    let app: InstalledApp

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: app.path)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).lineLimit(1)
                Text([app.version.map { "Версия \($0)" }, app.lastUsed.map { "запуск \($0.shortString)" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(app.bundleSize > 0 ? ByteFormat.string(app.bundleSize) : "—")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct AppDetail: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    @State private var confirm = false
    @State private var pending: PendingDeletion?
    @State private var running: Bool?

    private struct PendingDeletion {
        let app: InstalledApp
        let files: [AppFile]
        var size: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    var body: some View {
        let apps = model.apps
        let isRunning = running ?? (apps.runningApp(app) != nil)
        let removalBlocked = isRunning && apps.checked.contains(app.path)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        AppIcon(path: app.path, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.title2.bold())
                            Text([app.version.map { "Версия \($0)" }, app.bundleID].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            HStack(spacing: 8) {
                                if app.isAppStore {
                                    Label("App Store", systemImage: "bag").font(.caption)
                                }
                                if let last = app.lastUsed {
                                    Text("Последний запуск: \(last.formatted(.relative(presentation: .named)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                    }

                    if isRunning {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(removalBlocked ? "Приложение запущено. Завершите его перед удалением." : "Приложение запущено.")
                            Spacer()
                        }
                        .padding(10)
                        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 24) {
                        stat("Приложение", app.bundleSize)
                        stat("Данные и кэши", apps.leftoversTotal)
                        stat("Всего", app.bundleSize + apps.leftoversTotal, accent: true)
                    }

                    if apps.filesLoading {
                        ProgressView("Поиск связанных файлов…").controlSize(.small)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(apps.files.enumerated()), id: \.element.id) { index, file in
                                if index > 0 { Divider().padding(.leading, 40) }
                                AppFileRow(file: file)
                            }
                        }
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                        if apps.files.count == 1 {
                            Text("Связанных файлов в ~/Library не найдено.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                VStack(alignment: .leading) {
                    Text("В Корзину · \(ByteFormat.string(apps.checkedTotal))").font(.headline).monospacedDigit()
                    Text("Файлы можно вернуть через «Историю».")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if removalBlocked {
                    Button("Завершить приложение") { apps.quit(app) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button("Переместить выбранное в Корзину") {
                        let files = apps.files.filter { apps.checked.contains($0.path) }
                        pending = PendingDeletion(app: app, files: files)
                        confirm = !files.isEmpty
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(apps.checked.isEmpty || apps.filesLoading || model.cleaning || model.phase == .scanning)
                }
            }
            .padding(16)
            .background(.bar)
        }
        .task(id: app.id) {
            while !Task.isCancelled {
                running = apps.runningApp(app) != nil
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .confirmationDialog("Переместить в Корзину выбранные файлы (\(ByteFormat.string(pending?.size ?? 0)))?",
                            isPresented: $confirm, presenting: pending) { deletion in
            Button("Переместить в Корзину", role: .destructive) { apps.uninstall(deletion.app, files: deletion.files) }
        } message: { deletion in
            Text(deletion.files.contains(where: { $0.path == deletion.app.path }) && apps.runningApp(deletion.app) != nil
                 ? "Сначала завершите приложение."
                 : "Отменить можно в разделе «История», пока Корзина не очищена.")
        }
    }

    private func stat(_ title: String, _ value: Int64, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(ByteFormat.string(value))
                .font(.title3.weight(accent ? .bold : .semibold))
                .monospacedDigit()
                .foregroundStyle(accent ? Color.accentColor : .primary)
        }
    }
}

private struct AppFileRow: View {
    @Environment(AppModel.self) private var model
    let file: AppFile

    var body: some View {
        let apps = model.apps
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { apps.checked.contains(file.path) },
                set: { on in if on { apps.checked.insert(file.path) } else { apps.checked.remove(file.path) } }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!file.canConfirm)
            .help(file.canConfirm ? "Выбрать объект" : "Не удалось подтвердить объект. Обновите список файлов.")
            VStack(alignment: .leading, spacing: 1) {
                Text(file.kind.title).font(.callout.weight(.medium))
                Text(model.displayPath(file.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(ByteFormat.string(file.size)).monospacedDigit()
            RowActions(path: file.path, showMap: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.reveal([file.path]) }
        .contextMenu { FileContextMenu(path: file.path) }
    }
}
