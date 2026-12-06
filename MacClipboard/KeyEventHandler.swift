import SwiftUI
import CoreGraphics
import ApplicationServices

struct KeyEventHandler: NSViewRepresentable {
    /// Bump to make the handler take first responder back. Needed when a text editor that held it
    /// has been removed from the hierarchy, which leaves nothing listening for arrows or Enter.
    let focusToken: Int
    let onKeyEvent: (NSEvent) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = KeyEventView()
        view.onKeyEvent = onKeyEvent
        view.focusToken = focusToken
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let keyView = nsView as? KeyEventView else { return }
        keyView.onKeyEvent = onKeyEvent

        guard keyView.focusToken != focusToken else { return }
        keyView.focusToken = focusToken
        DispatchQueue.main.async {
            keyView.window?.makeFirstResponder(keyView)
        }
    }
}

class KeyEventView: NSView {
    var onKeyEvent: ((NSEvent) -> Bool)?
    var focusToken = 0

    override var acceptsFirstResponder: Bool { 
        return true 
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        
        // Ensure this view can receive key events
        DispatchQueue.main.async {
            self.window?.makeFirstResponder(self)
        }
    }
    
    override func becomeFirstResponder() -> Bool {
        return super.becomeFirstResponder()
    }
    
    override func keyDown(with event: NSEvent) {
        if let handler = onKeyEvent, handler(event) {
            return
        }
        super.keyDown(with: event)
    }
    
    // Handle events that might not reach keyDown
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
    }
    
    // Ensure we can handle key events
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let handler = onKeyEvent, handler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
