import AppKit
import Combine
import os
import SwiftUI

private let log = Logger(subsystem: "com.andymitch.pulse", category: "popover")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var store: Store { Workspace.shared.store! }
    private var badge: AnyCancellable?
    private var switching: AnyCancellable?
    private var recordingIcon: AnyCancellable?
    private var anchor: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try Workspace.shared.start()
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(NSMenuItem())
        NSApp.mainMenu?.addItem(editItem)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Pulse")
            button.action = #selector(clicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        switching = Workspace.shared.$store.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] store in
            guard let self else { return }
            self.badge = store.objectWillChange.prepend(()).receive(on: RunLoop.main).sink { [weak self] _ in
                let n = store.toDoCount
                self?.statusItem.button?.title = n > 0 ? "\(n)" : ""
                self?.statusItem.button?.imagePosition = .imageLeading
            }
            let size = self.popover.contentSize
            self.popover.contentViewController = NSHostingController(rootView: ContentView(store: store))
            if size.width > 0 { self.popover.contentSize = size }
        }

        recordingIcon = Meetings.shared.$recording.sink { [weak self] meeting in
            guard let meeting else {
                self?.statusItem.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Pulse")
                return
            }
            let image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Pulse, recording \(meeting.title)")?
                .withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            image?.isTemplate = false
            self?.statusItem.button?.image = image
        }
        Meetings.shared.watch { [weak self] in self?.store.me }
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: pulseChanged, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                Workspace.shared.store(for: note.object as? String ?? "")?.reloadDay()
                Meetings.shared.reload()
            }
        }
        center.addObserver(forName: pulseRegenerate, object: nil, queue: .main) { note in
            let id = note.object as? String ?? ""
            Task { @MainActor in await Workspace.shared.store(for: id)?.synthesize() }
        }

        popover.behavior = .transient
        popover.delegate = self
        GlobalHotkey.action = { [weak self] in self?.toggle() }
        GlobalHotkey.register(settings.hotkey)
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
            menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
            if Meetings.shared.recording != nil {
                menu.addItem(withTitle: "Mark Important Moment", action: #selector(markMoment), keyEquivalent: "").target = self
                menu.addItem(withTitle: "Stop Recording", action: #selector(stopRecording), keyEquivalent: "").target = self
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            sender.performClick(nil)
            statusItem.menu = nil
        } else {
            toggle(from: sender)
        }
    }

    private func toggle(from view: NSView? = nil) {
        if popover.isShown {
            popover.performClose(nil)
        } else if let (view, screen) = anchor(under: view ?? statusItem.button.flatMap({ $0.window?.occlusionState.contains(.visible) == true ? $0 : nil })) {
            let height = min(920, view.window!.frame.minY - screen.visibleFrame.minY - 40)
            popover.contentSize = NSSize(width: 760, height: height)
            store.refreshTodayIfStale()
            Updater.shared.checkIfDue(every: 1800)
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            log.log("Opened popover, active: \(NSApp.isActive, privacy: .public)")
        }
    }

    private func anchor(under icon: NSView?) -> (NSView, NSScreen)? {
        let rect = icon.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        guard let screen = rect.flatMap({ r in NSScreen.screens.first { $0.frame.minX <= r.midX && r.midX < $0.frame.maxX } }) ?? NSScreen.main else { return nil }
        let frame = screen.visibleFrame
        let below = rect ?? NSRect(x: frame.maxX - 400, y: frame.maxY, width: 1, height: 0)
        let window = anchor ?? NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setFrame(NSRect(x: below.minX, y: min(below.minY, frame.maxY) - 1, width: below.width, height: 1), display: false)
        window.orderFrontRegardless()
        anchor = window
        return window.contentView.map { ($0, screen) }
    }

    @objc private func refresh() { Task { await store.refreshAll() } }

    @objc private func markMoment() { Meetings.shared.mark() }

    @objc private func stopRecording() { Task { await Meetings.shared.stop(skip: true) } }

    func popoverWillClose(_ notification: Notification) {
        log.log("Closing popover, active: \(NSApp.isActive, privacy: .public), event: \(String(describing: NSApp.currentEvent), privacy: .public)")
    }

    func popoverDidClose(_ notification: Notification) {
        Speaker.shared.stop()
        anchor?.orderOut(nil)
        if !popover.isShown { NSApp.deactivate() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        log.log("Resigned active, frontmost: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none", privacy: .public)")
    }

    @objc private func showSettings() {
        store.showingSettings = true
        if !popover.isShown { toggle() }
    }
}

if CommandLine.arguments.contains("--self-test") {
    do { try selfTest() } catch { print(error); exit(1) }
    exit(0)
}

if CommandLine.arguments.contains("--mcp") {
    runMCP()
    exit(0)
}

adoptLoginShellPath()

// A crash mid-meeting would stop recording until someone reopened Pulse, so a crash reopens it.
// Not in the first minute, so a crash at launch can't loop. The signal is raised again, so the crash report is still written.
let launchedAt = time(nil)
let reopen: [UnsafeMutablePointer<CChar>?] = ["/usr/bin/open", "-n", Bundle.main.bundlePath].map { strdup($0) } + [nil]
for crash in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
    signal(crash) { crash in
        if time(nil) - launchedAt > 60 {
            var pid: pid_t = 0
            posix_spawn(&pid, reopen[0], nil, nil, reopen, environ)
        }
        signal(crash, SIG_DFL)
        raise(crash)
    }
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
MainActor.assumeIsolated {
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
