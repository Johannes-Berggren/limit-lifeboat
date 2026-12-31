import AppKit
import SwiftUI

/// Separate from the local popover so none of its Renew, Switch, Refresh or
/// CLI actions can target the wrong Mac. Closing the window stops the reader.
@MainActor
final class MacUsageWindow: NSObject, NSWindowDelegate {
    static let shared = MacUsageWindow()
    private var window: NSWindow?

    func show(reader: MacUsageReader, initialHost: String? = nil, initialTerminal: String? = nil,
              initialStandby: String? = nil) {
        if window == nil {
            let content = MacUsageView(reader: reader, initialHost: initialHost,
                                       initialTerminal: initialTerminal, initialStandby: initialStandby)
            let panel = NSWindow(contentViewController: NSHostingController(rootView: content))
            panel.title = "Limit Lifeboat — Mac usage"
            panel.setContentSize(NSSize(width: 660, height: 690))
            panel.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}

private struct MacUsageView: View {
    let reader: MacUsageReader
    let initialHost: String?
    let initialTerminal: String?
    let initialStandby: String?
    @StateObject private var picker = MacPicker()

    private final class MacPicker: ObservableObject {
        @Published var machines: [UsageMac] = []
        @Published var selectedID = ""
        @Published var reload = 0
        @Published var loading = true
        @Published var failed = false
        var usedInitialTerminal = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(.blue)
                Picker("Mac", selection: $picker.selectedID) {
                    Text("Choose a Mac").tag("")
                    ForEach(picker.machines) { mac in
                        Text(mac.name).tag(mac.id)
                    }
                }
                .labelsHidden()
                .disabled(picker.machines.isEmpty || picker.loading)
                Spacer()
                Label("Read-only usage", systemImage: "eye").foregroundStyle(.secondary).fixedSize()
                Button { picker.reload += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("Check bb and reread saved usage").disabled(picker.loading)
                    .keyboardShortcut("r", modifiers: .command)
            }
            .padding()
            Divider()
            Group {
                if picker.loading {
                    ProgressView("Finding Macs in bb…")
                } else if picker.failed {
                    ContentUnavailableView("Can’t reach bb", systemImage: "wifi.slash",
                        description: Text("Check that the bb CLI is connected and try again. For a remote bb server, open Mac usage from its terminal."))
                } else if let mac = picker.machines.first(where: { $0.id == picker.selectedID }) {
                    VStack(spacing: 0) {
                        let initial = mac.id == initialHost && !picker.usedInitialTerminal
                        MacSessionShortcut(reader: reader, host: mac.id, initialTerminal: initial ? initialTerminal : nil,
                                           initialStandby: initial ? initialStandby : nil)
                            .onAppear { if mac.id == initialHost { picker.usedInitialTerminal = true } }
                        Divider()
                        MacReportView(reader: reader, machine: mac)
                    }
                    .id(mac.id)
                    .id(picker.reload)
                } else {
                    ContentUnavailableView("Choose a Mac", systemImage: "laptopcomputer",
                        description: Text("Select a Mac connected to bb with Limit Lifeboat installed."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Text("Usage comes from the selected Mac. Your local accounts and sign-ins stay unchanged.")
                .font(.callout).foregroundStyle(.secondary).padding()
        }
        .frame(minWidth: 500, minHeight: 390)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: picker.reload) {
            picker.loading = true
            do {
                let list = try await reader.machines()
                guard !Task.isCancelled else { return }
                picker.machines = list
                let wanted = picker.reload == 0 ? initialHost : picker.selectedID
                picker.selectedID = list.first { $0.id == wanted }?.id ?? ""
                picker.failed = false
            } catch {
                guard !Task.isCancelled else { return }
                picker.machines = []
                picker.failed = true
            }
            picker.loading = false
        }
    }
}

/// The shortcut is independent of the usage report. An expired local login
/// or missing usage plugin doesn't stop bb from opening a running session.
struct MacSessionShortcut: View {
    let reader: MacUsageReader
    let host: String
    let initialTerminal: String?
    let initialStandby: String?
    @StateObject private var state = ShortcutState()

    private final class ShortcutState: ObservableObject {
        @Published var terminal: MacSessionLink.Terminal?
        @Published var pair: MacSessionPair?
        @Published var standbyRunning = false
        @Published var standbyInput = ""
        @Published var editing = false
        @Published var input = ""
        @Published var message = ""
        @Published var busy = false
        var operation: Task<Void, Never>?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let terminal = state.terminal {
                HStack {
                    Label { Text(verbatim: terminal.title).font(.headline).lineLimit(1) } icon: {
                        Image(systemName: "terminal").foregroundStyle(.blue)
                    }
                    Spacer()
                    Button("Open thread") {
                        state.operation = Task {
                            state.busy = true
                            defer { state.busy = false }
                            do {
                                if let pair = state.pair {
                                    let latest = try await reader.selection(for: pair)
                                    try Task.checkCancellation()
                                    state.terminal = latest.terminal
                                    state.standbyRunning = latest.standbyRunning
                                    try await reader.openThread(for: latest.terminal.link)
                                } else {
                                    try await reader.openThread(for: terminal.link)
                                }
                                state.message = "In bb, press ⌘⇧Enter and select the terminal above."
                            } catch {
                                state.message = "Couldn’t open the thread. Press ⌘R to check the terminal again."
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Copy reference") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(terminal.link.reference, forType: .string)
                        state.message = "Copied \(terminal.link.reference)"
                    }
                    Button("Unlink") { unlink() }
                }
                if let pair = state.pair {
                    if !state.standbyRunning {
                        Label("Standby unavailable. The original terminal is still running.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange).font(.callout)
                    } else {
                        Label(terminal.link == pair.standby ? "Using the standby terminal" : "Standby linked",
                              systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary).font(.callout)
                    }
                }
                Text("Opens the thread in connected bb windows. Press ⌘⇧Enter and select \(terminal.title).")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if state.editing {
                HStack {
                    VStack {
                        TextField("bb terminal ID (term_…)", text: $state.input)
                        TextField("Standby ID (optional)", text: $state.standbyInput)
                    }.textFieldStyle(.roundedBorder)
                    Button("Link terminal") {
                        state.operation = Task {
                            await check(id: state.input, standby: state.standbyInput, saved: nil)
                        }
                    }
                    .disabled(state.input.isEmpty)
                    Button("Cancel") { state.editing = false; state.message = "" }
                }
                Text("Find IDs with bb terminal list --thread <thread-id> --json. Use a running Claude standby in the same project.")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            } else if state.pair != nil {
                HStack {
                    Label("Waiting for the linked terminals in bb…", systemImage: "clock")
                    Spacer()
                    Button("Unlink") { unlink() }
                }
            } else if state.busy {
                ProgressView("Checking bb terminal…").controlSize(.small)
            } else {
                HStack {
                    Button("Link a running bb terminal…") { state.editing = true; state.message = "" }
                    Spacer()
                    if !state.message.isEmpty { Button("Unlink") { unlink() } }
                }
            }
            if !state.message.isEmpty {
                Text(state.message).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .disabled(state.busy)
        .task {
            let saved = MacSessionLink.saved(for: host)
            guard let id = initialTerminal ?? saved?.id else { return }
            if let saved, saved.id == id, let pair = MacSessionPair.saved(for: saved),
               initialStandby == nil || initialStandby == pair.standby.id {
                state.pair = pair
            } else {
                await check(id: id, standby: initialStandby, saved: saved?.id == id ? saved : nil)
            }
        }
        .task(id: state.pair) {
            guard let pair = state.pair else { return }
            while !Task.isCancelled {
                let result = try? await reader.selection(for: pair)
                guard !Task.isCancelled, state.pair == pair else { return }
                if !state.busy {
                    state.terminal = result?.terminal
                    state.standbyRunning = result?.standbyRunning ?? false
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onDisappear { state.operation?.cancel() }
    }

    private func check(id: String, standby: String?, saved: MacSessionLink?) async {
        state.busy = true
        defer { state.busy = false }
        do {
            let terminal = try await reader.terminal(id: id.trimmingCharacters(in: .whitespacesAndNewlines),
                                                     on: host, matching: saved)
            if let id = standby?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                let second = try await reader.terminal(id: id, on: host)
                let pair = try MacSessionPair(primary: terminal, standby: second)
                try Task.checkCancellation()
                pair.save()
                state.pair = pair
                state.standbyRunning = true
            } else {
                try Task.checkCancellation()
                terminal.link.save()
            }
            state.terminal = terminal
            state.editing = false
            state.message = ""
        } catch {
            state.message = "Can’t verify a running thread terminal on this Mac. Check the ID or retry with ⌘R."
        }
    }

    private func unlink() {
        MacSessionLink.forget(host: host)
        state.pair = nil
        state.standbyInput = ""
        state.terminal = nil
        state.message = ""
        state.input = ""
    }
}

private struct MacReportView: View {
    let reader: MacUsageReader
    let machine: UsageMac
    @StateObject private var state = LoadState()

    private final class LoadState: ObservableObject {
        @Published var report: MacUsageReport?
        @Published var failed = false
    }

    var body: some View {
        MacReportContents(machine: machine, report: state.report, failed: state.failed)
            .task {
                while !Task.isCancelled {
                    do {
                        let result = try await reader.report(for: machine)
                        guard !Task.isCancelled else { return }
                        state.report = result
                        state.failed = false
                    } catch {
                        guard !Task.isCancelled else { return }
                        state.report = nil
                        state.failed = true
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }
}

struct MacReportContents: View {
    let machine: UsageMac
    let report: MacUsageReport?
    let failed: Bool
    var localShortcut: ((MacUsageReport.Account) -> (() -> Void)?)? = nil

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView("Usage unavailable", systemImage: "wifi.slash",
                    description: Text("Check the connection to \(machine.name) and the Lifeboat plugin in bb. Retrying every minute."))
            } else if let report {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if !report.isCurrent(at: context.date) {
                        ContentUnavailableView("Waiting for this Mac", systemImage: "clock")
                    } else {
                        accounts(report, now: context.date)
                    }
                }
            } else {
                ProgressView("Reading saved usage…")
            }
        }
    }

    private func accounts(_ report: MacUsageReport, now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(report.status.app.running ? "Checking every minute" : "App closed · Last saved readings")
                    Spacer()
                    Text("Checked \(report.status.generatedAt, style: .time)")
                }
                .font(.callout).foregroundStyle(.secondary)
                ForEach(["claude", "codex"], id: \.self) { provider in
                    let rows = report.status.accounts.filter { $0.provider == provider }
                    if !rows.isEmpty {
                        Label {
                            Text(provider.capitalized + " · \(rows.count)").font(.headline)
                        } icon: {
                            Image(systemName: provider == "claude" ? "sparkles" : "terminal")
                                .foregroundStyle(Color(nsColor: .systemBlue))
                        }
                        ForEach(rows) { account in
                            MacAccountRow(account: account, now: now, openHere: localShortcut?(account))
                        }
                    }
                }
                if report.status.accounts.isEmpty {
                    ContentUnavailableView("No saved accounts", systemImage: "person.crop.circle")
                }
            }
            .padding()
        }
    }
}

private struct MacAccountRow: View {
    let account: MacUsageReport.Account
    let now: Date
    let openHere: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(account.label).font(.headline).lineLimit(1)
                if account.isActive {
                    Text("CLI default").font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: .systemBlue))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color(nsColor: .systemBlue).opacity(0.12), in: Capsule())
                }
                Spacer()
                if let openHere {
                    Button(action: openHere) {
                        Label("Open locally", systemImage: "terminal")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Open your pinned shortcut in Terminal on this Mac. Check the membership before starting.")
                }
                if let date = account.reading?.lastRefreshed {
                    Text("Read \(date.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
            }
            let detail = [account.email == account.label ? nil : account.email, account.plan]
                .compactMap { $0 }.joined(separator: " · ")
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            switch account.display(now: now) {
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            case .limits(let limits):
                let columns = limits.count > 2
                    ? [GridItem(.adaptive(minimum: 175), spacing: 16)]
                    : Array(repeating: GridItem(.flexible(), spacing: 16), count: limits.count)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(limits.indices, id: \.self) { index in
                        let limit = limits[index]
                        let left = 100 - limit.usedPercent
                        let tint = left <= 20 ? Color.orange : Color(nsColor: .systemBlue)
                        VStack(spacing: 6) {
                            HStack {
                                Text(limit.label).lineLimit(1).help(limit.label)
                                Spacer(minLength: 4)
                                Text("\(left)% left").bold().monospacedDigit().fixedSize()
                                    .foregroundStyle(left <= 20 ? Color.orange : Color.primary)
                            }
                            .font(.callout)
                            GeometryReader { bar in
                                Capsule().fill(.quaternary)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(tint)
                                            .frame(width: bar.size.width * CGFloat(left) / 100)
                                    }
                            }
                            .frame(height: 6)
                            .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }
}
