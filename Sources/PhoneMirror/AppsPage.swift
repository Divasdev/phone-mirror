import SwiftUI

/// Pinned apps: up to five, shown in the panel for one-click opening. Only the names the person
/// pinned are saved, on this Mac.
extension AppState {
    static let maxFavorites = 5

    func isFavorite(_ app: PhoneApp) -> Bool { favorites.contains { $0.package == app.package } }

    func toggleFavorite(_ app: PhoneApp) {
        if isFavorite(app) {
            favorites.removeAll { $0.package == app.package }
        } else if favorites.count < Self.maxFavorites {
            favorites.append(app)
        }
    }

    static func loadFavorites(_ defaults: UserDefaults) -> [PhoneApp] {
        let saved = defaults.array(forKey: "favoriteApps") as? [[String: String]] ?? []
        return Array(saved.compactMap { entry -> PhoneApp? in
            guard let package = entry["package"], Validation.isSafePackageName(package) else { return nil }
            return PhoneApp(name: QuickShareInbound.cleanLabel(entry["name"] ?? "", fallback: package),
                            package: package, builtIn: false)
        }.prefix(maxFavorites))
    }

    func saveFavorites() {
        defaults.set(favorites.map { ["name": $0.name, "package": $0.package] }, forKey: "favoriteApps")
    }
}

/// A coloured tile with the app's first letter. (The real icons are inside the apps on the phone;
/// fetching them would mean copying every app to the Mac.)
struct AppTile: View {
    let app: PhoneApp
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(Self.palette[Self.colour(app.package)].gradient)
            .overlay {
                Text(app.name.first.map { String($0).uppercased() } ?? "?")
                    .font(.system(size: size * 0.5, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private static let palette: [Color] = [
        Color(red: 0.20, green: 0.48, blue: 0.86), Color(red: 0.16, green: 0.62, blue: 0.48),
        Color(red: 0.86, green: 0.42, blue: 0.24), Color(red: 0.53, green: 0.38, blue: 0.80),
        Color(red: 0.80, green: 0.30, blue: 0.46), Color(red: 0.15, green: 0.58, blue: 0.68),
        Color(red: 0.78, green: 0.56, blue: 0.14), Color(red: 0.38, green: 0.45, blue: 0.56),
    ]

    /// The same colour for the same app, every time (Swift's own hash changes with every launch).
    static func colour(_ package: String) -> Int {
        let hash = package.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Int((hash ^ (hash >> 13)) % 8)
    }
}

/// The pinned apps in the panel.
struct FavoritesRow: View {
    @EnvironmentObject private var state: AppState
    var showApps: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(state.favorites) { app in
                let open = state.phoneWindows.contains { $0.content == .app(app) }
                Button { state.launchApp(app) } label: {
                    label(app.name) {
                        AppTile(app: app, size: 34).overlay(alignment: .bottom) {
                            Circle().fill(.primary.opacity(0.7)).frame(width: 4, height: 4).offset(y: 7).opacity(open ? 1 : 0)
                        }
                    }
                }
                .help("Open \(app.name)").accessibilityLabel("Open \(app.name)")
                .contextMenu { Button("Unpin \(app.name)") { state.toggleFavorite(app) } }
            }
            if state.favorites.count < AppState.maxFavorites {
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
        .buttonStyle(PanelPress())
        .disabled(state.isBusy || !state.toolsFound)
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
                    Button { state.loadApps() } label: { Image(systemName: "arrow.clockwise") }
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
        let pinned = state.isFavorite(app)
        return HStack(spacing: 10) {
            Button { state.launchApp(app) } label: {
                HStack(spacing: 10) {
                    AppTile(app: app)
                    Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }.frame(height: 37).contentShape(Rectangle())
            }.buttonStyle(PanelPress(radius: 8, spread: 6)).disabled(state.isBusy)
            Button { state.toggleFavorite(app) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 12))
                    .foregroundStyle(pinned ? Color.blue : .secondary.opacity(0.7)).frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .disabled(!pinned && state.favorites.count >= AppState.maxFavorites)
            .help(pinned ? "Unpin" : "Pin to the panel (up to \(AppState.maxFavorites))")
            .accessibilityLabel(pinned ? "Unpin \(app.name)" : "Pin \(app.name)")
        }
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
