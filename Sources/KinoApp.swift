import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UserNotifications

@main struct KinoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var library = Library()
    @StateObject private var updates = AppUpdateController.shared
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("Kino", id: "main") {
            MainView().environmentObject(library)
                .onAppear { delegate.library = library; NSApp.activate(ignoringOtherApps: true) }
                .onOpenURL { library.open($0) }
                .task { updates.checkAutomatically() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in updates.checkAutomatically() }
                .sheet(isPresented: $updates.isPresented) { AppUpdateView(updates: updates, working: library.scanning || library.exporting || library.creatingISO || library.usingMakeMKV || library.analysingBDInfo || library.analysingMediaInfo || library.installingMKVToolNix) }
        }
        .defaultSize(width: 1100, height: 740)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Kino") {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    let credits = NSAttributedString(
                        string: "License: GNU General Public License v3.0 (GPL-3.0)\nIncludes bdinfo-rs \(BDInfoClient.includedVersion) — LGPL-2.1-or-later\nIncludes MediaInfo — © MediaArea.net, BSD-2-Clause",
                        attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
                    )
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Kino", .credits: credits])
                }
                Button("Third-Party Licenses and Source…") {
                    if let folder = Bundle.main.resourceURL?.appendingPathComponent("ThirdParty") { NSWorkspace.shared.open(folder) }
                }
            }
            CommandGroup(after: .appInfo) { Button("Check for Updates…") { openWindow(id: "main"); updates.check() } }
            CommandGroup(replacing: .newItem) {
                Button("Add Blu-ray or MKV Sources…") { library.chooseSource() }.keyboardShortcut("o").disabled(library.exporting || library.scanning || library.creatingISO || library.usingMakeMKV || library.analysingBDInfo || library.analysingMediaInfo || library.installingMKVToolNix)
                Button("Create ISO from Folder…") { library.chooseISOSource() }.disabled(!library.canCreateISO)
                Button("Decrypt Blu-ray…") { library.openMakeMKVPreparation(output: .iso) }.disabled(!library.canPrepareMakeMKV)
                Button("BDInfo Report…") { library.openBDInfo() }.disabled(!library.canOpenBDInfo)
                Button("Media Information…") { library.openMediaInfo() }.keyboardShortcut("i").disabled(!library.canOpenMediaInfo)
                Button("Close Source") { library.closeSource() }.disabled(!library.canCloseSource)
                Button("Close All Sources") { library.closeAllSources() }.disabled(!library.canCloseSource)
                Button("Choose Destination…") { library.chooseDestination() }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(library.exporting || library.creatingISO || library.usingMakeMKV || library.analysingBDInfo || library.analysingMediaInfo || library.installingMKVToolNix)
            }
            CommandMenu("Convert") {
                Button("Create MKV Files") { library.startExport() }.keyboardShortcut("r").disabled(!library.canExport)
                Button("Select Main Feature Only") { library.includeOnlyMain() }.disabled(library.exporting || library.titles.isEmpty || library.isMatroskaSource)
                Divider()
                Button("Show Queue") { library.showJobs = true }.keyboardShortcut("j").disabled(library.jobs.isEmpty || library.creatingISO || library.usingMakeMKV)
            }
        }
        Settings { SettingsView().environmentObject(library) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var library: Library?
    private var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) { UNUserNotificationCenter.current().delegate = self }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([.banner, .sound]) }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in self.library?.showJobs = true; NSApp.activate(ignoringOtherApps: true); completionHandler() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library = library, !terminating else { return .terminateNow }
        if library.installingMKVToolNix {
            let alert = NSAlert()
            alert.messageText = "MKVToolNix is being installed"
            alert.informativeText = "Homebrew needs to finish updating its packages. Kino can quit when the installation finishes."
            alert.addButton(withTitle: "Keep Kino Open"); alert.addButton(withTitle: "Quit When Finished")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        if library.exporting || library.scanning || library.creatingISO || library.usingMakeMKV || library.analysingBDInfo || library.analysingMediaInfo {
            let alert = NSAlert()
            alert.messageText = "Stop the current operation and quit?"
            alert.informativeText = "Completed files are kept. The output currently being created will be discarded."
            alert.addButton(withTitle: "Keep Working"); alert.addButton(withTitle: "Stop and Quit")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        terminating = true
        Task { await AppUpdateController.shared.stopForQuit(); await library.cleanup(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

enum Palette {
    static let accent = Color.accentColor
    static let canvas = Color(nsColor: .textBackgroundColor)
}

/// Programmatic setup requests use the system Settings scene, as does Command-comma.
struct SettingsRequest: View {
    @EnvironmentObject var model: Library
    var body: some View {
        if #available(macOS 14, *) { ModernSettingsRequest() }
        else {
            Color.clear.onChange(of: model.showEngine) { requested in
                guard requested else { return }
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                model.showEngine = false
            }
        }
    }
}

@available(macOS 14, *) private struct ModernSettingsRequest: View {
    @EnvironmentObject var model: Library
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Color.clear.onChange(of: model.showEngine) { _, requested in
            guard requested else { return }
            openSettings()
            model.showEngine = false
        }
    }
}

struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Find a title or M2TS"
        field.setAccessibilityLabel("Find a title or M2TS")
        field.controlSize = .small
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}

struct KinoMark: View {
    var size: CGFloat = 56
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct MainView: View {
    @EnvironmentObject var model: Library
    @State private var dropTarget = false
    var body: some View {
        VStack(spacing: 0) {
            if model.sources.isEmpty { welcome }
            else {
                if model.scanning {
                    HStack { ProgressView().controlSize(.small); Text(model.scanStatus).font(.callout); Spacer(); Button("Cancel") { model.stopScan() } }.padding(12)
                    Divider()
                }
                sourceBrowser
            }
            if model.sessionIssue != nil {
                sessionBanner
            }
            Divider()
            destinationBar
        }
        .frame(minWidth: 840, minHeight: 580)
        .tint(Palette.accent)
        .background(Palette.canvas)
        .background(SettingsRequest())
        .toolbarRole(.editor)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.chooseSource() } label: { Label("Add Sources", systemImage: "folder.badge.plus") }.disabled(model.exporting || model.scanning || model.creatingISO || model.usingMakeMKV || model.analysingBDInfo || model.analysingMediaInfo || model.installingMKVToolNix).help("Add ISO, BDMV or MKV sources (⌘O)")
                Button { if model.creatingISO { model.showISO = true } else { model.chooseISOSource() } } label: {
                    Label(model.creatingISO ? "Creating ISO…" : "Create ISO…", systemImage: "opticaldisc")
                }.disabled(!model.canCreateISO && !model.creatingISO).help("Create an ISO image from a folder")
                Button { model.openMakeMKVPreparation(output: model.usingMakeMKV ? nil : .iso) } label: { Label("Decrypt Blu-ray…", systemImage: "lock.open") }
                    .disabled(!model.canPrepareMakeMKV && !model.usingMakeMKV).help("Create a decrypted ISO, folder or MKV from a Blu-ray disc, ISO or BDMV")
                if model.sourceURL != nil {
                    Button { model.closeSource() } label: { Label("Close Source", systemImage: "xmark.circle") }
                        .disabled(!model.canCloseSource).help("Remove the current source from this preparation")
                }
                if !model.jobs.isEmpty { Button { model.showJobs = true } label: { Label("Queue", systemImage: "list.bullet.rectangle") } }
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTarget) { providers in
            guard !model.exporting, !model.scanning, !model.creatingISO, !model.usingMakeMKV, !model.analysingBDInfo, !model.analysingMediaInfo, !model.installingMKVToolNix, !providers.isEmpty else { return false }
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    let url: URL? = await withCheckedContinuation { continuation in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                    }
                    if let url = url { urls.append(url) }
                }
                model.addSources(urls)
            }
            return true
        }
        .overlay { if dropTarget { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.accent, lineWidth: 3).padding(5).allowsHitTesting(false) } }
        .sheet(isPresented: $model.showJobs) { QueueView().environmentObject(model) }
        .sheet(isPresented: $model.showISO) { ISOCreationView().environmentObject(model) }
        .sheet(isPresented: $model.showMakeMKV) { MakeMKVPreparationView().environmentObject(model) }
        .sheet(isPresented: $model.showBDInfo) { BDInfoReportView().environmentObject(model).interactiveDismissDisabled(model.analysingBDInfo) }
        .sheet(isPresented: $model.showMediaInfo) { MediaInfoReportView().environmentObject(model) }
        .sheet(isPresented: Binding(get: { model.editingChapterID != nil }, set: { if !$0 { model.closeChapterEditor() } })) { ChapterEditorView().environmentObject(model) }
        .sheet(isPresented: $model.showNotes) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Source Notes").font(.title2.bold())
                ScrollView { Text(model.notes.joined(separator: "\n\n")).font(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                Button("Done") { model.showNotes = false }.keyboardShortcut(.defaultAction)
            }.padding(28).frame(width: 600, height: 400)
        }
        .alert("Kino", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var sourceBrowser: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 380)
        } detail: {
            detail.frame(minWidth: 450, maxWidth: .infinity, maxHeight: .infinity)
        }.navigationSplitViewStyle(.balanced)
    }
    private var sessionBanner: some View {
        HStack {
            Label("Preparation could not be saved or restored", systemImage: "exclamationmark.triangle")
            Spacer()
            Button("Details…") { model.settingsTab = 0; model.showEngine = true }
        }.font(.callout).padding(12)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            KinoMark(size: 64)
            Text(model.scanning ? model.sourceName : "Open a Source").font(.title2.weight(.semibold))
            Text(model.scanning ? model.scanStatus : "Drop an ISO, a BDMV folder or an MKV file here.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.scanning {
                ProgressView().controlSize(.small)
                Button("Cancel") { model.stopScan() }
            } else {
                Button("Add Sources…") { model.chooseSource() }.buttonStyle(.borderedProminent).keyboardShortcut("o")
            }
            if model.engine == nil && !model.checkingEngine {
                Divider().frame(width: 280).padding(.top, 12)
                Text("Connect MKVToolNix to get started.").font(.callout).foregroundStyle(.secondary)
                Button("Set Up…") { model.settingsTab = 1; model.showEngine = true }
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.sources.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sources").font(.caption).foregroundStyle(.secondary)
                    Picker("Current source", selection: Binding(get: { model.activeSourceID ?? "" }, set: { model.selectSource($0) })) {
                        ForEach(model.sources) { source in
                            Text(source.name + (source.issue == nil ? "" : " · Unavailable")).tag(source.id)
                        }
                    }.labelsHidden().frame(maxWidth: .infinity)
                }.padding(.horizontal, 12).padding(.top, 12)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(model.sourceName).font(.headline).lineLimit(2).textSelection(.enabled)
                if !model.isMatroskaSource {
                    Picker("Source View", selection: $model.showRaw) { Text("Titles").tag(false); Text("M2TS Files").tag(true) }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                        .onChange(of: model.showRaw) { _ in if !model.visible.contains(where: { $0.id == model.focused }) { model.focused = model.visible.first?.id } }
                    SidebarSearchField(text: $model.search).frame(height: 22)
                }
                HStack {
                    Text(model.isMatroskaSource ? "MKV source" : "\(model.visible.count) titles · longest first").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        if !model.isMatroskaSource { Button("Select Main Feature Only") { model.includeOnlyMain() } }
                        Button("Deselect All") { for id in model.titles.map(\.id) { model.update(id) { $0.included = false } } }
                        if model.preferences.enabled { Button("Apply Language Preferences") { model.applyPreferencesToSelection() } }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 18, height: 18) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Selection Options").accessibilityLabel("Selection Options").disabled(model.exporting)
                }
            }.padding(12)
            Divider()
            List(selection: $model.focused) {
                ForEach(model.visible) { title in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("Include \(title.url.lastPathComponent)", isOn: Binding(get: { title.included }, set: { value in model.update(title.id) { $0.included = value } }))
                            .labelsHidden().toggleStyle(.checkbox).disabled(model.exporting || title.issue != nil).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(title.url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if title.likelyMain { Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary).help("Likely main feature").accessibilityLabel("Likely main feature") }
                                if title.issue != nil { Image(systemName: "exclamationmark.triangle").help(title.issue ?? "") }
                                else if title.id == model.inspecting { ProgressView().controlSize(.mini) }
                            }
                            HStack(spacing: 7) {
                                Text(title.durationLabel).monospacedDigit()
                                Text("·"); Text(title.sizeLabel)
                            }.font(.caption).foregroundStyle(.secondary)
                            if title.inspected && title.issue == nil {
                                Text("\(title.audioCount) audio · \(title.subtitleCount) subtitles").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 3).tag(title.id)
                }
            }.listStyle(.sidebar)
            Divider()
            HStack {
                Text("\(model.selected.count) selected across \(model.sources.count) source\(model.sources.count == 1 ? "" : "s")").font(.caption)
                Spacer()
                if !model.notes.isEmpty { Button { model.showNotes = true } label: { Label("\(model.notes.count)", systemImage: "exclamationmark.bubble") }.buttonStyle(.borderless).help("Source Notes") }
            }.padding(10).background(.bar)
        }
    }

    @ViewBuilder private var detail: some View {
        if let title = model.current {
            GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(title.isMatroska ? "MKV File" : title.isPlaylist ? "Blu-ray Title" : "M2TS File", systemImage: "film").font(.headline).foregroundStyle(.secondary)
                            Spacer()
                            Toggle("Include in Batch", isOn: Binding(get: { title.included }, set: { v in model.update(title.id) { $0.included = v } })).toggleStyle(.checkbox).disabled(model.exporting || title.issue != nil)
                        }
                        TextField("Output Name", text: Binding(get: { title.outputName }, set: { name in model.update(title.id) { $0.outputName = name } }))
                            .font(.title3.weight(.semibold)).textFieldStyle(.roundedBorder).disabled(model.exporting).accessibilityLabel("Output file name").help("Name of this title's MKV file")
                        HStack(spacing: 20) {
                            Label(title.durationLabel, systemImage: "clock")
                            Label(title.sizeLabel, systemImage: "internaldrive")
                            if title.isPlaylist { Label("\(title.clips.count) M2TS", systemImage: "square.stack.3d.up") }
                        }.font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button { model.openInPlayer(title) } label: { Label("Open in \(model.defaultPlayer.name)", systemImage: "play.circle") }
                                .buttonStyle(.bordered).disabled(model.scanning)
                                .help("Open the original source file in \(model.defaultPlayer.name)")
                            Button { model.openMediaInfo() } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.borderless).disabled(!model.canOpenMediaInfo)
                                .help("Media Information (⌘I)").accessibilityLabel("Media Information")
                            if title.isPlaylist, let preview = title.preferredPreview {
                                Text(preview.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            if !title.isMatroska {
                                Button { model.openBDInfo() } label: { Label("BDInfo…", systemImage: "doc.text.magnifyingglass") }
                                    .disabled(!model.canOpenBDInfo).help("Analyse the Blu-ray source with BDInfo")
                            }
                        }
                    }
                    previews(for: title)
                    Divider()
                    if let notice = title.preferenceNotice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                    if let issue = title.issue {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("This title could not be read", systemImage: "exclamationmark.triangle").font(.headline)
                            Text(issue).font(.callout).textSelection(.enabled)
                            Button("Try Again") { model.update(title.id) { $0.inspected = false; $0.issue = nil }; if model.inspecting == nil { model.beginReading() } }.disabled(model.exporting)
                        }
                    } else if !title.inspected {
                        HStack(spacing: 12) { ProgressView().controlSize(.small); Text("Reading audio and subtitle tracks…").foregroundStyle(.secondary) }.padding(.vertical, 30)
                    } else {
                        if let video = title.tracks.first(where: { $0.type == "video" }) {
                            VStack(alignment: .leading, spacing: 8) {
                                detailHeading("Video", symbol: "video")
                                Text(video.detail).font(.callout).foregroundStyle(.secondary)
                                    .padding(.leading, detailContentInset)
                            }
                        }
                        trackGroup("Audio", type: "audio", symbol: "waveform", title: title)
                        trackGroup("Subtitles", type: "subtitles", symbol: "captions.bubble", title: title)
                        HStack(spacing: 8) {
                            detailHeading("Chapters", symbol: "list.number")
                            Toggle(isOn: Binding(get: { title.keepChapters }, set: { value in model.update(title.id) { $0.keepChapters = value } })) {
                                Text("Keep Chapters").font(.callout).foregroundStyle(.secondary)
                            }.toggleStyle(.checkbox).fixedSize().disabled(model.exporting)
                            if title.chapters > 0 { Text("\(title.chapters)").font(.callout).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Edit Chapters…") { model.openChapterEditor(title.id) }.buttonStyle(.borderless).disabled(model.exporting || !title.keepChapters)
                        }
                    }
                    DisclosureGroup("Source Files · \(title.clips.count)") {
                        VStack(alignment: .leading, spacing: 8) {
                            if title.isPlaylist {
                                ForEach(title.previewSources) { preview in
                                    HStack(spacing: 10) {
                                        Text("\(preview.id + 1).").font(.caption.monospacedDigit())
                                        Text(preview.url.lastPathComponent).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                        Spacer(minLength: 8)
                                        Button { model.openInPlayer(title, source: preview) } label: { Label(model.defaultPlayer.name, systemImage: "play") }
                                            .buttonStyle(.borderless).help("Open \(preview.url.lastPathComponent) in \(model.defaultPlayer.name)")
                                            .accessibilityLabel("Open \(preview.url.lastPathComponent) in \(model.defaultPlayer.name)")
                                    }
                                }
                            } else {
                                Text(title.clips.joined(separator: " → ")).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            }
                            Text(title.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if !title.aliases.isEmpty { Text("Identical playlists: " + title.aliases.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }.font(.callout).foregroundStyle(.secondary)
                }.padding(20).frame(width: geometry.size.width, alignment: .leading)
            }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "film.stack").font(.system(size: 38)).foregroundStyle(.tertiary)
                Text(model.activeSource?.issue ?? "Choose a title to see its tracks.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                if model.activeSource?.issue != nil && !model.scanning { Button("Retry Source") { model.retrySource() } }
            }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    @ViewBuilder private func previews(for title: MediaTitle) -> some View {
        if let frames = model.previewFrames[title.id], !frames.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text("Previews").font(.headline); Spacer(); Text(title.preferredPreview?.url.lastPathComponent ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                HStack(alignment: .top, spacing: 10) {
                    ForEach(frames) { frame in
                        VStack(spacing: 5) {
                            if let image = NSImage(data: frame.data) {
                                Image(nsImage: image).resizable().scaledToFit().aspectRatio(16.0 / 9.0, contentMode: .fit).background(Color.black).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityLabel("Source preview at " + frame.timeLabel)
                            }
                            Text(frame.timeLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
        } else if model.loadingPreview == title.id {
            HStack { ProgressView().controlSize(.small); Text("Reading preview images…").font(.callout).foregroundStyle(.secondary) }
        } else if model.ffmpeg == nil {
            Button("Set Up Preview Images…") { model.settingsTab = 2; model.showEngine = true }.buttonStyle(.borderless)
        } else if let issue = model.previewIssues[title.id] {
            Text(issue).font(.caption).foregroundStyle(.secondary)
        }
    }
    private let detailContentInset: CGFloat = 40
    private func detailHeading(_ name: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(name)
        }.font(.headline)
    }
    private func trackGroup(_ name: String, type: String, symbol: String, title: MediaTitle) -> some View {
        let tracks = title.tracks.filter { $0.type == type }
        let external = type == "subtitles" ? title.externalSubtitles : []
        let trackKind = type == "subtitles" ? "subtitle" : "audio"
        let allSelected = tracks.allSatisfy(\.included) && external.allSatisfy(\.included)
        let selections: [Binding<Bool>] = tracks.map { track in
            Binding(get: { track.included }, set: { value in
                model.update(title.id) { t in
                    if let i = t.tracks.firstIndex(where: { $0.id == track.id }) { t.tracks[i].included = value }
                }
            })
        } + external.map { subtitle in
            Binding(get: { subtitle.included }, set: { value in
                model.update(title.id) { t in
                    if let i = t.externalSubtitles.firstIndex(where: { $0.id == subtitle.id }) { t.externalSubtitles[i].included = value }
                }
            })
        }
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                detailHeading(name, symbol: symbol)
                if !selections.isEmpty {
                    Toggle("All \(trackKind) tracks", sources: selections, isOn: \.self)
                        .toggleStyle(.checkbox).labelsHidden().fixedSize()
                        .help("\(allSelected ? "Deselect" : "Select") all \(trackKind) tracks")
                        .disabled(model.exporting)
                }
                Text("\(tracks.filter(\.included).count + external.filter(\.included).count)/\(tracks.count + external.count)").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if type == "subtitles" {
                    Button("Add Subtitles…") { model.chooseSubtitles(for: title.id) }.buttonStyle(.borderless).disabled(model.exporting || model.addingSubtitlesTo != nil)
                }
            }
            VStack(alignment: .leading, spacing: 13) {
                if tracks.isEmpty && external.isEmpty { Text(type == "subtitles" ? "No subtitle tracks found." : "No audio tracks found.").font(.callout).foregroundStyle(.secondary) }
                if !tracks.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            if index > 0 { Divider().padding(.leading, 26) }
                            Toggle(isOn: Binding(get: { track.included }, set: { value in model.update(title.id) { t in if let i = t.tracks.firstIndex(where: { $0.id == track.id }) { t.tracks[i].included = value } } })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.languageName).font(.body.weight(.medium))
                                    Text(track.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }.padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading)
                            }.toggleStyle(.checkbox).padding(.vertical, 6).disabled(model.exporting)
                        }
                    }
                }
                ForEach(external) { subtitle in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Toggle(isOn: Binding(get: { subtitle.included }, set: { value in model.update(title.id) { t in if let i = t.externalSubtitles.firstIndex(where: { $0.id == subtitle.id }) { t.externalSubtitles[i].included = value } } })) {
                                Text(subtitle.url.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
                            }.toggleStyle(.checkbox).help(subtitle.url.path)
                            Spacer(minLength: 6)
                            Button { model.update(title.id) { $0.externalSubtitles.removeAll { $0.id == subtitle.id } } } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.borderless).help("Remove external subtitle").accessibilityLabel("Remove " + subtitle.url.lastPathComponent)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("External · " + subtitle.codec).font(.caption).foregroundStyle(.secondary)
                            TextField("Track name", text: Binding(get: { subtitle.name }, set: { value in model.update(title.id) { t in if let i = t.externalSubtitles.firstIndex(where: { $0.id == subtitle.id }) { t.externalSubtitles[i].name = value } } })).textFieldStyle(.roundedBorder).accessibilityLabel("External subtitle track name")
                            HStack {
                                Text("Language").font(.callout)
                                TextField("und", text: Binding(get: { subtitle.language }, set: { value in model.update(title.id) { t in if let i = t.externalSubtitles.firstIndex(where: { $0.id == subtitle.id }) { t.externalSubtitles[i].language = value } } })).textFieldStyle(.roundedBorder).frame(width: 85).accessibilityLabel("External subtitle language").help("Language code: fr, en, or und for unknown")
                                Spacer()
                                Toggle("Forced", isOn: Binding(get: { subtitle.isForced }, set: { value in model.update(title.id) { t in if let i = t.externalSubtitles.firstIndex(where: { $0.id == subtitle.id }) { t.externalSubtitles[i].isForced = value } } })).toggleStyle(.checkbox)
                            }
                        }.padding(.leading, 26)
                    }.padding(.vertical, 8).disabled(model.exporting)
                }
                if type == "subtitles", model.addingSubtitlesTo == title.id {
                    HStack { ProgressView().controlSize(.small); Text("Reading subtitle files…").font(.callout).foregroundStyle(.secondary) }
                }
            }.padding(.leading, detailContentInset)
        }
    }
    private var destinationBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            Button { model.chooseDestination() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Destination").font(.caption).foregroundStyle(.secondary)
                    Text(model.destination?.path ?? "Choose a destination…").font(.callout).lineLimit(1).truncationMode(.middle)
                }
            }.buttonStyle(.plain).disabled(model.exporting).help("Choose Destination")
            Spacer(minLength: 16)
            Button { model.startExport() } label: {
                Label(model.selected.count > 1 ? "Create \(model.selected.count) MKVs" : "Create MKV", systemImage: "arrow.right")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .tint(.blue)
            .fixedSize()
            .disabled(!model.canExport)
            .help("Create MKV files (⌘R)")
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }
}

struct EngineView: View {
    @EnvironmentObject var model: Library
    var body: some View {
        Form {
            Section("MKVToolNix CLI") {
                if let engine = model.engine {
                    Label(model.engineLabel, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    LabeledContent("Executable") { Text(engine.url.path).font(.caption.monospaced()).textSelection(.enabled) }
                } else {
                    Text(model.engineIssue).foregroundStyle(.secondary).textSelection(.enabled)
                    if !model.installingMKVToolNix {
                        Button("Install MKVToolNix with Homebrew") { model.installMKVToolNix() }
                            .buttonStyle(.borderedProminent).disabled(!model.canInstallMKVToolNix)
                        if model.homebrew == nil {
                            Text("Install Homebrew first, then choose Detect Again.").foregroundStyle(.secondary)
                            Link("Install Homebrew ↗", destination: URL(string: "https://brew.sh/")!)
                        }
                    }
                }
                if model.installingMKVToolNix {
                    HStack { ProgressView().controlSize(.small); Text(model.installStatus) }
                } else if !model.installStatus.isEmpty { Text(model.installStatus).foregroundStyle(.secondary) }
                if let issue = model.installIssue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
                if !model.installLog.isEmpty {
                    DisclosureGroup("Installation Log") {
                        ScrollView { Text(model.installLog).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 140)
                    }
                }
                HStack {
                    Button("Locate mkvmerge…") { model.chooseEngine() }.disabled(model.checkingEngine || model.installingMKVToolNix)
                    Button("Detect Again") { model.homebrew = HomebrewInstaller.discover(); Task { await model.refreshEngine() } }.disabled(model.checkingEngine || model.installingMKVToolNix)
                    if model.checkingEngine { ProgressView().controlSize(.small) }
                }
            }
            Section {
                Link("MKVToolNix on Homebrew ↗", destination: URL(string: "https://formulae.brew.sh/formula/mkvtoolnix")!)
            }
        }.formStyle(.grouped)
    }
}

struct ChapterEditorView: View {
    @EnvironmentObject var model: Library
    private var title: MediaTitle? { model.titles.first { $0.id == model.editingChapterID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Edit Chapters").font(.title2.bold())
            if let title = title {
                Text(title.outputName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if model.loadingChapters {
                    HStack { ProgressView().controlSize(.small); Text("Reading chapter names…") }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = model.chapterError {
                    VStack(alignment: .leading, spacing: 12) { Text(error).textSelection(.enabled); Button("Try Again") { model.openChapterEditor(title.id) } }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if title.chapterEntries.isEmpty {
                    Text("This source has no chapters to rename.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 15) {
                            ForEach(title.chapterEntries) { entry in
                                HStack(alignment: .top, spacing: 14) {
                                    Text(entry.timeLabel).font(.callout.monospacedDigit()).frame(width: 82, alignment: .leading).padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 4) {
                                        TextField("Chapter name", text: Binding(get: { title.chapterRenames[entry.id]?.name ?? entry.name }, set: { model.renameChapter(entry, in: title.id, to: $0) })).textFieldStyle(.roundedBorder).accessibilityLabel("Chapter " + entry.timeLabel + ", " + entry.languageLabel + ", edition \(entry.edition + 1)")
                                        Text((Set(title.chapterEntries.map(\.edition)).count > 1 ? "Edition \(entry.edition + 1) · " : "") + entry.languageLabel).font(.caption).foregroundStyle(.secondary)
                                    }.padding(.leading, CGFloat(entry.depth) * 16)
                                }
                            }
                        }.padding(.vertical, 4)
                    }
                }
                HStack {
                    Button("Reset Names") { model.update(title.id) { $0.chapterRenames = [:] } }.disabled(title.chapterRenames.isEmpty || model.loadingChapters)
                    Spacer()
                    Button("Done") { model.closeChapterEditor() }.keyboardShortcut(.defaultAction)
                }
            } else { Button("Done") { model.closeChapterEditor() } }
        }.padding(20).frame(width: 640, height: 500).tint(Palette.accent)
    }
}

struct MediaInfoReportView: View {
    @EnvironmentObject var model: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Media Information").font(.title2.bold())
            if model.mediaInfoFiles.count > 1 {
                Picker("Source file", selection: Binding(get: { model.mediaInfoFileID }, set: { model.selectMediaInfoFile($0) })) {
                    ForEach(model.mediaInfoFiles) { file in Text(file.url.lastPathComponent).tag(file.id) }
                }.disabled(model.analysingMediaInfo)
            } else if let file = model.mediaInfoFiles.first {
                Text(file.url.lastPathComponent).font(.headline).lineLimit(2).truncationMode(.middle)
            }
            if model.analysingMediaInfo {
                HStack { ProgressView().controlSize(.small); Text(model.cancellingMediaInfo ? "Stopping…" : "Reading media information…") }
                Spacer()
            } else if let report = model.mediaInfoReport {
                ScrollView([.vertical, .horizontal]) {
                    Text(report.text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(Color(nsColor: .textBackgroundColor))
            } else { Spacer() }
            if let issue = model.mediaInfoIssue {
                Text(issue).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Copy Report") { model.copyMediaInfoReport() }.disabled(model.mediaInfoReport == nil)
                Button("Save Report…") { model.saveMediaInfoReport() }.disabled(model.mediaInfoReport == nil)
                Spacer()
                if model.analysingMediaInfo {
                    Button("Cancel") { model.cancelMediaInfo() }.disabled(model.cancellingMediaInfo).keyboardShortcut(.cancelAction)
                } else {
                    if model.mediaInfoReport == nil { Button("Try Again") { model.startMediaInfo() } }
                    Button("Done") { model.showMediaInfo = false }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(minWidth: 720, idealWidth: 850, minHeight: 560, idealHeight: 700)
            .interactiveDismissDisabled(model.analysingMediaInfo)
    }
}

struct BDInfoReportView: View {
    @EnvironmentObject var model: Library
    @State private var showLog = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("BDInfo Report").font(.title2.bold())
            Text(model.bdInfoSourceName).font(.headline).lineLimit(2)
            if model.bdInfoPlaylist != nil {
                Picker("Analyse", selection: $model.bdInfoWholeDisc) {
                    Text(model.bdInfoPlaylist ?? "Selected title").tag(false)
                    Text("Whole Disc").tag(true)
                }.pickerStyle(.segmented).disabled(model.analysingBDInfo)
                    .onChange(of: model.bdInfoWholeDisc) { _ in model.bdInfoReport = nil; model.bdInfoStatus = "" }
            }
            if model.bdInfo == nil {
                Text("The included bdinfo-rs tool is unavailable. Reinstall Kino or choose another executable.").foregroundStyle(.secondary)
                HStack {
                    Button("Locate BDInfo…") { model.chooseBDInfo() }
                    Link("Download bdinfo-rs ↗", destination: BDInfoClient.projectURL)
                }
            }
            if model.analysingBDInfo {
                HStack { ProgressView().controlSize(.small); Text(model.bdInfoStatus).lineLimit(2) }
                Text("The scan reads the source streams and may take several minutes.").font(.callout).foregroundStyle(.secondary)
            } else if !model.bdInfoStatus.isEmpty {
                HStack {
                    Text(model.bdInfoStatus)
                    Spacer()
                    if let report = model.bdInfoReport { Text(report.version).font(.callout) }
                }.foregroundStyle(.secondary)
            }
            if let report = model.bdInfoReport {
                if report.hasWarnings { Label("BDInfo reported scan warnings. Review the report before using its results.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                ScrollView([.vertical, .horizontal]) {
                    Text(report.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(Color(nsColor: .textBackgroundColor)).cornerRadius(6)
                DisclosureGroup("Scan Log", isExpanded: $showLog) {
                    ScrollView { Text(report.log).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100)
                }
            } else { Spacer(minLength: 0) }
            if let issue = model.bdInfoIssue {
                ScrollView { Text(issue).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 130)
            }
            Divider()
            HStack {
                if model.analysingBDInfo {
                    Button(model.cancellingBDInfo ? "Stopping…" : "Cancel") { model.cancelBDInfo() }.disabled(model.cancellingBDInfo).keyboardShortcut(.cancelAction)
                } else {
                    Button("Copy Report") { model.copyBDInfoReport() }.disabled(model.bdInfoReport == nil)
                    Button("Save Report…") { model.saveBDInfoReport() }.disabled(model.bdInfoReport == nil)
                    Spacer()
                    Button("Close") { model.showBDInfo = false }.keyboardShortcut(.cancelAction)
                    Button(model.bdInfoReport == nil ? "Analyse" : "Scan Again") { model.startBDInfo() }
                        .buttonStyle(.borderedProminent).disabled(!model.canRunBDInfo).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(width: 760, height: 560)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: Library
    @ObservedObject private var updates = AppUpdateController.shared
    @Environment(\.openWindow) private var openWindow
    @State private var makeMKVLocationIssue: String?
    var body: some View {
        TabView(selection: $model.settingsTab) {
            general.tabItem { Label("General", systemImage: "gearshape") }.tag(0)
            previewSettings.tabItem { Label("Previews", systemImage: "photo") }.tag(2)
            EngineView().tabItem { Label("MKVToolNix", systemImage: "film") }.tag(1)
            makeMKVSettings.tabItem { Label("MakeMKV", systemImage: "lock.open") }.tag(3)
            bdInfoSettings.tabItem { Label("BDInfo", systemImage: "doc.text.magnifyingglass") }.tag(4)
            mediaInfoSettings.tabItem { Label("MediaInfo", systemImage: "info.circle") }.tag(5)
        }
        .frame(width: 620, height: 520)
        .disabled(model.exporting || model.scanning || model.creatingISO || model.usingMakeMKV || model.analysingBDInfo || model.analysingMediaInfo)
    }
    private var general: some View {
        Form {
            Section("Updates") {
                Toggle("Automatically check for updates", isOn: $updates.automatic)
                Button("Check for Updates…") { openWindow(id: "main"); updates.check() }
            }
            Section("Playback") {
                Picker("Default player", selection: $model.defaultPlayer) {
                    ForEach(MediaPlayer.allCases) { player in Text(player.name).tag(player) }
                }.pickerStyle(.menu)
            }
            Section("Language Preferences") {
                Toggle("Use preferred track languages for new titles", isOn: $model.preferences.enabled)
                Group {
                    TextField("Audio languages", text: $model.preferences.audioLanguages, prompt: Text("fr, en"))
                    TextField("Subtitle languages", text: $model.preferences.subtitleLanguages, prompt: Text("fr"))
                    Toggle("Keep tracks with an unknown language", isOn: $model.preferences.keepUnknown)
                    Text("Language codes separated by commas: fr = French, en = English. Leave subtitles empty to select none.").font(.caption).foregroundStyle(.secondary)
                    Button("Apply to Selected Titles") { model.applyPreferencesToSelection() }.disabled(model.selected.isEmpty)
                }.disabled(!model.preferences.enabled)
            }
            Section("Preparation") {
                Toggle("Restore my preparation when Kino opens", isOn: $model.restorePreparation)
                Toggle("Notify me when a batch finishes", isOn: $model.notifyWhenDone)
                Text("Notifications follow your macOS notification settings.").font(.caption).foregroundStyle(.secondary)
                if let issue = model.sessionIssue {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Try Saving Again") { model.persistNow() }
                }
            }
        }.formStyle(.grouped)
    }
    private var previewSettings: some View {
        Form {
            Section("Preview Images") {
                Text("Three images from the original MKV or M2TS. Blu-ray previews use the longest segment.").foregroundStyle(.secondary)
                if let executable = model.ffmpeg {
                    Label("FFmpeg detected", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    LabeledContent("Executable") { Text(executable.path).font(.caption.monospaced()).textSelection(.enabled) }
                } else { Text("brew install ffmpeg").font(.body.monospaced()).textSelection(.enabled) }
                HStack {
                    Button("Locate ffmpeg…") { model.chooseFFmpeg() }
                    Button("Detect Again") { model.detectFFmpeg() }
                }
            }
        }.formStyle(.grouped)
    }
    private var bdInfoSettings: some View {
        Form {
            Section("bdinfo-rs") {
                Text("bdinfo-rs \(BDInfoClient.includedVersion) is included with Kino and updates with the app.").foregroundStyle(.secondary)
                if let client = model.bdInfo {
                    if client.url != BDInfoClient.bundledExecutable {
                        LabeledContent("Custom Executable") { Text(client.url.path).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                } else { Text("The included bdinfo-rs executable is unavailable. Reinstall Kino or choose another executable.").foregroundStyle(.secondary) }
                HStack {
                    Button("Use Included Version") { model.useIncludedBDInfo() }.disabled(model.bdInfo?.url == BDInfoClient.bundledExecutable)
                    Button("Choose Another Executable…") { model.chooseBDInfo() }
                    Link("bdinfo-rs ↗", destination: BDInfoClient.projectURL)
                }
                if let issue = model.bdInfoIssue { Text(issue).foregroundStyle(.secondary).textSelection(.enabled) }
            }
        }.formStyle(.grouped)
    }
    private var makeMKVSettings: some View {
        Form {
            Section("MakeMKV") {
                Text("Decrypt a Blu-ray disc, ISO or BDMV folder into a complete ISO, folder or selected MKV titles.").foregroundStyle(.secondary)
                if let client = model.makeMKV {
                    Label("makemkvcon found", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    LabeledContent("Executable") { Text(client.url.path).font(.caption.monospaced()).textSelection(.enabled) }
                    Label(client.decryptionLibrary == nil ? "LibMMBD not found — locate the complete MakeMKV.app for ISO/BDMV backups" : "LibMMBD found — ISO/BDMV decryption available", systemImage: client.decryptionLibrary == nil ? "exclamationmark.triangle" : "checkmark.circle").foregroundStyle(.secondary)
                } else { Text("MakeMKV is not installed or could not be found.").foregroundStyle(.secondary) }
                HStack {
                    Button("Locate MakeMKV…") {
                        makeMKVLocationIssue = nil
                        do { try model.chooseMakeMKV() } catch { makeMKVLocationIssue = error.localizedDescription }
                    }
                    Button("Detect Again") { makeMKVLocationIssue = nil; model.detectMakeMKV() }
                    if model.makeMKV?.app != nil { Button("Open MakeMKV") { model.openMakeMKVApp() } }
                }
                if let issue = makeMKVLocationIssue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                }
                Link("Download MakeMKV ↗", destination: URL(string: "https://www.makemkv.com/download/")!)
            }
        }.formStyle(.grouped)
    }
    private var mediaInfoSettings: some View {
        Form {
            Section("MediaInfo") {
                LabeledContent("Version") { Text(MediaInfoClient.includedVersion).textSelection(.enabled) }
                if FileManager.default.isExecutableFile(atPath: MediaInfoClient.bundled.url.path) {
                    LabeledContent("Installation") { Text("Included with Kino").foregroundStyle(.secondary) }
                } else {
                    Label("The included MediaInfo executable is unavailable. Reinstall Kino.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                Link("MediaInfo ↗", destination: URL(string: "https://mediaarea.net/en/MediaInfo")!)
            }
        }.formStyle(.grouped)
    }
}

struct MakeMKVPreparationView: View {
    @EnvironmentObject var model: Library
    private var job: MakeMKVJob? { model.makeMKVJob }
    private var ready: Bool { job?.phase == .ready && !model.usingMakeMKV }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Decrypt Blu-ray").font(.title2.bold())
            Picker("Source type", selection: Binding(get: { model.makeMKVSourceMode }, set: { model.setMakeMKVSourceMode($0) })) {
                Text("ISO or BDMV").tag(0); Text("Blu-ray Disc").tag(1)
            }.pickerStyle(.segmented).labelsHidden().disabled(model.usingMakeMKV)
            if model.makeMKVSourceMode == 0 {
                HStack { Button("Choose Source…") { model.chooseMakeMKVSource() }; if let job = job, !ready { Text(job.input.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) } }
                    .disabled(model.usingMakeMKV)
            } else {
                HStack {
                    Button("Find Discs") { model.findMakeMKVDiscs() }
                    Picker("Drive", selection: $model.selectedMakeMKVDrive) {
                        Text("Choose a drive").tag(Optional<Int>.none)
                        ForEach(model.makeMKVDrives) { drive in Text(drive.label).tag(Optional(drive.id)) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                    Button("Open Disc") { model.inspectSelectedMakeMKVDisc() }.disabled(model.selectedMakeMKVDrive == nil)
                }.disabled(model.usingMakeMKV)
            }
            if !model.makeMKVDriveIssue.isEmpty && model.makeMKVSourceMode == 1 { Text(model.makeMKVDriveIssue).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Divider()
            if model.findingMakeMKVDrives {
                VStack(alignment: .leading, spacing: 12) { Text("Looking for Blu-ray drives…"); ProgressView().progressViewStyle(.linear) }.frame(maxHeight: .infinity)
            } else if let job = job {
                if ready {
                    if job.outputKind == .mkv { titleSelection(job) } else { backupSelection(job) }
                }
                else if job.phase.active {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(model.cancellingMakeMKV ? "Cancelling…" : job.status).lineLimit(2)
                        if let progress = job.progress { ProgressView(value: progress).progressViewStyle(.linear); Text(progress, format: .percent.precision(.fractionLength(0))).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                        else { ProgressView().progressViewStyle(.linear) }
                    }.frame(maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(job.status, systemImage: job.phase == .created ? "checkmark.circle" : "exclamationmark.circle").font(.headline)
                        if job.phase == .created, let output = job.outputs.first {
                            Text((job.outputKind == .mkv ? output.deletingLastPathComponent() : output).path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(job.outputs) }
                        }
                        if !job.details.isEmpty { ScrollView { Text(job.details).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) } }
                        if job.phase == .failed && job.directSource != nil {
                            Text("If this source is already unencrypted, open it directly in Kino to choose titles and tracks without MakeMKV.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if job.unexpectedStop { Link("MakeMKV support ↗", destination: URL(string: "https://forum.makemkv.com/forum/viewtopic.php?t=42490")!) }
                        if job.phase != .created { Button("Back") { model.inspectMakeMKV(job.input) } }
                        Spacer(minLength: 0)
                    }.frame(maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                Text(model.makeMKVSourceMode == 0 ? "Choose an ISO, a Blu-ray folder or a MakeMKV backup." : "Connect a Blu-ray drive, insert your disc and choose Find Discs.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            Divider()
            HStack {
                Text("Output")
                Picker("Output", selection: Binding(get: { model.makeMKVOutput }, set: { model.setMakeMKVOutput($0) })) {
                    ForEach(MakeMKVOutput.allCases) { kind in Text(kind.label).tag(kind) }
                }.labelsHidden().frame(width: 180).disabled(model.usingMakeMKV)
                if model.usingMakeMKV { Button("Cancel") { model.cancelMakeMKV() }.disabled(model.cancellingMakeMKV) }
                Spacer()
                Button("Done") { model.showMakeMKV = false }.disabled(model.usingMakeMKV).keyboardShortcut(.cancelAction)
                if ready {
                    Button(job?.outputKind.action ?? "Create Decrypted ISO") { model.prepareMakeMKVTitles() }.buttonStyle(.borderedProminent).tint(.blue).keyboardShortcut(.defaultAction)
                        .disabled(job?.outputKind == .mkv ? (job?.titles.contains(where: \.included) != true || model.engine == nil) : (job?.input.drive == nil && model.makeMKV?.decryptionLibrary == nil))
                } else if job?.phase == .created {
                    Button("Open in Kino") { model.openPreparedMakeMKVs() }.buttonStyle(.borderedProminent).tint(.blue).keyboardShortcut(.defaultAction)
                } else if job?.phase == .failed && job?.directSource != nil {
                    Button("Open Source in Kino") { model.openMakeMKVSourceInKino() }.buttonStyle(.borderedProminent).tint(.blue).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(minWidth: 700, idealWidth: 740, minHeight: 560, idealHeight: 600).tint(Palette.accent).interactiveDismissDisabled(model.usingMakeMKV)
    }
    private func backupSelection(_ job: MakeMKVJob) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(job.input.name).font(.headline).lineLimit(2).truncationMode(.middle)
            Text("Complete Blu-ray structure, including menus, titles and chapters.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("Save to").frame(width: 72, alignment: .leading)
                Label(model.makeMKVDestination?.lastPathComponent ?? "Choose a folder", systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(model.makeMKVDestination?.path ?? "Choose a folder")
                Spacer(); Button("Choose…") { model.chooseMakeMKVDestination() }
            }
            HStack {
                Text(job.outputKind == .iso ? "ISO name" : "New folder").frame(width: 72, alignment: .leading)
                TextField(job.outputKind == .iso ? "Disc - decrypted.iso" : "Disc - decrypted", text: $model.makeMKVFolderName)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(job.outputKind == .iso ? "Decrypted ISO filename" : "Decrypted backup folder name")
            }
            if job.input.drive == nil && model.makeMKV?.decryptionLibrary == nil {
                Label("Locate the complete MakeMKV.app in Settings → MakeMKV to decrypt an ISO or BDMV folder.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func titleSelection(_ job: MakeMKVJob) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(job.input.name).font(.headline).lineLimit(1).truncationMode(.middle); Spacer(); Text("\(job.titles.filter(\.included).count) of \(job.titles.count) titles").font(.callout).foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(job.titles) { title in
                        Toggle(isOn: Binding(get: { model.makeMKVJob?.titles.first(where: { $0.id == title.id })?.included ?? false }, set: { model.setMakeMKVTitle(title.id, included: $0) })) {
                            VStack(alignment: .leading, spacing: 3) { Text(title.label); Text(title.detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        }.toggleStyle(.checkbox)
                    }
                }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Save to").frame(width: 72, alignment: .leading)
                Text(model.makeMKVDestination?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(); Button("Choose…") { model.chooseMakeMKVDestination() }
            }
            HStack { Text("New folder").frame(width: 72, alignment: .leading); TextField("Folder name", text: $model.makeMKVFolderName).textFieldStyle(.roundedBorder).accessibilityLabel("Prepared MKVs folder name") }
            Text("MakeMKV’s conversion profile controls the extracted tracks. Choose which to keep after opening the MKVs in Kino.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.engine == nil { Text("Connect MKVToolNix in Settings before preparing titles.").font(.callout).foregroundStyle(.secondary) }
        }
    }
}

struct ISOCreationView: View {
    @EnvironmentObject var model: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let job = model.isoJob {
                Label(model.creatingISO ? "Creating ISO" : job.status, systemImage: "opticaldisc").font(.title2.bold())
                Text(job.source.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if model.creatingISO {
                    ProgressView(value: job.progress)
                    HStack {
                        Text(model.cancellingISO ? "Cancelling…" : job.status).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        Text(job.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Text(job.output.path).font(.callout.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                if !job.details.isEmpty {
                    ScrollView { Text(job.details).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                }
                Spacer(minLength: 0)
                HStack {
                    if model.creatingISO {
                        Button(model.cancellingISO ? "Cancelling…" : "Cancel") { model.cancelISO() }.disabled(model.cancellingISO)
                        Spacer()
                    } else {
                        if job.phase == .created { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.output]) } }
                        Spacer()
                        Button("Done") { model.showISO = false }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }.padding(24).frame(width: 620, height: 310).tint(Palette.accent).interactiveDismissDisabled(model.creatingISO)
    }
}

struct QueueView: View {
    @EnvironmentObject var model: Library
    @State private var expanded: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.exporting ? "Creating your MKVs" : "Batch Results").font(.title2.bold())
                    Text("\(model.jobs.filter(\.completed).count) of \(model.jobs.count) created · original quality").foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "film.stack").font(.title).foregroundStyle(Palette.accent)
            }
            if model.jobs.isEmpty {
                Text("No batch tasks").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 15) {
                        ForEach(model.jobs) { job in
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Text(job.output.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(job.state).font(.callout).foregroundStyle(job.phase == .failed ? Color.red : Color.secondary)
                                }
                                ProgressView(value: job.progress).tint(Palette.accent)
                                if job.phase == .running {
                                    TimelineView(.periodic(from: .now, by: 1)) { context in Text(job.remaining(at: context.date) ?? "").font(.caption).foregroundStyle(.secondary) }
                                }
                                HStack {
                                    if !job.details.isEmpty { Button(expanded == job.id ? "Hide Details" : "Show Details") { expanded = expanded == job.id ? nil : job.id }.buttonStyle(.borderless) }
                                    Spacer()
                                    if job.completed {
                                        Button("Open in \(model.defaultPlayer.name)") { model.openFileInPlayer(job.output) }.buttonStyle(.borderless)
                                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.output]) }.buttonStyle(.borderless)
                                    }
                                }.font(.callout)
                                if expanded == job.id { Text(job.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                            }.padding(.vertical, 10)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Button("Clear") { model.clearJobs() }.disabled(!model.canClearJobs).help("Remove finished, failed and cancelled tasks; keep files")
                if model.exporting { Button(model.cancelling ? "Cancelling…" : "Cancel Batch") { model.cancelExport() }.disabled(model.cancelling) }
                else if let folder = model.destination { Button("Open Destination") { NSWorkspace.shared.open(folder) } }
                Spacer()
                Button(model.exporting ? "Run in Background" : "Done") { model.showJobs = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 680, height: 520).tint(Palette.accent)
    }
}
