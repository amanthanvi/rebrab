//
//  ShelfDropTargetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import NotchModuleTestSupport
@testable import NotchShelf
import Testing

@MainActor
@Suite("Files page drop target")
struct ShelfDropTargetTests {
    @Test("The notch uses the running shelf's bookmark path and refuses delivery after stop")
    func directDelivery() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let target = try #require(shelf.module.trayPage?.fileDropTarget)
        #expect(shelf.module.trayPage?.fileDropTarget === target)
        let original = try shelf.scratch.file("sample.txt")
        let drag = NotchTestDrag()
        try #require(drag.draggingPasteboard.writeObjects([original as NSURL]))
        #expect(target.accepts(drag))
        #expect(shelf.model.addTask == nil)
        #expect(target.perform(drag))
        await shelf.model.addTask?.value
        #expect(shelf.model.items.map(\.name) == ["sample.txt"])
        #expect(shelf.model.items.first?.isOwnedCopy == false)
        #expect(shelf.recorder.permissionRequests.isEmpty)
        shelf.module.stop()
        try shelf.module.start(context: shelf.recorder.context)
        #expect(shelf.module.trayPage?.fileDropTarget !== target)
        #expect(!target.accepts(drag))
        #expect(!target.perform(drag))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test("The Files page and AirDrop reject own drags, move-only offers and non-file URLs")
    func rejectsUnsupported() throws {
        let drag = NotchTestDrag()
        let handler = ShelfDropHandler()
        var files: [URL] = []
        handler.onFiles = { files = $0; return true }
        let view = ShelfDropTargetView(handler: handler)
        drag.draggingPasteboard.declareTypes([.fileURL], owner: nil)
        drag.draggingSource = view
        #expect(view.draggingEntered(drag).isEmpty)
        #expect(!view.performDragOperation(drag))
        drag.draggingSource = nil
        drag.draggingSourceOperationMask = .move
        #expect(view.draggingEntered(drag).isEmpty)
        #expect(!view.performDragOperation(drag))
        drag.draggingSourceOperationMask = .copy
        drag.draggingPasteboard.declareTypes([.URL], owner: nil)
        try #require(drag.draggingPasteboard.setString("https://example.org", forType: .URL))
        #expect(view.draggingEntered(drag).isEmpty)
        #expect(!view.performDragOperation(drag))
        drag.draggingPasteboard.declareTypes([.fileURL], owner: nil)
        try #require(drag.draggingPasteboard.setString("file://untrusted.invalid/tmp/file", forType: .fileURL))
        #expect(!view.performDragOperation(drag))
        #expect(files.isEmpty)
    }

    @Test("Promise types open Files while AirDrop waits for a file on disk")
    func promiseAdmission() throws {
        let drag = NotchTestDrag()
        let handler = ShelfDropHandler()
        let types = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        try #require(!types.isEmpty)
        drag.draggingPasteboard.declareTypes(types, owner: nil)
        #expect(handler.entered(drag) == .copy)
        handler.takesPromises = false
        #expect(handler.entered(drag).isEmpty)
        #expect(!handler.perform(drag))
    }
}
