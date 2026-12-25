import SwiftUI

// Ronde172 — UI Vault Login. User menyimpan kredensial sekali
// di sini (SecureField, Keychain); password tidak pernah
// ditampilkan kembali plaintext dan tidak masuk chat/model.

struct BrowserVaultView172: View {
    @State private var summaries: [BrowserCredentialSummary172] = []
    @State private var domain = ""
    @State private var username = ""
    @State private var password = ""
    @State private var autoApprove = false
    @State private var editingDomain: String?
    @State private var statusText: String?

    var body: some View {
        Form {
            explanationSection
            savedSection
            editorSection
            statusSection
        }
        .onAppear { reload() }
    }

    private var explanationSection: some View {
        Section("Vault Login") {
            Text("Simpan login situs sekali di sini. Sesudah itu "
                + "bays bisa login sendiri di browser dalam "
                + "aplikasi: kamu menyetujui tiap login (domain + "
                + "username tersamar), password tidak pernah "
                + "dilihat agent/model dan tidak masuk chat.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var savedSection: some View {
        Section("Login tersimpan") {
            if summaries.isEmpty {
                Text("Belum ada login tersimpan.")
                    .foregroundStyle(.secondary)
            }
            ForEach(summaries) { item in
                savedRow(item)
            }
        }
    }

    private func savedRow(
        _ item: BrowserCredentialSummary172
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.domain).font(.headline)
                Text(item.maskedUsername
                    + (item.autoApprove
                        ? " · auto-approve aktif" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Edit") { startEdit(item) }
            Button("Hapus", role: .destructive) {
                delete(item)
            }
        }
    }

    private var editorSection: some View {
        Section(editingDomain == nil
            ? "Tambah login" : "Edit login") {
            TextField("Domain (mis. github.com)", text: $domain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .disabled(editingDomain != nil)
            TextField("Username / email", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(editingDomain == nil
                ? "Password"
                : "Password baru (kosong = tetap)",
                text: $password)
            Toggle("Auto-approve login domain ini",
                   isOn: $autoApprove)
            Text("Auto-approve = aturan persetujuan tersimpan "
                + "buatanmu: bays boleh autofill domain ini "
                + "tanpa sheet persetujuan per login. Matikan "
                + "untuk menyetujui manual tiap login.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(editingDomain == nil
                ? "Simpan ke Vault" : "Simpan perubahan") {
                save()
            }
            if editingDomain != nil {
                Button("Batal edit") { resetEditor() }
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if let statusText {
            Section {
                Text(statusText).font(.footnote)
            }
        }
    }

    private func reload() {
        summaries = BrowserVault172.summaries()
    }

    private func startEdit(_ item: BrowserCredentialSummary172) {
        editingDomain = item.domain
        domain = item.domain
        username = BrowserVault172.credential(
            forDomain: item.domain)?.username ?? ""
        password = ""
        autoApprove = item.autoApprove
        statusText = nil
    }

    private func resetEditor() {
        editingDomain = nil
        domain = ""
        username = ""
        password = ""
        autoApprove = false
    }

    private func save() {
        let ok = BrowserVault172.save(
            domain: domain, username: username,
            password: password, autoApprove: autoApprove)
        if ok {
            statusText = "Tersimpan aman di Keychain. "
                + "Perintah berikutnya: \"login "
                + "\(BrowserVault172.normalizeDomain(domain) ?? domain)"
                + " dengan browser\"."
            resetEditor()
            reload()
        } else {
            statusText = "Gagal menyimpan: periksa domain "
                + "persis (mis. github.com), username, dan "
                + "password tidak kosong."
        }
    }

    private func delete(_ item: BrowserCredentialSummary172) {
        if BrowserVault172.delete(domain: item.domain) {
            statusText = "Login \(item.domain) dihapus dari "
                + "Keychain."
            if editingDomain == item.domain { resetEditor() }
            reload()
        } else {
            statusText = "Gagal menghapus \(item.domain)."
        }
    }
}
