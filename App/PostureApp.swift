import AppKit
import SwiftUI

@main
struct PostureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environmentObject(model)
        } label: {
            Image(nsImage: MenuBarIcon.image(for: model.status, standing: model.mode == .standing))
                .accessibilityLabel("Posture")
        }
        .menuBarExtraStyle(.window)
    }
}

enum MenuBarIcon {
    /// The figure sits straight when all is well and bends, in colour, as posture slips.
    static func image(for status: AppModel.Status, standing: Bool = false) -> NSImage {
        switch status {
        case .good, .thinking:
            return FigureIcon.image(pose: FigurePose(standing: standing), tint: nil)
        case .slipping:
            return FigureIcon.image(pose: FigurePose(slump: 0.55, lean: 0.3, headPitch: 14, standing: standing), tint: .systemOrange)
        case .slouching:
            return FigureIcon.image(pose: FigurePose(slump: 1, lean: 0.7, headPitch: 30, standing: standing), tint: .systemRed)
        case .paused:
            return symbol("pause.circle")
        case .needsCalibration:
            return symbol("scope")
        case .away:
            return symbol("figure.walk")
        }
    }

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Posture") ?? NSImage()
        image.isTemplate = true
        return image
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var setupWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared

        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 2 {
            Snapshot.run(state: arguments[index + 1], path: arguments[index + 2], model: model)
            return
        }
        #endif

        model.start()
        if model.baseline == nil {
            showSetupWindow(model: model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }

    /// First launch: a menu bar icon alone is easy to miss, so open the panel as a window.
    private func showSetupWindow(model: AppModel) {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Posture"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PanelView().environmentObject(model))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        setupWindow = window
    }
}

#if DEBUG
/// Renders the UI to a PNG without showing it, to check the layout from the command line:
/// `Posture --snapshot <state> /path/to/out.png`
/// States: good, slipping, slouch, notice, setup, away, paused, calibrating, settings, icons, glow.
/// Prefix a state with `light-` to force the light appearance.
@MainActor
enum Snapshot {
    static func run(state: String, path: String, model: AppModel) {
        var name = state
        if name.hasPrefix("light-") {
            name.removeFirst("light-".count)
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        switch name {
        case "icons":
            write(IconSheet(), to: path)
        case "icons-standing":
            write(IconSheet(standing: true), to: path)
        case "glow":
            write(EdgeGlow(startsVisible: true).frame(width: 1280, height: 800).background(Color(hex: 0x1E293B)), to: path)
        case "pills":
            write(VStack(spacing: 14) {
                PillView(content: .init(kind: .eyes, title: "Look at something far away", detail: "12 seconds, hands off the Mac", progress: 0.4))
                PillView(content: .init(kind: .blink, title: "You're staring", detail: "Blink slowly a few times"))
                PillView(content: .init(kind: .posture, title: "You usually sink after 25 minutes", detail: "Sit tall for a moment"))
                PillView(content: .init(kind: .lock, title: "Locking in 7", detail: "Move the mouse to stay", progress: 0.7))
                PillView(content: .init(kind: .stretch, title: "45 minutes at your desk", detail: "One minute of neck stretches?"), start: {})
                PillView(content: .init(kind: .praise, title: "Eyes rested", detail: "Next one in 20 minutes"))
            }.padding(24), to: path)
        case "stretch":
            write(StretchView(session: .demo()).padding(20), to: path)
        case "settings":
            model.loadDemoState("good")
            write(PanelView(showingSettings: true).environmentObject(model), to: path)
        default:
            model.loadDemoState(name)
            write(PanelView().environmentObject(model), to: path)
        }
    }

    /// The menu bar icons, enlarged, on light and dark bars.
    private struct IconSheet: View {
        var standing = false
        private let statuses: [AppModel.Status] = [.good, .slipping, .slouching, .away, .paused, .needsCalibration]

        var body: some View {
            VStack(spacing: 0) {
                ForEach([ColorScheme.dark, .light], id: \.self) { scheme in
                    HStack(spacing: 22) {
                        ForEach(Array(statuses.enumerated()), id: \.offset) { _, status in
                            Image(nsImage: MenuBarIcon.image(for: status, standing: standing))
                                .interpolation(.high)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 60, height: 72)
                                .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                        }
                    }
                    .padding(20)
                    .background(scheme == .dark ? Color(hex: 0x1F1F22) : Color(hex: 0xEDEDED))
                }
            }
        }
    }

    static func write<Content: View>(_ view: Content, to path: String) {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            var code: Int32 = 1
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]),
                   (try? data.write(to: URL(fileURLWithPath: path))) != nil {
                    code = 0
                }
            }
            exit(code)
        }
    }
}
#endif
