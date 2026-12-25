// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import SwiftUI

/// The small floating bar: record, pause, scenes and displays. It floats over every app and, like all our windows, is left out of the recording.
@MainActor final class Compact: NSObject {
    static let shared = Compact()
    private var panel: NSPanel?
    private var hidden: [NSWindow] = []      // came down with the full window, such as the captions
    var main: NSWindow? { NSApp.windows.first { $0.title == "Studio Recorder" && !($0 is NSPanel) } }
    var shown: Bool { panel?.isVisible ?? false }

    func enter() {
        let p = panel ?? make(); panel = p; p.title = L("סרגל הקלטה", "Recording bar")
        place(p.contentView?.fittingSize ?? p.frame.size)
        hidden = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain && $0 != main }
        p.orderFrontRegardless(); (hidden + [main].compactMap { $0 }).forEach { $0.orderOut(nil) }
    }
    /// Back to the full window. A recording goes on as it is.
    func leave() {
        guard shown else { return }
        panel?.orderOut(nil); NSApp.activate(); hidden.forEach { $0.orderFront(nil) }; hidden = []; main?.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .init(x: 0, y: 0, width: 600, height: 70), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.becomesKeyOnlyIfNeeded = true; p.allowsToolTipsWhenApplicationIsInactive = true
        let h = FirstClick(rootView: AnyView(CompactBar())); h.sizingOptions = [.intrinsicContentSize]; p.contentView = h
        let c = NotificationCenter.default
        c.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: p)
        c.addObserver(self, selector: #selector(screens), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // The full window can also come back through the Window menu.
        c.addObserver(self, selector: #selector(mainBack), name: NSWindow.didBecomeMainNotification, object: main)
        return p
    }
    @objc private func mainBack() { if shown { panel?.orderOut(nil) } }
    @objc private func screens() { if shown, let p = panel { place(p.frame.size) } }
    @objc private func moved() {
        guard shown, !placing, let f = panel?.frame else { return }
        UserDefaults.standard.set([f.midX, f.minY], forKey: "compactPlace")
    }

    private var placing = false
    /// The middle of the bar's lower edge stays where the user put it, also when the bar gets wider; it never leaves the screens.
    func place(_ size: CGSize) {
        guard let p = panel, size.width > 10 else { return }
        let saved = UserDefaults.standard.array(forKey: "compactPlace") as? [Double]
        let at = saved.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        let screen = at.flatMap { a in NSScreen.screens.first { $0.frame.contains(CGPoint(x: a.x, y: a.y + 5)) } } ?? main?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        placing = true; p.setFrame(Self.fit(at, size, screen.visibleFrame), display: true); placing = false
        p.invalidateShadow()
    }
    nonisolated static func fit(_ at: CGPoint?, _ size: CGSize, _ v: CGRect) -> CGRect {
        let a = at ?? CGPoint(x: v.midX, y: v.minY + 24)
        return CGRect(x: max(v.minX, min(a.x - size.width / 2, v.maxX - size.width)), y: max(v.minY, min(a.y, v.maxY - size.height)), width: size.width, height: size.height)
    }
}

/// The bar is used while another app is in front, so the first click already counts.
private final class FirstClick: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct CompactBar: View {
    @ObservedObject var m = Model.shared
    @ObservedObject var keys = Shortcuts.shared
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                record
                Text(m.counting > 0 ? "\(m.counting)" : m.clockText).font(.system(size: 19, weight: .semibold).monospacedDigit())
                    .foregroundStyle(m.paused ? Color(red: 1, green: 0.82, blue: 0.48) : m.recording || m.counting > 0 ? .white : Ink.soft)
                    .frame(width: 88).environment(\.layoutDirection, .leftToRight)
                Button { m.togglePause() } label: { Image(systemName: m.paused ? "play.fill" : "pause.fill").font(.system(size: 14)).foregroundStyle(m.paused ? Ink.mintText : .white).frame(width: 36, height: 36).modifier(Chosen(on: m.paused, radius: 11)) }
                    .buttonStyle(.plain).disabled(!m.recording).opacity(m.recording ? 1 : 0.35)
                    .accessibilityLabel(m.paused ? L("המשך", "Resume") : L("השהיה", "Pause")).help(L("\(m.paused ? "המשך" : "השהיה"), \(keys.label(.pause))", "\(m.paused ? "Resume" : "Pause"), \(keys.label(.pause))"))
                line
                HStack(spacing: 7) { ForEach(Array(m.scenes.enumerated()), id: \.element.id) { i, s in tile(i, s) } }
                if m.displays.count > 1 {
                    line
                    HStack(spacing: 6) { ForEach(Array(m.displays.enumerated()), id: \.element.id) { i, d in display(i, d) } }
                }
                line
                Button { Compact.shared.leave() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).frame(width: 36, height: 36).modifier(Chosen(on: false, radius: 11)) }
                    .buttonStyle(.plain).accessibilityLabel(L("תצוגה מלאה", "Full view")).help(L("תצוגה מלאה", "Full view"))
            }.frame(height: 64)
            if !m.message.isEmpty {
                HStack(alignment: .top) {
                    Text(m.message).foregroundStyle(Ink.coral).lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(width: 480, alignment: .leading)
                    Button { m.message = "" } label: { Image(systemName: "xmark").foregroundStyle(Ink.soft).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L("סגירת ההודעה", "Close message"))
                }.font(.system(size: 12.5)).padding(.bottom, 11)
            }
        }
        .padding(.horizontal, 13).background(Ink.card, in: shape)
        .overlay(shape.strokeBorder(m.recording && !m.paused ? Ink.coral.opacity(0.9) : Color.white.opacity(0.16), lineWidth: m.recording && !m.paused ? 1.5 : 1))
        .foregroundStyle(.white).fixedSize().id(m.lang).environment(\.layoutDirection, Lang.now.direction).environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { s in Compact.shared.place(s) }
    }
    private var line: some View { Rectangle().fill(Color.white.opacity(0.13)).frame(width: 1, height: 34) }

    private var record: some View {
        let name = m.recording ? L("עצירה", "Stop") : m.counting > 0 || m.wantRecord ? L("ביטול", "Cancel") : L("הקלטה", "Record")
        return Button { m.recordNow() } label: {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 2.5)
                if m.wantRecord { ProgressView().controlSize(.small) }
                else if m.counting > 0 { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)) }
                else { RoundedRectangle(cornerRadius: m.recording ? 4 : 16).fill(Ink.record).frame(width: m.recording ? 16 : 31, height: m.recording ? 16 : 31) }
            }.frame(width: 42, height: 42).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(name).help("\(name), \(keys.label(.record))")
    }
    private func tile(_ i: Int, _ s: SceneModel) -> some View {
        let on = i == m.active
        return Button { m.select(i) } label: {
            ScenePicture(scene: s, tiny: true).frame(width: 88, height: 64).scaleEffect(0.6875).frame(width: 60, height: 44)
                .overlay(alignment: .topLeading) { Text("\(s.slot + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(on ? Ink.mint : .white.opacity(0.85)).padding(.horizontal, 5).padding(.vertical, 2).background(Ink.picture, in: UnevenRoundedRectangle(bottomTrailingRadius: 6)) }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)).modifier(Chosen(on: on, radius: 9))
        }.buttonStyle(.plain).help(s.name).accessibilityLabel(L("סצנה \(s.slot + 1), \(s.name)", "Scene \(s.slot + 1), \(s.name)")).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func display(_ i: Int, _ d: DisplayInfo) -> some View {
        let on = d.id == m.pickedDisplay
        return Button { m.showDisplay(i) } label: {
            HStack(spacing: 5) { Image(systemName: "display").font(.system(size: 14)); Text("\(i + 1)").font(.system(size: 13, weight: .semibold)) }
                .foregroundStyle(on ? Ink.mintText : .white.opacity(0.85)).frame(width: 48, height: 40).modifier(Chosen(on: on, radius: 10))
        }.buttonStyle(.plain).help(d.name).accessibilityLabel(L("צג \(i + 1), \(d.name)", "Display \(i + 1), \(d.name)")).accessibilityAddTraits(on ? .isSelected : [])
    }
}
