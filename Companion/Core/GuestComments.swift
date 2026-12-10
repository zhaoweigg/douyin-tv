import DouyinFeed
import Foundation

/// A response the video page received, including the site's pagination cursor.
public enum GuestCommentParser {
    public static func page(jsonText: String, cursor: Int) -> CommentPage? {
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(jsonText.utf8)),
              response.statusCode == 0, response.hasMore == 0 || response.hasMore == 1 else { return nil }
        let next = response.hasMore == 1 ? response.cursor : nil
        if response.hasMore == 1, next.map({ $0 > cursor }) != true { return nil }

        var seen = Set<String>()
        let comments = (response.comments ?? []).compactMap { entry -> VideoComment? in
            guard VideoComment.isIdentifier(entry.cid), seen.insert(entry.cid).inserted else { return nil }
            let text = (entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nickname = entry.user?.nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
            return VideoComment(id: entry.cid, author: nickname.flatMap { $0.isEmpty ? nil : $0 } ?? "Douyin viewer",
                                text: text.isEmpty ? "Media comment" : text,
                                replyCount: max(0, entry.replyCount ?? 0))
        }
        return CommentPage(comments: comments, nextCursor: next)
    }

    private struct Response: Decodable {
        let statusCode: Int
        let hasMore: Int
        let cursor: Int?
        let comments: [Entry]?

        enum CodingKeys: String, CodingKey {
            case statusCode = "status_code", hasMore = "has_more", cursor, comments
        }
    }

    private struct Entry: Decodable {
        let cid: String
        let text: String?
        let user: User?
        let replyCount: Int?

        enum CodingKeys: String, CodingKey {
            case cid, text, user, replyCount = "reply_comment_total"
        }
    }

    private struct User: Decodable { let nickname: String? }
}
