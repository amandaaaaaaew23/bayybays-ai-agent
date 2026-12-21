import SwiftUI
import UIKit
import UniformTypeIdentifiers
// ronde33-clipboard-secret-expiry: teks berpola secret disalin dengan
// kadaluarsa 120 detik + localOnly; teks bersih salin biasa.
private enum Ronde33ClipboardMarkdown {
    static func copy(_ text: String) {
        let looksSecret = text.count > 500_000
            || PrivacyGate.redactForDiagnosticExport(text) != text
            || text.range(of: #"(?i)(api[_-]?key|access[_-]?token|auth[_-]?token|password|passwd|private[_-]?key|BEGIN [A-Z ]*PRIVATE KEY|sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|Bearer\s+\S+)"#,
                          options: .regularExpression) != nil
        if looksSecret {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: [.expirationDate: Date().addingTimeInterval(120),
                          .localOnly: true])
        } else {
            UIPasteboard.general.string = text
        }
    }
}


/// RONDE63_MARKDOWN_MEMO: cache inline AttributedString langsung
/// (tanpa round-trip NSAttributedString yang bisa membekukan font),
/// berbatas count+byte; baris streaming tidak dimasukkan agar prefix
/// chunk tidak mengusir entri pesan selesai.
private enum InlineMarkdownCache {
    private final class AttrBox63: NSObject, @unchecked Sendable {
        let value: AttributedString
        init(_ v: AttributedString) { value = v }
    }
    private static let cache: NSCache<NSString, AttrBox63> = {
        let c = NSCache<NSString, AttrBox63>()
        c.countLimit = 800
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()

    static func attributedText(_ raw: String, cacheable: Bool = true) -> Text {
        let cacheable63 = cacheable && raw.utf8.count <= 16_384
        if cacheable63, let cached = cache.object(forKey: raw as NSString) {
            return Text(cached.value)
        }
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            if cacheable63 {
                cache.setObject(AttrBox63(attr), forKey: raw as NSString,
                                cost: raw.utf8.count * 4 + 64)
            }
            return Text(attr)
        }
        return Text(raw)
    }
}

/// Renderer markdown ringan & cepat untuk streaming: blok kode + wrap/salin, tabel horizontal, heading, list, quote, Dynamic Type.
struct MarkdownView: View {
    let text: String
    var fontScale: Double = 1.0
    var overrideTextColor: Color? = nil
    var isStreaming: Bool = false
    @Environment(AppStore.self) private var store
    @ScaledMetric(relativeTo: .body) private var dynamicTypeRatio: CGFloat = 1.0

    fileprivate enum Block: Equatable {
        case code(String, String)           // bahasa, isi
        case table([String], [[String]])    // header, baris
        case line(String)
    }

    private var theme: ThemeConfig { store.settings.theme }

    private var effectiveFontSize: Double {
        let clampedDynamic = Double(min(max(dynamicTypeRatio, 0.85), 1.45))
        return min(max(theme.fontSize * fontScale * clampedDynamic, 12), 28)
    }

    // RONDE63_MARKDOWN_MEMO: blocks murni fungsi teks; kunci teks
    // persis (NSString equality) = tidak pernah basi. Pesan selesai
    // dan streaming cache terpisah agar prefix chunk streaming tidak
    // mengusir memo pesan lama; streaming tetap parse per flush,
    // memo menangkap evaluasi body ganda dalam satu update.
    private final class BlockBox63: NSObject, @unchecked Sendable {
        let value: [Block]
        init(_ v: [Block]) { value = v }
    }
    private static let settledBlocks63: NSCache<NSString, BlockBox63> = {
        let c = NSCache<NSString, BlockBox63>()
        c.countLimit = 48
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()
    private static let streamingBlocks63: NSCache<NSString, BlockBox63> = {
        let c = NSCache<NSString, BlockBox63>()
        c.countLimit = 2
        c.totalCostLimit = 512 * 1024
        return c
    }()

    private var blocks: [Block] {
        let memo63 = isStreaming ? Self.streamingBlocks63 : Self.settledBlocks63
        if text.utf8.count <= 262_144,
           let hit63 = memo63.object(forKey: text as NSString) {
            return hit63.value
        }
        let parsed63 = parseBlocks63()
        if text.utf8.count <= 262_144 {
            memo63.setObject(BlockBox63(parsed63), forKey: text as NSString,
                             cost: max(text.utf8.count, 64))
        }
        return parsed63
    }

    private func parseBlocks63() -> [Block] {
        // Ronde 21: hanya proyeksi tampilan yang dibatasi (128KB,
        // gambar ditahan, link maks 100); text asli utuh untuk salin.
        // RONDE67_CRLF: CRLF/CR lama menyisakan \r di ekor tiap
        // baris (trim .whitespaces tidak membuangnya): separator
        // tabel gagal, bahasa fence dan heading membawa \r.
        // Normalisasi hanya proyeksi tampilan; teks asli utuh.
        var projected = MarkdownSafetyPolicy.displayProjection(text)
        if projected.contains("\r") {
            projected = projected
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        }
        let allLines = projected.components(separatedBy: "\n")
        var result: [Block] = []
        var nonCodeBuffer: [String] = []
        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []
        // RONDE67_FENCE: panjang+karakter fence pembuka diingat;
        // penutup wajib karakter sama, >= pembuka, tanpa info.
        var fenceChar67: Character = "`"
        var fenceLen67 = 0

        func flushNonCode() {
            guard !nonCodeBuffer.isEmpty else { return }
            var i = 0
            while i < nonCodeBuffer.count {
                let current = nonCodeBuffer[i]
                if i + 1 < nonCodeBuffer.count,
                   current.contains("|"),
                   Self.isTableSeparator(nonCodeBuffer[i + 1]) {
                    let headers = Self.parseTableCells64(
                        current, limit: MarkdownSafetyPolicy.maxTableCols + 1)
                    var rows: [[String]] = []
                    var totalRows63 = 0
                    var wideRow63 = false
                    var j = i + 2
                    while j < nonCodeBuffer.count {
                        let rowLine = nonCodeBuffer[j]
                        // RONDE64_TABLE_ROW_GUARD: ekuivalen persis
                        // tanpa trim per baris (baris kosong tidak
                        // mungkin mengandung |).
                        if !rowLine.contains("|") { break }
                        totalRows63 += 1
                        // RONDE63_TABLE_EARLY_CAP: sesudah cap baris,
                        // baris tetap dikonsumsi (batas tabel benar)
                        // tanpa parse sel; lebar dicek dari hitungan |.
                        if rows.count <= MarkdownSafetyPolicy.maxTableRows {
                            rows.append(Self.parseTableCells64(
                                rowLine, limit: MarkdownSafetyPolicy.maxTableCols + 1))
                        } else if rowLine.reduce(0, { $0 + ($1 == "|" ? 1 : 0) })
                            > MarkdownSafetyPolicy.maxTableCols + 1 {
                            wideRow63 = true
                        }
                        j += 1
                    }
                    let cappedHeaders = headers.prefix(MarkdownSafetyPolicy.maxTableCols)
                        .map { PersistenceStore.capUTF8($0, maxBytes: MarkdownSafetyPolicy.maxTableCellBytes) }
                    let tableTruncated = headers.count > MarkdownSafetyPolicy.maxTableCols
                        || totalRows63 > MarkdownSafetyPolicy.maxTableRows
                        || wideRow63
                        || rows.contains { $0.count > MarkdownSafetyPolicy.maxTableCols }
                    var cappedRows = rows.prefix(tableTruncated
                        ? MarkdownSafetyPolicy.maxTableRows - 1
                        : MarkdownSafetyPolicy.maxTableRows)
                        .map { $0.prefix(MarkdownSafetyPolicy.maxTableCols)
                            .map { PersistenceStore.capUTF8($0, maxBytes: MarkdownSafetyPolicy.maxTableCellBytes) } }
                    if tableTruncated { cappedRows.append(["[MARKDOWN_TABLE_TRUNCATED]"]) }
                    result.append(.table(Array(cappedHeaders), cappedRows))
                    i = j
                } else {
                    result.append(.line(current))
                    i += 1
                }
            }
            nonCodeBuffer = []
        }

        for rawLine in allLines {
            // RONDE67_FENCE: dulu semua baris berawalan ``` dianggap
            // fence: blok ```` (memuat contoh ```) tertutup dini,
            // baris ```lang di dalam kode ikut menutup, fence ~~~
            // tidak dikenal, dan ````x`y```` (backtick di info,
            // bukan fence CommonMark) membuka blok kode palsu.
            let trimmedFence = rawLine.trimmingCharacters(in: .whitespaces)
            var fenceRun67 = 0
            var fenceKind67: Character = "`"
            if let first67 = trimmedFence.first,
               first67 == "`" || first67 == "~" {
                fenceKind67 = first67
                fenceRun67 = trimmedFence.prefix(while: { $0 == first67 }).count
            }
            let fenceRest67 = fenceRun67 >= 3
                ? String(trimmedFence.dropFirst(fenceRun67))
                    .trimmingCharacters(in: .whitespaces)
                : ""
            let isFence67 = fenceRun67 >= 3 && (inCode
                ? fenceKind67 == fenceChar67 && fenceRun67 >= fenceLen67
                    && fenceRest67.isEmpty
                : fenceKind67 == "~" || !fenceRest67.contains("`"))
            if isFence67 {
                if inCode {
                    result.append(.code(codeLang, MarkdownSafetyPolicy.capJoinedLines71(
                        codeLines,
                        maxBytes: MarkdownSafetyPolicy.maxCodeBlockBytes,
                        marker: "\n\u{2026}[CODE_BLOCK_TRUNCATED]")))
                    codeLines = []
                    inCode = false
                    fenceLen67 = 0
                } else {
                    flushNonCode()
                    inCode = true
                    fenceChar67 = fenceKind67
                    fenceLen67 = fenceRun67
                    codeLang = fenceRest67
                }
                continue
            }
            if inCode {
                codeLines.append(rawLine)
            } else {
                nonCodeBuffer.append(rawLine)
            }
        }
        if inCode {
            // Fence menggantung (streaming SSE) ditutup virtual di sini.
            result.append(.code(codeLang, MarkdownSafetyPolicy.capJoinedLines71(
                codeLines,
                maxBytes: MarkdownSafetyPolicy.maxCodeBlockBytes,
                marker: "\n\u{2026}[CODE_BLOCK_TRUNCATED]")))
        } else {
            flushNonCode()
        }
        // Ronde 21: maks 400 blok; sisanya 1 blok teks polos penanda.
        if result.count > MarkdownSafetyPolicy.maxBlocks {
            let kept = Array(result.prefix(MarkdownSafetyPolicy.maxBlocks - 1))
            return kept + [.line("[MARKDOWN_BLOCK_CAP]")]
        }
        return result
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        // RONDE65_SEPARATOR_SCAN: state-machine tanpa substring;
        // dulu split tak terbatas mengalokasikan puluhan ribu sel
        // tiap flush untuk baris calon separator penuh pipe.
        // Ekuivalen lama: sel ter-trim non-kosong, wajib ada '-',
        // hanya '-'|':' (spasi internal sel = invalid).
        let t65 = line.trimmingCharacters(in: .whitespaces)
        guard t65.contains("|"), t65.contains("-") else { return false }
        var start65 = t65.startIndex
        var end65 = t65.endIndex
        if t65.hasPrefix("|") { start65 = t65.index(after: start65) }
        if t65.hasSuffix("|"), t65.count > 1 {
            end65 = t65.index(before: end65)
        }
        guard start65 < end65 else { return false }
        var cellDash65 = false
        var cellContent65 = false
        var cellTrailingSpace65 = false
        var idx65 = start65
        while idx65 < end65 {
            let ch65 = t65[idx65]
            if ch65 == "|" {
                guard cellContent65, cellDash65 else { return false }
                cellDash65 = false; cellContent65 = false
                cellTrailingSpace65 = false
            } else if ch65 == "-" || ch65 == ":" {
                guard !cellTrailingSpace65 else { return false }
                cellContent65 = true
                if ch65 == "-" { cellDash65 = true }
            } else if ch65 == " " || ch65 == "\t" {
                if cellContent65 { cellTrailingSpace65 = true }
            } else {
                return false
            }
            idx65 = t65.index(after: idx65)
        }
        return cellContent65 && cellDash65 // satu sel |-| sah (lama)
    }

    /// RONDE64_TABLE_CELLS_LIMIT: pindai manual maks `limit` sel
    /// (sentinel maxTableCols+1 menjaga flag overflow tetap benar)
    /// dan tangani pipe ter-escape GFM (\| = pipe literal, \\ =
    /// backslash literal); dulu baris 128KB penuh | mengalokasikan
    /// puluhan ribu substring dan \| ikut terbelah menggeser kolom.
    private static func parseTableCells64(_ line: String, limit: Int) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|"), !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var current = ""
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            let next = s.index(after: idx)
            if ch == "\\", next < s.endIndex,
               s[next] == "|" || s[next] == "\\" {
                current.append(s[next])
                idx = s.index(after: next)
                continue
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                if cells.count >= limit { return cells }
                current = ""
                idx = next
                continue
            }
            current.append(ch)
            idx = next
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }


    var body: some View {
        let baseSize = effectiveFontSize
        let blocks64 = blocks
        VStack(alignment: .leading, spacing: 3 + theme.lineSpacing * 0.4) {
            // RONDE64_STREAMING_CACHEABLE: blok sebelum blok terakhir
            // sudah final saat streaming (append-only), aman masuk
            // cache inline; kunci string persis tidak pernah basi.
            ForEach(Array(blocks64.enumerated()), id: \.offset) { offset64, block in
                switch block {
                case .code(let lang, let body):
                    CodeBlockView(language: lang, code: body, baseFontSize: baseSize,
                                  useCustomColors: theme.useCustomColors,
                                  surfaceHex: theme.surfaceHex,
                                  textHex: theme.textHex,
                                  autoContrastText: theme.autoContrastText)
                        .equatable()
                case .table(let headers, let rows):
                    MarkdownTableSubView63(
                        headers: headers, rows: rows, baseFontSize: baseSize,
                        fontDesign: theme.fontDesign,
                        useCustomColors: theme.useCustomColors,
                        surfaceHex: theme.surfaceHex,
                        cacheable: !isStreaming || offset64 < blocks64.count - 1)
                        .equatable()
                case .line(let line):
                    MarkdownLineSubView(
                        line: line,
                        baseFontSize: baseSize,
                        fontDesign: theme.fontDesign,
                        accentColor: store.accentColor,
                        cacheable: !isStreaming || offset64 < blocks64.count - 1
                    )
                    .equatable()
                }
            }
        }
        .font(.system(size: baseSize, weight: theme.swiftUIFontWeight, design: theme.fontDesign))
        .lineSpacing(theme.lineSpacing)
        .foregroundStyle(overrideTextColor ?? .primary)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            // Ronde 21: semua klik link Markdown lewat policy fail-closed;
            // penolakan = 1 audit persisten + toast, 0 navigasi keluar.
            if let code = MarkdownSafetyPolicy.evaluateLink(url) {
                store.upsertActivityItem(AgentActivityItem(
                    kind: .browser,
                    title: "Link Markdown ditahan",
                    summary: code,
                    detailText: MarkdownSafetyPolicy.auditPreview(url),
                    status: "denied"), persistNow: true)
                store.showToast("Link ditahan: \(code)", icon: "shield.lefthalf.filled", isError: true)
                return .discarded
            }
            return .systemAction
        })
        .transaction { txn in
            if isStreaming {
                txn.disablesAnimations = true
                txn.animation = nil
            }
        }
    }

}

/// RONDE63_MARKDOWN_MEMO: tabel equatable; semua input render masuk
/// == agar tema/font/cacheable berubah tetap render ulang.
private struct MarkdownTableSubView63: View, Equatable {
    let headers: [String]
    let rows: [[String]]
    let baseFontSize: Double
    let fontDesign: Font.Design
    let useCustomColors: Bool
    let surfaceHex: String
    let cacheable: Bool

    static func == (lhs: MarkdownTableSubView63, rhs: MarkdownTableSubView63) -> Bool {
        lhs.headers == rhs.headers && lhs.rows == rhs.rows
            && lhs.baseFontSize == rhs.baseFontSize
            && lhs.fontDesign == rhs.fontDesign
            && lhs.useCustomColors == rhs.useCustomColors
            && lhs.surfaceHex == rhs.surfaceHex
        // RONDE64_CACHEABLE_NOT_EQUATABLE: cacheable hanya soal memo,
        // output inline murni fungsi string; ikut == memaksa render
        // ulang semua baris saat streaming selesai tanpa perubahan
        // visual.
    }

var body: some View {
    let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
    let surfaceBg = useCustomColors
        ? ColorHex.color(surfaceHex)
        : Color(uiColor: .secondarySystemGroupedBackground)
    if colCount > 0 {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<colCount, id: \.self) { c in
                        MarkdownView.inlineText63(c < headers.count ? headers[c] : "", cacheable: true) // RONDE65_CELL_CACHEABLE header final sejak separator ada
                            .font(.system(size: max(baseFontSize - 2, 11), weight: .semibold, design: fontDesign))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                }
                .background(Color.primary.opacity(0.07))

                Divider()

                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    GridRow {
                        ForEach(0..<colCount, id: \.self) { c in
                            MarkdownView.inlineText63(c < row.count ? row[c] : "",
                                cacheable: cacheable || rIdx < rows.count - 1 || c < row.count - 1) // RONDE65_CELL_CACHEABLE
                                .font(.system(size: max(baseFontSize - 2, 11), design: fontDesign))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                        }
                    }
                    .background(rIdx % 2 == 1 ? Color.primary.opacity(0.03) : Color.clear)

                    if rIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .background(surfaceBg)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.09)))
        }
        .padding(.vertical, 4)
    }
}


}

extension MarkdownView {
    fileprivate static func inlineText63(_ s: String, cacheable: Bool = true) -> Text {
        InlineMarkdownCache.attributedText(s, cacheable: cacheable)
    }
}

private struct MarkdownLineSubView: View, Equatable {
    // RONDE63: scan digit manual, tanpa kompilasi regex per baris.
    private static func numberedPrefix63(_ t: String) -> (marker: String, rest: String)? {
        var idx = t.startIndex
        var digits = 0
        while idx < t.endIndex, t[idx].isNumber, t[idx].isASCII {
            digits += 1
            idx = t.index(after: idx)
        }
        guard digits > 0, idx < t.endIndex, t[idx] == "." else { return nil }
        let afterDot = t.index(after: idx)
        guard afterDot < t.endIndex, t[afterDot].isWhitespace else { return nil }
        var rest = afterDot
        while rest < t.endIndex, t[rest].isWhitespace { rest = t.index(after: rest) }
        return (String(t[..<idx]) + ".", String(t[rest...]))
    }

    let line: String
    let baseFontSize: Double
    let fontDesign: Font.Design
    let accentColor: Color
    var cacheable: Bool = true

    static func == (lhs: MarkdownLineSubView, rhs: MarkdownLineSubView) -> Bool {
        // RONDE63: accentColor + cacheable ikut == (dulu aksen basi).
        lhs.line == rhs.line && lhs.baseFontSize == rhs.baseFontSize
            && lhs.fontDesign == rhs.fontDesign
            && lhs.accentColor == rhs.accentColor
        // RONDE64_CACHEABLE_NOT_EQUATABLE: lihat tabel di atas.
    }

    var body: some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 6)
        } else if trimmed.hasPrefix("###### ") {
            // RONDE67_HEADING56: dulu ##### / ###### tampil mentah.
            MarkdownView.inlineText63(String(trimmed.dropFirst(7)), cacheable: cacheable)
                .font(.system(size: max(baseFontSize - 1, 11), weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("##### ") {
            MarkdownView.inlineText63(String(trimmed.dropFirst(6)), cacheable: cacheable)
                .font(.system(size: baseFontSize, weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("#### ") {
            MarkdownView.inlineText63(String(trimmed.dropFirst(5)), cacheable: cacheable)
                .font(.system(size: baseFontSize, weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("### ") {
            MarkdownView.inlineText63(String(trimmed.dropFirst(4)), cacheable: cacheable)
                .font(.system(size: baseFontSize + 1, weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("## ") {
            MarkdownView.inlineText63(String(trimmed.dropFirst(3)), cacheable: cacheable)
                .font(.system(size: baseFontSize + 3, weight: .bold, design: fontDesign))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("# ") {
            MarkdownView.inlineText63(String(trimmed.dropFirst(2)), cacheable: cacheable)
                .font(.system(size: baseFontSize + 5, weight: .bold, design: fontDesign))
                .padding(.top, 8)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            HStack(alignment: .top, spacing: 8) {
                Text("•").foregroundStyle(accentColor)
                MarkdownView.inlineText63(String(trimmed.dropFirst(2)), cacheable: cacheable)
            }
            .padding(.leading, 6)
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(accentColor).frame(width: 3)
                MarkdownView.inlineText63(String(trimmed.dropFirst(2)), cacheable: cacheable).opacity(0.84)
            }
        } else if trimmed == "---" || trimmed == "***" {
            Divider().padding(.vertical, 4)
        } else if let numbered63 = Self.numberedPrefix63(trimmed) {
            HStack(alignment: .top, spacing: 8) {
                Text(numbered63.marker)
                    .foregroundStyle(accentColor).fontWeight(.semibold).monospacedDigit()
                MarkdownView.inlineText63(numbered63.rest, cacheable: cacheable)
            }
            .padding(.leading, 6)
        } else {
            MarkdownView.inlineText63(line, cacheable: cacheable)
        }
    }
}

struct CodeBlockView: View, Equatable {
    let language: String
    let code: String
    var baseFontSize: Double = 16
    var useCustomColors: Bool = false
    var surfaceHex: String = ""
    var textHex: String = ""
    var autoContrastText: Bool = true
    @State private var copied = false
    @State private var wrapLines = false
    @State private var copiedGen65 = 0 // RONDE65_COPIED_GEN
    @Environment(AppStore.self) private var store

    static func == (lhs: CodeBlockView, rhs: CodeBlockView) -> Bool {
        // RONDE63: field tema ikut == agar ganti tema tidak basi.
        lhs.language == rhs.language && lhs.code == rhs.code
            && lhs.baseFontSize == rhs.baseFontSize
            && lhs.useCustomColors == rhs.useCustomColors
            && lhs.surfaceHex == rhs.surfaceHex
            && lhs.textHex == rhs.textHex
            && lhs.autoContrastText == rhs.autoContrastText
    }

    var body: some View {
        let theme = store.settings.theme
        let surfaceBg = theme.useCustomColors
            ? ColorHex.color(theme.surfaceHex)
            : Color(uiColor: .secondarySystemGroupedBackground)
        let codeFg = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.surfaceHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : .primary

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(language.isEmpty ? "kode" : language)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    wrapLines.toggle()
                    store.hapticSelection()
                } label: {
                    Label(wrapLines ? "Scroll" : "Wrap",
                          systemImage: wrapLines ? "arrow.left.and.right.text.vertical" : "text.word.spacing")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(wrapLines ? "Gunakan gulir horizontal kode" : "Bungkus baris kode panjang")

                Button {
                    Ronde33ClipboardMarkdown.copy(code) // ronde33-clipboard-secret-expiry
                    copied = true
                    copiedGen65 += 1
                    let gen65 = copiedGen65
                    store.hapticSuccess()
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedGen65 == gen65 { copied = false }
                    }
                } label: {
                    Label(copied ? "Tersalin" : "Salin", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copied ? .green : .primary)
                        .frame(minHeight: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Salin blok kode")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06))

            if wrapLines {
                Text(code)
                    .font(.system(size: max(baseFontSize - 3, 11.5), design: .monospaced))
                    .foregroundStyle(codeFg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .textSelection(.enabled)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(size: max(baseFontSize - 3, 11.5), design: .monospaced))
                        .foregroundStyle(codeFg)
                        .padding(10)
                        .textSelection(.enabled)
                }
            }
        }
        .background(surfaceBg)
        .onChange(of: code) { old65, new65 in
            copied = false
            copiedGen65 += 1
            // RONDE65_WRAP_RESET: identitas offset mewarisi state
            // saat konten diganti (edit); pertumbuhan append
            // streaming mempertahankan Wrap.
            if !new65.hasPrefix(old65) { wrapLines = false }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        .padding(.vertical, 4)
    }
}
