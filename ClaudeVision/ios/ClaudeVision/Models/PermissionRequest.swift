import Foundation

/// Something Claude Code on the PC wants to do and is waiting for a yes or no on.
struct PermissionRequest: Identifiable, Equatable {
    let id: String
    let toolName: String
    let details: String
    let preview: String

    init?(json: [String: Any]) {
        guard let id = json["request_id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        self.toolName = json["tool_name"] as? String ?? "Unknown tool"
        self.details = json["description"] as? String ?? ""
        self.preview = json["input_preview"] as? String ?? ""
    }
}
