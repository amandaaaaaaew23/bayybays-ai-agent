import Foundation
import AppIntents

/// Ronde 20 (Carbon): satu-satunya jalur baca/tulis prompt Shortcut.
/// Cap 65.536B UTF-8 di kedua sisi (produsen intent + konsumen app),
/// ambil atomik: kunci selalu dihapus sebelum nilai dikembalikan,
/// termasuk nilai kosong/sisa pra-ronde20, jadi onReceive dan
/// consumePendingShortcutPrompt tidak bisa mengonsumsi dua kali.
enum ShortcutPromptStore {
    static let key = "bayybays_pending_shortcut_prompt"
    static let maxBytes = 65_536

    /// RONDE131_SHORTCUT_RESTORE_GATE: pintu masuk eksternal
    /// (Shortcut/deep link) sejajar MCP ronde129 + Remote Test
    /// ronde130. Prompt antre di UserDefaults DI LUAR tree yang
    /// di-swap restore: tanpa gate ia menyeberang swap dan mendarat
    /// sebagai draft/chat baru di dunia hasil restore, dan konsumsi
    /// di tengah fence membuat chat+draft pra-restore yang hilang
    /// tertimpa reload. Gate = fence + jurnal bundle + artefak
    /// staging/rollback/jurnal Drive (gate recovery ronde51).
    nonisolated static var restoreBlocked131: Bool {
        PersistenceStore.launchRecoveryPending51
    }

    /// RONDE131_SHORTCUT_RESTORE_GATE: buang prompt antre
    /// pra-restore; dipanggil sejak jurnal bundle tertulis dan
    /// reload Drive (rollback tetap fail-closed, user antre ulang).
    nonisolated static func purgeForRestore131() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Simpan prompt ter-cap. Kosong sesudah trim = tolak + bersihkan
    /// kunci lama, tidak menulis apa pun.
    @discardableResult
    static func queue(_ prompt: String) -> String? {
        // RONDE131_SHORTCUT_RESTORE_GATE: jangan antre menyeberang
        // restore; sekalian buang sisa antrean pra-restore.
        guard !restoreBlocked131 else {
            purgeForRestore131()
            return nil
        }
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
        let capped = PersistenceStore.capUTF8(clean, maxBytes: maxBytes)
        UserDefaults.standard.set(capped, forKey: key)
        return capped
    }

    /// Ambil + hapus atomik, cap ulang di sisi konsumen.
    static func take() -> String? {
        // RONDE131_SHORTCUT_RESTORE_GATE: konsumsi di tengah
        // restore membuang prompt terang, bukan membuat chat/draft
        // pra-restore yang akan tertimpa swap.
        guard !restoreBlocked131 else {
            purgeForRestore131()
            return nil
        }
        let raw = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return PersistenceStore.capUTF8(clean, maxBytes: maxBytes)
    }
}

struct AskBayybaysIntent: AppIntent {
    static var title: LocalizedStringResource = "Tanya bays.Ai"
    static var description = IntentDescription("Buka bays.Ai dan isi pertanyaan ke kolom chat.")
    static var openAppWhenRun: Bool = true
    // Ronde 20: perform() tidak boleh mengantre prompt dari layar
    // terkunci sebelum transisi foreground selesai.
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Pertanyaan")
    var prompt: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // RONDE131_SHORTCUT_RESTORE_GATE: tolak terang, jangan
        // antre/post notifikasi selama restore (prompt tidak
        // menyeberang swap; user ulangi sesudah restore selesai).
        if ShortcutPromptStore.restoreBlocked131 {
            ShortcutPromptStore.purgeForRestore131()
            return .result(dialog: "bays.Ai sedang memulihkan data, coba lagi sesudah restore selesai.")
        }
        if let capped = ShortcutPromptStore.queue(prompt) {
            NotificationCenter.default.post(name: .mandyShortcutPrompt, object: capped)
            // RONDE44_SHORTCUT_REPOST: prompt kedua <1 dtk ditolak
            // cooldown konsumen tanpa pemicu ulang; post ulang sesudah
            // cooldown (take() atomik, aman bila sudah terkonsumsi).
            Task {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                NotificationCenter.default.post(name: .mandyShortcutPrompt, object: nil)
            }
        }
        return .result(dialog: "Membuka bays.Ai…")
    }
}

struct RunWorkspaceShellIntent: AppIntent {
    static var title: LocalizedStringResource = "Jalankan Perintah Shell Workspace"
    static var description = IntentDescription("Jalankan perintah mini-shell di sandbox workspace bays.Ai tanpa keluar dari Pintasan.")
    static var openAppWhenRun: Bool = false
    // Ronde 20 (Carbon): pertahankan intent, tapi wajib autentikasi +
    // konfirmasi untuk SEMUA perintah (termasuk baca: ReturnsValue
    // cat/grep bisa dieksfiltrasi Shortcut lain), agent/curl/js
    // diblokir mode headless, audit persisten walau onToolExecution nil.
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Perintah Shell")
    var command: String

    static let maxCommandBytes = 4_096
    static let maxOutputBytes = 65_536
    static let maxDialogBytes = 240
    static let maxPreviewBytes = 160

    static func cappedOutput(_ output: String) -> String {
        guard output.utf8.count > maxOutputBytes else { return output }
        let tail = "\n...[truncated]"
        var cut = PersistenceStore.capUTF8(
            output, maxBytes: maxOutputBytes - tail.utf8.count)
        if cut.hasSuffix("\u{2026}[truncated]") {
            cut = String(cut.dropLast("\u{2026}[truncated]".count))
        }
        return cut + tail
    }

    private func audit(status: String, summary: String, detail: String) {
        // RONDE131_SHORTCUT_RESTORE_GATE: audit pra-restore tidak
        // menulis activity di tengah/sesudah swap.
        guard !ShortcutPromptStore.restoreBlocked131 else { return }
        PersistenceStore.appendActivityItem(AgentActivityItem(
            kind: .terminal,
            title: "Shell Shortcut",
            summary: PersistenceStore.capUTF8(summary, maxBytes: 300),
            detailText: PersistenceStore.capUTF8(detail, maxBytes: 4_096),
            argumentsText: PersistenceStore.capUTF8(command, maxBytes: 4_096),
            status: status))
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // RONDE51_INTENT_RECOVERY_GATE: fail-closed SEBELUM audit
        // pertama (audit sendiri menulis activity + menciptakan
        // root). Artefak recovery pending = root kosong ciptaan
        // intent bisa menghapus staging/mengalahkan rollback;
        // jendela merge riwayat = audit RMW bisa tertimpa flush.
        // Tanpa audit pada penolakan ini; recovery hanya launch UI,
        // menjalankan recovery di intent ditolak (mutasi root di
        // bawah store yang mungkin sudah termuat).
        if PersistenceStore.launchRecoveryPending51 {
            return .result(value: "SHELL_INTENT_RECOVERY_PENDING",
                           dialog: "Buka bays.Ai dulu untuk menyelesaikan pemulihan data, lalu jalankan lagi.")
        }
        if PersistenceStore.historyLoadInProgress51 {
            return .result(value: "SHELL_INTENT_HISTORY_LOADING",
                           dialog: "bays.Ai sedang memuat riwayat, coba lagi sebentar.")
        }
        let clean = command.trimmingCharacters(in: .whitespacesAndNewlines)
        // Fail-closed, tidak pernah dipotong: memotong perintah shell
        // di tengah path/argumen bisa mengeksekusi hal tak dimaksud.
        guard !clean.isEmpty, clean.utf8.count <= Self.maxCommandBytes else {
            audit(status: "denied", summary: "SHELL_INTENT_COMMAND_INVALID",
                  detail: "Perintah kosong atau >\(Self.maxCommandBytes)B ditolak sebelum konfirmasi/eksekusi.")
            return .result(value: "SHELL_INTENT_COMMAND_INVALID",
                           dialog: "Perintah kosong atau terlalu panjang, ditolak.")
        }
        let preview = PersistenceStore.capUTF8(clean, maxBytes: Self.maxPreviewBytes)
        // requestConfirmation hanya iOS 18+ (compile CI run #18);
        // di bawah itu fail-closed, bukan jalan tanpa konfirmasi.
        guard #available(iOS 18.0, *) else {
            audit(status: "denied", summary: "SHELL_INTENT_CONFIRMATION_UNAVAILABLE",
                  detail: preview)
            return .result(value: "SHELL_INTENT_CONFIRMATION_UNAVAILABLE",
                           dialog: "Butuh iOS 18+ untuk konfirmasi shell Shortcut.")
        }
        // Ronde 32 (temuan 6): ronde32-shell-preview-full-chunked.
        // Konfirmasi menampilkan perintah UTUH (maks 4096B) dalam
        // potongan <=160B berurutan; tidak ada ekor perintah yang
        // tersembunyi dari preview. Satu potongan ditolak = batal.
        var previewChunks: [String] = []
        var rest = clean[...]
        while !rest.isEmpty {
            var used = 0
            var end = rest.startIndex
            while end < rest.endIndex {
                let chBytes = String(rest[end]).utf8.count
                if used + chBytes > Self.maxPreviewBytes { break }
                used += chBytes
                end = rest.index(after: end)
            }
            if end == rest.startIndex { end = rest.index(after: end) }
            previewChunks.append(String(rest[..<end]))
            rest = rest[end...]
        }
        do {
            for (i, chunk) in previewChunks.enumerated() {
                let header = previewChunks.count == 1
                    ? "Jalankan perintah shell workspace ini?"
                    : "Jalankan perintah shell workspace ini? "
                        + "Bagian \(i + 1)/\(previewChunks.count):"
                try await requestConfirmation(
                    dialog: IntentDialog("\(header)\n\(chunk)"))
            }
        } catch {
            audit(status: "denied", summary: "Konfirmasi shell Shortcut ditolak",
                  detail: preview)
            return .result(value: "", dialog: "Dibatalkan.")
        }
        // RONDE51_INTENT_RECOVERY_GATE: konfirmasi bisa lama;
        // restore/recovery yang mulai selama menunggu menutup
        // gerbang lagi sebelum eksekusi (tanpa audit, sama alasan).
        if PersistenceStore.launchRecoveryPending51
            || PersistenceStore.historyLoadInProgress51 {
            return .result(value: "SHELL_INTENT_RECOVERY_PENDING",
                           dialog: "Buka bays.Ai dulu untuk menyelesaikan pemulihan data, lalu jalankan lagi.")
        }
        // RONDE131_SHORTCUT_RESTORE_GATE: eksekusi shell bisa lama;
        // ikat generasi restore sebelum jalan. Restore yang mulai
        // (fence/jurnal) atau selesai (generasi naik) selama eksekusi
        // membuat output dunia pra-restore tidak boleh kembali ke
        // Shortcut dan auditnya tidak boleh mengotori data restore.
        let generation131 = PersistenceStore.currentRestoreGeneration
        let engine = MiniShellEngine(headlessIntentMode: true)
        let (output, isError) = await engine.executeForTool(clean)
        if ShortcutPromptStore.restoreBlocked131
            || PersistenceStore.currentRestoreGeneration != generation131 {
            return .result(value: "SHELL_INTENT_RESTORE_CROSSED",
                           dialog: "Restore data mulai selama perintah berjalan; output ditahan, jalankan lagi sesudah restore selesai.")
        }
        let capped = Self.cappedOutput(output)
        audit(status: isError ? "error" : "done",
              summary: preview,
              detail: PersistenceStore.capUTF8(capped, maxBytes: 4_096))
        let dialogText = capped.isEmpty
            ? "(selesai)"
            : PersistenceStore.capUTF8(capped, maxBytes: Self.maxDialogBytes)
        return .result(value: capped, dialog: IntentDialog(stringLiteral: dialogText))
    }
}

struct BayybaysAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskBayybaysIntent(),
            phrases: [
                "Tanya \(.applicationName)",
                "Chat dengan \(.applicationName)",
            ],
            shortTitle: "Tanya bays.Ai",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: RunWorkspaceShellIntent(),
            phrases: [
                "Jalankan shell di \(.applicationName)",
            ],
            shortTitle: "Shell Workspace",
            systemImageName: "terminal"
        )
    }
}
