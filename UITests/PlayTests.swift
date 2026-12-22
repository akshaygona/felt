import XCTest

/// Plays by tapping the screen, the way the owner does.
final class PlayTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor func testPlaysAWholeHandAndSavesTheGame() {
        continueAfterFailure = false
        app.launch()
        button("Home game").tap()

        // The board comes up only if the hand gets that far, so the cards are dealt from one list.
        var cards = [("Spades", "ace of spades"), ("Spades", "king of spades"), ("Hearts", "king of hearts"), ("Diamonds", "seven of diamonds"),
                     ("Spades", "two of spades"), ("Clubs", "nine of clubs"), ("Hearts", "four of hearts")]
        var answers = 0
        shot("Hand 1 suits")
        for step in 0..<80 {
            if app.buttons["Next hand"].exists { break }
            if app.buttons["answer"].exists {
                shot("Hand 2 answer \(answers)")
                answers += 1
                app.buttons["answer"].tap()
            } else if app.buttons["answer pending"].exists {
                XCTAssertTrue(app.buttons["answer"].waitForExistence(timeout: 60), "No final answer after a minute")
            } else if app.staticTexts["Who won?"].exists {
                shot("Hand 3 who won")
                // The advice may have folded the hero's hand on the way. Splitting is one tap between two players.
                let mine = app.buttons["You, BTN"]
                (mine.exists ? mine : app.buttons["Split pot"]).tap()
            } else if app.buttons["Spades"].exists {
                let (suit, card) = cards.removeFirst()
                app.buttons[suit].tap()
                if step == 0 { shot("Hand 1 ranks") }
                app.buttons[card].tap()
            } else if app.buttons["Check"].exists {
                app.buttons["Check"].tap()
            } else if answers == 0, app.buttons["Fold"].exists {
                // Two players fold before the first decision, so the pot starts small and the solver has a real job.
                app.buttons["Fold"].tap()
            } else if button("Call $").exists {
                button("Call $").tap()
            }
        }
        XCTAssertTrue(app.buttons["Next hand"].waitForExistence(timeout: 10), "The hand never finished")
        XCTAssertGreaterThan(answers, 0, "My turn never came")
        _ = app.staticTexts["Checking your play"].waitForNonExistence(timeout: 60)
        shot("Hand 4 over")

        app.buttons["Next hand"].tap()
        XCTAssertTrue(app.staticTexts["Your cards"].waitForExistence(timeout: 10), "The next hand did not start")
        app.buttons["Menu"].tap()
        app.buttons["End game"].tap()
        XCTAssertTrue(app.buttons["Save game"].waitForExistence(timeout: 10))
        shot("Hand 5 end game")
        app.buttons["Save game"].tap()
        XCTAssertTrue(app.tabBars.buttons["Journey"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Journey"].tap()
        shot("Hand 6 journey")
    }

    /// The largest text size most people use must not cut anything off. The pictures are for a person to look at.
    @MainActor func testLargeText() {
        let app = app
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]
        app.launch()
        shot("Large 1 play")
        for name in ["Practice", "Journey"] {
            app.tabBars.buttons[name].tap()
            shot("Large 2 \(name)")
        }
        app.tabBars.buttons["Play"].tap()
        app.buttons["New table"].tap()
        XCTAssertTrue(app.buttons["Start game"].waitForExistence(timeout: 10))
        shot("Large 3 setup")
    }

    /// The first button whose label contains `text`.
    @MainActor private func button(_ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
