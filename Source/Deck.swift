// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import SwiftUI

/// The controls under the preview: four scene tiles, the displays, recording, and how the picture looks.
/// Mint marks what is chosen now; red belongs to recording only.
struct Deck: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Box(L("סצנות", "Scenes")) { SceneTiles() }.frame(minWidth: 273, maxWidth: 350)
            Box(L("צגים", "Displays")) { DisplayList() }.frame(width: 150)
            RecordBox().frame(width: 154)
            Box(L("איך זה נראה", "Look")) { LookBox() }.frame(minWidth: 255, maxWidth: .infinity)
        }.frame(height: Self.inner + 48)
    }
    static let inner = 185.0
}

private struct Box<Content: View>: View {
    let title: String, content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.system(size: 13, weight: .semibold)).frame(height: 16); content.frame(height: Deck.inner, alignment: .top) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.edge))
    }
}

/// The surface of anything that can be chosen.
struct Chosen: ViewModifier {
    let on: Bool, radius: Double
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(on ? Ink.mintBack : Ink.raised, in: shape).overlay(shape.strokeBorder(on ? Ink.mint : Color.white.opacity(0.11), lineWidth: on ? 2 : 1)).contentShape(shape)
    }
}

// MARK: scenes

private struct SceneTiles: View {
    @ObservedObject var m = Model.shared
    @State private var naming: UUID?
    var body: some View {
        let slots = max(SceneModel.limit, (m.scenes.map(\.slot).max() ?? 0) + 1)     // more than four only if an older version saved more
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible(), spacing: 9)], spacing: 9) {
                ForEach(0..<slots, id: \.self) { n in
                    if let i = m.scenes.firstIndex(where: { $0.slot == n }) { SceneTile(i: i, scene: m.scenes[i], naming: $naming) } else { empty(n) }
                }
            }
        }.scrollIndicators(.never).scrollDisabled(slots <= SceneModel.limit)
    }
    private func empty(_ n: Int) -> some View {
        Button { m.addScene(slot: n) } label: {
            VStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 18, weight: .medium)); Text(L("סצנה חדשה", "New scene")).font(.system(size: 12)) }
                .foregroundStyle(Ink.soft).frame(maxWidth: .infinity, minHeight: SceneTile.height)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(m.scenes.count >= SceneModel.limit)
    }
}

private struct SceneTile: View {
    static let height = 88.0
    @ObservedObject var m = Model.shared
    let i: Int, scene: SceneModel
    @Binding var naming: UUID?
    @FocusState private var typing: Bool
    @State private var name = ""
    @AppStorage("open.scene") private var openScene = true
    var body: some View {
        let on = i == m.active
        VStack(spacing: 0) {
            Button { m.select(i) } label: { ScenePicture(scene: scene).frame(maxWidth: .infinity).frame(height: 60).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel(L("סצנה \(scene.slot + 1), \(scene.name)", "Scene \(scene.slot + 1), \(scene.name)")).accessibilityAddTraits(on ? .isSelected : [])
            HStack(spacing: 6) {
                Text("\(scene.slot + 1)").fontWeight(.bold).foregroundStyle(on ? Ink.mint : Ink.soft)
                if naming == scene.id {
                    TextField(L("שם", "Name"), text: $name).textFieldStyle(.plain).focused($typing).onSubmit(done).onExitCommand { naming = nil }
                        .onAppear { name = scene.name; typing = true }.onChange(of: typing) { if !typing { done() } }
                } else {
                    Text(scene.name).fontWeight(on ? .semibold : .regular).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle()).onTapGesture { m.select(i) }.help(scene.name)
                    Menu { actions } label: { Image(systemName: "ellipsis").foregroundStyle(Ink.soft).frame(width: 20, height: 22).contentShape(Rectangle()) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("אפשרויות לסצנה \(scene.name)", "Options for scene \(scene.name)"))
                }
            }.font(.system(size: 12)).padding(.horizontal, 8).frame(height: 28)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).modifier(Chosen(on: on, radius: 12)).contextMenu { actions }
    }
    private func done() {
        guard naming == scene.id else { return }
        naming = nil
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, m.scenes.indices.contains(i), m.scenes[i].id == scene.id { m.scenes[i].name = t }
    }
    @ViewBuilder private var actions: some View {
        Button(L("שינוי שם", "Rename")) { naming = scene.id }
        // Editing happens in the side panel, on the scene in use; during a recording that must not switch the picture.
        Button(L("עריכה", "Edit")) { if i != m.active { m.select(i) }; openScene = true }.disabled(m.recording && i != m.active)
        if let n = m.scenes.freeSlot { Button(L("שכפול", "Duplicate")) { m.addScene(slot: n, copy: i) } }
        Menu(L("העברה למקום", "Move to place")) { ForEach(0..<SceneModel.limit, id: \.self) { n in Button("\(n + 1)") { m.moveScene(i, to: n) }.disabled(n == scene.slot) } }
        Divider()
        Button(L("מחיקה", "Delete"), role: .destructive) { m.askDelete = i }.disabled(m.scenes.count == 1)
    }
}

/// A small drawing of what the scene shows, from its real settings.
struct ScenePicture: View {
    let scene: SceneModel
    var tiny = false
    var body: some View {
        ZStack {
            Ink.picture
            if scene.camera == .full { face(46) } else {
                switch scene.source {
                case .display: window
                case .image: Image(systemName: "photo").font(.system(size: 26)).foregroundStyle(Ink.screenLight)
                case .title: Text(scene.title.isEmpty ? L("כותרת", "Title") : scene.title).font(.system(size: tiny ? 13 : 10.5, weight: .bold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 10)
                }
                if scene.camera == .small {
                    face(22, circle: scene.cameraCircle).padding(5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing][min(3, max(0, scene.cameraCorner))])
                }
            }
        }.environment(\.layoutDirection, .leftToRight).accessibilityHidden(true)
    }
    private var window: some View {
        VStack(alignment: .leading, spacing: 5) {
            Rectangle().fill(Ink.screenLight).frame(height: 7)
            Capsule().fill(Ink.screenLight).frame(width: 36, height: 3).padding(.leading, 7)
            Capsule().fill(Ink.screenLight).frame(width: 25, height: 3).padding(.leading, 7)
            Spacer(minLength: 0)
        }.frame(width: tiny ? 54 : 66, height: 38).background(Ink.screen).clipShape(RoundedRectangle(cornerRadius: 4)).offset(y: tiny ? 4 : 0)
    }
    private func face(_ d: Double, circle: Bool = true) -> some View {
        let shape = circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 3))
        return shape.fill(Ink.mint).frame(width: d, height: d)
            .overlay { Image(systemName: "person.fill").resizable().scaledToFit().foregroundStyle(Ink.mintBack).frame(width: d * 0.62).offset(y: d * 0.1) }.clipShape(shape)
    }
}

// MARK: displays

private struct DisplayList: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        let few = m.displays.count <= 3
        ScrollView {
            VStack(spacing: 9) {
                ForEach(Array(m.displays.enumerated()), id: \.element.id) { i, d in
                    let on = d.id == m.pickedDisplay
                    Button { m.showDisplay(i) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "display").font(.system(size: 14))
                            Text(verbatim: "\(i + 1) \(d.short(among: m.displays))").fontWeight(on ? .semibold : .medium).lineLimit(1).minimumScaleFactor(0.75).environment(\.layoutDirection, .leftToRight)
                            Spacer(minLength: 0)
                        }.font(.system(size: 12.5)).foregroundStyle(on ? Ink.mintText : .white.opacity(0.85)).padding(.horizontal, 10)
                            .frame(height: (Deck.inner - 18) / 3).modifier(Chosen(on: on, radius: 12))
                    }.buttonStyle(.plain).help(d.name).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }.scrollIndicators(few ? .never : .automatic).scrollDisabled(few)
    }
}

// MARK: recording

private struct RecordBox: View {
    @ObservedObject var m = Model.shared
    @ObservedObject var keys = Shortcuts.shared
    var body: some View {
        let name = m.recording ? L("עצירה", "Stop") : m.counting > 0 ? L("ביטול", "Cancel") : L("הקלטה", "Record"), shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 9) {
            Button { m.toggleRecord() } label: {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 3)
                    if m.counting > 0 { Image(systemName: "xmark").font(.system(size: 22, weight: .bold)) }
                    else { RoundedRectangle(cornerRadius: m.recording ? 5 : 24).fill(Ink.record).frame(width: m.recording ? 24 : 48, height: m.recording ? 24 : 48) }
                }.frame(width: 62, height: 62).contentShape(Circle())
            }.buttonStyle(.plain).disabled(!m.live).opacity(m.live ? 1 : 0.4).accessibilityLabel(name).help("\(name), \(keys.label(.record))")
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(m.live ? .white : Ink.soft)
            Text(m.clockText).font(.system(size: 25, weight: .semibold).monospacedDigit()).foregroundStyle(m.recording ? .white : Ink.soft).environment(\.layoutDirection, .leftToRight)
            Button { m.togglePause() } label: { Label(m.paused ? L("המשך", "Resume") : L("השהיה", "Pause"), systemImage: m.paused ? "play.fill" : "pause.fill") }.buttonStyle(Pill()).disabled(!m.recording).help(keys.label(.pause))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.14, green: 0.07, blue: 0.12), in: shape).overlay(shape.strokeBorder(Ink.coral.opacity(m.recording ? 0.9 : 0.35), lineWidth: m.recording ? 2 : 1))
    }
}

// MARK: look

private struct LookBox: View {
    @ObservedObject var m = Model.shared
    @ObservedObject var keys = Shortcuts.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(m.cameraID.isEmpty ? L("מצלמה: לא נבחרה", "Camera: none chosen") : m.cameraPlace == .hidden ? L("מצלמה: לא מוצגת בסצנה הזאת", "Camera: not shown in this scene") : L("מצלמה", "Camera")).foregroundStyle(Ink.soft)
            Segment(items: [(L("כבויה", "Off"), nil, .off), (L("בפינה", "Corner"), nil, .corner), (L("מסך מלא", "Full screen"), nil, .full)], value: m.cameraPlace) { m.placeCamera($0) }
                .disabled(m.cameraID.isEmpty).help(L("כיבוי והדלקה \(keys.label(.cameraOnOff)), מסך מלא \(keys.label(.cameraFull))", "On or off \(keys.label(.cameraOnOff)), full screen \(keys.label(.cameraFull))"))
            Text(L("התאמת המסך", "Fit the screen")).foregroundStyle(Ink.soft).padding(.top, 9)
            FitPicker()
        }.font(.system(size: 12))
    }
}

struct FitPicker: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        Segment(items: [(L("עם פסים", "With bars"), "rectangle.arrowtriangle.2.inward", false), (L("ממלא", "Fill"), "rectangle.arrowtriangle.2.outward", true)], value: m.fill) { m.fill = $0 }
            .help(L("התאמה או מילוי \(Shortcuts.shared.label(.fill))", "Fit or fill \(Shortcuts.shared.label(.fill))"))
    }
}

struct Segment<T: Hashable>: View {
    let items: [(String, String?, T)], value: T, pick: (T) -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 3) {
            ForEach(items, id: \.2) { t, icon, v in
                let on = v == value, shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                Button { pick(v) } label: {
                    HStack(spacing: 5) { if let icon { Image(systemName: icon).font(.system(size: 11)) }; Text(t).lineLimit(1).fixedSize() }
                        .font(.system(size: 12.5, weight: on ? .semibold : .medium)).foregroundStyle(on ? Ink.mintText : .white.opacity(0.82)).frame(maxWidth: .infinity, minHeight: 42)
                        .background(on ? Ink.mintBack : .clear, in: shape).overlay(shape.strokeBorder(on ? Ink.mint : .clear, lineWidth: 1.5)).contentShape(shape)
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(3).background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.edge)).opacity(enabled ? 1 : 0.4)
    }
}
