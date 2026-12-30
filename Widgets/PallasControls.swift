import AppIntents
import SwiftUI
import WidgetKit

struct AskPallasControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PallasAsk") {
            ControlWidgetButton(action: OpenURLIntent(PallasShared.askURL)) {
                Label("问 Pallas", systemImage: "bubble.left.fill")
            }
        }
        .displayName("问 Pallas")
    }
}


