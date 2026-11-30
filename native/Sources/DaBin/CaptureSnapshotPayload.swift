import Foundation

/// Project and card management edit versioned payloads without constructing a
/// live Capture, which could migrate unrelated optional legacy fields. Keep
/// their JSON representation and preservation checks at this single boundary.
enum CaptureSnapshotPayload {
    static func encoded(_ snapshot: CaptureSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    static func reassigned(_ snapshot: CaptureSnapshot, project: String?, updatedAt: Date) throws -> CaptureSnapshot {
        var payload = try object(snapshot)
        payload["projectName"] = project
        payload["updatedAt"] = updatedAt.timeIntervalSinceReferenceDate
        return try decoded(payload)
    }

    static func trashed(_ snapshot: CaptureSnapshot, at date: Date) throws -> CaptureSnapshot {
        guard snapshot.reminderRevision < Int.max else {
            throw ProjectManagementError.invalid("This capture's reminder state cannot be updated safely.")
        }
        var payload = try object(snapshot)
        payload["deletedAt"] = date.timeIntervalSinceReferenceDate
        payload["updatedAt"] = date.timeIntervalSinceReferenceDate
        payload["reminderRevision"] = snapshot.reminderRevision + 1
        payload["notificationState"] = "trashed"
        return try decoded(payload)
    }

    /// Comparison deliberately follows the existing JSONSerialization contract,
    /// while exact receipt bytes above retain JSONEncoder's sorted-key encoding.
    static func comparing(_ snapshot: CaptureSnapshot, excluding fields: [String]) throws -> Data {
        var payload = try object(snapshot)
        for field in fields { payload.removeValue(forKey: field) }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    private static func object(_ snapshot: CaptureSnapshot) throws -> [String: Any] {
        guard let payload = try JSONSerialization.jsonObject(with: encoded(snapshot)) as? [String: Any] else {
            throw CaptureStoreError.invalidOriginal("The capture metadata could not be prepared safely.")
        }
        return payload
    }

    private static func decoded(_ payload: [String: Any]) throws -> CaptureSnapshot {
        try JSONDecoder().decode(CaptureSnapshot.self,
            from: JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
    }
}
