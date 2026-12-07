//
//  MoroControlWidgets.swift
//  moroWidgets
//
//  iOS 18+ Control Center, Lock Screen bottom button, and Action Button controls for Moro.
//

import AppIntents
import SwiftUI
import WidgetKit

struct MoroQuickComposeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: MoroControlWidgetKind.compose) {
            ControlWidgetButton(action: OpenMoroDestinationIntent(destination: .compose)) {
                Label("control.compose.label", systemImage: "square.and.pencil")
            }
        }
        .displayName("control.compose.title")
        .description("control.compose.description")
    }
}

struct MoroQuickSearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: MoroControlWidgetKind.search) {
            ControlWidgetButton(action: OpenMoroDestinationIntent(destination: .search)) {
                Label("control.search.label", systemImage: "magnifyingglass")
            }
        }
        .displayName("control.search.title")
        .description("control.search.description")
    }
}

struct MoroQuickInboxControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: MoroControlWidgetKind.inbox) {
            ControlWidgetButton(action: OpenMoroDestinationIntent(destination: .inbox)) {
                Label("control.inbox.label", systemImage: "bell.fill")
            }
        }
        .displayName("control.inbox.title")
        .description("control.inbox.description")
    }
}
