import XCTest

/// The forms and sheets of the app, driven on the simulator: the preview
/// app (the screens over the core's in-memory server with a seeded group)
/// is launched on a section, a form is opened, filled in and saved, and
/// what it wrote is looked for on the screen. Each step leaves a
/// screenshot (an attachment of the test, and a PNG under the directory
/// `DEAPPJE_SCREENSHOTS` names when it is set), which is how a person
/// looks at the forms without a phone in hand.
final class FormsUITests: XCTestCase {
    private var app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func launch(_ arguments: String...) {
        app.launchArguments = arguments
        app.launch()
    }

    /// A screenshot of the simulator's screen, kept under `name`.
    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["DEAPPJE_SCREENSHOTS"], !directory.isEmpty {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        }
    }

    @discardableResult
    private func wait(_ element: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let there = element.waitForExistence(timeout: 20)
        if !there {
            shot("missing-\(what.replacingOccurrences(of: " ", with: "-"))")
        }
        XCTAssertTrue(there, "\(what) is not on the screen", file: file, line: line)
        return there
    }

    /// A text field by what it asks for, whichever kind SwiftUI made it.
    private func field(_ prompt: String) -> XCUIElement {
        let single = app.textFields[prompt]
        return single.exists ? single : app.textViews[prompt]
    }

    private func type(_ text: String, into prompt: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = field(prompt)
        guard wait(element, "the field \(prompt)", file: file, line: line) else { return }
        element.tap()
        element.typeText(text)
    }

    /// Waits until a sheet has gone: a tap while it still slides away
    /// lands on nothing.
    private func gone(_ title: String) {
        let bar = app.navigationBars[title]
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: bar)
        wait(for: [closed], timeout: 20)
        sleep(1)
    }

    /// Turns a switch on or off: the control itself, at the row's end.
    private func flip(_ label: String) {
        let row = app.switches[label]
        guard wait(row, "the switch \(label)") else { return }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    /// Any text on the screen that contains `part`.
    private func text(containing part: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    func testTheGroupsListAndApprovals() {
        launch()
        wait(app.staticTexts["Weekend crew"], "the seeded group")
        shot("groups")
        app.buttons["Approvals"].tap()
        wait(app.buttons["Paste a device's code"], "the paste button")
        wait(app.buttons["Approve"], "the waiting device's approve button")
        shot("approvals")
        app.buttons["Paste a device's code"].tap()
        wait(app.navigationBars["A device's code"], "the paste sheet")
        type("not a code", into: "deappje://pair/...")
        shot("approvals-paste-sheet")
        app.buttons["Approve"].firstMatch.tap()
        wait(text(containing: "That is not a deappje device code."), "the refusal in words")
        shot("approvals-not-a-code")
    }

    func testARefusedWriteIsToldWithItsWords() {
        launch("-state", "refused")
        wait(text(containing: "Your new post in Weekend crew was not sent"), "the refused post, told")
        wait(text(containing: "We leave at nine, bring the big tent"), "the words that did not go")
        wait(text(containing: "Your change to a list in Weekend crew was not kept"), "the refused change, told")
        shot("refused-writes")
        app.buttons["Copy what you wrote"].firstMatch.tap()
        app.buttons["Dismiss"].firstMatch.tap()
        sleep(1)
        shot("refused-writes-one-dismissed")
    }

    func testTheAppOpensWithoutAServer() {
        launch("-state", "offline")
        wait(app.staticTexts["Weekend crew"], "the group as the phone last heard it")
        wait(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Offline")).firstMatch, "the offline footer")
        shot("offline-start")
        app.staticTexts["Weekend crew"].tap()
        // The group as the phone holds it, and a member may still write.
        wait(text(containing: "You made the pool Ski trip"), "the group's activity as the phone holds it")
        wait(field("Write a post"), "the composer")
        shot("offline-group")
    }

    func testTheNoteEditor() {
        launch("-screen", "note")
        let editor = app.textViews["Note"]
        guard wait(editor, "the note's text") else { return }
        shot("note")
        editor.tap()
        editor.typeText("Bring sunscreen. ")
        // The editor saves two seconds after the last key and syncs; what
        // is typed after that goes on where the person was.
        sleep(4)
        editor.typeText("And a hat.")
        sleep(4)
        shot("note-typed")
        let value = editor.value as? String ?? ""
        XCTAssertTrue(value.contains("Bring sunscreen. And a hat."), "the note reads: \(value)")
    }

    func testThePollForm() {
        launch("-section", "polls")
        wait(app.buttons["New poll"], "the new poll button")
        shot("polls")
        app.buttons["New poll"].tap()
        wait(app.navigationBars["New poll"], "the poll form")
        type("Where to?", into: "Question")
        type("The lake", into: "Option 1")
        type("The hills", into: "Option 2")
        shot("poll-form-choice")
        app.buttons["Dates"].tap()
        wait(app.buttons["Add a date"], "the dates of a dates poll")
        shot("poll-form-dates")
        app.buttons["Choice"].tap()
        app.buttons["Create"].tap()
        gone("New poll")
        wait(app.staticTexts["Where to?"], "the new poll")
        // Voting on it shows in the core's count.
        let lake = app.buttons["The lake"]
        lake.tap()
        let counted = expectation(for: NSPredicate(format: "value CONTAINS %@", "1 vote, in the lead, your answer"), evaluatedWith: lake)
        wait(for: [counted], timeout: 20)
        shot("poll-voted")
    }

    func testTheEventForm() {
        launch("-section", "calendar")
        wait(app.buttons["New event"], "the new event button")
        shot("calendar")
        app.buttons["New event"].tap()
        wait(app.navigationBars["New event"], "the event form")
        type("Picnic", into: "Title")
        type("The park", into: "Location")
        shot("event-form")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Picnic"], "the new event in its month")
        shot("calendar-with-event")
        // An event opens in the same form to be changed.
        app.staticTexts["Picnic"].tap()
        wait(app.navigationBars["Event"], "the form of an existing event")
        shot("event-form-edit")
        app.buttons["Cancel"].tap()
    }

    func testTheExpenseAndSettlementForms() {
        launch("-screen", "pool")
        wait(app.buttons["Pool"], "the pool's menu")
        shot("pool-balances")
        app.buttons["Pool"].tap()
        wait(app.buttons["Add an expense"], "the menu's entries")
        shot("pool-menu")
        app.buttons["Add an expense"].tap()
        wait(app.navigationBars["Expense"], "the expense form")
        type("Fuel", into: "What it was for")
        type("30", into: "Amount")
        wait(app.staticTexts["Each bears"], "what each would bear, from the core")
        shot("expense-form")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Fuel"], "the new expense")
        shot("pool-with-expense")
        app.buttons["Pool"].tap()
        app.buttons["Add a settlement"].tap()
        wait(app.navigationBars["Settlement"], "the settlement form")
        type("5", into: "Amount")
        shot("settlement-form")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Fuel"], "the pool again")
        shot("pool-with-settlement")
    }

    func testTheTicketSheets() {
        launch("-screen", "tickets")
        wait(app.buttons["Add a ticket"], "the tickets of a ticket expense")
        shot("tickets")
        app.buttons["Add a ticket"].tap()
        wait(app.navigationBars["Ticket for"], "the holder sheet")
        shot("ticket-holder-sheet")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Tickets"], "the tickets again")
        shot("tickets-after-adding")
        // The ticket with a file opens in Quick Look.
        app.buttons["Open the ticket"].firstMatch.tap()
        sleep(3)
        shot("ticket-quick-look")
    }

    func testTheRecommendationForm() {
        launch("-section", "places")
        wait(app.buttons["New recommendation"], "the new recommendation button")
        shot("map-recommendations")
        app.buttons["New recommendation"].tap()
        wait(app.navigationBars["New recommendation"], "the recommendation form")
        type("Cafe Zuid", into: "Name")
        type("52.3702", into: "Latitude, like 52.3702")
        type("4.8952", into: "Longitude, like 4.8952")
        shot("recommendation-form")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Cafe Zuid"], "the new recommendation")
        app.staticTexts["Cafe Zuid"].tap()
        wait(text(containing: "52.3702, 4.8952"), "its position")
        shot("recommendation-page")
    }

    func testTheListSheets() {
        launch("-section", "lists")
        wait(app.buttons["New list"], "the new list button")
        app.buttons["New list"].tap()
        wait(app.navigationBars["New list"], "the new list sheet")
        type("Errands", into: "Title")
        shot("list-new-sheet")
        app.buttons["Create"].tap()
        wait(app.staticTexts["Errands"], "the new list")
        // An item opens in its sheet: text, who it is for, when it is due.
        app.staticTexts["Charcoal"].tap()
        wait(app.navigationBars["Item"], "the item sheet")
        flip("Due")
        shot("todo-item-sheet")
        app.buttons["Save"].tap()
        wait(app.staticTexts["Charcoal"], "the list again")
        shot("lists")
    }

    func testTheTimelineSheets() {
        launch("-section", "timeline")
        wait(text(containing: "recommended 3 places"), "the activity the core folded")
        shot("timeline-with-activity")
        // The menu keeps the posts only.
        app.buttons["Show"].tap()
        app.buttons["Posts only"].tap()
        wait(text(containing: "Last time looked like this"), "the seeded post")
        shot("timeline-posts-only")
        // The reaction menu: the choices are emoji.
        app.buttons["Change my reaction"].firstMatch.tap()
        sleep(1)
        shot("reaction-menu")
        app.buttons["👍"].firstMatch.tap()
        sleep(1)
        app.buttons["Comment"].firstMatch.tap()
        wait(app.navigationBars["Comment"], "the comment sheet")
        type("See you there", into: "Write a comment")
        shot("comment-sheet")
        app.navigationBars["Comment"].buttons["Send"].tap()
        gone("Comment")
        wait(text(containing: "See you there"), "the new comment")
        shot("timeline-after-comment")
    }

    func testTheChatAndItsSideChats() {
        launch("-section", "chat")
        wait(app.buttons["New side chat"], "the side chat button")
        shot("chat")
        app.buttons["New side chat"].tap()
        wait(app.navigationBars["New side chat"], "the side chat sheet")
        type("A present", into: "Name")
        flip("Bob")
        shot("side-chat-sheet")
        app.buttons["Create"].tap()
        wait(app.buttons["Side chat A present"], "the new side chat above the messages")
        shot("chat-with-side-chat")
        app.buttons["Side chat A present"].tap()
        wait(app.navigationBars["A present"], "the side chat's own screen")
        shot("side-chat")
    }

    func testTheProfileAndMembers() {
        launch("-screen", "members")
        wait(app.buttons["Your profile in this group"], "the members screen")
        shot("members")
        app.buttons["Your profile in this group"].tap()
        wait(app.navigationBars["Your profile"], "the profile form")
        flip("With the year")
        shot("profile-form")
        app.buttons["Cancel"].tap()
        app.buttons["Leave this group"].tap()
        sleep(1)
        shot("leave-confirmation")
    }

    func testTheSettingsAndExport() {
        launch("-screen", "settings")
        wait(app.buttons["Export this group"], "the export button")
        shot("group-settings")
        app.buttons["Export this group"].tap()
        sleep(4)
        shot("export-share-sheet")
    }

    func testTheDevicePage() {
        launch("-screen", "device")
        wait(app.buttons["Export everything"], "the device page")
        shot("this-device")
        app.swipeUp()
        wait(app.buttons["Delete my account"], "the account's delete")
        app.buttons["Delete my account"].tap()
        sleep(1)
        shot("delete-account-confirmation")
    }

    func testAViewerIsOfferedNoWrite() {
        for section in ["timeline", "chat", "photos", "lists", "notes", "calendar", "polls", "money", "places"] {
            launch("-section", section, "-as", "viewer")
            wait(app.staticTexts["Weekend crew"], "the group's title")
            sleep(2)
            shot("viewer-\(section)")
            for label in ["New poll", "New event", "New recommendation", "New list", "New note", "New album", "New pool", "New side chat", "Send", "Comment", "React"] {
                XCTAssertFalse(app.buttons[label].exists, "a viewer is offered \(label) in \(section)")
            }
            app.terminate()
        }
    }

    /// Live location with the simulator's own positioning. Move the
    /// simulated location meanwhile (`xcrun simctl location <device> set`
    /// or `start`) to see the positions arrive: the line on top says what
    /// Bob's phone has (`-watch yes`).
    func testSharingTheLocation() {
        app.resetAuthorizationStatus(for: .location)
        launch("-section", "timeline", "-watch", "yes")
        wait(app.staticTexts["Weekend crew"], "the group's title")
        app.buttons["Group"].tap()
        app.buttons["Share my location"].tap()
        wait(app.buttons["For 15 minutes"], "the lengths to share for")
        shot("location-lengths")
        app.buttons["For 15 minutes"].tap()
        // The system asks, in the words of the usage description.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 10) {
            shot("location-permission")
            allow.tap()
        }
        let notice = text(containing: "Sharing your location with Weekend crew until")
        wait(notice, "the sharing notice")
        shot("location-notice")
        // The first position reaches Bob's phone.
        let arrived = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Bob has yours")).firstMatch
        wait(arrived, "the first position on Bob's phone")
        // A minute and some on, with the simulated location moving, a newer one.
        sleep(75)
        shot("location-after-a-minute")
        // Every screen shows the notice: another section, the members.
        app.buttons["Chat"].tap()
        wait(notice, "the notice on the chat")
        app.buttons["Group"].tap()
        app.buttons["Members"].tap()
        wait(app.navigationBars["Members"], "the members screen")
        wait(notice, "the notice on the members screen")
        shot("location-notice-members")
        // In the background the system's indicator says the position is
        // used, and the positions go on: the count on top has grown.
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("location-in-the-background")
        sleep(12)
        app.activate()
        wait(notice, "the notice after coming back")
        sleep(4)
        shot("location-back-from-the-background")
        // Stop: the notice goes.
        app.buttons["Stop sharing your location with Weekend crew"].tap()
        let stopped = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: notice)
        wait(for: [stopped], timeout: 20)
        shot("location-stopped")
    }

    func testARefusedLocationPermission() {
        app.resetAuthorizationStatus(for: .location)
        launch("-section", "timeline")
        wait(app.staticTexts["Weekend crew"], "the group's title")
        app.buttons["Group"].tap()
        app.buttons["Share my location"].tap()
        wait(app.buttons["For an hour"], "the lengths to share for")
        app.buttons["For an hour"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let refuse = springboard.buttons["Don\u{2019}t Allow"]
        if refuse.waitForExistence(timeout: 10) {
            refuse.tap()
        }
        wait(text(containing: "Your location is not shared: deappje may not use it."), "why nothing is shared")
        XCTAssertFalse(text(containing: "Sharing your location with").exists)
        shot("location-refused")
    }

    func testOthersPositionsOnTheMembersScreen() {
        launch("-screen", "members", "-state", "sharing")
        wait(text(containing: "Position taken 4 minutes ago, shared until"), "Bob's position, in words")
        wait(app.staticTexts["Sharing their location"], "the section's header")
        shot("members-sharing")
    }

    func testTheCalendarMirrorOnTheRealCalendar() {
        launch("-screen", "mirror")
        // The system asks whether the app may use the calendar.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: 10) {
            shot("mirror-permission")
            allow.tap()
        }
        let status = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Mirrored")).firstMatch
        wait(status, "the mirror's result")
        shot("mirror-result")
        XCTAssertTrue(status.label.hasSuffix("then removed: 0 left"), status.label)
        XCTAssertFalse(status.label.hasPrefix("Mirrored 0,"), status.label)
    }
}
