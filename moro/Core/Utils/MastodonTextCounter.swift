//
//  MastodonTextCounter.swift
//  moro
//
//  Counts status text the way Mastodon does, so the compose character counter matches the
//  server: every URL counts as a fixed 23 characters (regardless of its real length), and
//  the @domain part of a remote mention is excluded from the count.
//

import Foundation

public enum MastodonTextCounter {
    /// Mastodon's default `characters_reserved_per_url`.
    public static let charactersReservedPerURL = 23

    private static let urlRegex = try? NSRegularExpression(
        pattern: "https?://[^\\s]+",
        options: [.caseInsensitive]
    )

    /// `@user@domain` — captures the local `@user`; the `@domain` is dropped from the count.
    private static let remoteMentionRegex = try? NSRegularExpression(
        pattern: "@([a-zA-Z0-9_]+)@[a-zA-Z0-9.-]+",
        options: []
    )

    /// The Mastodon-equivalent character count of `text`.
    public static func count(_ text: String) -> Int {
        var transformed = text

        if let urlRegex {
            let placeholder = String(repeating: "x", count: charactersReservedPerURL)
            transformed = urlRegex.stringByReplacingMatches(
                in: transformed,
                range: NSRange(transformed.startIndex..., in: transformed),
                withTemplate: placeholder
            )
        }

        if let remoteMentionRegex {
            transformed = remoteMentionRegex.stringByReplacingMatches(
                in: transformed,
                range: NSRange(transformed.startIndex..., in: transformed),
                withTemplate: "@$1"
            )
        }

        return transformed.count
    }

    /// The count Mastodon validates against `max_characters`: the content warning
    /// (spoiler text) plus the status text. The server takes the spoiler text as-is,
    /// so URLs and mentions in it get no length concession. Pass an empty string
    /// when the content warning is off, because that text is never sent.
    public static func count(text: String, spoilerText: String) -> Int {
        spoilerText.count + count(text)
    }
}
