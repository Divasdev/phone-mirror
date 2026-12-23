import AppKit
import SwiftUI
import Testing
@testable import PhoneMirror

private func app(_ name: String) -> PhoneApp { PhoneApp(name: name.uppercased(), package: "com.example.\(name)", builtIn: false) }
private let desk = CGRect(x: 0, y: 25, width: 1470, height: 880), side = CGRect(x: -1920, y: 0, width: 1920, height: 1055)

@Test func workspacesAreSavedAndCheckedWhenRead() throws {
    let suite = "workspace-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let work = Workspace(name: "Work", items: [.init(app: app("a"), shape: .tablet, place: WindowPlace(x: -1900, y: 60, height: 600)), .init(app: app("b"))])
    Workspace.save([work, Workspace(name: "Empty")], to: defaults)
    let back = Workspace.load(defaults)
    #expect(back.first == work && back.map(\.name) == ["Work", "Empty"] && back[1].items.isEmpty)
    // Names, packages, shapes and places; nothing else.
    let saved = try #require((defaults.array(forKey: Workspace.key) as? [[String: Any]])?.first)
    #expect(Set(saved.keys) == ["id", "name", "apps"])
    #expect(Set((saved["apps"] as? [[String: Any]])?.first?.keys.map { $0 } ?? []) == ["name", "package", "shape", "x", "y", "height"])

    defaults.set([["id": "1", "name": String(repeating: "n", count: 900), "apps": [
        ["package": "com.example.a", "x": 1, "y": 2, "height": 9_999_999], ["package": "com.example.a"], ["package": "a; reboot"], ["package": 7], [:],
        ["package": "com.example.c", "shape": "round", "x": Int.max, "y": 0, "height": 500]] as [Any]],
        ["id": "1", "name": "twice"], ["name": "no id"], ["id": "2", "apps": "nonsense"],
        ["id": "3", "apps": (0..<30).map { ["package": "com.example.app\($0)"] }]], forKey: Workspace.key)
    let odd = Workspace.load(defaults)
    #expect(odd.map(\.id) == ["1", "2"] || odd.map(\.id) == ["1", "2", "3"])
    #expect(odd[0].name.count == Workspace.longestName && odd.allSatisfy { $0.items.count <= Workspace.mostApps })
    #expect(odd[0].items.allSatisfy { $0.place == nil && $0.shape == .phone })
    defaults.set(12, forKey: Workspace.key)
    #expect(Workspace.load(defaults).isEmpty)
}

@MainActor
@Test func aWorkspaceHoldsAsMuchAsAPhoneCanShow() { #expect(Workspace.mostApps == AppState.maxPhoneWindows) }

@Test func windowsSideBySideFitAndDontOverlap() {
    for screen in [desk, side, CGRect(x: 100, y: 40, width: 900, height: 600)] {
        for count in 1...4 {
            for mask in 0..<(1 << count) {
                let shapes = (0..<count).map { mask >> $0 & 1 == 1 ? AppWindowShape.tablet : .phone }
                let places = WindowPlace.sideBySide(shapes, on: screen, titleBar: 32)
                let windows = zip(places, shapes).map { $0.window($1, titleBar: 32) }
                #expect(windows.count == count && Set(places.map(\.height)).count == 1)
                #expect(windows.allSatisfy { screen.insetBy(dx: -1, dy: -1).contains($0) })
                for (index, one) in windows.enumerated() { #expect(windows[(index + 1)...].allSatisfy { !$0.insetBy(dx: 1, dy: 1).intersects(one) }) }
                // Good places stay as they are when they are opened.
                #expect(zip(places, shapes).allSatisfy { $0.fitted($1, on: [screen], titleBar: 32) == $0 || $0.height < 200 })
            }
        }
    }
    #expect(WindowPlace.sideBySide([.phone, .phone], on: desk, titleBar: 32)[0].height == AppWindowShape.phone.windowHeight)
    #expect(WindowPlace.sideBySide([], on: desk, titleBar: 32).isEmpty && WindowPlace.sideBySide([.phone], on: .zero, titleBar: 32).isEmpty)
}

@MainActor
@Test func workspacesAreEditedRenamedDuplicatedAndDeleted() throws {
    let phone = try AppsPhone(apps: ["com.example.a"])
    let (state, clean) = try phone.app()
    defer { clean() }
    let spaces = state.mac.workspaces
    spaces.screens = { [desk, side] }
    let work = try #require(spaces.create("Work"))
    #expect(spaces.selected == work.id && spaces.isNew)

    // While nothing was arranged by hand, all windows make room for a new one.
    for name in ["a", "b", "c"] { spaces.add(app(name), to: work.id) }
    spaces.add(app("a"), to: work.id)
    #expect(spaces[work.id]?.items.map(\.app.name) == ["A", "B", "C"])
    #expect(spaces[work.id]?.items.compactMap(\.place) == WindowPlace.sideBySide([.phone, .phone, .phone], on: desk, titleBar: WindowPlace.titleBar))
    #expect(state.mac.keptApps(state) == ["com.example.a", "com.example.b", "com.example.c"])
    // Arranged by hand: the others stay where they are.
    let mine = WindowPlace(x: -1500, y: 200, height: 500)
    spaces.move("com.example.b", to: mine, in: work.id)
    spaces.add(app("d"), to: work.id)
    spaces.add(app("e"), to: work.id)
    #expect(spaces[work.id]?.items.count == 4 && spaces[work.id]?.items[1].place == mine)
    spaces.setShape(.tablet, of: "com.example.b", in: work.id)
    #expect(spaces[work.id]?.items[1].shape == .tablet && spaces[work.id]?.items[1].place == mine)
    spaces.remove("com.example.a", from: work.id)
    #expect(spaces[work.id]?.items.map(\.app.name) == ["B", "C", "D"] && spaces[work.id]?.items[0].place == mine)
    // Dropped outside of every display: back onto one.
    spaces.move("com.example.b", to: WindowPlace(x: 90_000, y: -5000, height: 700), in: work.id)
    let place = try #require(spaces[work.id]?.items[0].place)
    #expect(desk.contains(place.window(.tablet, titleBar: WindowPlace.titleBar)))
    spaces.arrange(work.id)

    // Names stay different, whatever is typed.
    spaces.duplicate(work.id)
    #expect(spaces.all.map(\.name) == ["Work", "Work 2"] && spaces.all[1].items == spaces.all[0].items && spaces.all[1].id != work.id)
    spaces.rename(spaces.all[1].id, "Work")
    #expect(spaces.all[1].name == "Work 2")
    spaces.rename(spaces.all[1].id, "  Fun\u{0} ")
    #expect(spaces.all[1].name == "Fun")
    spaces.rename(work.id, "")
    #expect(!spaces.all[0].name.isEmpty)
    #expect(Workspace.load(state.defaults) == spaces.all)

    spaces.delete(spaces.all[1].id, state)
    #expect(spaces.all.count == 1 && spaces.selected == work.id)
    for _ in 0..<40 { spaces.create() }
    #expect(spaces.all.count == Workspace.most && !spaces.hasRoom && Set(spaces.all.map(\.name)).count == Workspace.most)
    for workspace in spaces.all { spaces.delete(workspace.id, state) }
    #expect(spaces.selected == nil && Workspace.load(state.defaults).isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func aWorkspaceIsSavedFromTheOpenWindowsAndOpenedAgain() async throws {
    let phone = try AppsPhone(apps: ["com.example.a", "com.example.b"])
    let (state, clean) = try phone.app()
    defer { clean() }
    var said: [FriendlyError] = []
    state.presentError = { said.append($0) }
    state.mac.lookAfter = .seconds(60)
    let spaces = state.mac.workspaces, bar = WindowPlace.titleBar
    #expect(state.tool(.workspaces)?.choices.isEmpty == true && !spaces.canSaveOpen(state))

    #expect(await state.openWindowsNow([.init(app: app("a"), shape: .phone), .init(app: app("b"), shape: .tablet)], on: nil, called: nil) == nil)
    let places = [WindowPlace(x: 40, y: 100, height: 500), WindowPlace(x: 400, y: 120, height: 400)]
    spaces.frame = { _, window in window.shape == .phone ? places[0].window(.phone, titleBar: bar) : places[1].window(.tablet, titleBar: bar) }
    spaces.saveOpen(state)
    let saved = try #require(spaces.all.first)
    #expect(saved.name == "A & B" && saved.items.compactMap(\.place) == places && saved.items.map(\.shape) == [.phone, .tablet])
    #expect(spaces.isOpen(saved, state))
    // Moved afterwards, and taken over.
    spaces.frame = { _, window in window.shape == .phone ? WindowPlace(x: 90, y: 200, height: 600).window(.phone, titleBar: bar) : nil }
    spaces.usePlaces(saved.id, state)
    #expect(spaces.all[0].items.compactMap(\.place) == [WindowPlace(x: 90, y: 200, height: 600), places[1]])

    // Everything is open: nothing is opened twice.
    spaces.open(saved, state)
    #expect(await waitFor { !state.isBusy })
    #expect(phone.windows.count == 2)
    state.closeAllPhoneWindows()
    #expect(await waitFor { state.phoneWindows.isEmpty })
    #expect(phone.windows.count == 2) // and nothing comes back by itself

    // One click, each at its place.
    let names = state.tool(.workspaces)?.choices.map(\.title)
    #expect(names == ["A & B", "Edit Workspaces…"])
    state.tool(.workspaces)?.choices.first?.action()
    #expect(state.isBusy)
    #expect(await waitFor { state.phoneWindows.count == 2 && !state.isBusy })
    let fitted = spaces.all[0].items.map { $0.place!.fitted($0.shape, on: WindowPlace.screens, titleBar: bar) }
    #expect(phone.windows[2].contains("com.example.a") && phone.windows[3].contains("com.example.b"))
    #expect((0...1).allSatisfy { phone.windows[2 + $0].contains(fitted[$0].arguments.joined(separator: " ")) } && said.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func whatDoesntFitInAWorkspaceIsSaidAndOthersCanMakeRoom() async throws {
    let phone = try AppsPhone(apps: ["a", "b", "c", "d", "e"].map { "com.example.\($0)" })
    let (state, clean) = try phone.app()
    defer { clean() }
    var said: [FriendlyError] = []
    state.presentError = { said.append($0) }
    state.mac.lookAfter = .seconds(60)
    let spaces = state.mac.workspaces
    #expect(await state.openWindowsNow(["c", "d", "e"].map { .init(app: app($0), shape: .phone) }, on: nil, called: nil) == nil)
    let work = try #require(spaces.create("Work", items: ["a", "b", "gone"].map { .init(app: app($0)) }))
    spaces.open(work, state)
    #expect(await waitFor { !said.isEmpty })
    #expect(said[0].title == "2 apps didn’t open." && said[0].advice.contains("“GONE” isn’t on this phone.") && said[0].advice.contains("“B”"))
    #expect(state.phoneWindows.count == 4 && said[0].wayOut?.title == "Close the Other Windows")
    said[0].wayOut?.action()
    #expect(await waitFor { said.count == 2 })
    #expect(Set(state.phoneWindows.compactMap(\.app?.name)) == ["A", "B"])
    #expect(said[1].title == "One app didn’t open." && said[1].wayOut == nil)

    // An empty one, or without a phone: nothing breaks.
    #expect(await waitFor { !state.isBusy })
    spaces.open(try #require(spaces.create("Empty")), state)
    #expect(!state.isBusy)
    try phone.set("gone")
    spaces.open(work, state)
    #expect(await waitFor { said.count == 3 })
    #expect(said[2].title == FriendlyError.phoneNotFound().title)
}

@MainActor
@Test func severalProblemsAreSaidTogether() {
    let one = FriendlyError(title: "“A” doesn’t open in a window of its own.", advice: "x", details: "1", wayOut: ("Open in Mirror", {}))
    let two = FriendlyError(title: "Couldn’t show “B” in its own window.", advice: "y", details: "2")
    #expect(AppState.leftOut(missing: [], tooMany: [], failed: [one])?.wayOut?.title == "Open in Mirror")
    let both = AppState.leftOut(missing: ["C"], tooMany: [], failed: [one, two])
    #expect(both?.title == "3 apps didn’t open." && both?.details == "1\n\n2")
    #expect(both?.advice.contains(one.title) == true && both?.advice.contains(two.title) == true && both?.advice.contains("“C”") == true)
}

@MainActor
@Test(.timeLimit(.minutes(3))) func pictureOfTheMacWorkspaces() async throws {
    guard MacPictures.folder != nil else { return }
    let state = try MacPictures.state(), spaces = state.mac.workspaces, size = NSSize(width: 700, height: 520)
    spaces.screens = { [desk] }
    try await MacPictures.save(WorkspacesView(workspaces: spaces), state, as: "mac-workspaces-empty.png", size: size)
    let work = try #require(spaces.create("Work"))
    for index in [0, 7, 6] { spaces.add(MacPictures.apps[index], to: work.id) }
    spaces.setShape(.tablet, of: MacPictures.apps[7].package, in: work.id)
    let fun = try #require(spaces.create("Evenings on the sofa with friends", items: [3, 4].map { .init(app: MacPictures.apps[$0]) }))
    spaces.create("Travel")
    spaces.selected = work.id
    try await MacPictures.save(WorkspacesView(workspaces: spaces), state, as: "mac-workspaces.png", size: size)
    spaces.screens = { [desk, side] }
    spaces.move(MacPictures.apps[3].package, to: WindowPlace(x: -1700, y: 150, height: 760), in: fun.id)
    spaces.selected = fun.id
    try await MacPictures.save(WorkspacesView(workspaces: spaces), state, as: "mac-workspaces-2.png", size: size)
    spaces.selected = spaces.all[2].id
    try await MacPictures.save(WorkspacesView(workspaces: spaces), state, as: "mac-workspaces-3.png", size: size)
    try await MacPictures.save(WorkspacesRow(workspaces: spaces).padding(14).frame(width: 340).mirrorBackground(), state, as: "mac-workspaces-row.png")
    try await MacPictures.save(VStack { MacToolsSettings(mac: state.mac) }.toggleStyle(.switch).padding(20).frame(width: 520).mirrorBackground(), state, as: "mac-settings.png")
}
