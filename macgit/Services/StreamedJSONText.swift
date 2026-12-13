// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Reads the leading `text` string of a JSON object that is still being written,
/// so an agent's answer can be shown before the whole reply has arrived.
struct StreamedJSONText: Sendable {
    private var json = ""
    private var emittedCount = 0

    /// Adds the next piece of JSON and returns the newly readable part of `text`.
    mutating func append(_ fragment: String) -> String {
        json += fragment
        guard let opening = json.range(
            of: #"^\s*\{\s*"text"\s*:\s*""#,
            options: .regularExpression
        ) else { return "" }
        let body = Array(json[opening.upperBound...].utf8)
        let readable = Data([UInt8(ascii: "\"")] + body[..<Self.completeLength(of: body)] + [UInt8(ascii: "\"")])
        guard let text = try? JSONDecoder().decode(String.self, from: readable),
              text.unicodeScalars.count > emittedCount else { return "" }
        let delta = String(String.UnicodeScalarView(text.unicodeScalars.dropFirst(emittedCount)))
        emittedCount = text.unicodeScalars.count
        return delta
    }

    /// Bytes up to the closing quote, or up to an escape that is still incomplete.
    private static func completeLength(of body: [UInt8]) -> Int {
        var index = 0
        while index < body.count {
            switch body[index] {
            case UInt8(ascii: "\""):
                return index
            case UInt8(ascii: "\\"):
                guard let length = escapeLength(body, at: index) else { return index }
                index += length
            default:
                index += 1
            }
        }
        return index
    }

    private static func escapeLength(_ body: [UInt8], at index: Int) -> Int? {
        guard index + 1 < body.count else { return nil }
        guard body[index + 1] == UInt8(ascii: "u") else { return 2 }
        guard index + 6 <= body.count,
              let code = UInt32(String(decoding: body[(index + 2)..<(index + 6)], as: UTF8.self), radix: 16)
        else { return nil }
        // A high surrogate is only readable together with the escape that follows it.
        guard (0xD800...0xDBFF).contains(code) else { return 6 }
        return index + 12 <= body.count ? 12 : nil
    }
}
