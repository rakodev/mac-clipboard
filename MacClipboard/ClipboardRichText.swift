import Foundation
import AppKit
import CryptoKit

/// The formatting a text clip carries beside its plain text.
///
/// Two extra flavours, RTF and HTML, and only for text items. Both are needed because apps split
/// cleanly down the middle: Word, Notes, Pages, Mail and TextEdit write RTF, while Chrome, Slack,
/// VS Code and everything else built on a web view write HTML and no RTF at all. Measured on a
/// Chrome copy: `public.html` at 12,993 bytes, plain text at 674, no `public.rtf`. Storing only one
/// of the two leaves half of what a user copies arriving plain.
///
/// The plain text stays the item's content, which is what `contentEquals`, search, the preview and
/// the editor all work over; the other flavours ride along and are written back on paste unless the
/// user asks for plain text.
///
/// Nothing here decides *whether* a clip is captured. A clip whose formatting is refused is still
/// recorded as text, so refusing formatting never loses the clip.
enum ClipboardRichText {
    /// The largest payload stored for one flavour.
    ///
    /// The same bound the plain text gets, and for the same reason: a clip is held in memory for
    /// the length of the session. It applies per flavour, so oversized HTML does not cost a clip
    /// the RTF that came with it. Unlike an image, neither is stored as an external binary, and
    /// they are not reachable by the image eviction that storage pressure runs.
    static let maxBytes = 1 * 1024 * 1024

    /// The RTF worth storing for a clip, or nil.
    ///
    /// The shape check is what keeps the marker in the row honest: the row says an item keeps its
    /// formatting, and it may only say so about bytes a reader can actually parse. A pasteboard can
    /// carry anything under any type, and storing bytes nothing can read would put a promise on
    /// screen that pasting cannot keep.
    static func storableRTF(_ data: Data?) -> Data? {
        storable(data, named: "rich text", shapedRight: isRTF)
    }

    /// The HTML worth storing for a clip, or nil. The same rules as `storableRTF`.
    static func storableHTML(_ data: Data?) -> Data? {
        storable(data, named: "HTML", shapedRight: looksLikeHTML)
    }

    private static func storable(_ data: Data?, named name: String, shapedRight: (Data) -> Bool) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        guard data.count <= maxBytes else {
            Logging.debug("⚠️ Dropped \(name) (\(data.count / 1024)KB) - exceeds \(maxBytes / 1024)KB limit; the clip is kept without it")
            return nil
        }
        guard shapedRight(data) else { return nil }
        return data
    }

    /// Whether `data` opens with the RTF signature. Cheap enough to run on every capture, unlike
    /// parsing the document.
    static func isRTF(_ data: Data) -> Bool {
        let signature = Array("{\\rtf".utf8)
        guard data.count >= signature.count else { return false }
        return data.prefix(signature.count).elementsEqual(signature)
    }

    /// Whether `data` opens a tag somewhere near its start.
    ///
    /// HTML has no signature the way RTF does: what a browser writes is a fragment, and Chrome's
    /// begins `<meta charset='utf-8'>` while another app's may begin `<!DOCTYPE`, `<html>` or a bare
    /// `<span>`. So this looks for the one thing all of them have, a `<` followed by the start of a
    /// tag name, and it scans bytes rather than decoding a string: the payload is up to 1 MB and
    /// this runs on every capture. A zero byte after the `<` is tolerated so UTF-16 is recognised,
    /// and prose containing `a < b` is not, because a space cannot start a tag.
    static func looksLikeHTML(_ data: Data) -> Bool {
        let head = Array(data.prefix(4096))
        var index = 0
        while index < head.count {
            guard head[index] == UInt8(ascii: "<") else {
                index += 1
                continue
            }
            var next = index + 1
            if next < head.count && head[next] == 0 { next += 1 }
            guard next < head.count else { return false }
            let byte = head[next]
            let isLetter = (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
            if isLetter || byte == UInt8(ascii: "!") || byte == UInt8(ascii: "/") { return true }
            index = next
        }
        return false
    }

    /// What a paste of a text clip puts on the pasteboard, richest flavour first.
    ///
    /// Every flavour the clip carries is written, rather than one being chosen here. The choice is
    /// not the sender's to make: `NSPasteboard.availableType(from:)` answers with the first type in
    /// the *receiving* app's own order of preference, so a rich text editor takes the RTF and a web
    /// view takes the HTML from the same pasteboard. Writing one flavour would be deciding for both
    /// of them. The ordering here is what an app writing both would use, and is otherwise cosmetic.
    ///
    /// Split out from `ClipboardMonitor.copyToClipboard` so a paste can be tested without a
    /// pasteboard, which is shared machine state no test may write to.
    static func flavours(text: String, rtfData: Data?, htmlData: Data?, asPlainText: Bool) -> [ClipboardTextFlavour] {
        guard !asPlainText else { return [.plainText(text)] }

        var flavours: [ClipboardTextFlavour] = []
        if let rtfData, isRTF(rtfData) { flavours.append(.rtf(rtfData)) }
        if let htmlData, looksLikeHTML(htmlData) { flavours.append(.html(htmlData)) }
        flavours.append(.plainText(text))
        return flavours
    }
}

/// One representation of a text clip on the pasteboard.
enum ClipboardTextFlavour: Equatable {
    case rtf(Data)
    case html(Data)
    case plainText(String)
}
