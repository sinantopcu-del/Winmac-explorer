import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var server: HttpServer!
    private var indexer: FileIndexer!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WinMacExplorer", isDirectory: true)

        let staticDir: URL
        if let bundleStatic = Bundle.main.resourceURL?.appendingPathComponent("static", isDirectory: true),
           fm.fileExists(atPath: bundleStatic.appendingPathComponent("index.html").path) {
            staticDir = bundleStatic
        } else {
            staticDir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("static", isDirectory: true)
        }

        let cfgMgr = ConfigManager(dataDirectory: appSupport)
        indexer = FileIndexer(configMgr: cfgMgr, dataDirectory: appSupport)
        server = HttpServer(configMgr: cfgMgr, indexer: indexer, staticDir: staticDir)

        let port: UInt16
        do {
            port = try server.start()
        } catch {
            let alert = NSAlert()
            alert.messageText = "WinMac Explorer başlatılamadı"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        indexer.startScan(forceRebuild: false)

        setupMenuBar()

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let winW = min(1360, screenFrame.width * 0.9)
        let winH = min(860, screenFrame.height * 0.9)
        let rect = NSRect(
            x: screenFrame.midX - winW / 2,
            y: screenFrame.midY - winH / 2,
            width: winW,
            height: winH
        )

        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "WinMac Explorer"
        window.minSize = NSSize(width: 820, height: 540)
        window.isReleasedWhenClosed = false

        let webCfg = WKWebViewConfiguration()
        webCfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        webView = WKWebView(frame: window.contentView!.bounds, configuration: webCfg)
        webView.autoresizingMask = [.width, .height]
        webView.uiDelegate = self
        window.contentView?.addSubview(webView)

        if let url = URL(string: "http://127.0.0.1:\(port)/") {
            webView.load(URLRequest(url: url))
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        indexer?.stopScan()
        server?.stop()
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        appMenu.addItem(withTitle: "WinMac Explorer Hakkında", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "WinMac Explorer'dan Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // Edit menu (required for Cmd+C/V/X/A in WKWebView inputs)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Düzenle")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "Geri Al", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Yinele", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        // Window menu
        let winMenuItem = NSMenuItem()
        mainMenu.addItem(winMenuItem)
        let winMenu = NSMenu(title: "Pencere")
        winMenuItem.submenu = winMenu
        winMenu.addItem(withTitle: "Küçült", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Yakınlaştır", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")

        NSApp.mainMenu = mainMenu
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
