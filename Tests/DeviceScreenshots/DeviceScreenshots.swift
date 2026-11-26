import XCTest

/// Attachments come from the selected device's screen, never a rendered mockup.
@MainActor final class DeviceScreenshots: XCTestCase {
    /// Opt-in, read-only check of the installed user's account after an update.
    /// Ordinary tests always use their own isolated libraries.
    func testSavedAccountDiagnostic() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BITCHORD_CHECK_SAVED_ACCOUNT"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let account = app.buttons["YouTube Music account"]
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        XCTAssertTrue(app.buttons["youtube-sign-in"].waitForExistence(timeout: 5))
        let connected = app.staticTexts["Accounts & channels"].exists
        print("SAVED_ACCOUNT_PRESENT=\(connected)")
        capture(connected ? "26-saved-account-present" : "26-saved-account-empty")
        app.buttons["Done"].tap()
    }

    func testYouTubeConnectionAndGuestBrowsing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let connect = app.buttons["connect-youtube-music"]
        XCTAssertTrue(connect.waitForExistence(timeout: 15))
        connect.tap()
        XCTAssertTrue(app.buttons["youtube-sign-in"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["youtube-client-id"].exists)
        capture("10-youtube-connection")
        app.buttons["Done"].tap()
        app.buttons["Search"].tap()
        XCTAssertTrue(app.textFields["Search music"].waitForExistence(timeout: 5))
        capture("12-youtube-guest-search")
    }

    func testCapturePhoneScreens() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launch()
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        capture("01-home")

        app.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["Import"].waitForExistence(timeout: 5))
        capture("02-library")

        app.buttons["Search"].tap()
        let search = app.textFields["Search music"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Light\n")
        XCTAssertTrue(app.buttons["Clear search"].waitForExistence(timeout: 5))
        capture("03-search")

        // Submitting dismisses the keyboard before using the native tab bar.
        app.buttons["Home"].tap()
        app.buttons["Open now playing"].tap()
        XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 5))
        capture("04-player")
        app.buttons["Show queue"].tap()
        XCTAssertTrue(app.staticTexts["Up Next"].waitForExistence(timeout: 5))
        capture("05-queue")
        app.terminate()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testEdgeSwipeBackAcrossCatalogAndLocalCollections() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-navigation"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.otherElements["catalog-detail-artist"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Settings"].exists)
        XCTAssertTrue(app.buttons["Share artist"].isHittable)
        XCTAssertEqual(app.staticTexts["artist-title"].frame.midX, app.windows.firstMatch.frame.midX, accuracy: 2)
        capture("47-artist-detail")
        let window = app.windows.firstMatch
        func swipeBack() {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45)).press(forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)))
        }
        // A normal vertical scroll must not pop the artist page.
        app.swipeUp()
        XCTAssertTrue(app.otherElements["catalog-detail-artist"].exists)
        swipeBack()
        XCTAssertTrue(app.otherElements["catalog-detail-album"].waitForExistence(timeout: 5))
        swipeBack()
        XCTAssertTrue(app.otherElements["local-collection-detail"].waitForExistence(timeout: 5), app.debugDescription)
        swipeBack()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Back"].exists)
    }

    func testAlbumAndLocalCollectionPresentation() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-collection-style"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Play album"].waitForExistence(timeout: 15))
        let window = app.windows.firstMatch.frame
        let title = app.staticTexts["album-title"]
        XCTAssertEqual(title.frame.midX, window.midX, accuracy: 2)
        XCTAssertTrue(window.contains(title.frame))
        XCTAssertTrue(app.buttons["Share album"].isHittable)
        XCTAssertFalse(app.buttons["Settings"].exists)
        XCTAssertLessThan(app.buttons["Shuffle album"].frame.midX, app.buttons["Play album"].frame.midX)
        capture("48-album-detail")
        app.buttons["Back"].tap()
        XCTAssertTrue(app.otherElements["local-collection-detail"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["playlist-title"].frame.midX, window.midX, accuracy: 2)
        XCTAssertTrue(app.buttons["Play playlist"].isHittable)
        XCTAssertFalse(app.buttons["Settings"].exists)
        capture("49-local-playlist-detail")
        for _ in 0..<5 {
            if app.buttons["collection-track-2"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["collection-track-2"].isHittable)
        app.buttons["collection-track-actions-1"].tap()
        app.buttons["Remove from Playlist"].tap()
        XCTAssertTrue(app.buttons["collection-track-2"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["collection-track-1"].exists)
        XCTAssertTrue(app.staticTexts["2 songs"].exists)
        capture("50-local-playlist-after-removal")
        XCTAssertTrue(app.buttons["Back"].isHittable)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
    }

    func testPlaylistPresentationAndPlayback() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-playlist"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let play = app.buttons["Play playlist"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        let window = app.windows.firstMatch.frame
        let title = app.staticTexts["playlist-title"]
        XCTAssertEqual(title.frame.midX, window.midX, accuracy: 2)
        XCTAssertTrue(window.contains(title.frame))
        XCTAssertTrue(app.buttons["Share playlist"].isHittable)
        XCTAssertFalse(app.buttons["Settings"].exists)
        XCTAssertLessThan(app.buttons["Shuffle playlist"].frame.midX, play.frame.midX)
        XCTAssertGreaterThan(app.buttons["Download all songs"].frame.midX, play.frame.midX)
        capture("44-playlist-header")
        app.buttons["Playlist actions"].tap()
        XCTAssertTrue(app.buttons["Reorder Songs"].waitForExistence(timeout: 3))
        app.buttons["Rename"].tap()
        XCTAssertTrue(app.alerts["Rename playlist"].waitForExistence(timeout: 3))
        app.alerts.buttons["Cancel"].tap()
        app.buttons["Show full description"].tap()
        XCTAssertTrue(app.buttons["Show less description"].exists)
        let lastSong = app.buttons["collection-track-8"]
        for _ in 0..<8 {
            if lastSong.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(lastSong.isHittable)
        XCTAssertTrue(app.buttons["Back"].isHittable)
        XCTAssertTrue(app.buttons["Share playlist"].isHittable)
        capture("45-playlist-songs")
        lastSong.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8))
        app.buttons["Pause"].tap()
        app.buttons["Back"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
    }

    func testReplayPeriodsAndAlbumNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-replay"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 15))
        app.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["replay-open"].waitForExistence(timeout: 5))
        capture("40-replay-library")
        app.buttons["replay-open"].tap()
        let periods = app.segmentedControls["replay-period"]
        XCTAssertTrue(periods.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["replay-Top songs-0"].waitForExistence(timeout: 5))
        capture("41-replay-lifetime")
        periods.buttons["This month"].tap()
        XCTAssertTrue(periods.buttons["This month"].isSelected)
        let album = app.buttons["replay-Top albums-3"]
        for _ in 0..<8 {
            if album.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(album.isHittable)
        capture("42-replay-charts")
        album.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "OK Computer")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Play album"].isHittable)
        XCTAssertTrue(app.buttons["Share album"].isHittable)
        capture("43-replay-album")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(periods.waitForExistence(timeout: 5))
        XCTAssertTrue(periods.buttons["This month"].isSelected)
    }

    func testPlayerFitsPortraitLandscapeAndLyrics() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-long-title"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait; app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        func controlsFit() {
            XCTAssertTrue(player.sliders["Volume"].isHittable)
            XCTAssertTrue(player.buttons["Lyrics"].isHittable)
            XCTAssertTrue(player.buttons["Song actions"].isHittable)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(player.buttons["Song actions"].frame))
            XCTAssertLessThanOrEqual(player.buttons["Close player"].frame.height, 48)
        }
        XCTAssertEqual(player.scrollViews.count, 0, "The artwork player must fit without an outer scroll view")
        controlsFit()
        capture("22-iphone-player-long-title")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(player.buttons["Lyrics"].waitForExistence(timeout: 5))
        controlsFit()
        capture("23-iphone-player-landscape")
        XCUIDevice.shared.orientation = .portrait
        player.buttons["Lyrics"].tap()
        let firstLine = player.buttons["lyric-line-0"]
        XCTAssertTrue(firstLine.waitForExistence(timeout: 10))
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0)
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))
        let elapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            player.staticTexts["0:04"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [elapsed], timeout: 10), .completed)
        if !player.buttons["Pause"].isHittable { player.buttons["Show playback controls"].tap() }
        player.buttons["Pause"].tap()
        controlsFit()
        XCTAssertEqual(player.scrollViews.count, 1, "Only lyrics scroll; controls remain fixed")
        capture("24-iphone-word-sweep")
        player.buttons["lyric-line-1"].tap()
        XCTAssertEqual(player.buttons["lyric-line-1"].value as? String, "Current line")
        capture("25-iphone-lyrics-seek")
    }

    func testMusicPlayerArtworkAndImmersiveLyrics() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        let art = player.descendants(matching: .any).matching(identifier: "player-artwork").firstMatch
        XCTAssertTrue(art.waitForExistence(timeout: 5))
        let pausedArt = art.frame
        let menuFrame = player.buttons["Song actions"].frame
        XCTAssertLessThan(player.buttons["Add to favorites"].frame.midX, menuFrame.midX)
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0)
        capture("29-iphone-artwork-paused")
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            art.frame.width > pausedArt.width * 1.3
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 4), .completed)
        XCTAssertEqual(pausedArt.width / art.frame.width, 0.73, accuracy: 0.025)
        XCTAssertEqual(pausedArt.midX, art.frame.midX, accuracy: 1)
        XCTAssertEqual(pausedArt.midY, art.frame.midY, accuracy: 1)
        XCTAssertEqual(menuFrame.midY, player.buttons["Song actions"].frame.midY, accuracy: 1)
        capture("30-iphone-artwork-playing")

        // Exercise the real native tracking underneath the knob-free bar.
        player.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.1)
        player.buttons["Lyrics"].tap()
        XCTAssertTrue(player.buttons["lyric-line-0"].waitForExistence(timeout: 10))
        XCTAssertTrue(player.buttons["Show playback controls"].exists)
        capture("31-iphone-lyrics-controls")
        let volume = player.sliders["Volume"]
        volume.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 7,
            thenDragTo: volume.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)))
        XCTAssertTrue(volume.isHittable, "Lyrics must not hide the controls during a slider adjustment")
        // XCTest's normalized helper stops a few points inside
        // the control. Drag through the visible endpoint to verify mute.
        volume.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: volume.coordinate(withNormalizedOffset: CGVector(dx: -0.05, dy: 0.5)))
        XCTAssertEqual(volume.value as? String, "0%", "The visible bar and native slider must agree at minimum volume")
        let immersive = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !player.sliders["Volume"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [immersive], timeout: 12), .completed)
        XCTAssertTrue(player.buttons["Song actions"].isHittable)
        XCTAssertEqual(player.scrollViews.count, 1)
        capture("32-iphone-lyrics-immersive")
        player.buttons["Show playback controls"].tap()
        XCTAssertTrue(player.sliders["Volume"].waitForExistence(timeout: 3))
        player.buttons["Pause"].tap()
        XCTAssertTrue(player.sliders["Volume"].isHittable)
        capture("33-iphone-lyrics-controls-restored")
    }

    func testQueueArtworkReturnsToPlayer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        player.buttons["Show queue"].tap()
        XCTAssertTrue(player.staticTexts["Up Next"].waitForExistence(timeout: 5))
        XCTAssertFalse(player.buttons["Clear"].exists)
        player.buttons["Show album artwork"].tap()
        XCTAssertTrue(player.descendants(matching: .any).matching(identifier: "player-artwork").firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(player.staticTexts["Up Next"].exists)
        XCTAssertTrue(player.buttons["Play"].isHittable)
    }

    func testSystemVolumeKeepsLyricsImmersiveUntilInteraction() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // Exercise MPVolumeView's teardown, which the muted fixture slider does
        // not use. Do not change the device's system volume during this test.
        app.launchArguments = ["--ui-screenshots", "--ui-system-volume"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))
        player.buttons["Lyrics"].tap()
        XCTAssertTrue(player.buttons["lyric-line-0"].waitForExistence(timeout: 10))
        let position = player.sliders["Playback position"]
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !position.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 12), .completed)
        let unexpectedlyVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in position.exists }, object: nil)
        unexpectedlyVisible.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [unexpectedlyVisible], timeout: 13), .completed,
            "Controls must stay hidden across multiple idle intervals")
        capture("46-lyrics-stable-immersive")
        player.buttons["Show playback controls"].tap()
        XCTAssertTrue(position.waitForExistence(timeout: 3))
        player.buttons["Pause"].tap()
    }

    func testFullScreenPlayerMinimizesWithoutInterruptingPlayback() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let miniPlayer = app.buttons["Open now playing"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 15))
        miniPlayer.tap()
        let player = app.otherElements["now-playing"]
        XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.sheets.count, 0, "Now Playing must cover the display, including the status-bar area")
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0)
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))
        capture("19-iphone-full-screen-player")

        // Use the system's interactive gesture, rather than the close button.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Close player"].exists)
        XCTAssertTrue(app.buttons["Pause"].exists, "Minimizing must not stop playback")
        capture("20-iphone-native-mini-player")
        miniPlayer.tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 5))
        XCTAssertTrue(player.staticTexts["First Light"].exists)
        player.buttons["Pause"].tap()
        app.buttons["Close player"].tap()

        // Verify both appearance choices reach the presentation, then restore
        // the isolated test library to its system-following default.
        for theme in ["Light", "Dark", "System"] {
            app.buttons["Settings"].tap()
            let picker = app.buttons["appearance-theme"]
            for _ in 0..<3 where !picker.isHittable { app.swipeUp() }
            XCTAssertTrue(picker.isHittable)
            picker.tap()
            app.buttons[theme].tap()
            app.buttons["Done"].tap()
            miniPlayer.tap()
            XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 5))
            capture("21-iphone-player-\(theme.lowercased())")
            app.buttons["Close player"].tap()
        }
    }

    func testEqualizerAudioProcessingAndPersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        // Keep this quiet while allowing the device to render decoded audio.
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0.02)
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 15))
        app.buttons["Close player"].tap()
        app.buttons["Settings"].tap()
        app.buttons["equalizer-settings"].tap()
        let enabled = app.switches["equalizer-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        enabled.switches.firstMatch.tap()
        XCTAssertEqual(enabled.value as? String, "1")
        // This status requires decoded PCM frames in the real audio callback.
        XCTAssertTrue(app.staticTexts["Applied to this track"].waitForExistence(timeout: 20), app.debugDescription)
        capture("13-iphone-dynamic-equalizer")
        app.buttons["Manual"].tap()
        let preset = app.buttons["equalizer-preset"]
        XCTAssertTrue(preset.waitForExistence(timeout: 5))
        preset.tap()
        let rock = app.buttons["Rock"]
        XCTAssertTrue(rock.waitForExistence(timeout: 5))
        // Native glass menus can expose a hit point outside the visible row.
        // Target the row's center and verify selection before testing storage.
        rock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            preset.label.contains("Rock") || (preset.value as? String) == "Rock"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Applied to this track"].exists)
        capture("14-iphone-manual-equalizer")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        app.buttons["Settings"].tap()
        app.buttons["equalizer-settings"].tap()
        XCTAssertEqual(enabled.value as? String, "1")
        XCTAssertTrue(preset.waitForExistence(timeout: 5))
        XCTAssertTrue(preset.label.contains("Rock") || (preset.value as? String) == "Rock")
        capture("15-iphone-equalizer-restored")
    }

    func testNormalizationAudioProcessingAndPersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-normalization"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0.02)
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 15))
        app.buttons["Close player"].tap()
        app.buttons["Settings"].tap()
        let enabled = app.switches["loudness-enabled"]
        let speaker = app.switches["loudness-skip-speaker"]
        app.swipeUp()
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        XCTAssertEqual(enabled.value as? String, "1")
        XCTAssertEqual(speaker.value as? String, "1")
        speaker.switches.firstMatch.tap()
        // Readout is the measured gain from the actual decoded PCM callback.
        XCTAssertTrue(app.staticTexts["Applied -6.0 dB"].waitForExistence(timeout: 20), app.debugDescription)
        capture("27-iphone-normalization-applied")
        enabled.switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["loudness-status"].label == "Off")
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        app.buttons["Settings"].tap(); app.swipeUp()
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        XCTAssertEqual(enabled.value as? String, "0")
        XCTAssertEqual(speaker.value as? String, "0")
        capture("28-iphone-normalization-restored")
    }

    func testLiveSearchStreamingAndBackgroundPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Only the local library is isolated. Catalog and audio use the live network.
        app.launchArguments = ["--ui-screenshots", "--ui-live-network"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 15))
        app.buttons["Search"].tap()
        let search = app.textFields["Search music"]
        search.tap()
        search.typeText("The Weeknd Blinding Lights\n")
        app.buttons["Songs"].tap()
        let result = app.buttons["collection-track-0"]
        XCTAssertTrue(result.waitForExistence(timeout: 45))
        XCTAssertTrue(result.label.localizedCaseInsensitiveContains("Blinding Lights"), result.label)
        capture("16-iphone-live-search")
        result.tap()
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 45), app.debugDescription)
        func elapsed() -> Int {
            let time = player.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9]{2}")).firstMatch
            guard time.exists else { return -1 }
            let parts = time.label.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
        }
        let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in elapsed() >= 3 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [started], timeout: 60), .completed)
        let remaining = player.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "−[0-9]+:[0-9]{2}")).firstMatch
        XCTAssertTrue(remaining.exists)
        let parts = remaining.label.dropFirst().split(separator: ":").compactMap { Int($0) }
        XCTAssertEqual(parts.count, 2)
        let duration = elapsed() + parts[0] * 60 + parts[1]
        XCTAssertTrue((190...215).contains(duration), "Blinding Lights duration was \(duration) seconds; fragmented AAC must not double it")
        capture("17-iphone-live-playback")
        player.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.25)
        let sought = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in elapsed() > 20 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sought], timeout: 20), .completed)
        let beforeBackground = elapsed()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))
        XCTAssertGreaterThan(elapsed(), beforeBackground + 1)
        player.buttons["Pause"].tap()
        capture("18-iphone-live-seek-and-background")
    }

    func testSearchSuggestionsAndRecommendationQueue() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots", "--ui-search"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 15))
        app.buttons["Search"].tap()
        let field = app.textFields["Search music"]
        field.tap(); field.typeText("Radiohead")
        let firstTrack = app.buttons["collection-track-0"]
        let suggestion = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            firstTrack.exists && firstTrack.label.contains("Let Down")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [suggestion], timeout: 10), .completed)
        capture("51-live-search-suggestions")
        field.typeText("\n")
        let result = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            firstTrack.exists && firstTrack.label.contains("You And Whose Army?")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["Radiohead"].firstMatch.exists)
        capture("52-ranked-search-results")
        firstTrack.tap()
        app.buttons["Open now playing"].tap()
        XCTAssertTrue(app.buttons["Show queue"].waitForExistence(timeout: 5))
        app.buttons["Show queue"].tap()
        XCTAssertTrue(app.buttons["Remove Everything In Its Right Place from queue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Remove Cry from queue"].exists)
        XCTAssertFalse(app.buttons["Remove Thinking About You from queue"].exists)
        XCTAssertFalse(app.buttons["Clear"].exists)
        capture("53-search-song-mix")
    }

    func testRepeatedPlaylistSelectionAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        XCTAssertTrue(player.sliders["Volume"].waitForExistence(timeout: 5))
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0)
        app.buttons["Show queue"].tap()
        let removals = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove ' AND label ENDSWITH ' from queue'"))
        for _ in 0..<20 {
            if !removals.firstMatch.exists { break }
            removals.firstMatch.tap()
        }
        XCTAssertEqual(removals.count, 0)
        app.buttons["Close player"].tap()

        app.buttons["Library"].tap()
        app.buttons["More actions for First Light"].tap()
        app.buttons["Add to Queue"].tap()
        app.buttons["Open now playing"].tap()
        app.buttons["Show queue"].tap()
        XCTAssertTrue(app.buttons["Remove First Light from queue"].waitForExistence(timeout: 5))
        app.buttons["Save Playlist"].tap()
        let prompt = app.alerts["Save queue as a playlist"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.textFields["Playlist name"].typeText("Repeated song check")
        prompt.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Saved to your library"].waitForExistence(timeout: 5))
        capture("08-saved-duplicate-playlist")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 15))
        app.buttons["Library"].tap()
        app.buttons["Playlists"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Repeated song check")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let secondOccurrence = app.buttons["collection-track-1"]
        for _ in 0..<3 where !secondOccurrence.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(secondOccurrence.isHittable)
        secondOccurrence.tap()
        app.buttons["Open now playing"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 5))
        player.buttons["Pause"].tap()
        app.buttons["Show queue"].tap()
        XCTAssertTrue(app.staticTexts["All caught up. Add songs with Play Next or Add to Queue."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Remove First Light from queue"].exists)
        capture("09-second-occurrence-after-relaunch")
    }

    func testPlaybackBackgroundAndFavoritePersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-screenshots"]
        app.launchEnvironment["BITCHORD_UI_TEST_SESSION"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        let player = app.otherElements["now-playing"]
        XCTAssertTrue(player.sliders["Volume"].waitForExistence(timeout: 5))
        player.sliders["Volume"].adjust(toNormalizedSliderPosition: 0)
        player.buttons["Add to favorites"].tap()
        player.buttons["Play"].tap()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 10))

        func elapsed() -> Int {
            let text = player.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9]{2}")).firstMatch
            guard text.exists else { return -1 }
            let parts = text.label.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
        }
        let advancing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in elapsed() >= 2 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [advancing], timeout: 10), .completed)
        let beforeBackground = elapsed()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(elapsed(), beforeBackground + 1)
        player.buttons["Pause"].tap()
        player.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertGreaterThan(elapsed(), 10)
        player.buttons["Previous song"].tap()
        XCTAssertLessThan(elapsed(), 3)
        player.buttons["Next song"].tap()
        XCTAssertTrue(player.staticTexts["Weightless"].waitForExistence(timeout: 5))
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 5))
        player.buttons["Pause"].tap()
        // The hardware slider gesture is approximate; verify the actual clock
        // is inside the 10-second boundary before exercising Previous.
        player.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.15)
        let beforeRestartBoundary = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (3..<10).contains(elapsed()) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [beforeRestartBoundary], timeout: 5), .completed, "Seek landed at \(elapsed()) seconds")
        player.buttons["Previous song"].tap()
        XCTAssertTrue(player.staticTexts["First Light"].waitForExistence(timeout: 5))
        XCTAssertTrue(player.buttons["Pause"].waitForExistence(timeout: 5))
        player.buttons["Pause"].tap()
        player.buttons["Shuffle upcoming songs"].tap()
        XCTAssertTrue(player.buttons["Turn shuffle off"].exists)
        player.buttons["Repeat: off"].tap()
        XCTAssertTrue(player.buttons["Repeat: all"].exists)
        capture("06-playback-controls")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Open now playing"].waitForExistence(timeout: 15))
        app.buttons["Open now playing"].tap()
        XCTAssertTrue(player.buttons["Remove from favorites"].waitForExistence(timeout: 5))
        capture("07-favorite-after-relaunch")
    }
}
