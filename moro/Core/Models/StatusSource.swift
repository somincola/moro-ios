import Foundation

/// The author's original text, before Mastodon formats links and mentions as HTML.
public struct StatusSource: Decodable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let spoilerText: String

    public init(id: String, text: String, spoilerText: String) {
        self.id = id
        self.text = text
        self.spoilerText = spoilerText
    }

    enum CodingKeys: String, CodingKey {
        case id, text
        case spoilerText = "spoiler_text"
    }
}
