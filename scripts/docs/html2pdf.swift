// html2pdf <in.html> <out.pdf>: prints an HTML file to a paginated A4 PDF with WebKit.
import AppKit
import WebKit

final class Printer: NSObject, WKNavigationDelegate {
    let output: URL
    let window: NSWindow
    let webView: WKWebView

    init(input: URL, output: URL) {
        self.output = output
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 794, height: 1123),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 794, height: 1123))
        super.init()
        window.contentView = webView
        webView.navigationDelegate = self
        webView.loadFileURL(input, allowingReadAccessTo: input.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.print() }
    }

    func print() {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        info.topMargin = 28; info.bottomMargin = 28; info.leftMargin = 28; info.rightMargin = 28
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = output
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: self, didRun: #selector(done(_:success:contextInfo:)), contextInfo: nil)
    }

    @objc func done(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        FileHandle.standardError.write(Data((success ? "saved \(output.path)\n" : "printing failed\n").utf8))
        exit(success ? 0 : 1)
    }
}

let arguments = CommandLine.arguments
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let printer = Printer(input: URL(fileURLWithPath: arguments[1]), output: URL(fileURLWithPath: arguments[2]))
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { FileHandle.standardError.write(Data("timed out\n".utf8)); exit(2) }
withExtendedLifetime(printer) { app.run() }
