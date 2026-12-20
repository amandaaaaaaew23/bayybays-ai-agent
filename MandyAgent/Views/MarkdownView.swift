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


/// Cache inline AttributedString berbatas memori agar baris Markdown lama 0x di-parse ulang saat streaming.
private enum InlineMarkdownCache {
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let c = NSCache<NSString, NSAttributedString>()
        c.countLimit = 800
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()

    static func attributedText(_ raw: String) -> Text {
        if raw.count <= 600, let cached = cache.object(forKey: raw as NSString),
           let swiftAttr = try? AttributedString(cached, including: \.foundation) {
            return Text(swiftAttr)
        }
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            if raw.count <= 600 {
                let nsAttr = NSAttributedString(attr)
                cache.setObject(nsAttr, forKey: raw as NSString, cost: raw.utf8.count)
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

    private var blocks: [Block] {
        // Ronde 21: hanya proyeksi tampilan yang dibatasi (128KB,
        // gambar ditahan, link maks 100); text asli utuh untuk salin.
        let projected = MarkdownSafetyPolicy.displayProjection(text)
        let allLines = projected.components(separatedBy: "\n")
        var result: [Block] = []
        var nonCodeBuffer: [String] = []
        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []

        func flushNonCode() {
            guard !nonCodeBuffer.isEmpty else { return }
            var i = 0
            while i < nonCodeBuffer.count {
                let current = nonCodeBuffer[i]
                if i + 1 < nonCodeBuffer.count,
                   current.contains("|"),
                   Self.isTableSeparator(nonCodeBuffer[i + 1]) {
                    let headers = Self.parseTableCells(current)
                    var rows: [[String]] = []
                    var j = i + 2
                    while j < nonCodeBuffer.count {
                        let rowLine = nonCodeBuffer[j]
                        let trimmedRow = rowLine.trimmingCharacters(in: .whitespaces)
                        if trimmedRow.isEmpty || !trimmedRow.contains("|") { break }
                        rows.append(Self.parseTableCells(rowLine))
                        j += 1
                    }
                    let cappedHeaders = headers.prefix(MarkdownSafetyPolicy.maxTableCols)
                        .map { PersistenceStore.capUTF8($0, maxBytes: MarkdownSafetyPolicy.maxTableCellBytes) }
                    let tableTruncated = headers.count > MarkdownSafetyPolicy.maxTableCols
                        || rows.count > MarkdownSafetyPolicy.maxTableRows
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
            let trimmedFence = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmedFence.hasPrefix("```") {
                if inCode {
                    result.append(.code(codeLang, MarkdownSafetyPolicy.capWithMarker(
                        codeLines.joined(separator: "\n"),
                        maxBytes: MarkdownSafetyPolicy.maxCodeBlockBytes,
                        marker: "\n\u{2026}[CODE_BLOCK_TRUNCATED]")))
                    codeLines = []
                    inCode = false
                } else {
                    flushNonCode()
                    inCode = true
                    codeLang = String(trimmedFence.dropFirst(3)).trimmingCharacters(in: .whitespaces)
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
            result.append(.code(codeLang, MarkdownSafetyPolicy.capWithMarker(
                codeLines.joined(separator: "\n"),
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
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let cells = parseTableCells(trimmed)
        guard !cells.isEmpty else { return false }
        for cell in cells {
            let clean = cell.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, clean.contains("-") else { return false }
            let validChars = clean.allSatisfy { $0 == "-" || $0 == ":" }
            if !validChars { return false }
        }
        return true
    }

    private static func parseTableCells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var body: some View {
        let baseSize = effectiveFontSize
        VStack(alignment: .leading, spacing: 3 + theme.lineSpacing * 0.4) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let lang, let body):
                    CodeBlockView(language: lang, code: body, baseFontSize: baseSize)
                        .equatable()
                case .table(let headers, let rows):
                    tableView(headers: headers, rows: rows, baseFontSize: baseSize)
                case .line(let line):
                    MarkdownLineSubView(
                        line: line,
                        baseFontSize: baseSize,
                        fontDesign: theme.fontDesign,
                        accentColor: store.accentColor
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

    @ViewBuilder
    private func tableView(headers: [String], rows: [[String]], baseFontSize: Double) -> some View {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        let surfaceBg = theme.useCustomColors
            ? ColorHex.color(theme.surfaceHex)
            : Color(uiColor: .secondarySystemGroupedBackground)
        if colCount > 0 {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(0..<colCount, id: \.self) { c in
                            Self.inlineText(c < headers.count ? headers[c] : "")
                                .font(.system(size: max(baseFontSize - 2, 11), weight: .semibold, design: theme.fontDesign))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                        }
                    }
                    .background(Color.primary.opacity(0.07))

                    Divider()

                    ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                        GridRow {
                            ForEach(0..<colCount, id: \.self) { c in
                                Self.inlineText(c < row.count ? row[c] : "")
                                    .font(.system(size: max(baseFontSize - 2, 11), design: theme.fontDesign))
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

    fileprivate static func inlineText(_ s: String) -> Text {
        InlineMarkdownCache.attributedText(s)
    }
}

private struct MarkdownLineSubView: View, Equatable {
    let line: String
    let baseFontSize: Double
    let fontDesign: Font.Design
    let accentColor: Color

    static func == (lhs: MarkdownLineSubView, rhs: MarkdownLineSubView) -> Bool {
        lhs.line == rhs.line && lhs.baseFontSize == rhs.baseFontSize && lhs.fontDesign == rhs.fontDesign
    }

    var body: some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 6)
        } else if trimmed.hasPrefix("#### ") {
            MarkdownView.inlineText(String(trimmed.dropFirst(5)))
                .font(.system(size: baseFontSize, weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("### ") {
            MarkdownView.inlineText(String(trimmed.dropFirst(4)))
                .font(.system(size: baseFontSize + 1, weight: .semibold, design: fontDesign))
        } else if trimmed.hasPrefix("## ") {
            MarkdownView.inlineText(String(trimmed.dropFirst(3)))
                .font(.system(size: baseFontSize + 3, weight: .bold, design: fontDesign))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("# ") {
            MarkdownView.inlineText(String(trimmed.dropFirst(2)))
                .font(.system(size: baseFontSize + 5, weight: .bold, design: fontDesign))
                .padding(.top, 8)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            HStack(alignment: .top, spacing: 8) {
                Text("•").foregroundStyle(accentColor)
                MarkdownView.inlineText(String(trimmed.dropFirst(2)))
            }
            .padding(.leading, 6)
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(accentColor).frame(width: 3)
                MarkdownView.inlineText(String(trimmed.dropFirst(2))).opacity(0.84)
            }
        } else if trimmed == "---" || trimmed == "***" {
            Divider().padding(.vertical, 4)
        } else if let match = trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) {
            HStack(alignment: .top, spacing: 8) {
                Text(String(trimmed[match]).trimmingCharacters(in: .whitespaces))
                    .foregroundStyle(accentColor).fontWeight(.semibold).monospacedDigit()
                MarkdownView.inlineText(String(trimmed[match.upperBound...]))
            }
            .padding(.leading, 6)
        } else {
            MarkdownView.inlineText(line)
        }
    }
}

struct CodeBlockView: View, Equatable {
    let language: String
    let code: String
    var baseFontSize: Double = 16
    @State private var copied = false
    @State private var wrapLines = false
    @Environment(AppStore.self) private var store

    static func == (lhs: CodeBlockView, rhs: CodeBlockView) -> Bool {
        lhs.language == rhs.language && lhs.code == rhs.code && lhs.baseFontSize == rhs.baseFontSize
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
                    store.hapticSuccess()
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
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
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        .padding(.vertical, 4)
    }
}
