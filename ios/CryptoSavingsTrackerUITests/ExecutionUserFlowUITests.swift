//
//  ExecutionUserFlowUITests.swift
//  CryptoSavingsTrackerUITests
//
//  End-to-end UI tests for execution tracking with shared assets.
//

import XCTest

final class ExecutionUserFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
#if os(iOS)
        // Launch screenshot configurations can leave the shared simulator in
        // landscape. Every execution flow starts from the portrait app shell.
        XCUIDevice.shared.orientation = .portrait
#endif
    }

    /// Verifies that a forced transaction save failure keeps the sheet open with entered data preserved.
    func testTransactionSaveFailureKeepsSheetDraftAndRetryVisible() throws {
#if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
#endif
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_SEED_GOALS",
            "UITEST_UI_FLOW",
            "UITEST_START_ON_GOALS",
            "UITEST_SIMULATE_TRANSACTION_SAVE_FAILURE",
            "-ApplePersistenceIgnoreState",
            "YES",
            "-ApplePersistenceDisableAutosave",
            "YES"
        ]
        app.launch()
        dismissMonthlyPlanningSettingsIfPresent(app)
        if app.tabBars.buttons["Goals"].waitForExistence(timeout: 3) {
            app.tabBars.buttons["Goals"].tap()
        }

        XCTAssertTrue(
            tapWithScroll(app: app, element: app.buttons["goalRow-UI Goal Seed"], maxSwipes: 10),
            "Unable to open seeded goal row"
        )
        if app.tabBars.buttons["Details"].waitForExistence(timeout: 2) {
            app.tabBars.buttons["Details"].tap()
        }

        let addAssetButton = app.buttons["addAssetButton"]
        XCTAssertTrue(tapWithScroll(app: app, element: addAssetButton, maxSwipes: 10), "Unable to find add asset button")
        if app.buttons["Fiat"].waitForExistence(timeout: 2) {
            app.buttons["Fiat"].tap()
        }
        pickCurrency(app, symbol: "USD", buttonId: "assetCurrencyButton")
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForExistence(timeout: 2))
        app.buttons["saveAssetButton"].tap()
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForNonExistence(timeout: 8))

        var assetRow = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] %@", "assetRow-USD")).firstMatch
        if !assetRow.exists {
            assetRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "assetRow-USD")).firstMatch
        }
        XCTAssertTrue(
            waitForExistenceWithScroll(app: app, element: assetRow, maxSwipes: 10, perAttemptTimeout: 1.0),
            "Asset row not found after saving asset"
        )
        tapForce(assetRow)

        let addTransactionButton = app.descendants(matching: .any)["addTransactionButton"]
        if !addTransactionButton.waitForExistence(timeout: 1) {
            tapForce(assetRow)
        }
        XCTAssertTrue(
            waitForExistenceWithScroll(app: app, element: addTransactionButton, maxSwipes: 3, perAttemptTimeout: 1.0)
                || addTransactionButton.waitForExistence(timeout: 6),
            "addTransactionButton did not appear after expanding the asset row"
        )
        tapForce(addTransactionButton)

        let amountField = app.textFields["transactionAmountField"]
        let commentField = app.textFields["transactionCommentField"]
        let datePicker = app.datePickers["transactionDatePicker"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 2))
        XCTAssertTrue(commentField.waitForExistence(timeout: 2))
        XCTAssertTrue(datePicker.waitForExistence(timeout: 2))

        amountField.tap()
        amountField.typeText("125.50")
        commentField.tap()
        commentField.typeText("April deposit")
        let dateValueBeforeSave = String(describing: datePicker.value ?? "")

        app.buttons["saveTransactionButton"].tap()

        XCTAssertTrue(app.alerts["Transaction Not Saved"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.alerts["Transaction Not Saved"].buttons["Retry"].exists)
        app.alerts["Transaction Not Saved"].buttons["Cancel"].tap()

        XCTAssertTrue(app.navigationBars["New Transaction"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["saveTransactionButton"].exists, "Save button should remain in the sheet after failure")
        let selectedAssetLabel = app.staticTexts["transactionAssetCurrencyLabel"]
        XCTAssertTrue(selectedAssetLabel.exists, "Selected asset currency should remain visible after failure")
        XCTAssertEqual(selectedAssetLabel.label, "USD")
        XCTAssertEqual(String(describing: amountField.value ?? ""), "125.50")
        XCTAssertEqual(String(describing: commentField.value ?? ""), "April deposit")
        XCTAssertEqual(String(describing: datePicker.value ?? ""), dateValueBeforeSave)
    }

    /// **Test: Sharing Asset After Starting Execution + Multi-Asset Contributions**
    ///
    /// This test validates:
    /// 1. Asset sharing between multiple goals after execution tracking starts
    /// 2. Multiple assets contributing to the same goal
    /// 3. Underfunded goals display correctly
    /// 4. Tracking view matches details view
    ///
    /// ## Part 1: USD Asset Sharing
    /// 1. Create two goals: Goal A ($800 target) and Goal B ($600 target)
    /// 2. Start execution tracking for the current month
    /// 3. Add a USD asset to Goal A (100% allocated initially)
    /// 4. Add a $200 transaction to the asset
    /// 5. Share the asset: allocate $50 to Goal A, $150 to Goal B
    ///    - Goal A is now underfunded ($50 of $800 target = 6.25%)
    /// 6. Verify execution view shows: Goal A: $50, Goal B: $150
    ///
    /// ## Part 2: BTC Asset Addition
    /// 7. Add a BTC asset to Goal A
    /// 8. Add 0.01 BTC transaction
    /// 9. Verify tracking shows BTC contribution for Goal A
    /// 10. Verify tracking numbers match details view
    ///
    /// ## What This Tests:
    /// - Asset sharing during active execution
    /// - Underfunded goal display (Goal A: $50 vs $800 target)
    /// - Multi-asset contributions (USD + BTC to same goal)
    /// - Consistency between details and tracking views
    ///
    /// ## Related Architecture:
    /// - See docs/CONTRIBUTION_TRACKING_REDESIGN.md for allocation rules
    /// - See docs/CONTRIBUTION_FLOW.md for timestamp-based tracking
    ///
    func testSharedAssetContributionFlow() throws {
#if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
#endif
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_SEED_EXECUTION_GOALS",
            "UITEST_UI_FLOW",
            "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
            "-ApplePersistenceIgnoreState",
            "YES",
            "-ApplePersistenceDisableAutosave",
            "YES"
        ]
        app.launch()
        dismissMonthlyPlanningSettingsIfPresent(app)

        // Start execution tracking before recording any transactions/allocations.
        startTracking(app)
        let displayCurrency = app.buttons["executionDisplayCurrencyButton"]
        XCTAssertTrue(displayCurrency.waitForExistence(timeout: 6))
        if displayCurrency.label != "USD" {
            pickCurrency(app, symbol: "USD", buttonId: "executionDisplayCurrencyButton")
        }

        navigateBackToGoalsList(app)

        // Open Goal A detail
        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10), "Unable to open Goal A row")
        dismissMonthlyPlanningSettingsIfPresent(app)

        // Add Asset to Goal A
        let addAssetButton = app.buttons["addAssetButton"]
        XCTAssertTrue(tapWithScroll(app: app, element: addAssetButton, maxSwipes: 10), "Unable to find/tap addAssetButton")
        let fiat = app.buttons["Fiat"]
        XCTAssertTrue(fiat.waitForExistence(timeout: 4))
        fiat.tap()
        pickCurrency(app, symbol: "USD", buttonId: "assetCurrencyButton")
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForExistence(timeout: 2))
        app.buttons["saveAssetButton"].tap()
        // Ensure we returned to Goal Detail after dismissing the sheet
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForNonExistence(timeout: 8))
        dismissMonthlyPlanningSettingsIfPresent(app)

        // Expand asset row and add transaction
        // SwiftUI can duplicate identifiers across the button + its label children; pick a deterministic match.
        var assetRow = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] %@", "assetRow-USD")).firstMatch
        if !assetRow.exists {
            assetRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "assetRow-USD")).firstMatch
        }
        XCTAssertTrue(
            waitForExistenceWithScroll(app: app, element: assetRow, maxSwipes: 10, perAttemptTimeout: 1.0),
            "Asset row not found after saving asset"
        )
        tapForce(assetRow)

        let addTransactionButton = app.descendants(matching: .any)["addTransactionButton"]
        if !addTransactionButton.waitForExistence(timeout: 1) {
            // Sometimes the first tap doesn't toggle expansion (SwiftUI + ScrollView flake). Retry once.
            tapForce(assetRow)
        }
        XCTAssertTrue(
            waitForExistenceWithScroll(app: app, element: addTransactionButton, maxSwipes: 3, perAttemptTimeout: 1.0)
                || addTransactionButton.waitForExistence(timeout: 6),
            "addTransactionButton did not appear after expanding the asset row"
        )
        tapForce(addTransactionButton)
        XCTAssertTrue(app.textFields["transactionAmountField"].waitForExistence(timeout: 2))
        app.textFields["transactionAmountField"].tap()
        app.textFields["transactionAmountField"].typeText("200")
        app.buttons["saveTransactionButton"].tap()
        XCTAssertTrue(app.buttons["saveTransactionButton"].waitForNonExistence(timeout: 8))

        navigateBackToGoalsList(app)
        openExecution(app)
        assertExecutionContribution(app, amount: 200)
        navigateBackToGoalsList(app)

        // Re-open Goal A detail to share asset
        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10), "Unable to re-open Goal A row")

        // Re-expand asset row
        var assetRowForShare = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] %@", "assetRow-USD")).firstMatch
        if !assetRowForShare.exists {
            assetRowForShare = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "assetRow-USD")).firstMatch
        }
        XCTAssertTrue(waitForExistenceWithScroll(app: app, element: assetRowForShare, maxSwipes: 10, perAttemptTimeout: 1.0), "Asset row not found for sharing")
        tapForce(assetRowForShare)

        // Share asset: allocate 120 to Goal A, 80 to Goal B
        let shareButton = app.buttons["manageAllocationButton"]
        if !shareButton.waitForExistence(timeout: 2) {
            tapForce(assetRow)
        }
        XCTAssertTrue(shareButton.waitForExistence(timeout: 6))
        tapForce(shareButton)
        let allocA = app.textFields["allocGoalAmountField-Goal A"]
        let allocB = app.textFields["allocGoalAmountField-Goal B"]
        if !allocA.waitForExistence(timeout: 2) {
            // Sheet might have been slow to present; retry tap once.
            tapForce(shareButton)
        }
        XCTAssertTrue(allocA.waitForExistence(timeout: 6))
        XCTAssertTrue(allocB.waitForExistence(timeout: 6))

        // Clear existing value and enter new allocation for Goal A
        // Using 50 instead of 120 so Goal A is clearly underfunded (target $800, contribution $50)
        allocA.tap()
        clearTextField(allocA)
        allocA.typeText("50")

        // Clear existing value and enter new allocation for Goal B
        allocB.tap()
        clearTextField(allocB)
        allocB.typeText("150")
        app.buttons["saveAllocationsButton"].tap()
        XCTAssertTrue(app.buttons["saveAllocationsButton"].waitForNonExistence(timeout: 8))

        // Back to goals list - navigate back until we see addGoalButton
        navigateBackToGoalsList(app)
        dismissMonthlyPlanningSettingsIfPresent(app)

        // Re-open Monthly Plan (execution mode) for assertions
        openExecution(app)

        // Execution view assertions
        let goalACard = app.staticTexts["goalCard-Goal A"]
        let goalBCard = app.staticTexts["goalCard-Goal B"]
        XCTAssertTrue(goalACard.waitForExistence(timeout: 6), "Goal A card not found in execution view")
        XCTAssertTrue(goalBCard.waitForExistence(timeout: 6), "Goal B card not found in execution view")

        assertExecutionContribution(app, amount: 50)
        assertExecutionContribution(app, amount: 150)

        // The shared allocation should agree with Goal A's current total.
        navigateBackToGoalsList(app)
        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10))
        assertGoalCurrentTotal(app, amount: 50)

        navigateBackToGoalsList(app)

        // Open Goal A detail
        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10), "Unable to open Goal A for USDT asset")
        dismissMonthlyPlanningSettingsIfPresent(app)

        // USD and USDT use the app's offline one-to-one rate.
        let addSecondAsset = app.buttons["addAssetButton"]
        XCTAssertTrue(tapWithScroll(app: app, element: addSecondAsset, maxSwipes: 10))
        let assetCurrency = app.textFields["assetCurrencyOverrideField"]
        XCTAssertTrue(tapWithScroll(app: app, element: assetCurrency))
        assetCurrency.typeText("USDT")
        let saveAsset = app.buttons["saveAssetButton"]
        XCTAssertTrue(saveAsset.waitForExistence(timeout: 4))
        saveAsset.tap()
        XCTAssertTrue(saveAsset.waitForNonExistence(timeout: 8))

        navigateBackToGoalsList(app)
        openExecution(app)

        let addToCloseMonth = app.buttons["addToCloseMonthButton-Goal A"]
        XCTAssertTrue(tapWithScroll(app: app, element: addToCloseMonth, maxSwipes: 5))
        let usdtAsset = app.buttons["assetPickerCell-USDT"]
        XCTAssertTrue(usdtAsset.waitForExistence(timeout: 6))
        tapForce(usdtAsset)

        let amountField = app.textFields["transactionAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 8))
        amountField.tap()
        clearTextField(amountField)
        amountField.typeText("10")
        XCTAssertEqual(amountField.value as? String, "10")
        app.buttons["saveTransactionButton"].tap()
        XCTAssertTrue(app.buttons["saveTransactionButton"].waitForNonExistence(timeout: 8))

        assertExecutionContribution(app, amount: 60)
        assertExecutionContribution(app, amount: 150)
        XCTAssertTrue(goalACard.exists)
        XCTAssertTrue(goalBCard.exists)

        navigateBackToGoalsList(app)
        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10))
        assertGoalCurrentTotal(app, amount: 60)
    }

    func testAddToCloseMonthSharedAssetOpensAllocationEditor() throws {
#if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
#endif
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_SEED_EXECUTION_GOALS",
            "UITEST_UI_FLOW",
            "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
            "-ApplePersistenceIgnoreState",
            "YES",
            "-ApplePersistenceDisableAutosave",
            "YES"
        ]
        app.launch()
        dismissMonthlyPlanningSettingsIfPresent(app)

        startTracking(app)
        navigateBackToGoalsList(app)

        XCTAssertTrue(tapWithScroll(app: app, element: app.buttons["goalRow-Goal A"], maxSwipes: 10), "Unable to open Goal A row")
        dismissMonthlyPlanningSettingsIfPresent(app)

        let addAssetButton = app.buttons["addAssetButton"]
        XCTAssertTrue(tapWithScroll(app: app, element: addAssetButton, maxSwipes: 10), "Unable to find/tap addAssetButton")
        let fiat = app.buttons["Fiat"]
        XCTAssertTrue(fiat.waitForExistence(timeout: 4))
        fiat.tap()
        pickCurrency(app, symbol: "USD", buttonId: "assetCurrencyButton")
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForExistence(timeout: 2))
        app.buttons["saveAssetButton"].tap()
        XCTAssertTrue(app.buttons["saveAssetButton"].waitForNonExistence(timeout: 8))

        var assetRow = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] %@", "assetRow-USD")).firstMatch
        if !assetRow.exists {
            assetRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "assetRow-USD")).firstMatch
        }
        XCTAssertTrue(
            waitForExistenceWithScroll(app: app, element: assetRow, maxSwipes: 10, perAttemptTimeout: 1.0),
            "Asset row not found after saving asset"
        )
        tapForce(assetRow)

        let addTransactionButton = app.descendants(matching: .any)["addTransactionButton"]
        if !addTransactionButton.waitForExistence(timeout: 1) {
            tapForce(assetRow)
        }
        XCTAssertTrue(addTransactionButton.waitForExistence(timeout: 6))
        tapForce(addTransactionButton)
        XCTAssertTrue(app.textFields["transactionAmountField"].waitForExistence(timeout: 2))
        app.textFields["transactionAmountField"].tap()
        app.textFields["transactionAmountField"].typeText("10")
        app.buttons["saveTransactionButton"].tap()
        XCTAssertTrue(app.buttons["saveTransactionButton"].waitForNonExistence(timeout: 8))

        var assetRowForShare = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] %@", "assetRow-USD")).firstMatch
        if !assetRowForShare.exists {
            assetRowForShare = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "assetRow-USD")).firstMatch
        }
        XCTAssertTrue(waitForExistenceWithScroll(app: app, element: assetRowForShare, maxSwipes: 10, perAttemptTimeout: 1.0), "Asset row not found for sharing")
        tapForce(assetRowForShare)

        let shareButton = app.buttons["manageAllocationButton"]
        if !shareButton.waitForExistence(timeout: 2) {
            tapForce(assetRowForShare)
        }
        XCTAssertTrue(shareButton.waitForExistence(timeout: 6))
        tapForce(shareButton)

        let allocFields = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH 'allocGoalAmountField-'"))
        XCTAssertTrue(allocFields.element(boundBy: 0).waitForExistence(timeout: 6))
        XCTAssertEqual(allocFields.element(boundBy: 0).identifier, "allocGoalAmountField-Goal A")
        XCTAssertEqual(allocFields.element(boundBy: 1).identifier, "allocGoalAmountField-Goal B")

        let allocA = app.textFields["allocGoalAmountField-Goal A"]
        let allocB = app.textFields["allocGoalAmountField-Goal B"]
        allocA.tap()
        clearTextField(allocA)
        allocA.typeText("5")
        allocB.tap()
        clearTextField(allocB)
        allocB.typeText("1")
        app.buttons["saveAllocationsButton"].tap()
        XCTAssertTrue(app.buttons["saveAllocationsButton"].waitForNonExistence(timeout: 8))

        navigateBackToGoalsList(app)
        dismissMonthlyPlanningSettingsIfPresent(app)

        openExecution(app)

        let addToClose = app.buttons["addToCloseMonthButton-Goal A"]
        XCTAssertTrue(tapWithScroll(app: app, element: addToClose, maxSwipes: 5), "Add to Close Month button not found or not tappable")

        let assetPicker = app.navigationBars["Select Asset"]
        XCTAssertTrue(assetPicker.waitForExistence(timeout: 6))
        assetPicker.buttons["Cancel"].tap()
        XCTAssertTrue(assetPicker.waitForNonExistence(timeout: 6))
        XCTAssertTrue(tapWithScroll(app: app, element: addToClose, maxSwipes: 5))
        XCTAssertTrue(assetPicker.waitForExistence(timeout: 6))

        let assetCell = app.buttons["assetPickerCell-USD"]
        XCTAssertTrue(assetCell.waitForExistence(timeout: 6))
        tapForce(assetCell)

        XCTAssertTrue(app.navigationBars["Manage Allocations"].waitForExistence(timeout: 6))
        XCTAssertTrue(waitForExistenceWithScroll(app: app, element: allocA, maxSwipes: 6))
        XCTAssertEqual(allocA.value as? String, "5")
        XCTAssertTrue(tapWithScroll(app: app, element: allocB, maxSwipes: 6))
        XCTAssertEqual(allocB.value as? String, "1")

        clearTextField(allocB)
        allocB.typeText("20")
        let warning = app.staticTexts["Allocated amount exceeds balance. Please reduce allocations."].firstMatch
        XCTAssertTrue(waitForExistenceWithScroll(app: app, element: warning, maxSwipes: 6))
        XCTAssertFalse(app.buttons["saveAllocationsButton"].isEnabled)
    }

    func testExecutionDisplayCurrencyPersists() throws {
#if os(macOS)
        throw XCTSkip("Flow is automated on iOS simulator.")
#endif
        let app = XCUIApplication()
        app.launchArguments += [
            "UITEST_RESET_DATA",
            "UITEST_SEED_GOALS",
            "UITEST_UI_FLOW",
            "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
            "-ApplePersistenceIgnoreState",
            "YES",
            "-ApplePersistenceDisableAutosave",
            "YES"
        ]
        app.launch()
        startTracking(app)

        pickCurrency(app, symbol: "USD", buttonId: "executionDisplayCurrencyButton")
        pickCurrency(app, symbol: "EUR", buttonId: "executionDisplayCurrencyButton")

        // Relaunch with a fresh in-memory test store to verify the saved display preference.
        app.terminate()
        app.launch()
        startTracking(app)

        let currencyButton = app.buttons["executionDisplayCurrencyButton"]
        XCTAssertTrue(currencyButton.waitForExistence(timeout: 4))
        let label = currencyButton.label.uppercased()
        XCTAssertTrue(label.contains("EUR"), "Expected display currency to persist as EUR, got \(currencyButton.label)")
    }

    // MARK: - Helpers

    private func assertExecutionContribution(_ app: XCUIApplication, amount: Double) {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.maximumFractionDigits = 2
        let formattedAmount = formatter.string(from: NSNumber(value: amount)) ?? "USD \(amount)"
        let progressLabel = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(formattedAmount) / ")
        ).firstMatch
        XCTAssertTrue(progressLabel.waitForExistence(timeout: 8), "Missing execution contribution of \(formattedAmount)")
    }

    private func assertGoalCurrentTotal(_ app: XCUIApplication, amount: Int) {
        let currentRow = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Current, \(amount).00 USD")
        ).firstMatch
        XCTAssertTrue(currentRow.waitForExistence(timeout: 8), "Missing goal total of \(amount) USD")
    }

    private func navigateBackToGoalsList(_ app: XCUIApplication) {
        let goalsTab = app.tabBars.buttons["Goals"]
        XCTAssertTrue(goalsTab.waitForExistence(timeout: 8))
        if !goalsTab.isSelected {
            tapForce(goalsTab)
        }

        let goalsNavBar = app.navigationBars["Goals"]
        if !goalsNavBar.waitForExistence(timeout: 2) {
            let backButton = app.navigationBars.buttons.firstMatch
            XCTAssertTrue(backButton.waitForExistence(timeout: 4))
            tapForce(backButton)
        }
        XCTAssertTrue(goalsNavBar.waitForExistence(timeout: 6))
    }

    private func openMonthlyPlan(_ app: XCUIApplication) {
        let planningTab = app.tabBars.buttons["Planning"]
        XCTAssertTrue(planningTab.waitForExistence(timeout: 8))
        if !planningTab.isSelected {
            tapForce(planningTab)
        }
        XCTAssertTrue(app.staticTexts["executionStatusLabel"].waitForExistence(timeout: 10))
    }

    private func openExecution(_ app: XCUIApplication) {
        openMonthlyPlan(app)
        XCTAssertTrue(app.buttons["returnToPlanningButton"].waitForExistence(timeout: 8))
    }

    private func startTracking(_ app: XCUIApplication) {
        openMonthlyPlan(app)

        let startButton = app.buttons["startTrackingButton"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 10))
        tapForce(startButton)

        let startTrackingLabel = NSPredicate(format: "label BEGINSWITH %@", "Start Tracking")
        let startAlert = app.alerts.matching(startTrackingLabel).firstMatch
        XCTAssertTrue(startAlert.waitForExistence(timeout: 4))
        let confirmButton = startAlert.buttons.matching(startTrackingLabel).firstMatch
        XCTAssertTrue(confirmButton.exists)
        tapForce(confirmButton)

        XCTAssertTrue(app.buttons["returnToPlanningButton"].waitForExistence(timeout: 8))
    }

    private func pickCurrency(_ app: XCUIApplication, symbol: String, buttonId: String) {
        XCTAssertTrue(app.buttons[buttonId].waitForExistence(timeout: 3))
        app.buttons[buttonId].tap()

        let symbolUpper = symbol.uppercased()
        var search = app.textFields["currencySearchField"]
        if !search.waitForExistence(timeout: 3) {
            let searchField = app.searchFields["currencySearchField"]
            if searchField.waitForExistence(timeout: 3) {
                search = searchField
            }
        }

        if !search.exists {
            let cell = app.buttons["currencyCell-\(symbolUpper)"].firstMatch
            if cell.waitForExistence(timeout: 2) {
                tapForce(cell)
                return
            }

            let overrideId = buttonId == "currencyButton" ? "goalCurrencyOverrideField" : "assetCurrencyOverrideField"
            let overrideField = app.textFields[overrideId]
            if waitForExistenceWithScroll(app: app, element: overrideField, maxSwipes: 3, perAttemptTimeout: 1.0) {
                tapForce(overrideField)
                clearTextField(overrideField)
                overrideField.typeText(symbolUpper)
                return
            }

            XCTFail("Currency picker did not appear for \(buttonId)")
            return
        }
        search.tap()
        search.typeText(symbol)

        let cell = app.buttons["currencyCell-\(symbolUpper)"].firstMatch

        // Picker may auto-pick and dismiss in UI test mode.
        if search.exists {
            if !search.waitForNonExistence(timeout: 1) {
                // Prefer explicit selection (cell tap triggers dismiss()).
                XCTAssertTrue(cell.waitForExistence(timeout: 6), "Currency cell not found: \(symbolUpper)")
                tapForce(cell)

                // Wait for picker dismissal; avoid gestures that could dismiss the parent view.
                if !search.waitForNonExistence(timeout: 6) {
                    let done = app.buttons["currencyDoneButton"].firstMatch
                    if done.waitForExistence(timeout: 2) {
                        done.tap()
                    }
                }
                XCTAssertTrue(search.waitForNonExistence(timeout: 6), "Currency picker did not dismiss after selecting \(symbolUpper)")
            }
        }

        // Verify we're still on the expected screen and the selection is reflected.
        let selectedButton = app.buttons[buttonId]
        XCTAssertTrue(selectedButton.waitForExistence(timeout: 3), "Expected currency button not found after picker dismissed (\(buttonId))")

        // Wait for the label to update with the selected currency (SwiftUI accessibility updates can be delayed)
        let predicate = NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", symbolUpper, symbolUpper)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: selectedButton)
        let result = XCTWaiter.wait(for: [expectation], timeout: 5)

        let labelUpper = selectedButton.label.uppercased()
        let valueUpper = ((selectedButton.value as? String) ?? "").uppercased()
        XCTAssertTrue(
            result == .completed || labelUpper.contains(symbolUpper) || valueUpper.contains(symbolUpper),
            "Currency selection not reflected in UI (buttonId=\(buttonId), label=\(selectedButton.label), value=\(String(describing: selectedButton.value)))"
        )
    }

    private func dismissMonthlyPlanningSettingsIfPresent(_ app: XCUIApplication) {
        let navBar = app.navigationBars["Monthly Planning Settings"]
        guard navBar.exists || navBar.waitForExistence(timeout: 0.5) else { return }

        let doneCandidates: [XCUIElement] = [
            navBar.buttons["Done"],
            app.buttons["Done"],
            app.navigationBars.buttons["Done"].firstMatch
        ]
        for button in doneCandidates where button.exists {
            tapForce(button)
            _ = navBar.waitForNonExistence(timeout: 2)
            if !navBar.exists { return }
        }

        let cancelCandidates: [XCUIElement] = [
            navBar.buttons["Cancel"],
            app.buttons["Cancel"],
            app.navigationBars.buttons["Cancel"].firstMatch
        ]
        for button in cancelCandidates where button.exists {
            tapForce(button)
            _ = navBar.waitForNonExistence(timeout: 2)
            if !navBar.exists { return }
        }

        // Final fallback: swipe down to dismiss a sheet.
        app.swipeDown()
        _ = navBar.waitForNonExistence(timeout: 2)
    }
}

private func tapForce(_ element: XCUIElement) {
    if element.isHittable {
        element.tap()
    } else {
        let coord = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        coord.tap()
    }
}

/// Clears all text from a text field by selecting all and deleting.
private func clearTextField(_ textField: XCUIElement) {
    guard let currentValue = textField.value as? String, !currentValue.isEmpty else { return }

    #if os(macOS)
    textField.click()
    textField.typeKey("a", modifierFlags: .command)
    #else
    // Triple-tap to select all text
    textField.tap(withNumberOfTaps: 3, numberOfTouches: 1)

    // Small delay to let selection happen
    usleep(100_000) // 100ms
    #endif

    // Delete selected text
    textField.typeText(XCUIKeyboardKey.delete.rawValue)
}

private extension XCUIElement {
    var hasKeyboardFocus: Bool {
        self.value(forKey: "hasKeyboardFocus") as? Bool ?? false
    }
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let exp = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [exp], timeout: timeout) == .completed
    }
}

/// Attempts to tap an element, scrolling if necessary.
@discardableResult
private func tapWithScroll(app: XCUIApplication, element: XCUIElement, maxSwipes: Int = 5) -> Bool {
    if element.exists && element.isHittable {
        element.tap()
        return true
    }
    for _ in 0..<maxSwipes {
        app.swipeUp()
        if element.exists && element.isHittable {
            element.tap()
            return true
        }
    }
    if element.exists {
        tapForce(element)
        return true
    }
    return false
}

@discardableResult
private func waitForExistenceWithScroll(
    app: XCUIApplication,
    element: XCUIElement,
    maxSwipes: Int = 5,
    perAttemptTimeout: TimeInterval = 1.0
) -> Bool {
    if element.waitForExistence(timeout: perAttemptTimeout) { return true }
    for _ in 0..<maxSwipes {
        app.swipeUp()
        if element.waitForExistence(timeout: perAttemptTimeout) { return true }
    }
    return element.exists
}
