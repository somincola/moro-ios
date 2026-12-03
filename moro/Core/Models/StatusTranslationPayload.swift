//
//  StatusTranslationPayload.swift
//  MoroModels
//
//  Server-side status translation payload returned by Mastodon.
//

import Foundation

public struct StatusTranslationPayload: Codable, Equatable, Sendable {
    public let content: String?
    public let detectedSourceLanguage: String?
    public let provider: String?
    public let spoilerText: String?

    public init(
        content: String? = nil,
        detectedSourceLanguage: String? = nil,
        provider: String? = nil,
        spoilerText: String? = nil
    ) {
        self.content = content
        self.detectedSourceLanguage = detectedSourceLanguage
        self.provider = provider
        self.spoilerText = spoilerText
    }

    enum CodingKeys: String, CodingKey {
        case content
        case detectedSourceLanguage = "detected_source_language"
        case provider
        case spoilerText = "spoiler_text"
    }
}
