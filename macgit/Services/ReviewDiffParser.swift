// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation

nonisolated struct ReviewRawEntry: Equatable, Sendable {
    let status: Character
    let score: Int?
    let oldMode: String
    let newMode: String
    let oldID: String
    let newID: String
    let path: String
    let oldPath: String?
}

nonisolated enum ReviewUnitIdentity {
    /// Line numbers are left out on purpose: a unit keeps its id when other parts of the file change.
    static func make(path: String, kind: String, body: Data, occurrence: Int) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(path.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(kind.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: body)
        hasher.update(data: Data([0]))
        hasher.update(data: Data(String(occurrence).utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Reads `git diff --raw -z` and the matching `git diff -p` output from bytes.
///
/// Paths come from the raw listing, never from the `diff --git` headers, so quoting, spaces and
/// non-ASCII names cannot confuse the parser. Patch sections are matched to entries in order.
nonisolated enum ReviewDiffParser {
    /// Options that make the output independent of user configuration. Pair with the `-c` settings
    /// in `configOverrides`.
    static let diffOptions = [
        "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative", "--no-color-moved",
        "--src-prefix=a/", "--dst-prefix=b/", "--find-renames", "--full-index",
        "--ignore-submodules=none", "--submodule=short", "--diff-algorithm=default",
        "--inter-hunk-context=0", "-U3"
    ]

    static let configOverrides = [
        "-c", "core.quotePath=false",
        "-c", "diff.noprefix=false",
        "-c", "diff.mnemonicPrefix=false",
        "-c", "diff.external=",
        "-c", "diff.suppressBlankEmpty=false",
        "-c", "diff.renames=true",
        "-c", "diff.context=3",
        "-c", "diff.interHunkContext=0",
        "-c", "diff.algorithm=default",
        "-c", "diff.ignoreSubmodules=none",
        "-c", "diff.submodule=short",
        "-c", "diff.relative=false"
    ]

    // MARK: Raw listing

    static func parseRaw(_ data: Data) -> [ReviewRawEntry] {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var entries: [ReviewRawEntry] = []
        var index = 0
        while index < fields.count {
            let field = fields[index]
            guard field.hasPrefix(":") else { index += 1; continue }
            let tokens = field.dropFirst().split(separator: " ").map(String.init)
            guard tokens.count >= 5, let statusCharacter = tokens[4].first else { index += 1; continue }
            let score = Int(tokens[4].dropFirst())
            if statusCharacter == "R" || statusCharacter == "C" {
                guard index + 2 < fields.count else { break }
                entries.append(ReviewRawEntry(
                    status: statusCharacter, score: score,
                    oldMode: tokens[0], newMode: tokens[1], oldID: tokens[2], newID: tokens[3],
                    path: fields[index + 2], oldPath: fields[index + 1]
                ))
                index += 3
            } else {
                guard index + 1 < fields.count else { break }
                entries.append(ReviewRawEntry(
                    status: statusCharacter, score: score,
                    oldMode: tokens[0], newMode: tokens[1], oldID: tokens[2], newID: tokens[3],
                    path: fields[index + 1], oldPath: nil
                ))
                index += 2
            }
        }
        return entries
    }

    /// Changed line counts per final path from `git diff --numstat -z`; binary files count as 0.
    static func parseNumstat(_ data: Data) -> [String: Int] {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        var counts: [String: Int] = [:]
        var index = 0
        while index < fields.count {
            let record = String(decoding: fields[index], as: UTF8.self)
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { index += 1; continue }
            let changed = (Int(parts[0]) ?? 0) + (Int(parts[1]) ?? 0)
            if parts[2].isEmpty {
                guard index + 2 < fields.count else { break }
                counts[String(decoding: fields[index + 2], as: UTF8.self)] = changed
                index += 3
            } else {
                counts[String(parts[2])] = changed
                index += 1
            }
        }
        return counts
    }

    // MARK: Patch sections

    struct Hunk {
        let lines: [Data]
        let header: ParsedHunkHeader
    }

    struct ParsedHunkHeader {
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
    }

    struct Section {
        /// Lines after the `diff --git` line up to the first hunk.
        let headerLines: [Data]
        let fileHeaderLines: [Data]
        let isBinary: Bool
        let hunks: [Hunk]
        let rawBody: Data
    }

    static func sections(in data: Data) -> [Section] {
        var result: [Section] = []
        var current: [Data] = []
        var started = false
        let prefix = Data("diff --git ".utf8)
        func flush() {
            if started { result.append(makeSection(from: current)) }
            current = []
        }
        for line in lines(of: data) {
            if line.starts(with: prefix) {
                flush()
                started = true
            } else if started {
                current.append(line)
            }
        }
        flush()
        return result
    }

    private static func lines(of data: Data) -> [Data] {
        var result = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        if result.last?.isEmpty == true { result.removeLast() }
        return result
    }

    private static func makeSection(from lines: [Data]) -> Section {
        var header: [Data] = []
        var fileHeader: [Data] = []
        var hunks: [Hunk] = []
        var currentHunk: [Data] = []
        var currentHeader: ParsedHunkHeader?
        var isBinary = false
        let hunkMarker = Data("@@".utf8)
        let minus = Data("--- ".utf8)
        let plus = Data("+++ ".utf8)
        let binary = Data("Binary files ".utf8)
        let gitBinary = Data("GIT binary patch".utf8)

        func closeHunk() {
            if let currentHeader { hunks.append(Hunk(lines: currentHunk, header: currentHeader)) }
            currentHunk = []
            currentHeader = nil
        }

        for line in lines {
            if line.starts(with: hunkMarker) {
                closeHunk()
                let text = String(decoding: line, as: UTF8.self)
                currentHeader = parseHunkHeader(text)
                currentHunk = [line]
                if currentHeader == nil { currentHeader = ParsedHunkHeader(oldStart: 0, oldCount: 0, newStart: 0, newCount: 0) }
                continue
            }
            if currentHeader != nil {
                currentHunk.append(line)
                continue
            }
            if line.starts(with: binary) || line.starts(with: gitBinary) { isBinary = true }
            if line.starts(with: minus) || line.starts(with: plus), fileHeader.count < 2 {
                fileHeader.append(line)
            }
            header.append(line)
        }
        closeHunk()

        var body = Data()
        for line in lines { body.append(line); body.append(0x0A) }
        return Section(headerLines: header, fileHeaderLines: fileHeader, isBinary: isBinary, hunks: hunks, rawBody: body)
    }

    static func parseHunkHeader(_ text: String) -> ParsedHunkHeader? {
        // @@ -a[,b] +c[,d] @@ optional section
        guard text.hasPrefix("@@ -"),
              let close = text.range(of: " @@", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) else {
            return nil
        }
        let numbers = text[text.index(text.startIndex, offsetBy: 4)..<close.lowerBound].split(separator: " ")
        guard numbers.count == 2, numbers[1].hasPrefix("+") else { return nil }
        func range(_ token: Substring) -> (Int, Int)? {
            let parts = token.split(separator: ",", omittingEmptySubsequences: false)
            guard let start = Int(parts[0]) else { return nil }
            if parts.count == 1 { return (start, 1) }
            guard let count = Int(parts[1]) else { return nil }
            return (start, count)
        }
        guard let old = range(numbers[0]), let new = range(numbers[1].dropFirst()) else { return nil }
        return ParsedHunkHeader(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1)
    }

    // MARK: Files

    /// Builds files from the raw listing and the patch for the same two trees.
    /// Entries listed in `truncatedPaths` have no patch section and become one truncated unit.
    static func files(
        entries: [ReviewRawEntry],
        patch: Data,
        truncatedPaths: Set<String> = []
    ) throws -> [ReviewFile] {
        let parsedSections = sections(in: patch)
        var sectionIndex = 0
        var occurrences: [String: Int] = [:]
        var files: [ReviewFile] = []

        for entry in entries {
            if truncatedPaths.contains(entry.path) {
                files.append(truncatedFile(for: entry, occurrences: &occurrences))
                continue
            }
            let needed = entry.status == "T" ? 2 : 1
            guard sectionIndex + needed <= parsedSections.count else {
                throw ReviewError.malformedDiff("missing patch for \(entry.path)")
            }
            let group = Array(parsedSections[sectionIndex..<(sectionIndex + needed)])
            sectionIndex += needed
            for section in group {
                if let indexLine = section.headerLines.first(where: { $0.starts(with: Data("index ".utf8)) }) {
                    let text = String(decoding: indexLine, as: UTF8.self)
                    let ids = text.dropFirst(6).split(separator: " ").first?.split(separator: ".", omittingEmptySubsequences: true)
                    if let ids, ids.count == 2, needed == 1,
                       String(ids[0]) != entry.oldID || String(ids[1]) != entry.newID {
                        throw ReviewError.malformedDiff("patch does not match \(entry.path)")
                    }
                }
            }
            files.append(file(for: entry, sections: group, occurrences: &occurrences))
        }
        guard sectionIndex == parsedSections.count else {
            throw ReviewError.malformedDiff("unexpected patch sections")
        }
        return files
    }

    private static func status(for character: Character) -> ReviewChangeStatus {
        switch character {
        case "A": .added
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "T": .typeChanged
        default: .modified
        }
    }

    private static func truncatedFile(for entry: ReviewRawEntry, occurrences: inout [String: Int]) -> ReviewFile {
        let body = Data("\(entry.oldID):\(entry.newID):\(entry.oldMode):\(entry.newMode)".utf8)
        let unit = ReviewUnit(
            id: nextID(path: entry.path, kind: ReviewWholeFileKind.truncated.rawValue, body: body, occurrences: &occurrences),
            path: entry.path,
            oldPath: entry.oldPath,
            content: .wholeFile(kind: .truncated, hunks: []),
            addedCount: 0,
            removedCount: 0
        )
        return ReviewFile(
            path: entry.path, oldPath: entry.oldPath, status: status(for: entry.status),
            oldMode: entry.oldMode, newMode: entry.newMode, units: [unit],
            isPartlyStaged: false, isBinary: false, isTruncated: true, oldID: entry.oldID, newID: entry.newID
        )
    }

    /// `total` is how many units of the file share this body. It is part of the id of repeated
    /// bodies, so when one of them goes away the others do not inherit its marks and assignments.
    private static func nextID(
        path: String, kind: String, body: Data, total: Int = 1, occurrences: inout [String: Int]
    ) -> String {
        let key = "\(path)\u{0}\(kind)\u{0}" + SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let occurrence = occurrences[key, default: 0]
        occurrences[key] = occurrence + 1
        return ReviewUnitIdentity.make(
            path: path, kind: total > 1 ? "\(kind) of \(total)" : kind, body: body, occurrence: occurrence
        )
    }

    private static func hunkBody(_ hunk: Hunk) -> Data {
        var body = Data()
        for line in hunk.lines.dropFirst() { body.append(line); body.append(0x0A) }
        return body
    }

    private static func file(for entry: ReviewRawEntry, sections: [Section], occurrences: inout [String: Int]) -> ReviewFile {
        let fileStatus = status(for: entry.status)
        let isBinary = sections.contains { $0.isBinary }
        let isSubmodule = entry.oldMode == "160000" || entry.newMode == "160000"
        let isSymlink = entry.oldMode == "120000" || entry.newMode == "120000"
        let allHunks = sections.flatMap(\.hunks)
        let validUTF8 = sections.allSatisfy { section in
            section.fileHeaderLines.allSatisfy { String(data: $0, encoding: .utf8) != nil }
                && section.hunks.allSatisfy { hunk in hunk.lines.allSatisfy { String(data: $0, encoding: .utf8) != nil } }
        }
        let hunkable = fileStatus == .modified
            && entry.oldMode == entry.newMode
            && !isBinary && !isSubmodule && !isSymlink && validUTF8
            && sections.count == 1
            && sections[0].fileHeaderLines.count == 2
            && !allHunks.isEmpty

        var units: [ReviewUnit] = []
        if hunkable {
            let fileHeader = sections[0].fileHeaderLines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
            let bodies = sections[0].hunks.map(hunkBody)
            let totals = Dictionary(bodies.map { ($0, 1) }, uniquingKeysWith: +)
            for (hunk, body) in zip(sections[0].hunks, bodies) {
                let text = hunk.lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
                let patch = ReviewHunkPatch(
                    fileHeader: fileHeader, text: text,
                    oldStart: hunk.header.oldStart, oldCount: hunk.header.oldCount,
                    newStart: hunk.header.newStart, newCount: hunk.header.newCount
                )
                let display = DiffParser.parse(withoutFinalNewline(text)).first
                    ?? DiffHunk(header: String(decoding: hunk.lines[0], as: UTF8.self), lines: [])
                let counts = lineCounts(of: hunk.lines)
                units.append(ReviewUnit(
                    id: nextID(
                        path: entry.path, kind: "hunk", body: body, total: totals[body] ?? 1, occurrences: &occurrences
                    ),
                    path: entry.path, oldPath: nil,
                    content: .hunk(patch, display),
                    addedCount: counts.added, removedCount: counts.removed
                ))
            }
        } else {
            let kind: ReviewWholeFileKind
            if isSubmodule { kind = .submodule }
            else if fileStatus == .typeChanged { kind = .typeChange }
            else if isBinary { kind = .binary }
            else if fileStatus == .renamed { kind = .renamed }
            else if fileStatus == .copied { kind = .copied }
            else if fileStatus == .added { kind = .added }
            else if fileStatus == .deleted { kind = .deleted }
            else if isSymlink { kind = .symlink }
            else if entry.oldMode != entry.newMode { kind = .modeChange }
            else { kind = .nonText }
            var body = Data()
            for section in sections { body.append(section.rawBody) }
            let displayText = allHunks.map { hunk in
                hunk.lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
            }.joined()
            var added = 0
            var removed = 0
            for hunk in allHunks {
                let counts = lineCounts(of: hunk.lines)
                added += counts.added
                removed += counts.removed
            }
            units.append(ReviewUnit(
                id: nextID(path: entry.path, kind: kind.rawValue, body: body, occurrences: &occurrences),
                path: entry.path, oldPath: entry.oldPath,
                content: .wholeFile(kind: kind, hunks: isBinary ? [] : DiffParser.parse(withoutFinalNewline(displayText))),
                addedCount: added, removedCount: removed
            ))
        }
        return ReviewFile(
            path: entry.path, oldPath: entry.oldPath, status: fileStatus,
            oldMode: entry.oldMode, newMode: entry.newMode, units: units,
            isPartlyStaged: false, isBinary: isBinary, isTruncated: false, oldID: entry.oldID, newID: entry.newID
        )
    }

    /// `DiffParser` reads the text after a final newline as one more blank context line.
    private static func withoutFinalNewline(_ text: String) -> String {
        text.hasSuffix("\n") ? String(decoding: Array(text.utf8.dropLast()), as: UTF8.self) : text
    }

    private static func lineCounts(of lines: [Data]) -> (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        for line in lines.dropFirst() {
            switch line.first {
            case 0x2B: added += 1
            case 0x2D: removed += 1
            default: break
            }
        }
        return (added, removed)
    }
}
