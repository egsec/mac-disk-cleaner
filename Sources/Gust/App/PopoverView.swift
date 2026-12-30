import SwiftUI

struct PopoverView: View {
    @Environment(AppModel.self) private var model
    let windows: WindowPresenter
    @AppStorage(Preferences.thresholdGB) private var threshold = 20
    @State private var showsList = true
    @Namespace private var glass

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topBar
            hero
            Divider()
            capacity
            if !model.items.isEmpty, !isFinished { list }
            footer
        }
        .padding(14)
        .frame(width: 300)
        .animation(.snappy(duration: 0.25), value: model.phase)
        .animation(.snappy(duration: 0.25), value: model.selection)
    }

    private var isFinished: Bool { if case .finished = model.phase { true } else { false } }

    // MARK: Top

    private var topBar: some View {
        GlassGroup {
            HStack(spacing: 8) {
                Text(model.space?.volumeName ?? "–").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button { model.scan() } label: {
                    Group {
                        if model.isScanning { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    }
                    .frame(width: 28, height: 28).contentShape(Circle())
                }
                .buttonStyle(.plain).controlGlass(in: Circle()).disabled(model.isScanning || model.isSweeping)
                .help(t("Yeniden tara", "Scan again")).accessibilityLabel(t("Yeniden tara", "Scan again"))
                Menu {
                    Button(t("Proje klasörü ekle…", "Add project folder…")) { model.addProjectFolder() }.disabled(model.isSweeping || model.isTrashing)
                    Button(t("Büyük ve büyüyen klasörler", "Big and growing folders")) { windows.show(.bigFolders) }
                    Divider()
                    Button(t("Ayarlar…", "Settings…")) { windows.show(.settings) }.keyboardShortcut(",")
                    Button(t("Gust'tan çık", "Quit Gust")) { NSApp.terminate(nil) }.keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Circle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().controlGlass(in: Circle())
                .accessibilityLabel(t("Menü", "Menu"))
            }
            .font(.system(size: 13, weight: .medium))
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                switch model.phase {
                case .ready, .confirming:
                    BigNumber(bytes: model.selectedBytes, label: t("seçili", "selected"))
                    subtitle(summary)
                case .sweeping(let done, let total, let title):
                    BigNumber(bytes: model.selectedBytes, label: t("temizleniyor", "clearing"))
                    subtitle("\(title) (\(done + 1)/\(total))")
                case .finished(let outcome):
                    BigNumber(bytes: outcome.freed, label: t("temizlendi", "cleared"))
                    VStack(alignment: .leading, spacing: 4) {
                        if outcome.freed > 0 { Text(outcome.explanation) }
                        if outcome.skipped > 0 {
                            Text(t("\(outcome.skipped) öğe kullanımda olduğu veya silinemediği için atlandı.",
                                   "Skipped \(outcome.skipped) that were in use or could not be deleted."))
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            GlassGroup { action }
        }
    }

    private func subtitle(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
    }

    private var summary: String {
        let names = model.selectedItems.map(\.title)
        if model.items.isEmpty, model.isScanning { return t("Geliştirici dosyaları ölçülüyor…", "Measuring developer files…") }
        if model.items.isEmpty { return t("Temizlenecek bir şey yok.", "There is nothing to clear.") }
        if names.isEmpty { return t("Temizlemek istediklerini işaretle.", "Tick what you want to clear.") }
        let shown = names.prefix(2).joined(separator: ", ")
        let rest = names.count - 2
        return rest > 0 ? t("\(shown) ve \(rest) öğe daha.", "\(shown) and \(rest) more.") : shown + "."
    }

    @ViewBuilder private var action: some View {
        switch model.phase {
        case .sweeping(let done, let total, _):
            ProgressView(value: Double(done), total: Double(total)).tint(.primary).frame(height: 32)
        case .finished:
            Button(t("Tamam", "Done")) { model.phase = .ready }.buttonStyle(PillStyle()).glassMorph("main", in: glass)
        case .ready:
            Button(model.selectedItems.isEmpty ? t("Temizle", "Clear")
                   : t("\(formatBytes(model.selectedBytes)) temizle", "Clear \(formatBytes(model.selectedBytes))")) { model.phase = .confirming }
                .buttonStyle(PillStyle()).glassMorph("main", in: glass).disabled(model.selectedItems.isEmpty)
        case .confirming:
            VStack(alignment: .leading, spacing: 10) {
                Text(erasesSimulators
                     ? t("Dosyalar kalıcı olarak silinir. Simülatörlerdeki uygulama ve veriler geri gelmez.",
                         "Files are deleted permanently. Apps and data in simulators do not come back.")
                     : needsDownload
                     ? t("Kalıcı olarak silinir. Runtime, model ve imajları geri getirmek için yeniden indirmen veya derlemen gerekir.",
                         "Deleted permanently. To get runtimes, models and images back you have to download or build them again.")
                     : t("Dosyalar kalıcı olarak silinir, Çöp Sepeti'ne gitmez.", "Files are deleted permanently and skip the Trash."))
                    .font(.callout).foregroundStyle(erasesSimulators ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(t("Vazgeç", "Cancel")) { model.phase = .ready }
                        .buttonStyle(PillStyle(prominent: false)).glassMorph("cancel", in: glass)
                    Button(t("Sil", "Delete")) { model.sweep() }.buttonStyle(PillStyle(color: .red)).disabled(model.isTrashing).glassMorph("main", in: glass)
                }
            }
        }
    }

    private var erasesSimulators: Bool { model.selectedItems.contains { $0.action == .eraseSimulators } }

    private var needsDownload: Bool {
        model.selectedItems.contains {
            switch $0.action {
            case .deleteRuntime, .removeModel, .removeOllamaModel, .pruneDocker(.images): true
            default: false
            }
        }
    }

    // MARK: Capacity

    @ViewBuilder private var capacity: some View {
        if let space = model.space {
            VStack(spacing: 8) {
                HStack {
                    Text(t("Dolu \(formatBytes(space.total - space.free))", "Used \(formatBytes(space.total - space.free))"))
                    Spacer()
                    Text(t("\(formatBytes(space.free)) boş", "\(formatBytes(space.free)) available"))
                }
                CapacityBar(space: space, selected: model.selectedBytes, found: model.foundBytes)
                if model.selectedBytes > 0 {
                    HStack(spacing: 5) {
                        Circle().fill(.mint).frame(width: 6, height: 6)
                        Text(t("Temizleyince yaklaşık \(formatBytes(space.free + model.selectedBytes)) boş olur",
                               "About \(formatBytes(space.free + model.selectedBytes)) available after clearing"))
                        Spacer()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.callout.weight(.medium)).monospacedDigit()
        }
    }

    // MARK: List

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SelectionToggle(items: model.items, title: t("Tümünü seç", "Select all"))
                Button { withAnimation(.snappy(duration: 0.25)) { showsList.toggle() } } label: {
                    HStack {
                        Text(t("\(model.selectedItems.count)/\(model.items.count) seçili · \(formatBytes(model.foundBytes)) bulundu",
                               "\(model.selectedItems.count) of \(model.items.count) selected · \(formatBytes(model.foundBytes)) found"))
                            .fontWeight(.medium)
                        Spacer()
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).rotationEffect(.degrees(showsList ? 0 : -90))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if showsList {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(CleanupCategory.allCases, id: \.self) { category in
                            let items = model.items.filter { $0.category == category }
                            if !items.isEmpty { CategorySection(category: category, items: items, largest: model.items.first?.bytes ?? 1) }
                        }
                        if model.projectFolders.isEmpty {
                            Button { model.addProjectFolder() } label: {
                                Label(t("Atıl proje ve worktree bul…", "Find dormant projects and worktrees…"), systemImage: "moon.zzz")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing, 10).padding(.vertical, 4)
                }
                .softScrollEdges()
                .frame(height: 180)
            }
        }
        .disabled(model.phase != .ready)
        .animation(.snappy(duration: 0.3), value: model.items.map(\.id))
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Label(footerText, systemImage: model.alertsAreActive ? "bell" : "bell.slash")
                .foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if !model.alertsAreActive {
                Button { Task { await model.turnOnAlerts() } } label: {
                    Text(isDenied ? t("Ayarları aç", "Open Settings") : t("Etkinleştir", "Turn on"))
                        .padding(.horizontal, 12).frame(height: 26).contentShape(Capsule())
                }
                .buttonStyle(.plain).controlGlass()
            }
        }
        .font(.callout)
    }

    private var isDenied: Bool { model.notifications.permission == .denied }

    private var footerText: String {
        if model.alertsAreActive { return t("\(threshold) GB altına inince haber verir", "Alerts you below \(threshold) GB") }
        if isDenied { return t("macOS bildirimleri engelliyor", "Blocked in System Settings") }
        return model.notifications.problem ?? t("Bildirimler kapalı", "Notifications are off")
    }
}

// MARK: - Parts

private struct BigNumber: View {
    let bytes: Int64
    let label: String

    var body: some View {
        let text = formatBytes(bytes)
        let split = text.lastIndex(where: \.isWhitespace) ?? text.endIndex
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text[..<split]).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(value: Double(bytes)))
            Text(text[split...].trimmingCharacters(in: .whitespaces) + " " + label).font(.title3).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}

private struct PillStyle: ButtonStyle {
    var prominent = true
    var color: Color?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold)).monospacedDigit()
            .foregroundStyle(!prominent ? Color.primary : color == nil ? Color(nsColor: .windowBackgroundColor) : .white)
            .frame(maxWidth: .infinity).frame(height: 32)
            .contentShape(Capsule())
            .controlGlass(tint: prominent ? color ?? .primary : nil)
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.75 : 1)
    }
}

private struct CheckStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 9) {
                let filled = configuration.isOn || configuration.isMixed
                RoundedRectangle(cornerRadius: 5)
                    .fill(filled ? Color.primary.opacity(0.9) : Color.primary.opacity(0.12))
                    .overlay {
                        Image(systemName: configuration.isMixed ? "minus" : "checkmark")
                            .font(.system(size: 9, weight: .heavy)).foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            .opacity(filled ? 1 : 0)
                    }
                    .frame(width: 16, height: 16)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// Selects or clears a whole group, and shows a dash when only part of it is selected.
private struct SelectionToggle: View {
    @Environment(AppModel.self) private var model
    let items: [CleanupItem]
    let title: String

    var body: some View {
        let ids = items.filter(\.isSelectable).map(\.id)
        let count = ids.filter(model.selection.contains).count
        // With a partial selection both sources differ, which SwiftUI reports as the mixed state.
        let all = Binding(get: { count == ids.count && count > 0 }, set: { model.setSelected($0, ids) })
        let any = Binding(get: { count > 0 }, set: { _ in })
        Toggle(sources: [all, any], isOn: \.self) { EmptyView() }
            .toggleStyle(CheckStyle())
            .disabled(ids.isEmpty)
            .help(title).accessibilityLabel(title)
    }
}

private struct CategorySection: View {
    @Environment(AppModel.self) private var model
    let category: CleanupCategory
    let items: [CleanupItem]
    let largest: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: category.symbol).frame(width: 16)
                Text(category.title)
                Spacer()
                if items.count > 1 {
                    let ids = items.filter(\.isSelectable).map(\.id)
                    let allOn = ids.allSatisfy(model.selection.contains)
                    Button(allOn ? t("Bırak", "Deselect") : t("Tümü", "Select all")) { model.setSelected(!allOn, ids) }
                        .buttonStyle(.plain).disabled(ids.isEmpty)
                }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
            ForEach(items) { ItemRow(item: $0, share: Double($0.bytes) / Double(max(largest, 1))) }
        }
    }
}

private struct ItemRow: View {
    @Environment(AppModel.self) private var model
    @State private var isExpanded = false
    let item: CleanupItem
    let share: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { item.isSelectable && model.selection.contains(item.id) },
                                     set: { model.setSelected($0, [item.id]) })) {
                    Text(item.title).lineLimit(1).truncationMode(.middle)
                }
                .toggleStyle(CheckStyle()).disabled(!item.isSelectable)
                Spacer(minLength: 4)
                Text(formatBytes(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                Button { withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() } } label: {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 14, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(t("Ayrıntılar", "Details"))
            }
            if let reason = item.keepReason {
                Text(t("Silinemez: \(reason)", "Kept: \(reason)")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).font(.caption).padding(.leading, 25)
            } else if let blocker = item.blockedBy {
                HStack {
                    Text(t("Kullanımda: \(blocker)", "In use: \(blocker)")).foregroundStyle(.orange)
                    Spacer()
                    if let app = model.blockingApp(of: item) {
                        Button(t("Uygulamayı kapat", "Quit app")) { model.quit(app) }.controlSize(.mini)
                    }
                }
                .font(.caption).padding(.leading, 25)
            }
            if isExpanded { details }
        }
        .padding(.vertical, 5)
        .background(alignment: .bottomLeading) {
            // Shows the size relative to the largest item.
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.22)).frame(width: max(2, (geometry.size.width - 25) * share), height: 2)
                    .offset(x: 25, y: geometry.size.height - 2)
            }
        }
        .contextMenu { Button(t("Bir daha gösterme", "Never show this")) { model.hide(item) } }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.detail).fixedSize(horizontal: false, vertical: true)
            ForEach(item.roots, id: \.self) { root in
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)]) } label: {
                    Label((root as NSString).abbreviatingWithTildeInPath, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain).help(t("Finder'da göster", "Show in Finder"))
            }
            Button(t("Bir daha gösterme", "Never show this")) { model.hide(item) }.buttonStyle(.plain).underline()
        }
        .font(.caption).foregroundStyle(.secondary).padding(.leading, 25).padding(.bottom, 4)
    }
}

/// Used space, with the part that would be cleared highlighted at its end.
private struct CapacityBar: View {
    let space: DiskSpace
    let selected: Int64
    let found: Int64

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / Double(max(space.total, 1))
            let used = Double(max(0, space.total - space.free))
            let chosen = min(Double(selected), used)
            let other = min(Double(max(0, found - selected)), used - chosen)
            HStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(0.8)).frame(width: (used - chosen - other) * scale)
                Rectangle().fill(.mint.opacity(0.35)).frame(width: other * scale)
                Rectangle().fill(.mint.gradient).frame(width: chosen * scale)
                Rectangle().fill(.primary.opacity(0.12))
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}
