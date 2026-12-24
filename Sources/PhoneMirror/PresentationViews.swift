import SwiftUI

/// Nearly solid: whatever the phone shows underneath, the words stay readable.
private struct PresentationSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.background(Color(nsColor: .windowBackgroundColor).opacity(opaque ? 1 : 0.97), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
    }
}

private extension View {
    func presentationSurface() -> some View { modifier(PresentationSurface()) }
}

/// The tools of a presentation: beside the phone when there is room, at the bottom otherwise.
struct PresentationControls: View {
    @ObservedObject var model: Presentation
    @ObservedObject var drawing: Annotations
    @ObservedObject var place: ControlsPlace

    private var isBeside: Bool { place.isBeside }

    var body: some View {
        let outer = isBeside ? AnyLayout(HStackLayout(alignment: .center, spacing: 8)) : AnyLayout(VStackLayout(alignment: .center, spacing: 8))
        outer {
            if drawing.tool != nil, drawing.tool != .eraser { strip { inks } }
            strip { tools }
        }
        .padding(4).fixedSize()
        .disabled(!model.controlsShown).accessibilityHidden(!model.controlsShown)
    }

    private func strip(@ViewBuilder _ content: () -> some View) -> some View {
        let layout = isBeside ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        return layout { content() }.padding(5).presentationSurface()
    }

    private var line: some View {
        Rectangle().fill(.primary.opacity(0.15)).frame(width: isBeside ? 20 : 1, height: isBeside ? 1 : 20).padding(isBeside ? .vertical : .horizontal, 4)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var tools: some View {
        key("Touch the phone (T)", "hand.point.up.left", isOn: drawing.tool == nil) { model.run(.touch) }
        ForEach(Annotations.Tool.allCases) { tool in
            key("\(tool.title) (\(tool.key.uppercased()))", tool.symbol, isOn: drawing.tool == tool) { model.run(.tool(tool)) }
        }
        key("Undo (Z)", "arrow.uturn.backward") { model.run(.undo) }.disabled(!drawing.canUndo)
        key("Clear the drawing (C)", "trash") { model.run(.clear) }.disabled(drawing.isEmpty)
        line
        key(model.isTyping ? "Stop typing on the phone (Escape)" : "Type on the phone (K)", "keyboard", isOn: model.isTyping) { model.run(.typing) }
            .disabled(model.phase != .live)
        key("Options (O)", "slider.horizontal.3", isOn: model.card == .options) { model.run(.options) }
        key("What others can see", "eye", isOn: model.card == .privacy) { model.card = model.card == .privacy ? nil : .privacy }
        key(model.isFullScreen ? "Leave full screen (F)" : "Fill the screen (F)",
            model.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { model.run(.fullScreen) }
        line
        key("End the presentation (Escape)", "xmark", tint: .red) { model.end() }
    }

    @ViewBuilder private var inks: some View {
        ForEach(Array(Annotations.Ink.allCases.enumerated()), id: \.element) { index, ink in
            Button { drawing.ink = ink } label: {
                Circle().fill(Color(nsColor: ink.color)).overlay(Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1))
                    .frame(width: 18, height: 18)
                    .padding(4).overlay(Circle().strokeBorder(.primary, lineWidth: drawing.ink == ink ? 2 : 0))
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(PanelPress(radius: 8)).help("\(ink.rawValue.capitalized) (\(index + 1))")
            .accessibilityLabel(ink.rawValue.capitalized).accessibilityAddTraits(drawing.ink == ink ? .isSelected : [])
        }
        line
        ForEach(Annotations.Width.allCases) { width in
            Button { drawing.width = width } label: {
                Circle().frame(width: 5 + CGFloat(width.rawValue) * 4, height: 5 + CGFloat(width.rawValue) * 4)
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(drawing.width == width ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PanelPress(radius: 8)).help("\(width.title) (\(["[", "\\", "]"][width.rawValue]))")
            .accessibilityLabel("\(width.title) line").accessibilityAddTraits(drawing.width == width ? .isSelected : [])
        }
    }

    private func key(_ title: String, _ symbol: String, isOn: Bool = false, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(isOn ? .white : tint)
                .frame(width: 32, height: 30)
                .background(isOn ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(PanelPress(radius: 8)).help(title).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// What stands in the middle: the state of the connection, or one of the cards.
struct PresentationCards: View {
    @ObservedObject var model: Presentation
    @ObservedObject var drawing: Annotations

    var body: some View {
        Group {
            switch model.card {
            case .privacy?: PrivacyCard(model: model)
            case .options?: OptionsCard(model: model)
            case .keys?:    KeysCard(model: model)
            case nil:       state
            }
        }
        .frame(width: 350)
        .fixedSize()
        .onChange(of: model.card) { _, _ in model.stage?.updateControls() }
        .onChange(of: model.phase) { _, _ in model.stage?.updateControls() }
    }

    @ViewBuilder private var state: some View {
        switch model.phase {
        case .off, .live: EmptyView()
        case .connecting:   waiting("Connecting to \(model.phoneName)…")
        case .reconnecting: waiting("Connection lost. Looking for your phone…")
        case .lost:
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 28)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("The connection was lost").font(.system(size: 15, weight: .semibold))
                Text("Check the cable or Wi-Fi, and unlock the phone.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("End") { model.end() }.buttonStyle(QuietButtonStyle())
                    Button("Try Again") { model.tryAgain() }.buttonStyle(QuietButtonStyle())
                }.padding(.top, 4)
            }
            .multilineTextAlignment(.center).padding(22).presentationSurface()
        }
    }

    private func waiting(_ words: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(words).lineLimit(2)
        }.padding(.horizontal, 18).padding(.vertical, 13).presentationSurface().accessibilityElement(children: .combine)
    }
}

private struct CardFrame<Content: View>: View {
    let title: String
    let model: Presentation
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.card = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(PanelPress(radius: 7)).help("Close (Escape)").accessibilityLabel("Close")
            }
            content
        }.padding(18).presentationSurface()
    }
}

private struct PrivacyCard: View {
    @ObservedObject var model: Presentation

    var body: some View {
        CardFrame(title: "What Others Can See", model: model) {
            point("iphone.gen3", "Everything on the phone’s screen",
                  "Also its notifications. Switch on Do Not Disturb on the phone for as long as you present, and off again afterwards. Phone Mirror doesn’t change it for you.")
            Button("Open the Phone’s Quick Settings") {
                model.openQuickSettings()
                model.card = nil
            }.buttonStyle(QuietButtonStyle()).disabled(model.phase != .live).padding(.leading, 30)
            point("bell.slash", "No alerts from Phone Mirror", "The phone’s notifications aren’t repeated on this Mac until you have finished.")
            point("moon", "Your Mac’s own notifications", "They do appear. Choose a Focus in Control Center to stop them.")
            point("lock", "Protected apps stay black", "Banking apps, for example. That is up to the app.")
        }
    }

    private func point(_ symbol: String, _ title: String, _ words: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(words).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }
}

private struct OptionsCard: View {
    @ObservedObject var model: Presentation

    var body: some View {
        CardFrame(title: "Options", model: model) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 9) {
                    Text("Background")
                    Spacer(minLength: 0)
                    ForEach(Presentation.backgrounds, id: \.name) { choice in
                        let isOn = Presentation.hex(choice.color) == Presentation.hex(model.background)
                        Button { model.background = choice.color } label: {
                            Circle().fill(Color(nsColor: choice.color)).overlay(Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1))
                                .frame(width: 18, height: 18).padding(3).overlay(Circle().strokeBorder(.primary, lineWidth: isOn ? 2 : 0)).contentShape(Circle())
                        }.buttonStyle(ControlPress()).help(choice.name).accessibilityLabel(choice.name).accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                Toggle("Frame around the phone", isOn: $model.showsFrame)
                Toggle("Show where I touch", isOn: $model.showsTouches)
                Toggle("Highlight the pointer", isOn: $model.highlightsPointer)
                Toggle("Hide the mirror window meanwhile", isOn: $model.hidesMirror)
                HStack {
                    Text("Show in").accessibilityHidden(true)
                    Spacer()
                    Picker("Show in", selection: Binding(get: { model.isFullScreen ? model.displayID : nil }, set: { model.fill($0) })) {
                        Text("A window").tag(UInt32?.none)
                        ForEach(model.displays, id: \.id) { Text($0.name).tag(UInt32?.some($0.id)) }
                    }.labelsHidden().fixedSize()
                }
                Button("Keyboard Shortcuts…") { model.card = .keys }.buttonStyle(QuietButtonStyle())
            }.toggleStyle(WideSwitch())
        }
    }
}

/// The words on the left, the switch on the right.
private struct WideSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

private struct KeysCard: View {
    let model: Presentation
    private static let keys: [(String, String)] = [
        ("T", "Touch the phone"), ("P", "Pen"), ("H", "Highlighter"), ("A", "Arrow"), ("E", "Eraser"), ("1 – 6", "Colours"), ("[  \\  ]", "Thin, medium, thick"),
        ("Z", "Undo"), ("C", "Clear"), ("K", "Type on the phone"), ("F", "Fill the screen"), ("O", "Options"), ("esc", "One step back, then end"),
    ]

    var body: some View {
        CardFrame(title: "Keyboard Shortcuts", model: model) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(Self.keys, id: \.0) { key, words in
                    GridRow {
                        Text(key).font(.system(size: 12, weight: .semibold, design: .rounded)).frame(minWidth: 46).padding(.vertical, 2)
                            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text(words)
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }
}
