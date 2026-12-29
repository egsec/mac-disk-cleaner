import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var opensAtLogin = true
    @State private var alerts = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Gust").font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(t("Boş disk alanını menü çubuğunda gösterir ve geliştirici araçlarının bıraktığı dosyaları temizler.",
                       "Shows free disk space in the menu bar and clears the files developer tools leave behind."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                point("arrow.clockwise", t("Varsayılan seçimler araçların yeniden oluşturabildiği dosyalardır.",
                                           "The default selection is files that tools can create again."))
                point("hand.raised", t("Haftalık otomatik temizliği açmadıkça hiçbir şey onaysız silinmez.", "Unless you turn on weekly cleaning, nothing is deleted until you confirm."))
                point("lock.open.display", t("Açık olan uygulamaların dosyalarına dokunmaz.", "Files of apps that are open are left alone."))
            }
            VStack(alignment: .leading) {
                Toggle(t("Girişte aç", "Open at login"), isOn: $opensAtLogin)
                Toggle(t("Alan azalınca haber ver", "Tell me when space runs low"), isOn: $alerts)
            }
            HStack {
                Spacer()
                Button(t("Başla", "Get started"), action: finish).prominentGlassButton().controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28).frame(width: 440).tint(.teal).containerBackground(.ultraThinMaterial, for: .window)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.teal).frame(width: 22)
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Preferences.onboarded)
        if opensAtLogin { try? Preferences.setOpensAtLogin(true) }
        if alerts { Task { await model.turnOnAlerts() } }
        close()
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.thresholdGB) private var threshold = 20
    @AppStorage(Preferences.dormantDays) private var days = 30
    @State private var opensAtLogin = Preferences.opensAtLogin
    @AppStorage(Preferences.autoClean) private var autoClean = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle(t("Girişte aç", "Open at login"), isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in
                        guard on != Preferences.opensAtLogin else { return }
                        do { try Preferences.setOpensAtLogin(on) } catch {
                            message = error.localizedDescription
                            opensAtLogin = Preferences.opensAtLogin
                        }
                    }
                Toggle(t("Alan azalınca haber ver", "Tell me when space runs low"), isOn: Binding(
                    get: { model.wantsAlerts },
                    set: { on in if on { Task { await model.turnOnAlerts() } } else { model.wantsAlerts = false } }))
                if model.wantsAlerts, model.notifications.permission == .denied {
                    HStack {
                        Text(t("macOS bildirimleri engelliyor.", "macOS is blocking notifications.")).foregroundStyle(.orange)
                        Spacer()
                        Button(t("Sistem Ayarları'nı aç", "Open System Settings")) { Notifications.openSystemSettings() }
                    }
                } else if let problem = model.notifications.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                if model.alertsAreActive {
                    Button(t("Deneme bildirimi gönder", "Send a test notification")) {
                        Task { await model.notifications.post("test", title: "Gust", body: t("Bildirimler çalışıyor.", "Notifications work.")) }
                    }
                }
                Stepper(t("Eşik: \(threshold) GB", "Threshold: \(threshold) GB"), value: $threshold, in: 5...500, step: 5).disabled(!model.wantsAlerts)
                if let message { Text(message).font(.caption).foregroundStyle(.orange) }
            }
            Section {
                ForEach(model.projectFolders, id: \.self) { folder in
                    HStack {
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(t("Kaldır", "Remove")) { model.projectFolders.removeAll { $0 == folder } }
                    }
                }
                Button(t("Klasör ekle…", "Add folder…")) { model.addProjectFolder() }.disabled(model.isSweeping)
                Stepper(t("\(days) gündür dokunulmamış", "Untouched for \(days) days"), value: $days, in: 7...365, step: 1)
            } header: {
                Text(t("Atıl projeler", "Dormant projects"))
            } footer: {
                note(t("Yalnızca derleme klasörleri listelenir. Kaynak koda dokunulmaz.",
                       "Only build folders are listed. Source code is not touched."))
            }
            Section {
                Toggle(t("Önbellekleri her hafta temizle", "Clear caches every week"), isOn: $autoClean)
                    .onChange(of: autoClean) { _, on in
                        // The first run comes a week after turning it on.
                        if on { UserDefaults.standard.set(Date(), forKey: Preferences.lastAutoClean) }
                    }
            } footer: {
                note(t("Onay sormadan siler. Yalnızca listede işaretli olan ve araçların kendiliğinden yeniden oluşturduğu önbellekleri kapsar; simülatörlere ve projelere dokunmaz.",
                       "Deletes without asking. Covers only ticked caches that tools create again by themselves; simulators and projects are left alone."))
            }
            if !model.hidden.isEmpty {
                Section(t("Gizlenen öğeler", "Hidden items")) {
                    ForEach(model.hidden.sorted { $0.value < $1.value }, id: \.key) { id, title in
                        HStack { Text(title); Spacer(); Button(t("Geri getir", "Show again")) { model.unhide(id) } }
                    }
                }
            }
            if !model.history.isEmpty {
                Section(t("Geçmiş · toplam \(formatBytes(model.totalFreed))", "History · \(formatBytes(model.totalFreed)) in total")) {
                    ForEach(model.history.prefix(10)) { record in
                        LabeledContent(record.date.formatted(date: .abbreviated, time: .shortened)
                                       + (record.automatic ? t(" · otomatik", " · automatic") : ""), value: formatBytes(record.bytes))
                    }
                }
            }
        }
        .formStyle(.grouped).frame(width: 460, height: 560).tint(.teal)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
    }
}

struct BigFoldersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(t("En çok büyüyen klasörler ve Gust'ın temizlemediği, 100 MB ve üzeri klasörler. Buradan hiçbir şey silinmez.",
                   "Folders that grew most, and folders of 100 MB or more that Gust does not clear. Nothing is deleted from here."))
                .foregroundStyle(.secondary).padding()
            Divider()
            if let folders = model.bigFolders {
                List {
                    Section(growthTitle) {
                        if let growth = model.growth {
                            // A folder can be in both sections, and a list needs different identifiers for the two rows.
                            ForEach(growth.folders.prefix(5), id: \.grownID) { folder in
                                row(folder.path, hint: t("Şimdi \(formatBytes(folder.bytes))", "Now \(formatBytes(folder.bytes))"),
                                    size: "+" + formatBytes(folder.grown))
                            }
                            if growth.folders.isEmpty {
                                Text(t("50 MB'tan fazla büyüyen klasör yok.", "No folder grew by more than 50 MB.")).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(t("Boyutlar her gün kaydedilir. İlk karşılaştırma yarın görünür.",
                                   "Sizes are recorded every day. The first comparison appears tomorrow.")).foregroundStyle(.secondary)
                        }
                    }
                    Section(t("En büyükler", "Biggest")) {
                        ForEach(folders) { row($0.path, hint: $0.hint, size: formatBytes($0.bytes)) }
                        if folders.isEmpty { Text(t("Büyük klasör yok", "No big folders")).foregroundStyle(.secondary) }
                    }
                }
            } else {
                ProgressView(t("Klasörler ölçülüyor…", "Measuring folders…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 460, minHeight: 320).tint(.teal)
        .task { await model.scanBigFolders() }
    }

    private var growthTitle: String {
        guard let growth = model.growth else { return t("En çok büyüyenler", "Grew most") }
        return t("Son \(growth.days) günde en çok büyüyenler", "Grew most in the last \(growth.days) days")
    }

    private func row(_ path: String, hint: String?, size: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(size).monospacedDigit().foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless).help(t("Finder'da göster", "Show in Finder"))
            .accessibilityLabel(t("Finder'da göster", "Show in Finder"))
        }
        .padding(.vertical, 3)
    }
}
