//
//  ConcealedItemOpenMethodTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// Pins the order ConcealedItemOpenMethod.openAttempts(for:learned:showInMenuBar:) tries
/// the ways of opening a concealed item.
@MainActor
struct ConcealedItemOpenMethodTests {
    @Test("with nothing learned, a left click is the real click, and a learned press goes before it")
    func defaultLeftOrder() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: nil)
                == [[.revealAndClick], [.pressInPlace]]
        )
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .pressInPlace)
                == [[.pressInPlace], [.revealAndPress, .revealAndClick]]
        )
    }

    @Test("a learned reveal and press goes first, and the real click runs only when neither could be sent")
    func learnedRevealAndPressGoesFirst() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .revealAndPress)
                == [[.revealAndPress, .revealAndClick], [.pressInPlace]]
        )
    }

    @Test("a learned real click goes straight to it, skipping both presses' waits")
    func learnedRealClickSkipsPresses() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .revealAndClick)
                == [[.revealAndClick], [.pressInPlace]]
        )
    }

    @Test("an item learned as reveal in place, before the real click split off, isn't read as reveal and press")
    func oldRevealInPlaceIsNotRead() {
        #expect(ConcealedItemOpenMethod(rawValue: "revealInPlace") == nil)
    }

    @Test("a right click opens its menu in place first and never tries a press")
    func rightClickSkipsPress() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .right, learned: nil)
                == [[.showMenuInPlace], [.revealAndClick]]
        )
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .right, learned: .pressInPlace)
                == [[.showMenuInPlace], [.revealAndClick]]
        )
    }

    @Test("a right click's method is never tried first on a left click")
    func leftClickIgnoresLearnedShowMenu() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .showMenuInPlace)
                == [[.revealAndClick], [.pressInPlace]]
        )
    }

    @Test("showing items in the menu bar reveals first and keeps the press as a fallback")
    func showInMenuBarRevealsFirst() {
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: nil, showInMenuBar: true)
                == [[.revealAndClick], [.pressInPlace]]
        )
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .pressInPlace, showInMenuBar: true)
                == [[.revealAndPress, .revealAndClick], [.pressInPlace]]
        )
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .left, learned: .revealAndClick, showInMenuBar: true)
                == [[.revealAndClick], [.pressInPlace]]
        )
        #expect(
            ConcealedItemOpenMethod.openAttempts(for: .right, learned: nil, showInMenuBar: true)
                == [[.revealAndClick], [.showMenuInPlace]]
        )
    }

    @Test("an item opened from another display is clicked on that display's bar before any press")
    func anotherDisplayClicksFirst() {
        for learned in [nil] + ConcealedItemOpenMethod.allCases.map(Optional.some) {
            for showInMenuBar in [false, true] {
                #expect(
                    ConcealedItemOpenMethod.openAttempts(for: .left, learned: learned, showInMenuBar: showInMenuBar, onAnotherDisplay: true)
                        == [[.revealAndClick], [.pressInPlace]]
                )
                #expect(
                    ConcealedItemOpenMethod.openAttempts(for: .right, learned: learned, showInMenuBar: showInMenuBar, onAnotherDisplay: true)
                        == [[.revealAndClick], [.showMenuInPlace]]
                )
            }
        }
    }

    @Test("an item macOS has folded is opened in place only, whatever was learned, wherever it was opened from")
    func aFoldedItemIsOpenedInPlaceOnly() {
        for learned in [nil] + ConcealedItemOpenMethod.allCases.map(Optional.some) {
            for showInMenuBar in [false, true] {
                for onAnotherDisplay in [false, true] {
                    #expect(
                        ConcealedItemOpenMethod.openAttempts(for: .left, learned: learned, showInMenuBar: showInMenuBar, onAnotherDisplay: onAnotherDisplay, folded: true)
                            == [[.pressInPlace]]
                    )
                    #expect(
                        ConcealedItemOpenMethod.openAttempts(for: .right, learned: learned, showInMenuBar: showInMenuBar, onAnotherDisplay: onAnotherDisplay, folded: true)
                            == [[.showMenuInPlace]]
                    )
                }
            }
        }
    }
}
