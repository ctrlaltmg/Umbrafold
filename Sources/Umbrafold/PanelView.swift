import SwiftUI
import UmbrafoldCore

/// What opens from the menu bar.
struct PanelView: View {
    let model: AppModel
    @State var opened: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if let problem = model.settingsProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(10)
            }
            ForEach(model.engines, id: \.pair.id) { engine in
                PairRow(engine: engine, model: model, isOpened: opened == engine.pair.id) {
                    withAnimation(.snappy(duration: 0.25)) {
                        opened = opened == engine.pair.id ? nil : engine.pair.id
                    }
                }
            }
            if !model.engines.isEmpty { Divider().padding(.horizontal, 10).padding(.vertical, 2) }
            footer
        }
        .padding(8)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Umbrafold").font(.headline)
                Text(model.status.title).font(.caption).foregroundStyle(.secondary).contentTransition(.opacity)
            }
            Spacer()
            if !model.engines.isEmpty {
                Button("Sync Everything Now", systemImage: "arrow.clockwise") { model.syncEverything() }
                    .disabled(model.isPaused)
                Button(
                    model.isPaused ? "Resume" : "Pause",
                    systemImage: model.isPaused ? "play.fill" : "pause.fill",
                    action: model.togglePause
                )
                .contentTransition(.symbolEffect(.replace))
            }
            Button("Settings", systemImage: "gearshape") { SettingsWindow.show(model) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .animation(.snappy, value: model.status)
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var footer: some View {
        HStack {
            Button("Add a Folder…", systemImage: "plus.circle.fill", action: model.addFolder)
                .disabled(model.settingsProblem != nil)
            Spacer()
            Button("Quit Umbrafold", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .padding(10)
    }
}

private struct PairRow: View {
    let engine: SyncEngine
    let model: AppModel
    let isOpened: Bool
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) { summary.contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityHint(isOpened ? "Hides the actions" : "Shows the actions")
            if isOpened {
                actions.padding(.leading, 42).transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(10)
        .background(.primary.opacity(isOpened ? 0.07 : isHovered ? 0.05 : 0), in: .rect(cornerRadius: 12))
        .onHover { isHovered = $0 }
        .animation(.snappy, value: engine.state)
    }

    private var summary: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(engine.pair.name).fontWeight(.medium).layoutPriority(1)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                        .accessibilityLabel("to")
                    Text(engine.pair.place).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    Text(note).font(.caption).foregroundStyle(engine.state.needsAttention ? .orange : .secondary)
                        .contentTransition(.numericText()).lineLimit(2)
                }
            }
            Spacer()
            StateBadge(state: engine.state)
        }
    }

    private var note: String {
        switch engine.state {
        case .syncing: return "Copying changes…"
        case .paused: return "Paused"
        case .upToDate:
            guard let date = engine.lastSync else { return "Checking…" }
            let time = -date.timeIntervalSinceNow < 60 ? "just now" : date.formatted(.relative(presentation: .named))
            return "Up to date · \(time)"
        default: return engine.state.message ?? ""
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if case .needsApproval = engine.state {
                Button("Review…") { model.reviewDeletions(for: engine) }.buttonStyle(.borderedProminent).tint(.orange)
            } else if engine.pair.isPaused {
                Button("Resume", systemImage: "play.fill") { model.update(engine) { $0.isPaused = false } }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Sync Now", systemImage: "arrow.clockwise") { engine.syncEverything() }
                    .buttonStyle(.borderedProminent)
            }
            Button("Show Copy", systemImage: "folder") { Dialogs.showInFinder(engine.pair.destination) }
            Spacer()
            Menu("More", systemImage: "ellipsis") {
                Button("Show Original") { Dialogs.showInFinder(engine.pair.source) }
                if !engine.pair.isPaused { Button("Pause") { model.update(engine) { $0.isPaused = true } } }
                Button("Settings…") { SettingsWindow.show(model, pair: engine.pair.id) }
                Divider()
                Button("Stop Syncing…") { model.remove(engine) }
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .controlSize(.small)
    }
}

private struct StateBadge: View {
    let state: SyncEngine.State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let image = Image(systemName: symbol)
            .font(.system(size: 17))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
        if #available(macOS 15, *) {
            image.symbolEffect(.rotate, options: .repeat(.continuous), isActive: state == .syncing && !reduceMotion)
        } else {
            image.symbolEffect(.pulse, isActive: state == .syncing && !reduceMotion)
        }
    }

    private var symbol: String {
        switch state {
        case .upToDate: "checkmark.circle.fill"
        case .syncing: "arrow.triangle.2.circlepath.circle.fill"
        case .paused: "pause.circle.fill"
        case .waiting: "clock.fill"
        case .needsApproval: "hand.raised.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch state {
        case .upToDate: .green
        case .syncing: .blue
        case .paused, .waiting: .gray
        case .needsApproval, .failed: .orange
        }
    }
}
