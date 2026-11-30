//
//  CryptoSavingsTrackerUITests.swift
//  CryptoSavingsTrackerUITests
//
//  Created by user on 25/07/2025.
//

import XCTest

final class CryptoSavingsTrackerUITests: XCTestCase {

    var app: XCUIApplication!
    private let baseLaunchArguments = [
        "UITEST_RESET_DATA",
        "UITEST_UI_FLOW",
        "UITEST_START_ON_GOALS",
        "-ApplePersistenceIgnoreState",
        "YES"
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
#if os(iOS)
        // UI launch configurations share simulator orientation across suites.
        XCUIDevice.shared.orientation = .portrait
#endif
        launchApp()
    }

    override func tearDownWithError() throws {
        app = nil
    }
    
    // MARK: - App Launch Tests
    
    @MainActor
    func testAppLaunch() throws {
        // Verify the main UI elements are present
        let goalsNavExists = app.navigationBars["Goals"].exists || app.navigationBars["Crypto Goals"].exists
        XCTAssertTrue(goalsNavExists)
        XCTAssertTrue(addGoalButton().waitForExistence(timeout: 5))
    }
    
    @MainActor
    func testEmptyStateDisplay() throws {
        // On first launch, should show empty list
        let goalsList = app.collectionViews.firstMatch
        
        // Wait for the list to appear
        XCTAssertTrue(goalsList.waitForExistence(timeout: 5))
        
        // Should have no goal cells initially
        let goalCells = app.cells.containing(.staticText, identifier: "days").count
        XCTAssertEqual(goalCells, 0)
    }
    
    // MARK: - Goal Creation Flow Tests

    @MainActor
    func testDashboardEmptyStateCanOpenGoalForm() throws {
        let dashboardTab = app.rootTab(named: "Dashboard")
        XCTAssertTrue(dashboardTab.waitForExistence(timeout: 5))
        dashboardTab.tap()

        XCTAssertTrue(app.navigationBars["Dashboard"].waitForExistence(timeout: 5))

        let createGoalButton = app.buttons["Create Goal"]
        XCTAssertTrue(createGoalButton.waitForExistence(timeout: 5))
        createGoalButton.tap()

        XCTAssertTrue(
            app.navigationBars["New Goal"].waitForExistence(timeout: 5)
                || app.navigationBars["Add Goal"].waitForExistence(timeout: 5),
            "Dashboard navigation should open the goal form"
        )
    }
    
    @MainActor
    func testCreateNewGoal() throws {
        let goalName = "Bitcoin Savings"
        relaunch(extraArguments: ["UITEST_SEED_PUBLIC_CURRENCY_CATALOG", "-mvp.settings.appearance", "light"])
        openAddGoalForm()

        let currency = app.buttons["currencyButton"]
        currency.staticTexts["currencyValueLabel"].tap()
        let usd = catalogCell("USD", search: app.textFields["currencySearchField"])
        usd.tap()
        XCTAssertTrue(usd.waitForNonExistence(timeout: 5))
        XCTAssertEqual(currency.value as? String, "USD")

        let textInset = CGVector(dx: 0.06, dy: 0.5)
        let amountField = app.textFields["targetAmountField"]
        amountField.coordinate(withNormalizedOffset: textInset).tap()
        amountField.typeText("10000")
        XCTAssertEqual(amountField.value as? String, "10000")

        let nameField = app.textFields["goalNameField"]
        nameField.coordinate(withNormalizedOffset: textInset).tap()
        // The iPad simulator can drop the end of a single synthesized key sequence.
        for character in goalName {
            nameField.typeText(String(character))
        }
        XCTAssertEqual(nameField.value as? String, goalName)
        
        // The form already supplies a future default deadline. Opening the
        // compact picker without selecting a value only obscures the bottom
        // action bar and does not exercise a deadline change.
        
        // Save the goal
        let saveButton = app.buttons["saveGoalButton"].exists ? app.buttons["saveGoalButton"] : app.buttons["Save"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        #if os(iOS)
        assertGoalFooter(save: saveButton, screenshotName: "Add Goal footer (light)")
        #endif
        saveButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        
        // Wait for form to dismiss and navigation to complete
        sleep(2)

        // After saving, we might end up on:
        // 1. Goals list (nav title "Goals" or "Crypto Goals")
        // 2. Goal detail view (nav title is goal name "Bitcoin Savings")
        // 3. Still on the form if save failed (nav title "New Goal")

        let goalsNav = app.navigationBars["Goals"]
        let cryptoGoalsNav = app.navigationBars["Crypto Goals"]
        let goalDetailNav = app.navigationBars[goalName]
        let newGoalNav = app.navigationBars["New Goal"]

        // Check for expected navigation states
        _ = goalsNav.waitForExistence(timeout: 3) ||
            cryptoGoalsNav.waitForExistence(timeout: 3) ||
            goalDetailNav.waitForExistence(timeout: 3)

        // If still on the form, the save might have failed - try again
        if newGoalNav.exists {
            let saveButton = app.buttons["saveGoalButton"].exists ? app.buttons["saveGoalButton"] : app.buttons["Save"]
            if saveButton.exists && saveButton.isEnabled {
                saveButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                sleep(2)
            }
        }

        // Re-check navigation after potential retry
        let navExists = goalsNav.waitForExistence(timeout: 5) ||
                        cryptoGoalsNav.waitForExistence(timeout: 5) ||
                        goalDetailNav.waitForExistence(timeout: 5)
        XCTAssertTrue(navExists, "Expected to return to goals list or goal detail after saving")

        // If we're on goal detail, go back to list
        if goalDetailNav.exists {
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            if backButton.exists {
                backButton.tap()
                _ = goalsNav.waitForExistence(timeout: 3) || cryptoGoalsNav.waitForExistence(timeout: 3)
            }
        }

        XCTAssertTrue(app.buttons["goalRow-\(goalName)"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPublicGoalCurrencyPickerSelectsCatalogCell() throws {
        relaunch(extraArguments: ["UITEST_SEED_PUBLIC_CURRENCY_CATALOG"])
        openAddGoalForm()

        let currencyButton = app.buttons["currencyButton"]
        XCTAssertTrue(currencyButton.waitForExistence(timeout: 3))
        for currency in ["EUR", "RON"] {
            currencyButton.tap()
            let searchField = app.textFields["currencySearchField"]
            XCTAssertTrue(searchField.waitForExistence(timeout: 5), "The public currency picker must open.")
            catalogCell(currency, search: searchField).tap()
            XCTAssertTrue(searchField.waitForNonExistence(timeout: 5), "Selecting \(currency) must dismiss the picker.")
            XCTAssertEqual(currencyButton.value as? String, currency, "The goal form must show the selected currency.")
        }
    }

    @MainActor
    func testLocalizedGoalAmountCanBeSaved() throws {
        relaunch(extraArguments: [
            "-AppleLanguages",
            "(de)",
            "-AppleLocale",
            "de_DE"
        ])
        openGoalsTab()
        openAddGoalForm()

        let nameField = app.textFields["goalNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Localized Goal")
        setGoalCurrency("EUR")

        let amountField = app.textFields["targetAmountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 3))
        amountField.tap()
        amountField.typeText("1,50")

        let saveButton = app.buttons["saveGoalButton"].exists
            ? app.buttons["saveGoalButton"]
            : app.buttons["Save Goal"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        saveButton.tap()

        XCTAssertTrue(
            app.buttons["goalRow-Localized Goal"].waitForExistence(timeout: 8),
            "A comma-decimal amount should save as a localized value"
        )
    }

    @MainActor
    func testArchivedGoalCanBeRestoredFromGoalsList() throws {
        relaunch(extraArguments: ["UITEST_SEED_GOALS"])
        openGoalsTab()

        let goalRow = app.buttons["goalRow-UI Goal Seed"]
        XCTAssertTrue(goalRow.waitForExistence(timeout: 8))
        goalRow.swipeLeft()

        let editButton = app.buttons["Edit"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 3))
        editButton.tap()

        let archiveButton = app.buttons["Archive this goal"]
        XCTAssertTrue(archiveButton.waitForExistence(timeout: 5))
        archiveButton.tap()

        let archiveConfirmation = app.buttons["Archive"]
        XCTAssertTrue(archiveConfirmation.waitForExistence(timeout: 3))
        archiveConfirmation.tap()

        let archivedRow = app.otherElements["archivedGoalRow-UI Goal Seed"]
        XCTAssertTrue(
            archivedRow.waitForExistence(timeout: 8),
            "Archived goals should remain reachable from the Goals list"
        )

        let restoreButton = app.buttons["restoreGoalButton-UI Goal Seed"]
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 3))
        restoreButton.tap()

        XCTAssertTrue(
            app.buttons["goalRow-UI Goal Seed"].waitForExistence(timeout: 8),
            "Restoring should return the goal to the active list"
        )
        XCTAssertFalse(archivedRow.exists)
    }

    @MainActor
    func testEditGoalKeyboardAmountAndCurrencySave() {
        #if os(iOS)
        relaunch(extraArguments: [
            "UITEST_SEED_GOALS", "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-mvp.settings.appearance", "dark"
        ])
        openGoalsTab()

        func openEditor() {
            let row = app.buttons["goalRow-UI Goal Seed"]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.swipeLeft()
            let edit = app.buttons["Edit"]
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
        }

        openEditor()
        let amount = app.textFields["editGoalTargetAmountField"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        amount.tap()
        clearTextField(amount)
        amount.typeText("24")
        XCTAssertEqual(amount.value as? String, "24")
        amount.typeText("00.50")
        XCTAssertEqual(amount.value as? String, "2400.50")
        amount.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(amount.value as? String, "2400.5")

        let currency = app.buttons["editGoalCurrencyButton"]
        XCTAssertTrue(currency.exists)
        currency.tap()
        let search = app.textFields["currencySearchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("GBP")
        let pounds = app.descendants(matching: .any)["currencyCell-GBP"].firstMatch
        XCTAssertTrue(pounds.waitForExistence(timeout: 8))
        pounds.tap()
        XCTAssertEqual(currency.value as? String, "GBP")
        XCTAssertEqual(amount.value as? String, "2400.5")

        let save = app.buttons["saveGoalChangesButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        assertGoalFooter(save: save, screenshotName: "Edit Goal footer (dark)")
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        openEditor()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "2400.5")
        XCTAssertEqual(currency.value as? String, "GBP")
        #endif
    }

    #if os(iOS)
    @MainActor
    private func assertGoalFooter(save: XCUIElement, screenshotName: String) {
        let cancel = app.buttons["cancelGoalFormButton"]
        XCTAssertTrue(cancel.isHittable && save.isHittable)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        XCTAssertGreaterThanOrEqual(save.frame.height, 44)
        XCTAssertEqual(cancel.frame.midY, save.frame.midY, accuracy: 2)
        XCTAssertLessThan(cancel.frame.maxX, save.frame.minX)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = screenshotName
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testEditGoalCurrencyOnlySaveAndDiscardReopensPersistedValues() {
        relaunch(extraArguments: [
            "UITEST_SEED_GOALS", "UITEST_SEED_PUBLIC_CURRENCY_CATALOG",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ])
        openGoalsTab()
        let amount = app.textFields["editGoalTargetAmountField"]
        let currency = app.buttons["editGoalCurrencyButton"]
        let save = app.buttons["saveGoalChangesButton"]

        func selectCurrency(_ code: String) {
            XCTAssertTrue(currency.waitForExistence(timeout: 8))
            currency.tap()
            let search = app.textFields["currencySearchField"]
            XCTAssertTrue(search.waitForExistence(timeout: 8))
            search.tap()
            search.typeText(code)
            let row = app.descendants(matching: .any)["currencyCell-\(code)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.tap()
            XCTAssertEqual(currency.value as? String, code)
        }

        openSeededGoalEditor()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        let initialAmount = amount.value as? String
        XCTAssertEqual(initialAmount, "1000")
        XCTAssertEqual(currency.value as? String, "USD")
        selectCurrency("EUR")
        XCTAssertEqual(amount.value as? String, initialAmount, "Selecting EUR must not convert or rewrite the untouched amount.")
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))

        openSeededGoalEditor()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, initialAmount)
        XCTAssertEqual(currency.value as? String, "EUR")

        selectCurrency("GBP")
        amount.tap()
        clearTextField(amount)
        amount.typeText("1550")
        XCTAssertEqual(amount.value as? String, "1550")
        let cancel = app.buttons["cancelGoalFormButton"]
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        let discard = app.buttons["Discard Changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 8))
        discard.tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))

        openSeededGoalEditor()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, initialAmount)
        XCTAssertEqual(currency.value as? String, "EUR")
    }

    @MainActor
    func testEditGoalShowsReadableCurrencyLockForExistingPlan() {
        relaunch(extraArguments: [
            "UITEST_SEED_GOALS", "UITEST_SEED_STALE_DRAFTS",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ])
        openGoalsTab()
        openSeededGoalEditor()
        let lockedCurrency = app.descendants(matching: .any)["editGoalLockedCurrency"].firstMatch
        XCTAssertTrue(lockedCurrency.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Currency cannot change after this goal has been included in a monthly plan."].exists)
        XCTAssertFalse(app.buttons["editGoalCurrencyButton"].exists)
        XCTAssertTrue(app.textFields["editGoalTargetAmountField"].isEnabled)
    }

    @MainActor
    private func openSeededGoalEditor() {
        let row = app.buttons["goalRow-UI Goal Seed"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.swipeLeft()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
    }
    #endif

    @MainActor
    func testArchiveFailureStaysInEditorAndRetrySucceeds() throws {
        relaunch(extraArguments: [
            "UITEST_SEED_GOALS",
            "UITEST_SIMULATE_GOAL_ARCHIVE_FAILURE"
        ])
        openGoalsTab()

        let goalRow = app.buttons["goalRow-UI Goal Seed"]
        XCTAssertTrue(goalRow.waitForExistence(timeout: 8))
        goalRow.swipeLeft()

        let editButton = app.buttons["Edit"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 3))
        editButton.tap()

        let archiveButton = app.buttons["Archive this goal"]
        XCTAssertTrue(archiveButton.waitForExistence(timeout: 5))
        archiveButton.tap()

        let archiveConfirmation = app.buttons["Archive"]
        XCTAssertTrue(archiveConfirmation.waitForExistence(timeout: 3))
        archiveConfirmation.tap()

        let archiveError = app.alerts["Unable to Archive Goal"]
        XCTAssertTrue(archiveError.waitForExistence(timeout: 5))
        XCTAssertTrue(
            archiveError.staticTexts["Unable to archive this goal right now. Please try again."].exists
        )
        XCTAssertTrue(app.navigationBars["Edit Goal"].exists)

        let retryButton = archiveError.buttons["Retry Archive"]
        XCTAssertTrue(retryButton.exists)
        retryButton.tap()

        XCTAssertTrue(
            app.otherElements["archivedGoalRow-UI Goal Seed"].waitForExistence(timeout: 8),
            "A successful retry should dismiss the editor and expose the archived goal"
        )
        XCTAssertFalse(archiveError.exists)
    }
    
    @MainActor
    func testGoalFormValidation() throws {
        openAddGoalForm()
        
        // Try to save without filling required fields
        let primarySaveButton = app.buttons["saveGoalButton"]
        let fallbackSaveGoalButton = app.buttons["Save Goal"]
        let fallbackSaveButton = app.buttons["Save"]
        let saveButton: XCUIElement
        if primarySaveButton.waitForExistence(timeout: 3) {
            saveButton = primarySaveButton
        } else if fallbackSaveGoalButton.waitForExistence(timeout: 2) {
            saveButton = fallbackSaveGoalButton
        } else {
            XCTAssertTrue(fallbackSaveButton.waitForExistence(timeout: 2), "A save action should be visible on the goal form")
            saveButton = fallbackSaveButton
        }

        saveButton.tap()

        // Should stay on the form (validation failed)
        XCTAssertTrue(app.navigationBars["New Goal"].exists || app.navigationBars["Add Goal"].exists)
        XCTAssertTrue(
            primarySaveButton.exists || fallbackSaveGoalButton.exists || fallbackSaveButton.exists,
            "Primary save CTA should remain visible after validation failure"
        )
        XCTAssertTrue(
            app.staticTexts["Review this goal"].waitForExistence(timeout: 2) ||
            app.staticTexts["Goal name is required"].waitForExistence(timeout: 2),
            "Validation summary or first validation reason should appear after attempting to save an invalid goal"
        )
        
        // Cancel and return
        let cancelButton = app.buttons["Cancel"]
        if cancelButton.exists {
            cancelButton.tap()
        } else {
            // Try swipe down to dismiss on iOS
            app.swipeDown()
        }
    }

    @MainActor
    func testAddGoalInvalidSaveFocusesFirstInvalidField() throws {
        openAddGoalForm()

        let saveButton = app.buttons["saveGoalButton"].exists ? app.buttons["saveGoalButton"] : app.buttons["Save Goal"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        saveButton.tap()

        let focusedField = app.otherElements["goalFormFocusedField"]
        XCTAssertTrue(focusedField.waitForExistence(timeout: 2), "Focused field hook should be available after validation failure")
        XCTAssertEqual(focusedField.label, "name", "First invalid field should receive focus after invalid submit")
        XCTAssertTrue(
            app.staticTexts["Review this goal"].waitForExistence(timeout: 2) ||
            app.staticTexts["Goal name is required"].waitForExistence(timeout: 2),
            "Validation feedback should be visible after invalid submit"
        )
    }

    @MainActor
    func testGoalFormPersistenceFailureRetryFlow() throws {
        relaunch(extraArguments: ["UITEST_SIMULATE_GOAL_SAVE_FAILURE"])
        openAddGoalForm()

        let nameField = app.textFields["goalNameField"].exists ? app.textFields["goalNameField"] : app.textFields["Goal Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Retry Goal")

        setGoalCurrency("USD")

        let amountField = app.textFields["targetAmountField"].exists ? app.textFields["targetAmountField"] : app.textFields["Target Amount"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 3))
        amountField.tap()
        amountField.typeText("2500")

        let saveButton = app.buttons["saveGoalButton"].exists ? app.buttons["saveGoalButton"] : app.buttons["Save Goal"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 3))
        saveButton.tap()

        let saveErrorText = app.staticTexts["Unable to save this goal right now. Please try again."]
        XCTAssertTrue(saveErrorText.waitForExistence(timeout: 5), "Save failure should surface a blocking error")
        let retryButton = app.buttons["goalFormRetryButton"].exists ? app.buttons["goalFormRetryButton"] : app.buttons["Retry"]
        XCTAssertTrue(retryButton.waitForExistence(timeout: 3), "Retry CTA should be visible after save failure")

        retryButton.tap()

        let navExists = app.navigationBars["Goals"].waitForExistence(timeout: 5) ||
            app.navigationBars["Crypto Goals"].waitForExistence(timeout: 5) ||
            app.navigationBars["Retry Goal"].waitForExistence(timeout: 5)
        XCTAssertTrue(navExists, "Retry should eventually complete the save flow")
        XCTAssertFalse(saveErrorText.exists, "Save error should disappear after a successful retry")
    }

    @MainActor
    func testAddGoalDirtyDismissConfirmationFlow() throws {
        openAddGoalForm()

        let nameField = app.textFields["goalNameField"].exists ? app.textFields["goalNameField"] : app.textFields["Goal Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("Dirty Goal")

        #if os(iOS)
        let cancelButton = app.buttons["cancelGoalFormButton"]
        #else
        let cancelButton = app.buttons["Cancel"]
        #endif
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 3))
        cancelButton.tap()

        let discardButton = app.buttons["Discard Changes"]
        XCTAssertTrue(discardButton.waitForExistence(timeout: 3))
        discardButton.tap()

        XCTAssertTrue(
            app.navigationBars["Goals"].waitForExistence(timeout: 5) ||
            app.navigationBars["Crypto Goals"].waitForExistence(timeout: 5)
        )
    }
    
    // MARK: - Goal Detail Flow Tests
    
    @MainActor
    func testGoalDetailNavigation() throws {
        relaunch(extraArguments: ["UITEST_SEED_GOALS"])
        let goalRow = app.buttons["goalRow-UI Goal Seed"]
        XCTAssertTrue(goalRow.waitForExistence(timeout: 5))
        goalRow.tap()

        XCTAssertTrue(app.navigationBars["UI Goal Seed"].waitForExistence(timeout: 5))
        
        // Should show goal information
        let targetLabel = app.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH 'Target'")
        ).firstMatch
        XCTAssertTrue(targetLabel.waitForExistence(timeout: 3))
        XCTAssertTrue(targetLabel.label.contains("USD"))

        let dailyDeposit = app.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Suggested daily deposit")
        ).firstMatch
        XCTAssertTrue(dailyDeposit.waitForExistence(timeout: 3), "The suggested deposit should specify its daily period.")
        
        // Should have Add Asset button
        XCTAssertTrue(app.buttons["addAssetButton"].waitForExistence(timeout: 3) || app.buttons["Add Asset"].waitForExistence(timeout: 3))
    }
    
    @MainActor
    func testAddAssetToGoal() throws {
        // Create a goal and navigate to detail
        createTestGoal(name: "Asset Goal", amount: "5000", currency: "USD")
        
        let goalCell = app.cells.containing(.staticText, identifier: "Asset Goal").firstMatch
        goalCell.tap()
        
        // Tap Add Asset
        let addAssetButton = app.buttons["addAssetButton"].exists ? app.buttons["addAssetButton"] : app.buttons["Add Asset"]
        XCTAssertTrue(addAssetButton.waitForExistence(timeout: 5))
        addAssetButton.tap()
        
        // Should show add asset form
        XCTAssertTrue(app.navigationBars["New Asset"].waitForExistence(timeout: 3) || app.navigationBars["Add Asset"].waitForExistence(timeout: 3))
        
        // Fill in asset details
        setAssetCurrency("BTC")
        
        // Save asset
        let saveButton = app.buttons["saveAssetButton"].exists ? app.buttons["saveAssetButton"] : app.buttons["Save"]
        if saveButton.exists {
            saveButton.tap()
        }
        
        // Should return to goal detail and show the asset
        XCTAssertTrue(app.staticTexts["BTC"].waitForExistence(timeout: 5))
    }
    
    #if os(iOS)
    @MainActor
    func testEditEURAssetOffersRevolutAlongsideManualSource() {
        verifyManualAssetCanChooseRevolut(currency: "EUR")
    }

    @MainActor
    func testEditGBPAssetOffersRevolutAlongsideManualSource() {
        verifyManualAssetCanChooseRevolut(currency: "GBP")
    }

    @MainActor
    func testRevolutGBPAssetAllocatesToEURGoalFromAssetRow() {
        openRevolutGBPAllocation()
        assign100GBPAndVerify(bankTotal: "459.77")
    }

    @MainActor
    func testStaleRevolutWriterRetriesRefreshAndAllocatesGBPToEURGoal() {
        openRevolutGBPAllocation(staleFlag: "UITEST_REVOLUT_STALE_WRITER")
        XCTAssertTrue(app.staticTexts["The test bank did not respond."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["saveAllocationsButton"].isEnabled)
        let retry = app.buttons["Refresh Revolut Balance and Allocations"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        assign100GBPAndVerify(bankTotal: "319.77")
    }

    @MainActor
    func testStaleRevolutReaderChecksICloudWithoutEnablingAllocations() {
        openRevolutGBPAllocation(staleFlag: "UITEST_REVOLUT_STALE_READER")
        let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Test iPhone")).firstMatch
        let check = app.buttons["Check iCloud"]
        let bankRefresh = app.buttons["Refresh Revolut Balance and Allocations"]
        let save = app.buttons["saveAllocationsButton"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertFalse(bankRefresh.exists)
        XCTAssertFalse(save.isEnabled)
        check.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertFalse(bankRefresh.exists)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.staticTexts["A reader called the test bank."].exists)
    }

    @MainActor
    private func openRevolutGBPAllocation(staleFlag: String? = nil) {
        var arguments = ["UITEST_SEED_REVOLUT_GBP_ALLOCATION", "-AppleLocale", "en_US"]
        if let staleFlag { arguments.append(staleFlag) }
        relaunch(extraArguments: arguments)
        let goal = app.buttons["goalRow-Holidays in UK"]
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        goal.tap()
        expandAssetRow(for: "GBP")
        let bankRow = app.buttons["assetRow-GBP"]
        XCTAssertTrue(bankRow.label.contains("459.77"))
        XCTAssertTrue(bankRow.label.contains(staleFlag == nil ? "0.00 for this goal" : "Balance needs refresh"))
        let allocate = app.buttons["manageAllocationButton"]
        XCTAssertTrue(allocate.waitForExistence(timeout: 5))
        allocate.tap()
    }

    @MainActor
    private func assign100GBPAndVerify(bankTotal: String) {
        let bankRow = app.buttons["assetRow-GBP"]
        let allocate = app.buttons["manageAllocationButton"]
        let field = app.textFields["allocGoalAmountField-Holidays in UK"]
        for _ in 0..<5 where !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.isHittable, "The EUR goal must accept assignments from its GBP asset.")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        clearTextField(field)
        field.typeText("100")
        XCTAssertEqual(field.value as? String, "100")
        let save = app.buttons["saveAllocationsButton"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        let assigned = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", bankTotal, "100.00 for this goal")
        let bankUpdated = XCTNSPredicateExpectation(predicate: assigned, object: bankRow)
        XCTAssertEqual(XCTWaiter.wait(for: [bankUpdated], timeout: 8), .completed)

        let progress = app.descendants(matching: .any)["goalSummaryProgress"]
        let converted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "25%"), object: progress)
        XCTAssertEqual(XCTWaiter.wait(for: [converted], timeout: 10), .completed, "£100 covers €125 of the €500 goal.")
        allocate.tap()
        for _ in 0..<5 where !field.isHittable { app.swipeUp() }
        XCTAssertEqual(field.value as? String, "100")
    }

    @MainActor
    func testExistingGBPAssetKeepsRevolutDraftAfterReturningFromSafariUntilCancel() {
        openNewFiatAsset(currency: "GBP")
        tapForce(app.buttons["saveAssetButton"])
        expandAssetRow(for: "GBP")
        let edit = app.buttons["editAssetButton"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()

        let editor = app.navigationBars["Edit Asset"]
        let manual = app.buttons["Manual"].firstMatch
        let revolut = app.buttons["Revolut"].firstMatch
        let importKey = app.buttons["revolut.connection.import"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(manual.isSelected)
        revolut.tap()
        XCTAssertTrue(importKey.waitForExistence(timeout: 8))
        XCTAssertTrue(revolut.isSelected)

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.activate()
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.wait(for: .runningBackgroundSuspended, timeout: 3))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))

        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(revolut.isSelected)
        XCTAssertTrue(importKey.waitForExistence(timeout: 5))
        assertBankCurrency("GBP")
        app.buttons["cancelAssetButton"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(manual.isSelected)
        XCTAssertFalse(importKey.exists)
    }

    @MainActor
    private func verifyManualAssetCanChooseRevolut(currency: String) {
        openNewFiatAsset(currency: currency)
        tapForce(app.buttons["saveAssetButton"])
        expandAssetRow(for: currency)
        let edit = app.buttons["editAssetButton"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        tapForce(edit)
        XCTAssertTrue(app.navigationBars["Edit Asset"].waitForExistence(timeout: 5))
        let source = app.buttons["Revolut"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        tapForce(source)
        let importKey = app.buttons["revolut.connection.import"]
        XCTAssertTrue(importKey.waitForExistence(timeout: 8))
        assertBankCurrency(currency)
        XCTAssertFalse(app.buttons["saveAssetButton"].isEnabled)
        tapForce(app.buttons["Manual"].firstMatch)
        let save = app.buttons["saveAssetButton"]
        XCTAssertTrue(save.isEnabled)
        tapForce(save)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "assetRow-\(currency)").count, 1)
        XCTAssertTrue(app.buttons["manageAllocationButton"].exists)
    }

    @MainActor
    func testNewEURAssetImportsRevolutKeyBeforeSavingAndCancelsCleanly() {
        openNewFiatAsset(currency: "EUR")
        tapForce(app.buttons["Revolut"].firstMatch)
        let importKey = app.buttons["revolut.connection.import"]
        XCTAssertTrue(importKey.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["saveAssetButton"].isEnabled)
        let setup = app.buttons["How to set up Enable Banking"].firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        setup.tap()
        let redirect = app.staticTexts["https://lueurxax.github.io/revolut/callback.html"]
        XCTAssertTrue(redirect.waitForExistence(timeout: 5))
        setup.tap()
        tapForce(importKey)
        let pickerCancel = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "Cancel", "cancelAssetButton"
        )).firstMatch
        XCTAssertTrue(pickerCancel.waitForExistence(timeout: 8))
        tapForce(pickerCancel)
        XCTAssertTrue(importKey.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["The file could not be opened. Choose the PEM file again."].exists)
        tapForce(app.buttons["cancelAssetButton"])
        XCTAssertTrue(app.buttons["addAssetButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assetRow-EUR"].exists)
    }

    @MainActor
    func testChangingCurrencyBeforeRevolutAuthorizationUpdatesTheNewAssetSource() {
        openNewFiatAsset(currency: "EUR")
        tapForce(app.buttons["Revolut"].firstMatch)
        assertBankCurrency("EUR")
        chooseFiatCurrency("GBP")
        assertBankCurrency("GBP")
        XCTAssertTrue(app.buttons["revolut.connection.import"].exists)
        XCTAssertFalse(app.buttons["saveAssetButton"].isEnabled)
        tapForce(app.buttons["cancelAssetButton"])
        XCTAssertTrue(app.buttons["addAssetButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assetRow-GBP"].exists)
    }

    @MainActor
    private func assertBankCurrency(_ currency: String) {
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "updates the \(currency) balance")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 6))
    }

    @MainActor
    private func openNewFiatAsset(currency: String) {
        relaunch(extraArguments: ["UITEST_SEED_GOALS", "UITEST_SEED_PUBLIC_CURRENCY_CATALOG"])
        let goal = app.buttons["goalRow-UI Goal Seed"]
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
        tapForce(goal)
        let add = app.buttons["addAssetButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        tapForce(add)
        tapForce(app.buttons["Fiat"].firstMatch)
        chooseFiatCurrency(currency)
    }

    @MainActor
    private func chooseFiatCurrency(_ currency: String) {
        tapForce(app.buttons["assetCurrencyButton"])
        let search = app.textFields["currencySearchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let cell = catalogCell(currency, search: search)
        cell.tap()
        XCTAssertTrue(cell.waitForNonExistence(timeout: 5))
    }
    #endif

    @MainActor
    private func catalogCell(_ currency: String, search: XCUIElement) -> XCUIElement {
        // Keep the selected row above the iPhone keyboard before tapping it.
        search.tap()
        search.typeText(String(currency.prefix(1)))
        let cell = app.buttons["currencyCell-\(currency)"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "The public catalog should list \(currency).")
        XCTAssertTrue(cell.isHittable, "The currency must be selectable through its catalog cell.")
        return cell
    }

    @MainActor
    func testAddTransactionToAsset() throws {
        // Create goal, add asset, then add transaction
        createTestGoal(name: "Transaction Goal", amount: "2000", currency: "USD")
        
        let goalCell = app.cells.containing(.staticText, identifier: "Transaction Goal").firstMatch
        goalCell.tap()
        
        // Add asset first
        addTestAsset(currency: "ETH")

        // Expand the asset row to reveal actions
        expandAssetRow(for: "ETH")
        
        // Tap Add Transaction button for the asset
        let addTransactionButton = app.buttons["addTransactionButton"].exists ? app.buttons["addTransactionButton"] : app.buttons["Add Transaction"]
        XCTAssertTrue(addTransactionButton.waitForExistence(timeout: 5))
        addTransactionButton.tap()
        
        // Should show add transaction form
        XCTAssertTrue(app.navigationBars["New Transaction"].waitForExistence(timeout: 3) || app.navigationBars["Add Transaction"].waitForExistence(timeout: 3))
        
        // Fill in transaction amount
        let amountField = app.textFields["transactionAmountField"].exists ? app.textFields["transactionAmountField"] : app.textFields["Amount"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 3))
        amountField.tap()
        amountField.typeText("1.5")
        
        // Save transaction
        let saveButton = app.buttons["saveTransactionButton"].exists ? app.buttons["saveTransactionButton"] : app.buttons["Save"]
        if saveButton.exists {
            saveButton.tap()
        }
        
        // Should return to goal detail and show updated transaction amount
        let amountText = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '1.5'")).firstMatch
        XCTAssertTrue(amountText.waitForExistence(timeout: 5))
    }

    @MainActor
    func testGoalDepositSuggestionFillsAmountWithoutSaving() throws {
        relaunch(extraArguments: ["-AppleLocale", "en_US"])
        createTestGoal(name: "Deposit Suggestion Goal", amount: "1000", currency: "USD")

        let goalRow = app.buttons["goalRow-Deposit Suggestion Goal"]
        XCTAssertTrue(goalRow.waitForExistence(timeout: 5))
        tapForce(goalRow)
        addTestAsset(currency: "USD")
        addTestTransaction(amount: "250", assetCurrency: "USD")

        let addTransactionButton = app.buttons["addTransactionButton"]
        if !addTransactionButton.exists {
            expandAssetRow(for: "USD")
        }
        XCTAssertTrue(addTransactionButton.waitForExistence(timeout: 5))
        tapForce(addTransactionButton)

        let amountField = app.textFields["transactionAmountField"]
        let saveButton = app.buttons["saveTransactionButton"]
        let suggestion = app.buttons["transactionGoalDepositSuggestion"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        XCTAssertTrue(saveButton.exists)
        XCTAssertFalse(saveButton.isEnabled)
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(suggestion.label.contains("750"))
        tapForce(suggestion)

        XCTAssertTrue(amountField.exists, "Applying the suggestion should keep the transaction form open")
        let enteredAmount = (amountField.value as? String).flatMap { Double($0) }
        XCTAssertEqual(enteredAmount, 750)
        XCTAssertTrue(saveButton.isEnabled)
    }
    
    // MARK: - Goal Management Tests
    
    @MainActor
    func testDeleteGoal() throws {
        // Create a goal to delete
        createTestGoal(name: "Delete Me", amount: "500", currency: "EUR")
        
        // Find the goal cell
        let goalRow = app.buttons["goalRow-Delete Me"]
        XCTAssertTrue(goalRow.waitForExistence(timeout: 5))
        
        // Swipe to delete (iOS standard pattern)
        goalRow.swipeLeft()
        
        // Tap delete button
        let deleteButton = app.buttons["Delete"]
        XCTAssertTrue(
            deleteButton.waitForExistence(timeout: 3),
            "Swiping an active goal must expose the Delete action"
        )
        deleteButton.tap()

        // The active row must disappear and the goal must remain recoverable in the archive.
        XCTAssertFalse(goalRow.waitForExistence(timeout: 2))
        XCTAssertTrue(
            app.otherElements["archivedGoalRow-Delete Me"].waitForExistence(timeout: 5),
            "Deleting from the active list should archive the goal"
        )
    }
    
    // MARK: - Progress Display Tests
    
    @MainActor
    func testProgressCalculationDisplay() throws {
        // Create goal with known values
        createTestGoal(name: "Progress Goal", amount: "1000", currency: "USD")
        
        let goalCell = app.cells.containing(.staticText, identifier: "Progress Goal").firstMatch
        goalCell.tap()
        
        // Add asset and transaction for 25% progress
        addTestAsset(currency: "USD")
        addTestTransaction(amount: "250", assetCurrency: "USD")

        let progressSummary = app.descendants(matching: .any)["goalSummaryProgress"]
        XCTAssertTrue(progressSummary.waitForExistence(timeout: 5))
        let progressUpdated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "25%"),
            object: progressSummary
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [progressUpdated], timeout: 10),
            .completed,
            "Expected goal-specific progress to be 25%, got \(progressSummary.label)"
        )
    }
    
    // MARK: - Platform-Specific Tests
    
    @MainActor
    func testPlatformSpecificUI() throws {
        #if os(macOS)
        // Test macOS-specific popover behavior
        openAddGoalForm()
        
        // On macOS, should show as popover
        XCTAssertTrue(app.popovers.count > 0 || app.sheets.count > 0)
        
        #else
        // Test iOS-specific sheet behavior
        openAddGoalForm()
        
        // On iOS, should show as sheet
        XCTAssertTrue(app.sheets.count > 0 || app.navigationBars["New Goal"].exists || app.navigationBars["Add Goal"].exists)
        #endif
    }
    
    // MARK: - Performance Tests
    
    @MainActor
    func testLaunchPerformance() throws {
        // Measure app launch time
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
    
    @MainActor
    func testScrollPerformance() throws {
        // Create multiple goals for scroll testing
        for i in 1...10 {
            createTestGoal(name: "Goal \(i)", amount: "\(i * 100)", currency: "USD")
        }
        
        let goalsList = app.collectionViews.firstMatch
        
        // Measure scroll performance
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric]) {
            goalsList.swipeUp()
            goalsList.swipeDown()
        }
    }
    
    // MARK: - Helper Methods
    
    private func createTestGoal(name: String, amount: String, currency: String) {
        openAddGoalForm()
        
        let nameField = app.textFields["goalNameField"].exists ? app.textFields["goalNameField"] : app.textFields["Goal Name"]
        if nameField.waitForExistence(timeout: 3) {
            nameField.tap()
            nameField.typeText(name)
        }

        setGoalCurrency(currency)
        
        let amountField = app.textFields["targetAmountField"].exists ? app.textFields["targetAmountField"] : app.textFields["Target Amount"]
        if amountField.exists {
            amountField.tap()
            amountField.typeText(amount)
        }
        
        let saveButton = app.buttons["saveGoalButton"].exists ? app.buttons["saveGoalButton"] : app.buttons["Save"]
        if saveButton.exists {
            saveButton.tap()
        }
        
        // Wait for return to main screen
        _ = app.navigationBars["Goals"].waitForExistence(timeout: 5)
    }
    
    private func addTestAsset(currency: String) {
        let addAssetButton = app.buttons["addAssetButton"].exists ? app.buttons["addAssetButton"] : app.buttons["Add Asset"]
        XCTAssertTrue(addAssetButton.waitForExistence(timeout: 5), "Add Asset control is unavailable")
        tapForce(addAssetButton)

        setAssetCurrency(currency)

        let saveButton = app.buttons["saveAssetButton"].exists ? app.buttons["saveAssetButton"] : app.buttons["Save"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5), "Save Asset control is unavailable")
        tapForce(saveButton)
        XCTAssertTrue(saveButton.waitForNonExistence(timeout: 8), "Asset form did not dismiss after Save")
    }
    
    private func addTestTransaction(amount: String, assetCurrency: String? = nil) {
        expandAssetRow(for: assetCurrency)

        let addTransactionButton = app.buttons["addTransactionButton"].exists ? app.buttons["addTransactionButton"] : app.buttons["Add Transaction"]
        XCTAssertTrue(addTransactionButton.waitForExistence(timeout: 5), "Add Transaction control is unavailable")
        tapForce(addTransactionButton)

        let amountField = app.textFields["transactionAmountField"].exists ? app.textFields["transactionAmountField"] : app.textFields["Amount"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 5), "Transaction amount field is unavailable")
        guard acquireKeyboardFocus(amountField) else {
            XCTFail("Transaction amount field did not acquire keyboard focus")
            return
        }
        amountField.typeText(amount)

        let saveButton = app.buttons["saveTransactionButton"].exists ? app.buttons["saveTransactionButton"] : app.buttons["Save"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5), "Save Transaction control is unavailable")
        tapForce(saveButton)
        XCTAssertTrue(saveButton.waitForNonExistence(timeout: 8), "Transaction form did not dismiss after Save")
    }

    private func expandAssetRow(for currency: String?) {
        let row: XCUIElement
        if let currency {
            row = app.buttons["assetRow-\(currency.uppercased())"]
        } else {
            row = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'assetRow-'")
            ).firstMatch
        }

        if !row.waitForExistence(timeout: 2) {
            for _ in 0..<6 where !row.exists {
                app.swipeUp()
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 3), "Saved asset row is unavailable")
        tapForce(row)
    }

    private func tapForce(_ element: XCUIElement) {
        if element.isHittable {
            element.tap()
        } else {
            let coord = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            coord.tap()
        }
    }

    private func addGoalButton() -> XCUIElement {
        let candidates = [
            app.buttons["addGoalButton"],
            app.buttons["Create Your First Goal"],
            app.buttons["Plus"],
            app.buttons["+"]
        ]

        for button in candidates where button.exists || button.waitForExistence(timeout: 2) {
            return button
        }

        return app.buttons["addGoalButton"]
    }

    private func openAddGoalForm() {
        let button = addGoalButton()
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()

        let newGoalNav = app.navigationBars["New Goal"]
        let addGoalNav = app.navigationBars["Add Goal"]
        XCTAssertTrue(newGoalNav.waitForExistence(timeout: 5) || addGoalNav.waitForExistence(timeout: 5))
    }

    private func openGoalsTab() {
        let goalsTab = app.rootTab(named: "Goals")
        XCTAssertTrue(goalsTab.waitForExistence(timeout: 5))
        goalsTab.tap()
        XCTAssertTrue(app.navigationBars["Goals"].waitForExistence(timeout: 5))
    }

    private func setGoalCurrency(_ symbol: String) {
        XCTAssertTrue(
            setCurrency(symbol: symbol, overrideId: "goalCurrencyOverrideField", buttonId: "currencyButton"),
            "Unable to choose goal currency \(symbol)"
        )
    }

    private func setAssetCurrency(_ symbol: String) {
        XCTAssertTrue(
            setCurrency(symbol: symbol, overrideId: "assetCurrencyOverrideField", buttonId: "assetCurrencyButton"),
            "Unable to choose asset currency \(symbol)"
        )
    }

    private func setCurrency(symbol: String, overrideId: String, buttonId: String) -> Bool {
        let button = app.buttons[buttonId]
        if button.waitForExistence(timeout: 2) {
            tapForce(button)

            let search = app.textFields["currencySearchField"]
            if search.waitForExistence(timeout: 2) {
                search.tap()
                search.typeText(symbol)
                let cell = app.buttons["currencyCell-\(symbol.uppercased())"].firstMatch
                if cell.waitForExistence(timeout: 3) {
                    tapForce(cell)
                    return true
                }

                // The public picker can legitimately have no rows while its
                // backing catalog is unavailable. Close it and use the
                // UI-test-only field rather than pretending a selection was
                // made.
                let doneButton = app.buttons["currencyDoneButton"]
                if doneButton.waitForExistence(timeout: 2) {
                    tapForce(doneButton)
                } else {
                    let cancelButton = app.buttons["currencyCancelButton"]
                    if cancelButton.waitForExistence(timeout: 2) {
                        tapForce(cancelButton)
                    }
                }
            }
        }

        let overrideField = app.textFields[overrideId]
        guard overrideField.waitForExistence(timeout: 2) else { return false }
        tapForce(overrideField)
        clearTextField(overrideField)
        overrideField.typeText(symbol)
        return true
    }

    private func launchApp(extraArguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = baseLaunchArguments + extraArguments
        app.launch()
    }

    private func relaunch(extraArguments: [String] = []) {
        app.terminate()
        launchApp(extraArguments: extraArguments)
    }

    private func clearTextField(_ element: XCUIElement) {
        guard let currentValue = element.value as? String else { return }
        if currentValue.isEmpty { return }
        let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentValue.count)
        element.typeText(deleteString)
    }

    private func acquireKeyboardFocus(_ element: XCUIElement) -> Bool {
        let hasFocus = NSPredicate(format: "hasKeyboardFocus == true")
        if hasFocus.evaluate(with: element) {
            return true
        }

        for attempt in 0..<3 {
            switch attempt {
            case 0:
                element.tap()
            case 1:
                element.doubleTap()
            default:
                element.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)
                ).tap()
            }

            let focused = XCTNSPredicateExpectation(predicate: hasFocus, object: element)
            if XCTWaiter.wait(for: [focused], timeout: 1) == .completed {
                return true
            }
        }
        return false
    }
}
