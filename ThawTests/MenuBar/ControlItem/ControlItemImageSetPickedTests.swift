//
//  ControlItemImageSetPickedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// MB-SEC-012: Rebrab's icon picked as an SF Symbol or an emoji, stored as the custom icon forms that already exist.
@MainActor
@Suite("Rebrab icon picked as a symbol or an emoji", .serialized, .scratchDefaults)
struct ControlItemImageSetPickedTests {
    @Test("Every symbol the picker offers exists, once each")
    func offeredSymbolsResolve() {
        let names = ControlItemImageSet.pickerSymbols
        #expect(Set(names).count == names.count)
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @Test("A symbol is a custom icon of that symbol, drawn as a template; a name macOS doesn't know is refused")
    func pickedSymbol() throws {
        let appState = AppState()
        let icon = try #require(ControlItemImageSet.pickedSymbol("  star.fill \n"))
        #expect(icon == ControlItemImageSet(name: .custom, image: .symbol("star.fill")))
        #expect(icon.hidden.nsImage(for: appState)?.isTemplate == true)
        #expect(!icon.isPickedImage, "the template switch doesn't apply to a symbol")
        #expect(ControlItemImageSet.pickedSymbol("not.a.real.symbol.name") == nil)
        #expect(ControlItemImageSet.pickedSymbol("   ") == nil)
    }

    @Test("An emoji is drawn into PNG data that reads back as a picked image", arguments: ["🔥", "a🦊b", "👩‍👩‍👧"])
    func pickedEmoji(text: String) throws {
        let icon = try #require(ControlItemImageSet.pickedEmoji(text))
        #expect(icon.name == .custom)
        #expect(icon.isPickedImage)
        guard case let .data(data) = icon.hidden else {
            Issue.record("an emoji is stored as image data")
            return
        }
        let image = try #require(NSImage(data: data))
        #expect(image.size.width > 17 && image.size.height > 17, "drawn large, to be brought down to the bar")
        let fitted = try #require(ControlItemImage.scaledToFitMenuBar(image))
        #expect(fitted.size.height <= ControlItemImage.maximumSize.height + 0.5)
    }

    @Test("Text with no emoji picks nothing")
    func noEmoji() {
        #expect(ControlItemImageSet.pickedEmoji("abc") == nil)
        #expect(ControlItemImageSet.pickedEmoji("") == nil)
        #expect(ControlItemImageSet.pickedEmoji("123") == nil, "digits are emoji only with a keycap")
    }

    @Test("A joined emoji is drawn whole, as one image of the whole sequence")
    func joinedEmojiWhole() throws {
        let family = try #require(ControlItemImageSet.pickedEmoji("👩‍👩‍👧"))
        let woman = try #require(ControlItemImageSet.pickedEmoji("👩"))
        #expect(family != woman)
    }

    @Test("Only a picked image counts for the template switch: not a symbol, not a built-in icon")
    func pickedImageKinds() {
        #expect(ControlItemImageSet(name: .custom, image: .data(Data([1]))).isPickedImage)
        #expect(!ControlItemImageSet(name: .custom, image: .symbol("star")).isPickedImage)
        #expect(!ControlItemImageSet.defaultThawIcon.isPickedImage)
        #expect(!ControlItemImageSet.userSelectableThawIcons.contains { $0.isPickedImage })
    }

    @Test("A picked symbol or emoji is kept as the last custom icon and survives a reload")
    func persists() throws {
        for icon in try [#require(ControlItemImageSet.pickedSymbol("bolt.fill")), #require(ControlItemImageSet.pickedEmoji("🦊"))] {
            let settings = GeneralSettings()
            settings.thawIcon = icon
            #expect(settings.takeThawIconPersistenceError() == nil)
            #expect(settings.lastCustomThawIcon == icon)
            let reloaded = GeneralSettings()
            reloaded.loadInitialState()
            #expect(reloaded.thawIcon == icon)
        }
    }
}
