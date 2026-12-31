import SwiftUI
import LimitLifeboatCore

/// The local provider controls are outside this view entirely. Only the
/// source picker, saved usage and the user's verified bb link are available.
struct MacMenuView: View {
    @ObservedObject var source: MacMenuSource
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Group {
                if let machine = source.machine, let reader = source.reader {
                    VStack(alignment: .leading, spacing: 0) {
                        MacSessionShortcut(reader: reader, host: machine.id, initialTerminal: nil, initialStandby: nil)
                        Divider()
                        MacReportContents(machine: machine, report: source.report, failed: source.state == .failed)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .id(source.revision)
                } else if source.state == .loading {
                    ProgressView("Finding Macs in bb…")
                } else if source.state == .unavailable {
                    ContentUnavailableView {
                        Label("Mac unavailable", systemImage: "wifi.slash")
                    } description: {
                        Text("Check the bb connection or choose another Mac. Local accounts are under This Mac.")
                    } actions: {
                        Button("Try again") { source.reload() }
                    }
                } else {
                    ContentUnavailableView("Choose a Mac", systemImage: "desktopcomputer",
                        description: Text("Select a Mac above to show its accounts and link a running bb session."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "lifepreserver.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DS.accent)
                .frame(width: 34, height: 34)
                .background(DS.accent.opacity(0.11), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(ApplicationVariant.current.displayName).font(.system(size: 17, weight: .semibold))
                Label("Remote accounts", systemImage: "desktopcomputer")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize()
            Spacer(minLength: 4)
            Picker("Mac", selection: Binding(
                get: { source.machine?.id ?? "" },
                set: { source.select($0) }
            )) {
                Text("Choose a Mac").tag("").disabled(true)
                ForEach(source.machines) { mac in Text(verbatim: mac.name).tag(mac.id) }
            }
            .labelsHidden()
            .frame(maxWidth: 240)
            .disabled(source.machines.isEmpty)
            Button { source.showLocal() } label: {
                Label("This Mac", systemImage: "laptopcomputer")
            }
            .fixedSize()
            .help("Return to local accounts, sign-ins and settings")
            Button { source.reload() } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Read saved usage and check the linked session again (⌘R)")
            .accessibilityLabel("Check remote usage")
            .keyboardShortcut("r", modifiers: .command)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.md)
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.md) {
            Label("Sign-ins and files stay on the selected Mac.", systemImage: "eye")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if !source.choices.isEmpty || !source.connection.isEmpty {
                Menu {
                    Button { source.changeConnection("") } label: {
                        if source.connection.isEmpty { Label("Default", systemImage: "checkmark") }
                        else { Text("Default") }
                    }
                    ForEach(source.choices, id: \.self) { name in
                        Button { source.changeConnection(name) } label: {
                            if name == source.connection { Label(name, systemImage: "checkmark") }
                            else { Text(verbatim: name) }
                        }
                    }
                } label: {
                    Label("bb connection", systemImage: "network")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(source.connection.isEmpty ? "Default bb connection" : source.connection)
            }
            Button("Quit", action: quit)
                .buttonStyle(.borderless)
                .keyboardShortcut("q")
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.md)
        .background(.bar)
    }
}
