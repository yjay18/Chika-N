import AppKit
import SwiftUI
import WebKit

private final class BrowserChallengeDelegate: NSObject, NSWindowDelegate {
    let didClose: () -> Void
    init(_ didClose: @escaping () -> Void) { self.didClose = didClose }
    func windowWillClose(_ notification: Notification) { didClose() }
}

private struct ChallengeWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor
func presentBrowserChallenge(_ host: String, _ view: WKWebView,
                             _ didClose: @escaping () -> Void) -> () -> Void {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                          styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
    let delegate = BrowserChallengeDelegate(didClose)
    window.delegate = delegate
    window.isReleasedWhenClosed = false
    window.title = "Checking \(host)…"
    window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
        Text("This site checks that a person is browsing. This closes by itself; tick the box if one appears.")
            .font(.archivo(13))
            .foregroundStyle(Chika.cream)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Chika.inkSoft)
        ChallengeWebView(view: view)
    })
    window.center()
    // The person may have to tick a box, so the window must be seen even if Chika-N is behind another
    // app (and WebKit slows pages in hidden windows): float it to the front and bounce the Dock icon.
    window.level = .floating
    window.orderFrontRegardless()
    window.makeKey()
    NSApp.requestUserAttention(.informationalRequest)
    return {
        withExtendedLifetime(delegate) {
            window.delegate = nil
            window.close()
        }
    }
}
