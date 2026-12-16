import SwiftUI

/// Renderer markdown ringan: blok kode + copy, tabel horizontal, heading, list, quote, inline markdown.
struct MarkdownView: View {
    let text: String
    var fontScale: Double = 1.0
    @Environment(AppStore.self) private var store

    private enum Block {
        case code(String, String)           // bahasa, isi
        case table([String], [[String]])    // header, baris
        case line(String)
    }

    private var blocks: [Block] {
        let allLines = text.components(separatedBy: "\n")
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
                    result.append(.table(headers, rows))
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
                    result.append(.code(codeLang, codeLines.joined(separator: "\n")))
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
            result.append(.code(codeLang, codeLines.joined(separator: "\n")))
        } else {
            flushNonCode()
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
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let lang, let body):
                    CodeBlockView(language: lang, code: body, fontScale: fontScale)
                case .table(let headers, let rows):
                    tableView(headers: headers, rows: rows)
                case .line(let line):
                    lineView(line)
                }
            }
        }
        .font(.system(size: 16 * fontScale))
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func tableView(headers: [String], rows: [[String]]) -> some View {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        if colCount > 0 {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(0..<colCount, id: \.self) { c in
                            inline(c < headers.count ? headers[c] : "")
                                .font(.system(size: 14 * fontScale, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                        }
                    }
                    .background(Color.primary.opacity(0.07))

                    Divider()

                    ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                        GridRow {
                            ForEach(0..<colCount, id: \.self) { c in
                                inline(c < row.count ? row[c] : "")
                                    .font(.system(size: 14 * fontScale))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                            }
                        }
                        .background(rIdx % 2 == 1 ? Color.primary.opacity(0.025) : Color.clear)

                        if rIdx < rows.count - 1 {
                            Divider()
                        }
                    }
                }
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func lineView(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 6)
        } else if trimmed.hasPrefix("#### ") {
            inline(String(trimmed.dropFirst(5))).font(.system(size: 16 * fontScale, weight: .semibold))
        } else if trimmed.hasPrefix("### ") {
            inline(String(trimmed.dropFirst(4))).font(.system(size: 17 * fontScale, weight: .semibold))
        } else if trimmed.hasPrefix("## ") {
            inline(String(trimmed.dropFirst(3))).font(.system(size: 19 * fontScale, weight: .bold))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("# ") {
            inline(String(trimmed.dropFirst(2))).font(.system(size: 21 * fontScale, weight: .bold))
                .padding(.top, 8)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
            HStack(alignment: .top, spacing: 8) {
                Text("•").foregroundStyle(store.accentColor)
                inline(String(trimmed.dropFirst(2)))
            }
            .padding(.leading, 6)
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(store.accentColor).frame(width: 3)
                inline(String(trimmed.dropFirst(2))).foregroundStyle(.secondary)
            }
        } else if trimmed == "---" || trimmed == "***" {
            Divider().padding(.vertical, 4)
        } else if let match = trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) {
            HStack(alignment: .top, spacing: 8) {
                Text(String(trimmed[match]).trimmingCharacters(in: .whitespaces))
                    .foregroundStyle(store.accentColor).fontWeight(.semibold)
                inline(String(trimmed[match.upperBound...]))
            }
            .padding(.leading, 6)
        } else {
            inline(line)
        }
    }

    private func inline(_ s: String) -> Text {
        if let attr = try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(s)
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    var fontScale: Double = 1.0
    @State private var copied = false
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "kode" : language)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    store.haptic()
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                } label: {
                    Label(copied ? "Tersalin" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.primary.opacity(0.06))
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13 * fontScale, design: .monospaced))
                    .padding(10)
                    .textSelection(.enabled)
            }
        }
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
        .padding(.vertical, 4)
    }
}
