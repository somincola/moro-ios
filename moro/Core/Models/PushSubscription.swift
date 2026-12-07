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

    public let id: Int?
    public let endpoint: String?
    public let serverKey: String?
    public var alerts: Alerts
    public var policy: String?

    public init(
        id: Int? = nil,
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

    enum CodingKeys: String, CodingKey {
        case id
        case endpoint
        case serverKey = "server_key"
        case alerts
        case policy
    }
}
