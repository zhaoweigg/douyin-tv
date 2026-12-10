import Foundation

public struct VideoComment: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let text: String
    public let replyCount: Int

    public init(id: String, author: String, text: String, replyCount: Int = 0) {
        self.id = id
        self.author = author
        self.text = text
        self.replyCount = replyCount
    }

    public static func isIdentifier(_ text: String) -> Bool {
        (8...30).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
    }
}

public struct CommentPage: Codable, Equatable, Sendable {
    public let comments: [VideoComment]
    public let nextCursor: Int?

    public init(comments: [VideoComment], nextCursor: Int?) {
        self.comments = comments
        self.nextCursor = nextCursor
    }
}
