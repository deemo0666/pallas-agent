import UIKit
import XCTest
@testable import PallasCore

@MainActor
final class ForegroundConfirmationTests: XCTestCase {
    func testForegroundAppPresentsAndResolvesBothAnswers() async throws {
        let confirmation = PhoneConfirmation.shared
        for allowed in [false, true] {
            let owner = UUID(), step = "Core confirmation " + UUID().uuidString
            let task = Task { await confirmation.ask(step, owner: owner) }
            defer { confirmation.cancel(owner) }
            var alert: UIAlertController?
            for _ in 0..<100 {
                let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                for window in windows {
                    var view = window.rootViewController
                    while let current = view {
                        if let found = current as? UIAlertController, found.message?.contains(step) == true,
                           found.viewIfLoaded?.window === window, !found.isBeingDismissed {
                            alert = found
                        }
                        view = current.presentedViewController
                    }
                }
                if alert != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let shown = try XCTUnwrap(alert, "The exported app did not show this question in its foreground window.")
            XCTAssertGreaterThanOrEqual(shown.actions.count, 2)
            let question = try XCTUnwrap(confirmation.question)
            if allowed { confirmation.allow(question) } else { confirmation.answer(question.id, allowed: false) }
            let answer = await task.value
            XCTAssertEqual(answer, allowed ? .allowed : .denied)
            for _ in 0..<100 where shown.viewIfLoaded?.window != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(shown.viewIfLoaded?.window)
        }
    }
}
