// snapshot-html <page.html> <out.png> <light|dark> [width] [height] [element id]
//
// Loads a page in WebKit (the engine of MeetScribe's Help window) with the light or
// dark appearance, optionally scrolls to an element, and saves what is visible as a
// PNG. Used to check the built-in help in both appearances.
import AppKit
import WebKit

final class Snapshotter: NSObject, WKNavigationDelegate {
    let output: URL
    let anchor: String?
    let window: NSWindow
    let webView: WKWebView

    init(page: URL, output: URL, dark: Bool, size: NSSize, anchor: String?) {
        self.output = output
        self.anchor = anchor
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        webView = WKWebView(frame: NSRect(origin: .zero, size: size))
        webView.appearance = window.appearance
        super.init()
        window.contentView = webView
        window.orderFrontRegardless()
        webView.navigationDelegate = self
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let script = anchor.map { "var e = document.getElementById('\($0)'); if (e) { e.scrollIntoView() }" } ?? "0"
        webView.evaluateJavaScript(script) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.capture() }
        }
    }

    func capture() {
        webView.takeSnapshot(with: nil) { image, error in
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("snapshot failed: \(String(describing: error))\n".utf8))
                exit(1)
            }
            try? png.write(to: self.output)
            exit(0)
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write(Data("usage: snapshot-html <page.html> <out.png> <light|dark> [width] [height] [id]\n".utf8))
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let width = arguments.count > 4 ? Double(arguments[4]) ?? 940 : 940
let height = arguments.count > 5 ? Double(arguments[5]) ?? 760 : 760
let snapshotter = Snapshotter(
    page: URL(fileURLWithPath: arguments[1]),
    output: URL(fileURLWithPath: arguments[2]),
    dark: arguments[3] == "dark",
    size: NSSize(width: width, height: height),
    anchor: arguments.count > 6 ? arguments[6] : nil
)
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { FileHandle.standardError.write(Data("timed out\n".utf8)); exit(2) }
withExtendedLifetime(snapshotter) { app.run() }
