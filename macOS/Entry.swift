import Carbon.HIToolbox
import SwiftUI

private var shortcut: EventHotKeyRef?
func shortcutSet(_ index: Int) -> Bool {
  if let old = shortcut {
    UnregisterEventHotKey(old)
    shortcut = nil
  }
  guard (1...3).contains(index) else { return true }
  let mods = [optionKey | shiftKey, controlKey | optionKey, controlKey | shiftKey]
  let keys = [kVK_ANSI_E, kVK_ANSI_B, kVK_ANSI_S]
  return RegisterEventHotKey(
    UInt32(keys[index - 1]), UInt32(mods[index - 1]), EventHotKeyID(signature: 0x4549_4E4B, id: 1),
    GetApplicationEventTarget(), 0, &shortcut) == noErr
}

final class StatusDropView: NSView {
  var onClick: (() -> Void)?
  var onDrop: (([URL]) -> Void)?
  private var hovering = false
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
    toolTip = "墨驿 · EinkSend · 拖入文件直接发送，点击查看队列"
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
  static func files(_ pasteboard: NSPasteboard) -> [URL] {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
    let items = pasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? []
    let urls = items.compactMap { ($0 as? NSURL).map { $0 as URL } }
    if !urls.isEmpty { return urls }
    let paths =
      pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
      as? [String] ?? []
    return paths.map { URL(fileURLWithPath: $0) }
  }
  private func mark(_ value: Bool) {
    hovering = value
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if hovering {
      NSColor.controlAccentColor.withAlphaComponent(0.32).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 5, yRadius: 5).fill()
    }
  }
  // Toggle after the click finishes, rather than during mouse-down.
  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
  }
  override func rightMouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let can = prefs.bool(forKey: "drag") && !Self.files(sender.draggingPasteboard).isEmpty
    mark(can)
    return can ? .copy : []
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    hovering ? .copy : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { mark(false) }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    mark(false)
    let urls = Self.files(sender.draggingPasteboard)
    guard prefs.bool(forKey: "drag"), !urls.isEmpty else { return false }
    onDrop?(urls)
    return true
  }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  private let model = Model()
  private var item: NSStatusItem?
  private let popover = NSPopover()
  private var localMonitor: Any?
  private var globalMonitor: Any?
  private var activationObserver: NSObjectProtocol?
  @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    let item = NSStatusBar.system.statusItem(withLength: 30)
    self.item = item
    guard let button = item.button else { return }
    button.image = NSImage(systemSymbolName: "book.closed", accessibilityDescription: "墨驿 · EinkSend")
    button.image?.isTemplate = true
    let target = StatusDropView(frame: button.bounds)
    target.autoresizingMask = [.width, .height]
    button.addSubview(target)
    target.onClick = { [weak self] in self?.togglePopover() }
    target.onDrop = { [weak self] urls in if prefs.bool(forKey: "drag") { self?.model.add(urls) } }
    // Explicit dismissal avoids a race between automatic closing and status-item toggling.
    popover.behavior = .applicationDefined
    popover.animates = true
    popover.delegate = self
    model.dismissPopover = { [weak self] in self?.closePopover() }
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ in
        DispatchQueue.main.async { (NSApp.delegate as? Delegate)?.togglePopover() }
        return noErr
      }, 1, &spec, nil, nil)
    if !shortcutSet(prefs.integer(forKey: "keys")) {
      prefs.set(0, forKey: "keys")
      model.message = "快捷键已被占用"
    }
    let bar = NSMenu()
    let edit = NSMenu(title: "编辑")
    let menuItem = NSMenuItem()
    bar.addItem(menuItem)
    menuItem.submenu = edit
    for (t, k, a) in [
      ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
    ] {
      edit.addItem(withTitle: t, action: NSSelectorFromString(a), keyEquivalent: k)
    }
    NSApp.mainMenu = bar
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
  }
  private func togglePopover() {
    if popover.isShown {
      closePopover()
      return
    }
    guard let button = item?.button, button.window != nil else { return }
    let available = button.window?.screen?.visibleFrame.height ?? 500
    let height = min(CGFloat(390), max(CGFloat(100), available - 44))
    popover.contentViewController = NSHostingController(
      rootView: PopoverPanel(model: model, height: height))
    popover.contentSize = NSSize(width: 348, height: height)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    if popover.isShown { installDismissalMonitors() }
  }
  private func closePopover() {
    removeDismissalMonitors()
    if popover.isShown { popover.close() }
  }
  private func installDismissalMonitors() {
    removeDismissalMonitors()
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    // Only outside mouse clicks, no global keyboard monitoring or event interception.
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
      self?.closePopover()
    }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) {
      [weak self] event in
      guard let self, self.popover.isShown else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53 && event.window === self.popover.contentViewController?.view.window {
          self.closePopover()
          return nil
        }
        return event
      }
      if let window = self.popover.contentViewController?.view.window, event.window === window {
        return event
      }
      // Let the status item's mouse-up toggle close the panel exactly once.
      if let button = self.item?.button, let window = button.window, event.window === window,
        button.bounds.contains(button.convert(event.locationInWindow, from: nil))
      {
        return event
      }
      self.closePopover()
      return event
    }
    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
          as? NSRunningApplication,
        app.processIdentifier != ProcessInfo.processInfo.processIdentifier
      else { return }
      Task { @MainActor in self?.closePopover() }
    }
  }
  private func removeDismissalMonitors() {
    if let localMonitor {
      NSEvent.removeMonitor(localMonitor)
      self.localMonitor = nil
    }
    if let globalMonitor {
      NSEvent.removeMonitor(globalMonitor)
      self.globalMonitor = nil
    }
    if let activationObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
      self.activationObserver = nil
    }
  }
  func popoverDidClose(_ notification: Notification) { removeDismissalMonitors() }
  func applicationWillTerminate(_ notification: Notification) { removeDismissalMonitors() }
  @objc(sendToEinkmate:userData:error:)
  func sendToEinkmate(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    guard prefs.bool(forKey: "finder") else {
      error.pointee = "Finder 服务已关闭"
      return
    }
    let urls = StatusDropView.files(pasteboard)
    guard !urls.isEmpty else {
      error.pointee = "没有可发送的文件"
      return
    }
    model.add(urls)
  }
}
@main struct Entry {
  @MainActor static func main() {
    let app = NSApplication.shared
    Migration.run()
    let delegate = Delegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}
