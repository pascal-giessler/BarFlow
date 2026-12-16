import AppShell
import BartopStore
import Foundation
import Testing
@testable import SettingsWindow

@MainActor @Suite struct BartopsSettingsTests {
    @Test func editingInactiveRowPreservesActivationAndCopiesTheCurrentArrangement() async throws {
        let env = try await TestSettingsEnvironment()
        let model = BartopsSettingsModel(store: env.store, documents: env.files)
        let main = await env.store.snapshot.activeBartop
        try await model.edit(main.id, .icon("briefcase.fill"))
        try await model.add()
        let copy = await env.store.snapshot.activeBartop
        #expect(copy.id != main.id && copy.name == "New Bartop")
        #expect(copy.icon == "briefcase.fill")
        #expect(copy.menuBar == main.menuBar && copy.shelf == main.shelf && copy.hidden == main.hidden)
        try await model.edit(main.id, .name("  Work  "))
        try await model.edit(main.id, .icon("hammer.fill"))
        try await model.edit(main.id, .name(" \n"))
        let current = await env.store.snapshot
        #expect(current.activeBartop == copy)
        #expect(current.settings.bartops[0].name == "Work")
        #expect(current.settings.bartops[0].icon == "hammer.fill")
        #expect(current.settings.bartops[0].shelf == main.shelf)
    }

    @Test func dragUsesVisibleDropEdgeAndRenumbersTheFirstNineRows() async throws {
        let env = try await TestSettingsEnvironment()
        let model = BartopsSettingsModel(store: env.store, documents: env.files)
        for number in 2...10 { try await env.store.create(name: "Bartop \(number)") }
        let rows = await env.store.snapshot.settings.bartops
        try await model.move(IndexSet(integer: 0), to: 10, in: rows)
        var file = await env.store.snapshot.settings
        #expect(file.bartop(forShortcut: 1) == rows[1])
        #expect(file.bartop(forShortcut: 9) == rows[9])
        #expect(file.bartop(forShortcut: 10) == nil)
        #expect(file.bartops.last == rows[0])
        try await model.move(IndexSet(integer: 9), to: 2, in: file.bartops)
        file = await env.store.snapshot.settings
        #expect(file.bartop(forShortcut: 3) == rows[0])
    }

    @Test func deletionRequiresAChoiceAndTheStoreProtectsTheLastRow() async throws {
        let env = try await TestSettingsEnvironment()
        let model = BartopsSettingsModel(store: env.store, documents: env.files)
        let main = await env.store.snapshot.activeBartop
        model.requestDeletion(main, count: 1)
        #expect(model.pendingDeletion == nil)
        try await model.add()
        let new = await env.store.snapshot.activeBartop
        model.requestDeletion(new, count: 2)
        #expect(model.pendingDeletion == new)
        #expect(await env.store.snapshot.settings.bartops.count == 2)
        model.pendingDeletion = nil
        #expect(await env.store.snapshot.settings.bartops.count == 2)
        model.requestDeletion(new, count: 2)
        try await model.confirmDeletion(new.id)
        #expect(await env.store.snapshot.activeBartop == main)
        await #expect(throws: BartopStoreError.lastBartop) { try await model.confirmDeletion(main.id) }
    }
}
