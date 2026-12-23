//
//  DiffPatchBuilder.swift
//  macgit
//

//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
import Foundation

enum DiffPatchBuilder {
    /// A patch for one hunk of a file's diff. Pass `reverse: true` when it is first applied with
    /// `git apply --reverse` (unstage, discard); undo then applies the same text the other way.
    nonisolated static func patchString(for hunk: DiffHunk, filePath: String, reverse: Bool = false) -> String {
        patch(for: hunk, selectedIDs: nil, filePath: filePath, reverse: reverse)
    }

    /// Like the above, limited to `selectedLines`. The other changes of the hunk stay as they are in
    /// the file the patch is applied to: the old side for stage, the new side for unstage and discard.
    nonisolated static func patchString(
        for hunk: DiffHunk, selectedLines: [DiffLine], filePath: String, reverse: Bool = false
    ) -> String {
        patch(for: hunk, selectedIDs: Set(selectedLines.map(\.id)), filePath: filePath, reverse: reverse)
    }

    nonisolated private static func patch(
        for hunk: DiffHunk, selectedIDs: Set<UUID>?, filePath: String, reverse: Bool
    ) -> String {
        var oldCount = 0
        var newCount = 0
        var body: [String] = []
        var previousLineIsKept = true

        for (index, line) in hunk.lines.enumerated() {
            let isSelected = selectedIDs?.contains(line.id) ?? true
            var prefix: String?
            switch line.type {
            case .context, .added, .removed, .conflictMarker:
                // Real changes may look like conflict markers (a "=======" heading underline), so the
                // line numbers, not the type, tell which side a marker line is on.
                let isAdded = line.type == .added
                    || (line.type == .conflictMarker && line.oldLineNumber == nil && line.newLineNumber != nil)
                let isRemoved = line.type == .removed
                    || (line.type == .conflictMarker && line.newLineNumber == nil && line.oldLineNumber != nil)
                if isAdded {
                    prefix = isSelected ? "+" : (reverse ? " " : nil)
                } else if isRemoved {
                    prefix = isSelected ? "-" : (reverse ? nil : " ")
                } else {
                    // The parser reads the end of Git's output as one more blank line without numbers.
                    if index == hunk.lines.count - 1, line.oldLineNumber == nil, line.newLineNumber == nil,
                       line.text.isEmpty { continue }
                    prefix = " "
                }
            case .header:
                // "\\ No newline at end of file" belongs to the line above it.
                if previousLineIsKept { body.append(line.text) }
                continue
            }
            previousLineIsKept = prefix != nil
            guard let prefix else { continue }
            body.append(prefix + line.text)
            if prefix != "+" { oldCount += 1 }
            if prefix != "-" { newCount += 1 }
        }

        let header = positionedHeader(hunk.header, oldCount: oldCount, newCount: newCount, reverse: reverse)
        return "--- a/\(filePath)\n+++ b/\(filePath)\n\(header)\n\(body.joined(separator: "\n"))\n"
    }

    /// `git apply` looks for the hunk at the header's position and takes the nearest match, so with
    /// repeated code a wrong position changes the wrong place. The hunk is applied alone, so both
    /// sides start where it is in the target file, not where the file's other hunks would move it.
    nonisolated private static func positionedHeader(
        _ header: String, oldCount: Int, newCount: Int, reverse: Bool
    ) -> String {
        let pattern = #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else {
            return header
        }
        func number(_ group: Int) -> Int? {
            Range(match.range(at: group), in: header).flatMap { Int(header[$0]) }
        }
        guard let start = number(reverse ? 3 : 1) else { return header }
        // An empty range names the line before it instead of its first line.
        let firstLine = (number(reverse ? 4 : 2) ?? 1) == 0 ? start + 1 : start
        let oldStart = oldCount == 0 ? firstLine - 1 : firstLine
        let newStart = newCount == 0 ? firstLine - 1 : firstLine
        return "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }
}
