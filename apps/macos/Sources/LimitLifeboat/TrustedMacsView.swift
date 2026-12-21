import AppKit
import LimitLifeboatCore
import LimitLifeboatSharing
import LocalAuthentication
import SwiftUI

/// Opt-in development sheet. Only public names, encrypted transfer codes and
/// the currently edited SecureField cross the SwiftUI boundary.
struct TrustedMacsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var summary: VaultSummary?
    @State private var pairing = false
    @State private var name = ""
    @State private var secret = ""
    @State private var replacing: UUID?
    @State private var sample = SyntheticToken.personal
    @State private var incoming = ""
    @State private var outgoing = ""
    @State private var review: Review?
    @State private var error: String?
    @State private var status = ""
    @State private var selected: VaultSummary.Account?
    @State private var prompt = ""
    @State private var answer = ""
    @State private var busy = false

    private struct Review: Identifiable {
        let id = UUID()
        let title: String
        let action: String
        let perform: () throws -> Void
    }

    let vault: SharingVault

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Trusted Macs", systemImage: "laptopcomputer").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }.padding()
            Divider()
            Form {
                Section {
                    if vault.synthetic {
                        Label("Sample data only", systemImage: "testtube.2").font(.headline)
                        Text("Practice pairing and replacement with built-in examples. This build cannot store or send a real token.")
                    } else {
                        Label("Private preview", systemImage: "lock.shield").font(.headline)
                        Text("Only pair Macs you control. A recipient can keep a working copy until you revoke it at Claude.")
                    }
                    Text("Names are unverified. These tokens stay separate from saved profiles, usage and automatic switching.")
                        .foregroundStyle(.secondary)
                }
                if let summary {
                    devices(summary)
                    transfers
                    accounts(summary)
                    if !vault.synthetic, let selected { launch(selected) }
                }
            }
            .formStyle(.grouped)
            .disabled(busy)
            if !status.isEmpty || error != nil {
                Divider()
                Text(error ?? status).foregroundStyle(error == nil ? Color.secondary : .red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        }
        .frame(width: 570, height: 660)
        .interactiveDismissDisabled(busy)
        .onAppear { update {} }
        .onDisappear { secret = "" }
        .sheet(isPresented: $pairing, onDismiss: { update {} }) { PairMacView(vault: vault) }
        .alert(item: $review) { item in
            Alert(title: Text(item.title), primaryButton: .default(Text(item.action)) { update(item.perform) },
                  secondaryButton: .cancel())
        }
    }

    private func devices(_ summary: VaultSummary) -> some View {
        Section("Paired Macs") {
            ForEach(summary.devices) { device in
                HStack {
                    Label(device.name, systemImage: "desktopcomputer")
                    Spacer()
                    Button("Forget…") {
                        review = Review(title: "Forget \(device.name) and remove its incoming tokens here? Copies on the other Mac may still work.", action: "Forget") {
                            try vault.forget(device.id)
                            outgoing = ""
                            selected = nil
                        }
                    }
                }
            }
            Button("Pair another Mac…") { pairing = true }
        }
    }

    private var transfers: some View {
        Section("Exchange codes") {
            Text("Pass each code to the other Mac. Review it there and return any reply. Codes expire after ten minutes except removals.")
                .font(.callout).foregroundStyle(.secondary)
            if !outgoing.isEmpty {
                HStack {
                    Label("Encrypted code ready", systemImage: "lock.fill")
                    Spacer()
                    CopyPairCode(code: outgoing)
                }
            }
            HStack {
                TextField("Paste a code from a paired Mac", text: $incoming)
                Button("Review…") {
                    let code = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
                    update {
                        review = Review(title: try vault.preview(code), action: "Confirm") {
                            let reply = try vault.receive(code)
                            incoming = ""
                            outgoing = reply ?? ""
                            status = reply == nil ? "Confirmed." : "Copy the reply and return it to the other Mac."
                            selected = nil
                        }
                    }
                }.disabled(incoming.isEmpty)
            }
        }
    }

    private func accounts(_ summary: VaultSummary) -> some View {
        Section("Automation tokens") {
            ForEach(summary.accounts) { account in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(account.name).bold()
                        Text(account.from.map { "From \($0)" } ?? "This Mac").foregroundStyle(.secondary)
                        Spacer()
                        if !vault.synthetic && !account.rejected {
                            Button("Run…") { selected = account; answer = ""; prompt = "" }
                        }
                        if account.from == nil {
                            Button("Replace") { replacing = account.id; name = account.name; secret = "" }
                            Button("Delete…") {
                                review = Review(title: "Delete \(account.name) locally? This leaves its Claude authorization active.", action: "Delete") {
                                    try vault.deleteLocal(account.id)
                                    resetInput()
                                    selected = nil
                                }
                            }.disabled(summary.outgoing.contains { $0.source == account.id })
                        }
                    }
                    if account.rejected { Text("Claude rejected this token. Replace it on its original Mac.").foregroundStyle(.red) }
                    if account.from == nil {
                        ForEach(summary.devices) { peer in
                            accessRow(account, peer, summary.outgoing.first { $0.source == account.id && $0.peer == peer.id })
                        }
                    }
                }
            }
            TextField("Short name, such as Work", text: $name).disabled(replacing != nil)
            if vault.synthetic {
                Picker("Sample", selection: $sample) {
                    Text("Personal").tag(SyntheticToken.personal)
                    Text("Team").tag(SyntheticToken.team)
                }
            } else {
                SecureField("Claude setup token", text: $secret).privacySensitive()
            }
            HStack {
                Button(replacing == nil ? "Save in Keychain" : "Save replacement") {
                    defer { secret = "" }
                    update {
                        try vault.save(name: name, token: vault.synthetic ? sample.value : secret, replacing: replacing)
                        status = replacing == nil ? "Saved on this Mac." : "Replaced locally. Send the update to each approved Mac."
                        outgoing = ""
                        selected = nil
                        resetInput()
                    }
                }.disabled(name.isEmpty || (!vault.synthetic && secret.isEmpty))
                if replacing != nil { Button("Cancel") { resetInput() } }
            }
        }
    }

    private func accessRow(_ account: VaultSummary.Account, _ peer: VaultSummary.Device,
                           _ access: VaultSummary.Access?) -> some View {
        HStack {
            Text(peer.name).foregroundStyle(.secondary)
            Spacer()
            if let access {
                Text(access.phase.rawValue.capitalized).font(.caption)
                if access.phase == .offered {
                    Button("New offer code") { makeOffer(account, peer) }
                } else if access.phase != .removing {
                    Button("Send token…") {
                        review = Review(title: "Encrypt \(account.name) for \(peer.name)? This Mac cannot recall a delivered copy.", action: "Send") {
                            authorizeSend(access.id, peer: peer.name)
                        }
                    }.disabled(account.rejected)
                }
                Button(access.phase == .removing ? "New removal code" : "Stop sharing…") {
                    review = Review(title: "Stop sharing \(account.name) with \(peer.name)? Deliver the removal code to finish.", action: "Create removal code") {
                        try present(vault.send(access.id, removing: true), to: peer.name)
                    }
                }
            } else {
                Button("Offer access") { makeOffer(account, peer) }.disabled(account.rejected)
            }
        }
    }

    private func makeOffer(_ account: VaultSummary.Account, _ peer: VaultSummary.Device) {
        update { try present(vault.offer(source: account.id, to: peer.id), to: peer.name) }
    }

    private func present(_ code: String, to name: String) {
        outgoing = code
        status = "Copy the encrypted code to \(name) and bring its reply back here."
    }

    private func authorizeSend(_ id: UUID, peer: String) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            if !vault.synthetic {
                let verified = try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: "Share the selected Claude setup token with \(peer).")
                guard verified == true else { error = "Sharing cancelled."; return }
            }
            update { try present(vault.send(id), to: peer) }
        }
    }

    private func launch(_ account: VaultSummary.Account) -> some View {
        Section("Run one Haiku prompt · \(account.name) · \(account.from ?? "This Mac")") {
            Text("Uses subscription quota. Tools are off and this session won’t be saved.").font(.callout)
            TextField("Prompt", text: $prompt)
            Button("Send prompt") {
                busy = true
                error = nil
                answer = ""
                let text = prompt
                let binary = ClaudeCodeProcessLaunchPolicy.executableCandidates(
                    homeDirectory: FileManager.default.homeDirectoryForCurrentUser, environment: [:]
                ).first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path ?? ""
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        answer = try await Task.detached { [vault] in
                            try vault.run(account.id, binary: binary, prompt: text)
                        }.value
                        prompt = ""
                    } catch {
                        update { throw (error as? SharingError) ?? SharingError.unavailable }
                        summary = try? vault.summary()
                    }
                }
            }.disabled(prompt.isEmpty)
            if !answer.isEmpty { Text(verbatim: answer).textSelection(.enabled) }
        }
    }

    private func resetInput() { replacing = nil; name = ""; secret = "" }

    private func update(_ action: () throws -> Void) {
        do {
            error = nil
            try action()
            summary = try vault.summary()
        } catch {
            self.error = (error as? SharingError ?? .invalid).rawValue
        }
    }
}

private struct CopyPairCode: View {
    let code: String
    @State private var copied: String?
    var body: some View {
        Button(copied == code ? "Copy again" : "Copy code") {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(code, forType: .string) { copied = code }
        }
    }
}

private struct PairMacView: View {
    let vault: SharingVault
    @Environment(\.dismiss) private var dismiss
    @State private var request: PairingRequest
    @State private var name = ""
    @State private var input = ""
    @State private var fingerprint = ""
    @State private var proof = ""
    @State private var error: String?

    init(vault: SharingVault) {
        self.vault = vault
        _request = State(initialValue: PairingRequest(synthetic: vault.synthetic))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Pair another Mac", systemImage: "link").font(.title2.bold())
            if fingerprint.isEmpty {
                Text("Open this sheet on both Macs. Give the other Mac a name and exchange invitation codes.")
                TextField("Other Mac’s name", text: $name)
                CopyPairCode(code: request.invitation)
                TextField("Paste the other invitation", text: $input)
                Button("Compare codes") {
                    perform { fingerprint = try request.compare(trimmed) }
                }.disabled(input.isEmpty || name.isEmpty)
            } else if proof.isEmpty {
                Text("Compare every group directly on both screens. Cancel if any group differs.")
                CopyPairCode(code: request.invitation)
                Text(fingerprint).font(.system(.title3, design: .monospaced).bold())
                Button("The codes match") {
                    perform { proof = try request.confirm(fingerprint) }
                }
            } else {
                Text("Exchange confirmation codes to finish. Pairing grants no token access by itself.")
                CopyPairCode(code: proof)
                TextField("Paste the other confirmation", text: $input)
                TextField("Other Mac’s name", text: $name)
                Button("Trust \(name)") {
                    perform {
                        try vault.pair(request, proof: trimmed, name: name)
                        dismiss()
                    }
                }.disabled(input.isEmpty || name.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(width: 460)
    }

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            input = ""
            error = nil
        } catch { self.error = (error as? SharingError ?? .invalid).rawValue }
    }
}
