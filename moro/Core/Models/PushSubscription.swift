//
//  PushSubscription.swift
//  MoroModels
//
//  Server push subscription model.
//

import Foundation

public struct PushSubscription: Codable, Equatable, Sendable {
    public struct Alerts: Codable, Equatable, Sendable {
        public var mention: Bool
        public var status: Bool
        public var reblog: Bool
        public var follow: Bool
        public var followRequest: Bool
        public var favourite: Bool
        public var poll: Bool
        public var update: Bool
        public var adminSignUp: Bool
        public var adminReport: Bool

        private var extensions: [String: Bool] = [:]

        enum CodingKeys: String, CodingKey {
            case mention
            case status
            case reblog
            case follow
            case followRequest = "follow_request"
            case favourite
            case poll
            case update
            case adminSignUp = "admin.sign_up"
            case adminReport = "admin.report"
        }

        private struct AlertKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        // Older servers omit alert types they do not implement. Never enable an
        // omitted switch when carrying this subscription across a token change.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AlertKey.self)
            var values: [String: Bool] = [:]
            for key in container.allKeys {
                if CodingKeys(rawValue: key.stringValue) != nil {
                    values[key.stringValue] = try container.decodeIfPresent(Bool.self, forKey: key)
                } else {
                    // Carry opaque boolean flags forward without interpreting unrelated metadata.
                    values[key.stringValue] = try? container.decode(Bool.self, forKey: key)
                }
            }
            func flag(_ key: CodingKeys) -> Bool {
                values[key.rawValue] ?? false
            }
            self.init(
                mention: flag(.mention), status: flag(.status), reblog: flag(.reblog),
                follow: flag(.follow), followRequest: flag(.followRequest),
                favourite: flag(.favourite), poll: flag(.poll), update: flag(.update),
                adminSignUp: flag(.adminSignUp), adminReport: flag(.adminReport)
            )
            extensions = values.filter { CodingKeys(rawValue: $0.key) == nil }
        }

        public func encode(to encoder: Encoder) throws {
            var values = extensions
            values["mention"] = mention
            values["status"] = status
            values["reblog"] = reblog
            values["follow"] = follow
            values["follow_request"] = followRequest
            values["favourite"] = favourite
            values["poll"] = poll
            values["update"] = update
            values["admin.sign_up"] = adminSignUp
            values["admin.report"] = adminReport
            try values.encode(to: encoder)
        }

        public init(
            mention: Bool = false,
            status: Bool = false,
            reblog: Bool = false,
            follow: Bool = false,
            followRequest: Bool = false,
            favourite: Bool = false,
            poll: Bool = false,
            update: Bool = false,
            adminSignUp: Bool = false,
            adminReport: Bool = false
        ) {
            self.mention = mention
            self.status = status
            self.reblog = reblog
            self.follow = follow
            self.followRequest = followRequest
            self.favourite = favourite
            self.poll = poll
            self.update = update
            self.adminSignUp = adminSignUp
            self.adminReport = adminReport
        }
    }

    // Mastodon has used numeric IDs. Other servers may return an opaque ULID.
    public let id: String?
    public let endpoint: String?
    public let serverKey: String?
    public var alerts: Alerts
    public var policy: String?

    public init(
        id: String? = nil,
        endpoint: String? = nil,
        serverKey: String? = nil,
        alerts: Alerts,
        policy: String? = nil
    ) {
        self.id = id
        self.endpoint = endpoint
        self.serverKey = serverKey
        self.alerts = alerts
        self.policy = policy
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let numericID = try? values.decode(Int64.self, forKey: .id) {
            id = String(numericID)
        } else {
            id = try values.decodeIfPresent(String.self, forKey: .id)
        }
        endpoint = try values.decodeIfPresent(String.self, forKey: .endpoint)
        serverKey = try values.decodeIfPresent(String.self, forKey: .serverKey)
        alerts = try values.decode(Alerts.self, forKey: .alerts)
        policy = try values.decodeIfPresent(String.self, forKey: .policy)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case endpoint
        case serverKey = "server_key"
        case alerts
        case policy
    }
}
