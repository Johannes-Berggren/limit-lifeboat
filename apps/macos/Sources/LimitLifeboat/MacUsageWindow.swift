import AppKit
import SwiftUI

/// Separate from the local popover so none of its Renew, Switch, Refresh or
/// CLI actions can target the wrong Mac. Closing the window stops the reader.
@MainActor
final class MacUsageWindow: NSObject, NSWindowDelegate {
    static let shared = MacUsageWindow()
    private var window: NSWindow?

    func show(reader: MacUsageReader, initialHost: String? = nil) {
        if window == nil {
            let content = MacUsageView(reader: reader, initialHost: initialHost)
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
    @StateObject private var picker = MacPicker()

    private final class MacPicker: ObservableObject {
        @Published var machines: [UsageMac] = []
        @Published var selectedID = ""
        @Published var reload = 0
        @Published var loading = true
        @Published var failed = false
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
                Label("Read only", systemImage: "eye").foregroundStyle(.secondary).fixedSize()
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
                    MacReportView(reader: reader, machine: mac).id(mac.id).id(picker.reload)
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

private struct MacReportView: View {
    let reader: MacUsageReader
    let machine: UsageMac
    @StateObject private var state = LoadState()

    private final class LoadState: ObservableObject {
        @Published var report: MacUsageReport?
        @Published var failed = false
    }

    var body: some View {
        Group {
            if state.failed {
                ContentUnavailableView("Usage unavailable", systemImage: "wifi.slash",
                    description: Text("Check the connection to \(machine.name) and the Lifeboat plugin in bb. Retrying every minute."))
            } else if let report = state.report {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if context.date.timeIntervalSince(report.status.generatedAt) > 120 {
                        ContentUnavailableView("Waiting for this Mac", systemImage: "clock")
                    } else {
                        accounts(report, now: context.date)
                    }
                }
            } else {
                ProgressView("Reading saved usage…")
            }
        }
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
                            MacAccountRow(account: account, now: now)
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
