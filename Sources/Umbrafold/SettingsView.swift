import SwiftUI
import UmbrafoldCore

/// The app's only window.
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(_ model: AppModel, pair: UUID? = nil) {
        // Made anew each time, so that it opens with the right folder and nothing stays in memory.
        window?.close()
        let new = NSWindow(
            contentViewController: NSHostingController(rootView: SettingsView(model: model, selected: pair))
        )
        new.title = "Umbrafold Settings"
        new.styleMask = [.titled, .closable, .miniaturizable]
        new.isReleasedWhenClosed = false
        new.center()
        window = new
        NSApp.activate()
        new.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    let model: AppModel
    @State var selected: UUID?
    @State private var opensAtLogin = LoginItem.isOn
    @State private var showsLog = false

    private var engine: SyncEngine? {
        model.engines.first { $0.pair.id == selected } ?? model.engines.first
    }

    var body: some View {
        Form {
            if let engine {
                if model.engines.count > 1 {
                    Picker(
                        "Folder",
                        selection: Binding {
                            engine.pair.id
                        } set: {
                            selected = $0
                        }
                    ) {
                        ForEach(model.engines, id: \.pair.id) { Text($0.pair.name).tag($0.pair.id) }
                    }
                }
                PairSettings(engine: engine, model: model)
            } else {
                welcome
            }
            appSettings
        }
        .formStyle(.grouped)
        .frame(width: 480, height: engine == nil ? 460 : 640)
        .sheet(isPresented: $showsLog) { LogView() }
        .animation(.snappy, value: engine?.pair.id)
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(
                true
            )
            Text("Keep a copy that’s always up to date").font(.title3.weight(.semibold))
            Text(
                "Choose a folder and where its copy goes. Umbrafold then stays in the menu bar and copies every change within a second."
            )
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Add a Folder…", action: model.addFolder).buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.settingsProblem != nil)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var appSettings: some View {
        Section("Umbrafold") {
            Toggle("Open at login", isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, isOn in
                    if isOn != LoginItem.isOn { LoginItem.set(isOn) }
                    opensAtLogin = LoginItem.isOn
                }
            Toggle(
                "Notify me when something needs attention",
                isOn: Binding {
                    model.notifies
                } set: {
                    model.notifies = $0
                    if $0 { Notifier.askForPermission() }
                }
            )
            LabeledContent("Activity") { Button("Show Log…") { showsLog = true } }
        }
    }
}

private struct PairSettings: View {
    let engine: SyncEngine
    let model: AppModel
    @State private var editsSkipped = false

    private var pair: SyncPair { engine.pair }

    private func toggle(_ value: WritableKeyPath<SyncPair, Bool>) -> Binding<Bool> {
        Binding {
            pair[keyPath: value]
        } set: { isOn in
            model.update(engine) { $0[keyPath: value] = isOn }
        }
    }

    var body: some View {
        Section(pair.name) {
            folder("Copy from", pair.source, shownAs: pair.name)
            folder("Copy to", pair.destination, shownAs: destination)
        }
        Section {
            Toggle(
                isOn: Binding {
                    pair.mirrorDeletions
                } set: {
                    model.setMirroring($0, for: engine)
                }
            ) {
                Text("Mirror deletions")
                Text("Files you delete are removed from the copy too.")
            }
            Toggle(isOn: toggle(\.keepDeleted)) {
                Text("Keep deleted files for 30 days")
                Text("They move to an “Umbrafold Archive” folder in the copy first.")
            }
            .disabled(!pair.mirrorDeletions)
            Toggle(isOn: asksBeforeLargeDeletions) {
                Text("Ask before large deletions")
                Text("When more than \(limit.formatted()) items would go at once.")
            }
            .disabled(!pair.mirrorDeletions)
            if pair.mirrorDeletions, pair.maxDeletions > 0 {
                TextField("Largest deletion without asking", value: maxDeletions, format: .number)
            }
            LabeledContent("Skip") {
                Text(skipped).foregroundStyle(.secondary).lineLimit(1)
                Button("Edit…") { editsSkipped = true }
            }
        }
        .sheet(isPresented: $editsSkipped) {
            SkippedItemsView(excludes: pair.excludes) { excludes in model.update(engine) { $0.excludes = excludes } }
        }
    }

    private var destination: String {
        let name = (pair.destination as NSString).lastPathComponent
        return name == pair.place ? name : "\(pair.place) › \(name)"
    }

    private func folder(_ title: String, _ path: String, shownAs name: String) -> some View {
        LabeledContent(title) {
            Button {
                Dialogs.showInFinder(path)
            } label: {
                Label(name, systemImage: "folder").lineLimit(1)
            }
            .buttonStyle(.plain)
            .help(Paths.abbreviated(path))
        }
    }

    private var limit: Int { pair.maxDeletions > 0 ? pair.maxDeletions : SyncPair.defaultMaxDeletions }

    private var asksBeforeLargeDeletions: Binding<Bool> {
        Binding {
            pair.maxDeletions > 0
        } set: { isOn in
            model.update(engine) { $0.maxDeletions = isOn ? SyncPair.defaultMaxDeletions : 0 }
        }
    }

    private var maxDeletions: Binding<Int> {
        Binding {
            pair.maxDeletions
        } set: { number in
            model.update(engine) { $0.maxDeletions = max(1, number) }
        }
    }

    private var skipped: String {
        let names = pair.excludes.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        guard names.count > 3 else { return names.isEmpty ? "Nothing" : names.formatted(.list(type: .and)) }
        return names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
    }
}

private struct SkippedItemsView: View {
    @State private var text: String
    private let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss

    init(excludes: [String], save: @escaping ([String]) -> Void) {
        _text = State(initialValue: excludes.joined(separator: "\n"))
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Items to skip").font(.headline)
            TextEditor(text: $text).font(.body.monospaced()).frame(height: 180).autocorrectionDisabled()
                .clipShape(.rect(cornerRadius: 8))
            Text("One name per line. End it with / to match folders only. * stands for any characters.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Restore Defaults") { text = SyncPair.defaultExcludes.joined(separator: "\n") }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(
                        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private struct LogView: View {
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                Text(text.isEmpty ? "Nothing yet" : text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .defaultScrollAnchor(.bottom)
            .background(.background.secondary, in: .rect(cornerRadius: 8))
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppFiles.log]) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 420)
        // The latest part is what matters, and long texts are slow to show.
        .task { text = String(Log.read().suffix(50_000)) }
    }
}
