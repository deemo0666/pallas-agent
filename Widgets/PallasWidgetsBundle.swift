import SwiftUI
import WidgetKit

@main
struct PallasWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecentTaskWidget()
        // Its tap starts dictation, which needs iOS 26's on-device recognizer.
        if #available(iOS 26, *) {
            AskPallasWidget()
        }
        PallasTaskActivity()
        AskPallasControl()
    }
}

