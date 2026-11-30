import Foundation

/// A creator the viewer chose to keep. This is a list on this Apple TV, not a Douyin follow:
/// the app uses no account, so nothing about it is sent to Douyin.
public struct FollowedCreator: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The followed creators, most recently followed first.
public struct FollowList: Equatable, Sendable {
    public static let limit = 200
    public private(set) var creators: [FollowedCreator]

    public init(creators: [FollowedCreator] = []) {
        self.creators = []
        // Stored oldest-last, so adding from the end keeps the order.
        for creator in creators.reversed() { follow(id: creator.id, name: creator.name) }
    }

    /// Reads what `stored` wrote. Text that cannot be read is an empty list, never an error.
    public init(stored: String) {
        self.init(creators: (try? JSONDecoder().decode([FollowedCreator].self, from: Data(stored.utf8))) ?? [])
    }

    public var stored: String {
        (try? JSONEncoder().encode(creators)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    public func contains(_ id: String) -> Bool { creators.contains { $0.id == id } }

    /// Adds a creator at the front. An identifier that could not open a creator's page is ignored.
    public mutating func follow(id: String, name: String) {
        guard FeedVideo.isCreatorID(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = FollowedCreator(id: id, name: trimmed.isEmpty ? "Douyin creator" : String(trimmed.prefix(80)))
        creators.removeAll { $0.id == id }
        creators.insert(entry, at: 0)
        if creators.count > Self.limit { creators.removeLast(creators.count - Self.limit) }
    }

    public mutating func unfollow(_ id: String) { creators.removeAll { $0.id == id } }

    /// Follows or unfollows, and returns whether the creator is followed afterwards.
    @discardableResult
    public mutating func toggle(id: String, name: String) -> Bool {
        if contains(id) {
            unfollow(id)
            return false
        }
        follow(id: id, name: name)
        return contains(id)
    }
}
