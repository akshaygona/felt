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
            } else if button("Call ").exists {  // "Call $2", or "Call all-in $98"
                button("Call ").tap()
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

    @MainActor func testAnswersAQuestionInEveryDrill() {
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Practice"].waitForExistence(timeout: 120))
        app.tabBars.buttons["Practice"].tap()
        for (n, drill) in ["Play hands", "Preflop"].enumerated() {
            button(drill).tap()
            answer("Drill \(n + 1) \(drill)")
            goBack()
        }
        let grid = app.descendants(matching: .any)["Starting hand grid"].firstMatch
        button("Charts").tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 120), "No chart after two minutes")
        shot("Drill 3 chart")
        goBack()
        button("Paint the range").tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 120), "Nothing to paint after two minutes")
        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.04)).press(forDuration: 0.1, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.12)))
        // Some charts have a brush called "Check" above the button that checks.
        let checks = app.buttons.matching(identifier: "Check")
        checks.element(boundBy: checks.count - 1).tap()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10), "The painted range was not graded")
        shot("Drill 4 painted")
        goBack()
        button("Numbers").tap()
        app.buttons["choice 0"].tap()
        sleep(1)
        shot("Drill 5 numbers")
        goBack()
        XCTAssertTrue(app.staticTexts["4 answers today"].waitForExistence(timeout: 10), "The answers were not counted")
        shot("Drill 6 home")
    }

    /// Folds or checks as soon as the question is there. The first one waits for the solver, and a simulator on GitHub is slow.
    @MainActor private func answer(_ name: String) {
        let fold = app.buttons["Fold"], check = app.buttons["Check"]
        for _ in 0..<120 where !fold.exists && !check.exists { sleep(1) }
        shot(name)
        (fold.exists ? fold : check).tap()
        sleep(1)  // until the screen stands still
        shot(name + " graded")
    }

    /// Taps the place and not the button, because a drill that moves on right now replaces the button.
    @MainActor private func goBack() {
        app.navigationBars.buttons.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
        app.tabBars.buttons["Practice"].tap()
        button("Play hands").tap()
        answer("Large 4 hand")
        goBack()
        button("Numbers").tap()
        app.buttons["choice 0"].tap()
        sleep(1)
        shot("Large 5 numbers")
        goBack()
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
