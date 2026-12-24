import AppKit
import LimitLifeboatCore
import LimitLifeboatSharing
import SwiftUI

struct DeliveryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var client: DeliveryClient
    @State private var label = ""
    @State private var value = ""
    @State private var sample = SyntheticToken.personal
    @State private var replacing: DeliverySummary.Source?
    @State private var selected: UUID?
    @State private var prompt = ""
    @State private var result = ""
    @State private var removal: Removal?

    private struct Removal: Identifiable {
        var id = UUID()
        let title, message: String
        let perform: () -> Void
    }

    private func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Lifeboat account").font(.title2.bold())
                    Text(client.origin).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(client.synthetic ? "Samples only" : "Private preview")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            Form {
                if let summary = client.summary, summary.active {
                    account(summary)
                    computers(summary)
                    deliveries(summary)
                    sources(summary)
                    if !client.synthetic { runner(summary) }
                } else {
                    login
                }
            }
            .formStyle(.grouped)
            .disabled(client.busy)
            Divider()
            HStack {
                if client.busy { ProgressView().controlSize(.small) }
                if let issue = client.issue {
                    Text(issue).foregroundStyle(.red)
                } else {
                    Text(client.status).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding()
        }
        .frame(width: 590, height: 600)
        .alert(item: $removal) { choice in
            Alert(title: Text(choice.title), message: Text(choice.message),
                  primaryButton: .destructive(Text("Remove"), action: choice.perform), secondaryButton: .cancel())
        }
        .onChange(of: client.summary?.active) { _, active in
            if active != true { reset(); selected = nil; prompt = ""; result = "" }
        }
        .onDisappear { reset(); prompt = ""; result = "" }
    }

    private var login: some View {
        Section("Connect your Macs") {
            Text("Create one account, then use the same passkey on each Mac. Pairing and sharing need separate approval on both Macs.")
            if let code = client.signInCode {
                LabeledContent("Sign-in code", value: code).font(.system(.body, design: .monospaced).bold())
                Text("Continue only if the code in the browser matches. This request lasts five minutes.")
                Button("Cancel sign-in") { client.cancel() }
            } else {
                HStack {
                    Button("Sign in with a passkey") { begin(false) }.buttonStyle(.borderedProminent)
                    if client.summary?.account == nil {
                        Button("Create account") { begin(true) }
                    }
                }
            }
            Text("Only named Claude Code setup tokens can be shared. Existing Claude sessions stay on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func begin(_ create: Bool) {
        Task {
            if let url = await client.begin(create: create), !NSWorkspace.shared.open(url) { client.cancel() }
        }
    }

    private func account(_ summary: DeliverySummary) -> some View {
        Section("Account") {
            if let account = summary.account {
                LabeledContent("Lifeboat", value: short(account))
            }
            LabeledContent("This Mac", value: short(summary.device))
            HStack {
                Text("Signing out pauses delivery and keeps saved items on this Mac.").font(.caption)
                Spacer()
                Button("Sign out") { Task { await client.signOut() } }
            }
        }
    }

    private func computers(_ summary: DeliverySummary) -> some View {
        Section("Your Macs") {
            if summary.available.isEmpty && summary.peers.isEmpty {
                Text("Sign in on the other Mac with this passkey. It will appear here automatically.").foregroundStyle(.secondary)
            }
            ForEach(summary.available, id: \.self) { device in
                HStack {
                    Text("Mac \(short(device))")
                    Spacer()
                    Button("Pair…") { client.connect(device) }
                }
            }
            ForEach(summary.peers) { peer in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Mac \(short(peer.device))", systemImage: peer.trusted ? "checkmark.shield" : "laptopcomputer")
                        Spacer()
                        if peer.trusted {
                            Button("Forget…") {
                                removal = Removal(title: "Forget Mac \(short(peer.device))?",
                                    message: "This deletes the pairing and any tokens received from this Mac. Remove outgoing access first.") {
                                    client.forget(peer.id)
                                }
                            }.disabled(summary.access.contains { $0.pair == peer.id && $0.outgoing })
                        } else {
                            if peer.answer { Button("Accept pairing") { client.answer(peer.id) } }
                            Button("Cancel") { client.forget(peer.id) }
                        }
                    }
                    if let code = peer.code {
                        Text(code).font(.system(.body, design: .monospaced).bold())
                        if peer.confirmed {
                            Text("Waiting for confirmation on the other Mac.")
                        } else {
                            Text("Compare all six groups on both Macs within ten minutes. Cancel if any differ.")
                            Button("All six groups match") { client.confirm(peer.id, code: code) }
                        }
                    } else if !peer.trusted && !peer.answer {
                        Text("Waiting for the other Mac to answer…").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func deliveries(_ summary: DeliverySummary) -> some View {
        if !summary.access.isEmpty {
            Section("Automatic delivery") {
                ForEach(summary.access) { access in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(access.label).bold()
                            Text("\(access.outgoing ? "to" : "from") Mac \(short(access.device))")
                            Spacer()
                            Text(phase(access)).foregroundStyle(.secondary)
                        }
                        if access.outgoing {
                            HStack {
                                if [.approved, .expired].contains(access.phase) {
                                    Button("Send to \(short(access.device))") { Task { await client.send(access) } }
                                }
                                if access.phase != .removing {
                                    Button("Remove access…") {
                                        removal = Removal(title: "Remove \(access.label) from Mac \(short(access.device))?",
                                            message: "Offline Macs may still have the token. Revoke it with Claude if the Mac is lost.") {
                                            client.remove(access.id)
                                        }
                                    }
                                }
                            }
                        } else if access.phase == .offer {
                            Text("The other Mac chose this label. Accept to receive this token and its future replacements.").font(.caption)
                            Button("Accept from \(short(access.device))") { client.accept(access.id) }
                        }
                    }
                }
            }
        }
    }

    private func phase(_ access: DeliverySummary.Access) -> String {
        if access.rejected { return "Rejected by Claude" }
        switch access.phase {
        case .offer: return access.outgoing ? "Offer pending" : "New offer"
        case .approved: return access.outgoing ? "Ready to send" : "Accepted"
        case .queued: return "Queued on this Mac"
        case .waiting: return "Waiting for Mac"
        case .delivered: return "Delivered"
        case .removing: return "Removal unconfirmed"
        case .expired: return "Needs approval"
        case .removed: return "Removed"
        }
    }

    private func sources(_ summary: DeliverySummary) -> some View {
        Section("Issued on this Mac") {
            ForEach(summary.sources) { source in
                HStack {
                    Text(source.label).bold()
                    if source.rejected { Text("Rejected").foregroundStyle(.red) }
                    Spacer()
                    let destinations = summary.peers.filter { peer in
                        peer.trusted && !summary.access.contains {
                            $0.outgoing && $0.source == source.id && $0.pair == peer.id
                        }
                    }
                    if !destinations.isEmpty && !source.rejected {
                        Menu("Offer to") {
                            ForEach(destinations) { peer in
                                Button("Mac \(short(peer.device))") { client.offer(source.id, pair: peer.id) }
                            }
                        }.fixedSize()
                    }
                    Button("Replace…") { reset(); replacing = source }
                    Button("Delete…") {
                        removal = Removal(title: "Delete \(source.label)?", message: "This removes the local setup token.") {
                            client.delete(source.id)
                            reset()
                        }
                    }.disabled(summary.access.contains { $0.outgoing && $0.source == source.id })
                }
            }
            if let replacing {
                Text("Replace \(replacing.label)").bold()
            } else {
                TextField("Short label, e.g. Work", text: $label)
            }
            if client.synthetic {
                Picker("Sample", selection: $sample) {
                    Text("Personal").tag(SyntheticToken.personal)
                    Text("Team").tag(SyntheticToken.team)
                }
            } else {
                SecureField("Claude Code setup token", text: $value)
            }
            if let replacing {
                let targets = summary.access.filter {
                    $0.outgoing && $0.source == replacing.id && ![.offer, .removing].contains($0.phase)
                }
                if !targets.isEmpty {
                    Text("Send this replacement to " + targets.map { "Mac " + short($0.device) }.joined(separator: ", "))
                }
                HStack {
                    Button(targets.isEmpty ? "Replace locally" : "Replace and send to \(targets.count)") {
                        let replacement = client.synthetic ? sample.value : value
                        reset()
                        Task { await client.replace(replacing.id, value: replacement, approved: Set(targets.map(\.id))) }
                    }
                    Button("Cancel") { reset() }
                }
            } else {
                Button("Save on this Mac") {
                    client.save(label: label, value: client.synthetic ? sample.value : value)
                    reset()
                }.disabled(label.isEmpty)
                Text("Use a unique label of up to 32 letters, digits, spaces, dots, hyphens or underscores. Offers share the label first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func reset() { value = ""; replacing = nil; label = "" }

    private func runner(_ summary: DeliverySummary) -> some View {
        Section("One Claude Code prompt") {
            Picker("Use", selection: $selected) {
                Text("Choose a token").tag(UUID?.none)
                ForEach(summary.sources.filter { !$0.rejected }) { source in
                    Text("\(source.label) · This Mac").tag(Optional(source.id))
                }
                ForEach(summary.access.filter { !$0.outgoing && !$0.rejected && $0.phase == .delivered }) { access in
                    Text("\(access.label) · \(short(access.device))").tag(Optional(access.id))
                }
            }.onChange(of: selected) { _, _ in result = "" }
            TextField("Prompt", text: $prompt, axis: .vertical)
            Button("Send prompt · uses Claude quota") {
                guard let selected else { return }
                let binary = ClaudeCodeProcessLaunchPolicy.executableCandidates(
                    homeDirectory: FileManager.default.homeDirectoryForCurrentUser, environment: [:]
                ).first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path ?? ""
                let text = prompt
                result = ""
                Task { result = await client.run(selected, binary: binary, prompt: text) ?? "" }
            }.disabled(selected == nil || prompt.isEmpty)
            if !result.isEmpty { Text(result).textSelection(.enabled) }
        }
    }
}
