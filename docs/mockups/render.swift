// Renders every <section class="frame"> of an HTML file to PNG with WebKit, for checking mockups
// outside Proof. Usage: swift render.swift <file.html> <outdir>
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: render.swift <file.html> <outdir>"); exit(2) }
let file = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

final class R: NSObject, WKNavigationDelegate {
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1440, height: 1000))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 1000), styleMask: [.borderless], backing: .buffered, defer: false)
    func start() {
        window.contentView = web
        window.orderBack(nil)
        web.navigationDelegate = self
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        let js = "JSON.stringify([...document.querySelectorAll('section.frame')].map(s=>{const r=s.getBoundingClientRect();return [s.id,r.left+scrollX,r.top+scrollY,r.width,r.height]}))"
        w.evaluateJavaScript(js) { res, _ in
            let data = (res as! String).data(using: .utf8)!
            let frames = try! JSONSerialization.jsonObject(with: data) as! [[Any]]
            let total = frames.map { ($0[2] as! Double) + ($0[4] as! Double) }.max() ?? 1000
            self.web.setFrameSize(NSSize(width: 1440, height: total))
            self.window.setContentSize(NSSize(width: 1440, height: total))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.shoot(frames, 0) }
        }
    }
    func shoot(_ frames: [[Any]], _ i: Int) {
        guard i < frames.count else { exit(0) }
        let f = frames[i]
        let c = WKSnapshotConfiguration()
        c.rect = NSRect(x: f[1] as! Double, y: f[2] as! Double, width: f[3] as! Double, height: f[4] as! Double)
        c.afterScreenUpdates = true
        web.takeSnapshot(with: c) { img, err in
            if let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try! png.write(to: out.appendingPathComponent("\(f[0] as! String).png"))
            } else { print("fail", f[0], err as Any) }
            self.shoot(frames, i + 1)
        }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let r = R()
r.start()
app.run()
