import AppKit
import SwiftUI

/// Workspaces: a few phone apps that belong together, e.g. "Work", each in its own window at its own place, all
/// opened with one click.
///
/// Saved in the settings of this Mac: the names, which apps, and where their windows go. Nothing about the phone and
/// nothing from inside the apps. A workspace only opens when the person clicks it. After a lost connection the panel
/// offers the windows again (WindowPlaces.swift); it never opens them by itself.
struct Workspace: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let app: PhoneApp
        var shape = AppWindowShape.phone
        /// nil: in the middle of the screen, in the usual size.
        var place: WindowPlace?
        var id: String { app.package }
    }

    let id: String
    var name: String
    var items: [Item]

    /// As many as a phone can show at once (AppState.maxPhoneWindows).
    static let mostApps = 4, most = 20, longestName = 40
    static let key = "workspaces"

    init(id: String = UUID().uuidString, name: String, items: [Item] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    static func cleanName(_ name: String) -> String { QuickShareInbound.cleanLabel(name, fallback: "Workspace", limit: longestName) }

    static func load(_ defaults: UserDefaults) -> [Workspace] {
        var ids = Set<String>()
        return ((defaults.array(forKey: key) as? [[String: Any]]) ?? []).compactMap { entry -> Workspace? in
            guard let id = entry["id"] as? String, !id.isEmpty, id.count <= 64, ids.insert(id).inserted else { return nil }
            var packages = Set<String>()
            let items = ((entry["apps"] as? [[String: Any]]) ?? []).compactMap { saved -> Item? in
                guard let package = saved["package"] as? String, Validation.isSafePackageName(package), packages.insert(package).inserted else { return nil }
                let app = PhoneApp(name: QuickShareInbound.cleanLabel(saved["name"] as? String ?? "", fallback: package), package: package, builtIn: false)
                var place: WindowPlace?
                if let x = saved["x"] as? Int, let y = saved["y"] as? Int, let height = saved["height"] as? Int,
                   (-50_000...50_000).contains(x), (-50_000...50_000).contains(y), (100...10_000).contains(height) { place = WindowPlace(x: x, y: y, height: height) }
                return Item(app: app, shape: (saved["shape"] as? String).flatMap(AppWindowShape.init(rawValue:)) ?? .phone, place: place)
            }
            return Workspace(id: id, name: cleanName(entry["name"] as? String ?? ""), items: Array(items.prefix(mostApps)))
        }.prefix(most).map { $0 }
    }

    static func save(_ all: [Workspace], to defaults: UserDefaults) {
        defaults.set(all.map { workspace -> [String: Any] in
            ["id": workspace.id, "name": workspace.name, "apps": workspace.items.map { item -> [String: Any] in
                var entry: [String: Any] = ["name": item.app.name, "package": item.app.package, "shape": item.shape.rawValue]
                if let place = item.place { (entry["x"], entry["y"], entry["height"]) = (place.x, place.y, place.height) }
                return entry
            }]
        }, forKey: key)
    }
}

extension WindowPlace {
    /// Windows next to each other on one display, all of the same height, as big as they fit (and not bigger than
    /// usual): in one row, or in two when that gives them more room.
    static func sideBySide(_ shapes: [AppWindowShape], on screen: CGRect, titleBar: CGFloat) -> [WindowPlace] {
        guard !shapes.isEmpty, screen.width > 0, screen.height > 0 else { return [] }
        let gap: CGFloat = 12
        func layout(_ rows: [[AppWindowShape]]) -> (height: CGFloat, places: [WindowPlace]) {
            let high = (screen.height - gap * CGFloat(rows.count + 1)) / CGFloat(rows.count) - titleBar
            let wide = rows.map { (screen.width - gap * CGFloat($0.count + 1)) / $0.reduce(0) { $0 + $1.ratio } }.min() ?? high
            let height = max(min(high, wide, CGFloat(AppWindowShape.phone.windowHeight)), 100).rounded(.down)
            var places: [WindowPlace] = []
            for (index, row) in rows.enumerated() {
                let width = row.reduce(0) { $0 + height * $1.ratio } + gap * CGFloat(row.count - 1)
                var x = screen.midX - width / 2
                let y = screen.minY + gap + titleBar + CGFloat(index) * (height + titleBar + gap)
                for shape in row {
                    places.append(WindowPlace(x: Int(x.rounded(.down)), y: Int(y.rounded()), height: Int(height)))
                    x += height * shape.ratio + gap
                }
            }
            return (height, places)
        }
        let half = (shapes.count + 1) / 2
        let one = layout([shapes]), two = shapes.count > 1 ? layout([Array(shapes[..<half]), Array(shapes[half...])]) : one
        return (two.height > one.height ? two : one).places
    }
}

@MainActor
final class Workspaces: ObservableObject {
    @Published private(set) var all: [Workspace]
    /// The one shown in the window.
    @Published var selected: String?
    /// Its name should be typed next.
    @Published var isNew = false

    private let defaults: UserDefaults
    /// The panel shows the names.
    var onChange: () -> Void = {}
    var showsWindow = true
    var screens: () -> [CGRect] = { WindowPlace.screens }
    var frame: (AppState, PhoneWindow) -> CGRect? = { $0.frame(of: $1) }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        all = Workspace.load(defaults)
        showsWindow = defaults === UserDefaults.standard
        selected = all.first?.id
    }

    subscript(id: String?) -> Workspace? { all.first { $0.id == id } }
    var hasRoom: Bool { all.count < Workspace.most }

    // MARK: Changing them

    private func changed() {
        Workspace.save(all, to: defaults)
        onChange()
    }

    /// Two with the same name couldn't be told apart in a menu.
    func freeName(_ name: String, except id: String? = nil) -> String {
        let name = Workspace.cleanName(name), taken = Set(all.filter { $0.id != id }.map(\.name))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name.prefix(Workspace.longestName - 3)) \($0)" }.first { !taken.contains($0) } ?? name
    }

    @discardableResult
    func create(_ name: String = "Workspace", items: [Workspace.Item] = []) -> Workspace? {
        guard hasRoom else { return nil }
        let new = Workspace(name: freeName(name), items: Array(items.prefix(Workspace.mostApps)))
        all.append(new)
        (selected, isNew) = (new.id, true)
        changed()
        return new
    }

    func duplicate(_ id: String) {
        guard let original = self[id], hasRoom else { return }
        create(original.name, items: original.items)
    }

    func rename(_ id: String, _ name: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let new = freeName(name, except: id)
        guard new != all[index].name else { return }
        all[index].name = new
        changed()
    }

    func setItems(_ id: String, _ items: [Workspace.Item]) {
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].items != items else { return }
        all[index].items = Array(items.prefix(Workspace.mostApps))
        changed()
    }

    func add(_ app: PhoneApp, to id: String) {
        guard var items = self[id]?.items, items.count < Workspace.mostApps, !items.contains(where: { $0.app.package == app.package }) else { return }
        let before = arranged(items)
        items.append(.init(app: app))
        // Not arranged by hand yet: all of them make room. Otherwise only the new one gets a place.
        let after = arranged(items)
        if items.dropLast().elementsEqual(before) { items = after } else { items[items.count - 1] = after[after.count - 1] }
        setItems(id, items)
    }

    func remove(_ package: String, from id: String) {
        guard let items = self[id]?.items else { return }
        let left = items.filter { $0.app.package != package }
        setItems(id, items == arranged(items) ? arranged(left) : left)
    }

    func setShape(_ shape: AppWindowShape, of package: String, in id: String) {
        guard var items = self[id]?.items, let index = items.firstIndex(where: { $0.app.package == package }), items[index].shape != shape else { return }
        let wasArranged = items == arranged(items)
        items[index].shape = shape
        if wasArranged { items = arranged(items) }
        else if let place = items[index].place { items[index].place = place.fitted(shape, on: screens(), titleBar: WindowPlace.titleBar) }
        setItems(id, items)
    }

    func move(_ package: String, to place: WindowPlace, in id: String) {
        guard var items = self[id]?.items, let index = items.firstIndex(where: { $0.app.package == package }) else { return }
        items[index].place = place.fitted(items[index].shape, on: screens(), titleBar: WindowPlace.titleBar)
        setItems(id, items)
    }

    func arrange(_ id: String) {
        if let items = self[id]?.items { setItems(id, arranged(items)) }
    }

    /// The apps side by side on the main display.
    private func arranged(_ items: [Workspace.Item]) -> [Workspace.Item] {
        guard let screen = screens().first else { return items }
        let places = WindowPlace.sideBySide(items.map(\.shape), on: screen, titleBar: WindowPlace.titleBar)
        return zip(items, places).map { .init(app: $0.app, shape: $0.shape, place: $1) }
    }

    func delete(_ id: String, _ state: AppState) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all.remove(at: index)
        if selected == id { selected = all.isEmpty ? nil : all[min(index, all.count - 1)].id }
        changed()
        state.mac.icons.tidy(state)
    }

    // MARK: What is open now

    /// The app windows that are open, as they stand on the screen.
    func openItems(_ state: AppState) -> [Workspace.Item] {
        var seen = Set<String>()
        return state.phoneWindows.compactMap { window in
            guard let app = window.app, seen.insert(app.package).inserted else { return nil }
            return .init(app: app, shape: window.shape,
                         place: frame(state, window).map { WindowPlace(window: $0, shape: window.shape, titleBar: WindowPlace.titleBar) })
        }
    }

    func canSaveOpen(_ state: AppState) -> Bool { hasRoom && state.phoneWindows.contains { $0.app != nil } }

    /// "Save What Is Open Now".
    func saveOpen(_ state: AppState) {
        let items = openItems(state)
        guard !items.isEmpty, hasRoom else { return NSSound.beep() }
        create(items.count == 2 ? "\(items[0].app.name) & \(items[1].app.name)" : items.count == 1 ? items[0].app.name : "Workspace", items: items)
        state.mac.icons.tidy(state)
    }

    /// Takes over the places and shapes of the windows that are open and belong to this workspace.
    func usePlaces(_ id: String, _ state: AppState) {
        guard var items = self[id]?.items else { return }
        for open in openItems(state) {
            guard let index = items.firstIndex(where: { $0.id == open.id }), open.place != nil else { continue }
            items[index] = open
        }
        setItems(id, items)
    }

    func isOpen(_ workspace: Workspace, _ state: AppState) -> Bool {
        !workspace.items.isEmpty && workspace.items.allSatisfy { state.openWindow(of: $0.app.package, on: state.currentPhone?.serial) != nil }
    }

    // MARK: Opening

    func open(_ workspace: Workspace, _ state: AppState, closingOthers: Bool = false) {
        guard !workspace.items.isEmpty else {
            selected = workspace.id
            return show(state)
        }
        guard !state.isBusy else { return NSSound.beep() }
        let own = Set(workspace.items.map(\.app.package))
        func others() -> [PhoneWindow] { state.phoneWindows.filter { $0.app.map { !own.contains($0.package) } ?? false } }
        state.busyMessage = "Opening \(workspace.name)…"
        Task {
            if closingOthers {
                others().forEach { state.closePhoneWindow($0.id) }
                for _ in 0..<80 where !others().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            }
            var problem = await state.openWindowsNow(workspace.items.map { .init(app: $0.app, shape: $0.shape, place: $0.place) }, on: nil, called: workspace.name)
            // No room because of windows that don't belong to it: closing those is one click.
            if problem != nil, problem?.wayOut == nil, !others().isEmpty, state.phoneWindows.count >= AppState.maxPhoneWindows {
                problem?.wayOut = ("Close the Other Windows", { self.open(workspace, state, closingOthers: true) })
            }
            if let problem { state.show(problem) }
        }
    }

    /// For the button in the panel and in the toolbar.
    func choices(_ state: AppState) -> [Tool.Choice] {
        guard !all.isEmpty || canSaveOpen(state) else { return [] }
        var choices = all.map { workspace in Tool.Choice(workspace.name) { [weak self, weak state] in if let state { self?.open(workspace, state) } } }
        if canSaveOpen(state) {
            choices.append(.init("Save What Is Open Now…", newGroup: !all.isEmpty) { [weak self, weak state] in
                guard let self, let state else { return }
                self.saveOpen(state)
                self.show(state)
            })
        }
        choices.append(.init("Edit Workspaces…", newGroup: !canSaveOpen(state)) { [weak self, weak state] in if let state { self?.show(state) } })
        return choices
    }

    // MARK: The window

    private var window: NSWindow?

    func show(_ state: AppState) {
        guard showsWindow else { return }
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 520),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Workspaces"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: WorkspacesView(workspaces: self).environmentObject(state))
            window.setContentSize(NSSize(width: 700, height: 520))
            window.contentMinSize = NSSize(width: 620, height: 440)
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Views

/// The saved workspaces as a row of buttons, for the panel. Empty when there are none.
struct WorkspacesRow: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var workspaces: Workspaces
    /// Called after a click, e.g. to put the panel away.
    var opened: () -> Void = {}

    var body: some View {
        if !workspaces.all.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(workspaces.all) { workspace in
                        Button {
                            workspaces.open(workspace, state)
                            opened()
                        } label: {
                            HStack(spacing: 6) {
                                AppStack(items: workspace.items, size: 17)
                                Text(workspace.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).frame(maxWidth: 130).fixedSize()
                            }
                            .padding(.horizontal, 9).frame(height: 28)
                            .background(.primary.opacity(0.09), in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(PanelPress(radius: 14))
                        .help("Open \(workspace.items.map(\.app.name).formatted())")
                        .accessibilityLabel("Open workspace \(workspace.name)").accessibilityValue(workspaces.isOpen(workspace, state) ? "Open" : "")
                        .contextMenu {
                            Button("Edit…") {
                                workspaces.selected = workspace.id
                                workspaces.show(state)
                                opened()
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never).disabled(state.isBusy || !state.toolsFound).environment(\.isInPanel, true)
        }
    }
}

/// The icons of a few apps, overlapping a little.
private struct AppStack: View {
    let items: [Workspace.Item]
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(items) { AppTile(app: $0.app, size: size) }
            if items.isEmpty { Image(systemName: "square.dashed").font(.system(size: size * 0.8)).foregroundStyle(.secondary) }
        }.accessibilityHidden(true)
    }
}

/// The window: all workspaces on the left, the chosen one on the right.
struct WorkspacesView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var workspaces: Workspaces
    final class Question: ObservableObject { @Published var deleting: Workspace? }
    @StateObject private var question = Question()

    var body: some View {
        Group {
            if workspaces.all.isEmpty { empty } else {
                HStack(spacing: 0) {
                    list.frame(width: 200)
                    Divider()
                    if let workspace = workspaces[workspaces.selected] {
                        WorkspaceEditor(workspaces: workspaces, workspace: workspace) { question.deleting = workspace }.id(workspace.id)
                    } else {
                        Text("Choose a workspace.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity).mirrorBackground()
        .alert("Delete “\(question.deleting?.name ?? "")”?",
               isPresented: Binding(get: { question.deleting != nil }, set: { if !$0 { question.deleting = nil } }), presenting: question.deleting) { workspace in
            Button("Delete", role: .destructive) { workspaces.delete(workspace.id, state) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This removes the saved arrangement. The apps on your phone stay, and open windows stay open.") }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(workspaces.all) { workspace in
                        let isSelected = workspace.id == workspaces.selected
                        Button {
                            workspaces.isNew = false
                            workspaces.selected = workspace.id
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(workspace.name).font(.system(size: 13, weight: .medium)).lineLimit(1).help(workspace.name)
                                AppStack(items: workspace.items)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
                            .background(.blue.opacity(isSelected ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PanelPress(radius: 9)).accessibilityLabel(workspace.name).accessibilityAddTraits(isSelected ? .isSelected : [])
                        .contextMenu {
                            Button("Open") { workspaces.open(workspace, state) }.disabled(workspace.items.isEmpty)
                            Button("Duplicate") { workspaces.duplicate(workspace.id) }.disabled(!workspaces.hasRoom)
                            Divider()
                            Button("Delete…") { question.deleting = workspace }
                        }
                    }
                }.padding(10)
            }
            Menu {
                Button("From the Open Windows") { workspaces.saveOpen(state) }.disabled(!workspaces.canSaveOpen(state))
                Button("Empty Workspace") { workspaces.create() }
            } label: { Label("New", systemImage: "plus") }
                .menuStyle(.button).fixedSize().disabled(!workspaces.hasRoom).padding([.leading, .bottom], 12)
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.3.group").font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Open apps that belong together").font(.title3.weight(.semibold))
            Text("A workspace remembers a few phone apps and where their windows stand. Open some apps, put their windows where you like them, and save that. One click brings them all back.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 400)
            HStack {
                Button("New Workspace") { workspaces.create() }
                Button("Save What Is Open Now") { workspaces.saveOpen(state) }.disabled(!workspaces.canSaveOpen(state))
                    .help(workspaces.canSaveOpen(state) ? "" : "Open an app in its own window first")
            }.padding(.top, 6)
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WorkspaceEditor: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var workspaces: Workspaces
    let workspace: Workspace
    let delete: () -> Void
    final class Draft: ObservableObject {
        @Published var name = ""
        @Published var isAdding = false
    }
    @StateObject private var draft = Draft()
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder).font(.title3).focused($isNaming).onSubmit(rename)
                Menu {
                    Button("Duplicate") { workspaces.duplicate(workspace.id) }.disabled(!workspaces.hasRoom)
                    Button("Delete…", action: delete)
                } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(PanelPress(radius: 6)).menuIndicator(.hidden).fixedSize().help("Duplicate or delete").accessibilityLabel("More")
            }
            WorkspaceMap(workspaces: workspaces, workspace: workspace)
            if workspace.items.isEmpty {
                Text("Add the apps that belong in here. Up to \(Workspace.mostApps), because a phone can’t show more at once.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(workspace.items) { row($0) } }.padding(.horizontal, 12).padding(.vertical, 3)
                }.mirrorGroup()
            }
            HStack {
                Button("Add an App…") { draft.isAdding = true }
                    .disabled(workspace.items.count >= Workspace.mostApps || state.currentPhone == nil)
                    .help(workspace.items.count >= Workspace.mostApps ? "A phone can show \(Workspace.mostApps) windows at once"
                          : state.currentPhone == nil ? "Connect your phone first" : "Add one of your phone’s apps")
                    .popover(isPresented: $draft.isAdding, arrowEdge: .top) {
                        AppChooser(title: "Add to “\(workspace.name)”", chosen: Set(workspace.items.map(\.id))) { app in
                            workspaces.add(app, to: workspace.id)
                            if workspaces[workspace.id]?.items.count == Workspace.mostApps { draft.isAdding = false }
                        }.environmentObject(state)
                    }
                Menu("Arrange") {
                    Button("Side by Side") { workspaces.arrange(workspace.id) }
                    Button("Like the Open Windows") { workspaces.usePlaces(workspace.id, state) }
                        .disabled(!workspace.items.contains { state.openWindow(of: $0.app.package) != nil })
                }.fixedSize().disabled(workspace.items.isEmpty)
                Spacer()
                Button("Open") {
                    rename()
                    if let now = workspaces[workspace.id] { workspaces.open(now, state) }
                }
                .buttonStyle(.borderedProminent).disabled(workspace.items.isEmpty || state.isBusy || state.currentPhone == nil)
                .help(state.currentPhone == nil ? "Connect your phone first" : "Open all these apps")
            }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            draft.name = workspace.name
            if workspaces.isNew { isNaming = true }
            workspaces.isNew = false
        }
        .onChange(of: isNaming) { if !isNaming { rename() } }
        .onDisappear(perform: rename)
    }

    private func rename() {
        guard !draft.name.isEmpty, draft.name != workspace.name else { return }
        workspaces.rename(workspace.id, draft.name)
        if let name = workspaces[workspace.id]?.name { draft.name = name }
    }

    private func row(_ item: Workspace.Item) -> some View {
        HStack(spacing: 10) {
            AppTile(app: item.app, size: 28)
            Text(item.app.name).font(.system(size: 13, weight: .medium)).lineLimit(1).help(item.app.name)
            Spacer(minLength: 8)
            Picker("Shape of \(item.app.name)", selection: Binding(get: { item.shape }, set: { workspaces.setShape($0, of: item.id, in: workspace.id) })) {
                ForEach(AppWindowShape.allCases) { Text("\($0.title) shape").tag($0) }
            }.labelsHidden().fixedSize()
            Button { workspaces.remove(item.id, from: workspace.id) } label: {
                Image(systemName: "minus.circle").foregroundStyle(.secondary).frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(PanelPress(radius: 6)).help("Take it out of this workspace").accessibilityLabel("Remove \(item.app.name)")
        }.frame(height: 42)
    }
}

/// The Mac's displays, small, with the windows where they will open. A window can be dragged to another place.
private struct WorkspaceMap: View {
    @ObservedObject var workspaces: Workspaces
    let workspace: Workspace
    final class Drag: ObservableObject { @Published var item: String?; @Published var way = CGSize.zero }
    @StateObject private var drag = Drag()

    var body: some View {
        GeometryReader { space in
            let screens = workspaces.screens(), titleBar = WindowPlace.titleBar
            let all = screens.dropFirst().reduce(screens.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)) { $0.union($1) }
            let scale = min(space.size.width / all.width, space.size.height / all.height)
            let left = (space.size.width - all.width * scale) / 2, top = (space.size.height - all.height * scale) / 2
            let onMap = { (box: CGRect) in
                CGRect(x: (box.minX - all.minX) * scale + left, y: (box.minY - all.minY) * scale + top, width: box.width * scale, height: box.height * scale)
            }
            ZStack(alignment: .topLeading) {
                ForEach(Array(screens.enumerated()), id: \.offset) { _, screen in
                    let box = onMap(screen)
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.06))
                        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.primary.opacity(0.18), lineWidth: 1) }
                        .frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
                }
                ForEach(workspace.items) { item in
                    let place = (item.place ?? middle(item.shape, screens.first)).fitted(item.shape, on: screens, titleBar: titleBar)
                    window(item, onMap(place.window(item.shape, titleBar: titleBar)))
                        .offset(drag.item == item.id ? drag.way : .zero)
                        .gesture(DragGesture(minimumDistance: 2)
                            .onChanged { (drag.item, drag.way) = (item.id, $0.translation) }
                            .onEnded { value in
                                (drag.item, drag.way) = (nil, .zero)
                                workspaces.move(item.id, to: WindowPlace(x: place.x + Int(value.translation.width / scale), y: place.y + Int(value.translation.height / scale),
                                                                         height: place.height), in: workspace.id)
                            })
                }
            }
        }
        .frame(height: 150)
        .accessibilityElement().accessibilityLabel("Where the windows open. Use the Arrange menu to change it.")
    }

    private func middle(_ shape: AppWindowShape, _ screen: CGRect?) -> WindowPlace {
        let screen = screen ?? .zero, height = CGFloat(shape.windowHeight)
        return WindowPlace(x: Int(screen.midX - height * shape.ratio / 2), y: Int(screen.midY - height / 2), height: Int(height))
    }

    private func window(_ item: Workspace.Item, _ box: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape.fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .overlay { shape.strokeBorder(.blue.opacity(0.7), lineWidth: 1) }
            .overlay { AppTile(app: item.app, size: min(24, box.width * 0.6, box.height * 0.6)) }
            .frame(width: box.width, height: box.height).contentShape(Rectangle())
            .offset(x: box.minX, y: box.minY).help("\(item.app.name): drag it where its window should open")
    }
}
