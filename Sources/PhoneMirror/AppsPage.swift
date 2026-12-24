import SwiftUI

/// Pinned apps: up to ten, in the panel for one-click opening. Up to five stand in one row; more make a second one.
/// Only the names the person pinned are saved, on this Mac.
extension AppState {
    static let maxFavorites = 10

    func isFavorite(_ app: PhoneApp) -> Bool { favorites.contains { $0.package == app.package } }

    func toggleFavorite(_ app: PhoneApp) {
        if isFavorite(app) {
            favorites.removeAll { $0.package == app.package }
        } else if favorites.count < Self.maxFavorites {
            favorites.append(app)
        }
        mac.icons.tidy(self)
    }

    /// Puts a pinned app at another place in the row.
    func moveFavorite(_ package: String, to index: Int) {
        guard let from = favorites.firstIndex(where: { $0.package == package }) else { return }
        let to = min(max(index, 0), favorites.count - 1)
        guard to != from else { return }
        var list = favorites
        list.insert(list.remove(at: from), at: to)
        favorites = list
    }

    static func loadFavorites(_ defaults: UserDefaults) -> [PhoneApp] {
        let saved = defaults.array(forKey: "favoriteApps") as? [[String: String]] ?? []
        var seen = Set<String>()
        return Array(saved.compactMap { entry -> PhoneApp? in
            guard let package = entry["package"], Validation.isSafePackageName(package), seen.insert(package).inserted else { return nil }
            return PhoneApp(name: QuickShareInbound.cleanLabel(entry["name"] ?? "", fallback: package),
                            package: package, builtIn: false)
        }.prefix(maxFavorites))
    }

    func saveFavorites() {
        defaults.set(favorites.map { ["name": $0.name, "package": $0.package] }, forKey: "favoriteApps")
    }
}

/// Everything that can be done with one phone app, the same wherever it is shown.
struct AppMenu: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.leavePanel) private var leavePanel
    let app: PhoneApp

    var body: some View {
        let index = state.favorites.firstIndex { $0.package == app.package }
        Button("Open in Its Own Window") { state.openInWindow(app) }
        Button("Open in the Mirror") { state.openApp(app) }
        Divider()
        if let index {
            Button("Move Left") { state.moveFavorite(app.package, to: index - 1) }.disabled(index == 0)
            Button("Move Right") { state.moveFavorite(app.package, to: index + 1) }.disabled(index == state.favorites.count - 1)
            Button("Unpin \(app.name)") { state.toggleFavorite(app) }
        } else {
            Button("Pin to the Panel") { state.toggleFavorite(app) }.disabled(state.favorites.count >= AppState.maxFavorites)
        }
        Button("Add to Mac…") { state.mac.dock.add(app, state); leavePanel() }.disabled(state.mac.dock.adding != nil)
    }
}

/// The pinned apps in the panel. Drag one to move it; with the keyboard, Option and an arrow key do the same.
struct FavoritesRow: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var still
    @StateObject private var drag = Drag()
    /// On a very small screen there is one row, and the Apps page has the others.
    var rows = 2
    var showApps: () -> Void

    static let columns = 5
    private static let rowHeight: CGFloat = 63, gap: CGFloat = 2

    private final class Drag: ObservableObject {
        @Published var package: String?
        @Published var offset = CGSize.zero
        /// Where the app was picked up, and where in the row it is now.
        var start = 0, width: CGFloat = 60
        var endedAt = Date.distantPast
    }

    var body: some View {
        let apps = state.favorites.prefix(rows * Self.columns)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: Self.columns), spacing: Self.gap) {
            ForEach(apps) { app in tile(app) }
            // Never a second row just for the plus.
            if apps.count < AppState.maxFavorites, apps.count % Self.columns != 0 || apps.isEmpty {
                Button(action: showApps) {
                    label("Pin app") {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                            .overlay { Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary) }
                            .frame(width: 34, height: 34)
                    }
                }.help("Choose the apps you open most")
            }
        }
        .background { GeometryReader { space in Color.clear.onAppear { drag.width = space.size.width / CGFloat(Self.columns) } } }
        .buttonStyle(PanelPress())
        .disabled(state.isBusy || !state.toolsFound)
        .environment(\.isInPanel, true)
    }

    private func tile(_ app: PhoneApp) -> some View {
        let isOpen = state.openWindow(of: app.package) != nil, isDragged = drag.package == app.package
        return Button {
            guard Date().timeIntervalSince(drag.endedAt) > 0.3 else { return } // it was let go, not clicked
            state.launchApp(app)
        } label: {
            label(app.name) {
                AppTile(app: app, size: 34).overlay(alignment: .bottom) {
                    Circle().fill(.primary.opacity(0.7)).frame(width: 4, height: 4).offset(y: 7).opacity(isOpen ? 1 : 0)
                }
            }
        }
        .offset(isDragged ? drag.offset : .zero).scaleEffect(isDragged ? 1.08 : 1).zIndex(isDragged ? 1 : 0)
        .highPriorityGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in dragged(app, by: value.translation) }
            .onEnded { _ in letGo() })
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.contains(.option), let index = index(app) else { return .ignored }
            withAnimation(still ? nil : .snappy(duration: 0.2)) {
                state.moveFavorite(app.package, to: index + (press.key == .leftArrow ? -1 : 1))
            }
            return .handled
        }
        .help(isOpen ? "Bring \(app.name) to the front" : "Open \(app.name)")
        .accessibilityLabel(app.name).accessibilityValue(isOpen ? "Open" : "").accessibilityHint(isOpen ? "Brings its window to the front" : "Opens it on this Mac")
        .accessibilityAction(named: "Move left") { move(app, -1) }
        .accessibilityAction(named: "Move right") { move(app, 1) }
        .contextMenu { AppMenu(app: app) }
    }

    private func index(_ app: PhoneApp) -> Int? { state.favorites.firstIndex { $0.package == app.package } }
    private func move(_ app: PhoneApp, _ step: Int) {
        if let index = index(app) { state.moveFavorite(app.package, to: index + step) }
    }

    /// The app follows the pointer, and the others make room as soon as it is over their place.
    private func dragged(_ app: PhoneApp, by way: CGSize) {
        guard let now = index(app) else { return }
        if drag.package != app.package {
            drag.package = app.package
            drag.start = now
        }
        let target = Self.target(from: drag.start, by: way, width: drag.width, count: state.favorites.count)
        if target != now { withAnimation(still ? nil : .snappy(duration: 0.22)) { state.moveFavorite(app.package, to: target) } }
        // Its own place has moved, so what is left of the way is less.
        let home = Self.position(drag.start, width: drag.width), place = Self.position(target, width: drag.width)
        drag.offset = CGSize(width: way.width + home.x - place.x, height: way.height + home.y - place.y)
    }

    private func letGo() {
        drag.endedAt = Date()
        withAnimation(still ? nil : .snappy(duration: 0.22)) {
            drag.package = nil
            drag.offset = .zero
        }
    }

    static func position(_ index: Int, width: CGFloat) -> CGPoint {
        CGPoint(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * (rowHeight + gap))
    }

    /// The place in the row that an app is over after it was dragged this far.
    static func target(from index: Int, by way: CGSize, width: CGFloat, count: Int) -> Int {
        guard width > 0, count > 0 else { return index }
        let start = position(index, width: width)
        let column = min(max(Int(((start.x + way.width) / width).rounded()), 0), columns - 1)
        let row = min(max(Int(((start.y + way.height) / (rowHeight + gap)).rounded()), 0), (count - 1) / columns)
        return min(row * columns + column, count - 1)
    }

    private func label<Tile: View>(_ name: String, @ViewBuilder tile: () -> Tile) -> some View {
        VStack(spacing: 8) {
            tile()
            Text(name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity).padding(.horizontal, 2).padding(.vertical, 3).contentShape(Rectangle())
    }
}

/// The list of the phone's apps inside the panel: search, open, pin.
struct AppsPage: View {
    @EnvironmentObject private var state: AppState
    final class Search: ObservableObject { @Published var text = "" }
    @StateObject private var search = Search()
    var back: () -> Void

    private var apps: [PhoneApp] { Self.matching(search.text, in: state.appsForCurrentPhone ?? []) }

    static func matching(_ text: String, in apps: [PhoneApp]) -> [PhoneApp] {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return apps }
        return apps.filter { $0.name.localizedStandardContains(wanted) || $0.package.localizedCaseInsensitiveContains(wanted) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: back) {
                    Label("Phone apps", systemImage: "chevron.left").font(.headline).contentShape(Rectangle())
                }.keyboardShortcut(.cancelAction).accessibilityLabel("Back from Phone apps")
                Spacer()
                if state.isLoadingApps {
                    ProgressView().controlSize(.small)
                } else if state.appsForCurrentPhone != nil {
                    Button { state.loadApps() } label: { Image(systemName: "arrow.clockwise").frame(width: 26, height: 26) }
                        .help("Read the list again").accessibilityLabel("Refresh Apps")
                }
            }.frame(height: 26)

            Picker("Open apps in", selection: $state.appsInOwnWindow) {
                Text("Own window").tag(true)
                Text("In the mirror").tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)

            if state.appsForCurrentPhone != nil {
                TextField("Search apps", text: $search.text).textFieldStyle(.roundedBorder)
                list
            } else {
                empty
            }
            if state.favorites.isEmpty, state.appsForCurrentPhone != nil {
                Label("Click a pin to keep that app in the panel.", systemImage: "pin").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if state.appsInOwnWindow {
                    Picker("Window shape", selection: $state.appWindowShape) {
                        ForEach(AppWindowShape.allCases) { Text("\($0.title) shape").tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Spacer()
                if !state.phoneWindows.isEmpty {
                    Button("Close \(state.phoneWindows.count == 1 ? "Window" : "All \(state.phoneWindows.count) Windows")") {
                        state.closeAllPhoneWindows()
                    }.foregroundStyle(.blue)
                }
            }.font(.callout).frame(height: 24)
        }
        .environment(\.isInPanel, true)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(apps) { app in row(app) }
                if apps.isEmpty { Text("No app with that name.").foregroundStyle(.secondary).padding(.vertical, 24) }
            }.padding(.horizontal, 10).padding(.vertical, 4)
        }
        .frame(height: 262).mirrorGroup()
    }

    private func row(_ app: PhoneApp) -> some View {
        let pinned = state.isFavorite(app), isOpen = state.openWindow(of: app.package) != nil
        return HStack(spacing: 4) {
            Button { state.launchApp(app) } label: {
                HStack(spacing: 10) {
                    AppTile(app: app)
                    Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if isOpen { Circle().fill(.primary.opacity(0.6)).frame(width: 4, height: 4).accessibilityLabel("Open") }
                    Spacer(minLength: 0)
                }.frame(height: 37).contentShape(Rectangle())
            }.buttonStyle(PanelPress(radius: 8, spread: 6)).disabled(state.isBusy).help(app.name)
            Button { state.toggleFavorite(app) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 12))
                    .foregroundStyle(pinned ? Color.blue : .secondary.opacity(0.8)).frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .disabled(!pinned && state.favorites.count >= AppState.maxFavorites)
            .help(pinned ? "Unpin" : "Pin to the panel (up to \(AppState.maxFavorites))")
            .accessibilityLabel(pinned ? "Unpin \(app.name)" : "Pin \(app.name)")
            Menu { AppMenu(app: app) } label: {
                Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 22, height: 30).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .help("More for \(app.name)").accessibilityLabel("More for \(app.name)")
        }
        .contextMenu { AppMenu(app: app) }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.2x2").font(.system(size: 26)).foregroundStyle(.secondary)
            Text(state.isLoadingApps ? "Reading your phone’s apps…" : "Unlock your phone, then load its apps. This takes a few seconds.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !state.isLoadingApps { Button("Load Phone Apps") { state.loadApps() }.buttonStyle(.borderedProminent) }
        }
        .frame(maxWidth: .infinity).frame(height: 180).padding(.horizontal, 24).mirrorGroup()
    }
}
