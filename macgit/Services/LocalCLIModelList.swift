// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Reads the model lists the CLIs report about themselves.
enum LocalCLIModelList {
    /// Asks Claude Code to describe itself; answering does not call a model.
    static let claudeRequest = #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n"

    /// From Claude Code's stream-json output. Its "default" entry is left out:
    /// Commit+ offers that as "CLI default".
    static func claudeModels(from output: Data) -> [AIProviderModelOption] {
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  message["type"] as? String == "control_response",
                  let response = message["response"] as? [String: Any],
                  let payload = response["response"] as? [String: Any],
                  let models = payload["models"] as? [[String: Any]] else { continue }
            return models.compactMap { model in
                guard let id = model["value"] as? String, id != "default" else { return nil }
                return AIProviderModelOption(id: id, name: model["displayName"] as? String ?? id, group: "")
            }
        }
        return []
    }

    /// From `codex debug models`; hidden entries are internal to Codex.
    static func codexModels(from output: Data) -> [AIProviderModelOption] {
        guard let catalog = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let models = catalog["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { model in
            guard model["visibility"] as? String == "list", let id = model["slug"] as? String else { return nil }
            return AIProviderModelOption(id: id, name: model["display_name"] as? String ?? id, group: "")
        }
    }
}
