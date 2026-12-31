import Foundation

/// Pills hidden because the user started typing. They come back if the user deletes the draft without sending it and
/// nothing else in the conversation changed.
public struct ParkedPills<Payload> {
    public enum Content {
        case shown(Payload)
        /// Typing cancelled a prediction that had not produced anything yet.
        case unfinished
    }

    public let content: Content
    private let epoch: UInt64
    private let fingerprint: String
    private let parkedAt: Date

    public init(_ content: Content, epoch: UInt64, fingerprint: String, at date: Date = Date()) {
        self.content = content
        self.epoch = epoch
        self.fingerprint = fingerprint
        self.parkedAt = date
    }

    /// Return pressed after parking means the draft was probably sent, not deleted.
    public func canReturn(epoch: UInt64, snapshot: AXChatSnapshot, lastReturnAt: Date?) -> Bool {
        epoch == self.epoch
            && snapshot.draftText.isEmpty
            && snapshot.contentFingerprint == fingerprint
            && !(lastReturnAt.map { $0 >= parkedAt } ?? false)
    }
}
