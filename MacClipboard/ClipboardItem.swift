import Foundation
import AppKit
import CryptoKit

/// A class so that every copy of an item shares it: each image is digested and thumbnailed once.
final class ClipboardImageMemo {
    private let lock = NSLock()
    /// An image unloaded and read back from the store is another instance, whose TIFF bytes can differ.
    private weak var digestedImage: NSImage?
    private var digest: Data?
    private var thumbnail: NSImage?

    func digest(of image: NSImage) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if digest == nil || digestedImage !== image {
            digest = image.tiffRepresentation.map { Data(SHA256.hash(data: $0)) }
            digestedImage = image
        }
        return digest
    }

    /// The centred square, which is what the row's aspect-filled square shows, at 2x.
    func thumbnail(of image: NSImage) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        if let thumbnail { return thumbnail }
        let side = 56
        let crop = min(image.size.width, image.size.height)
        guard crop > 0, let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: side, height: side),
            from: NSRect(x: (image.size.width - crop) / 2, y: (image.size.height - crop) / 2, width: crop, height: crop),
            operation: .copy,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()

        let made = NSImage(size: NSSize(width: side / 2, height: side / 2))
        made.addRepresentation(bitmap)
        thumbnail = made
        return made
    }
}

struct ClipboardItem: Identifiable, Equatable {
    let id: UUID
    var content: Any  // Can be nil for lazy-loaded images
    let type: ClipboardContentType
    let timestamp: Date
    let displayText: String?
    var isFavorite: Bool
    var isSensitive: Bool
    var isAutoSensitive: Bool  // True if auto-detected as sensitive (API keys, tokens, etc.)
    var isPasswordLike: Bool   // True if detected as password-like string
    var isManuallyUnsensitive: Bool  // True if user explicitly un-marked as sensitive (prevents re-apply)
    var note: String?
    /// Whether this text was read out of an image rather than copied. See
    /// `ClipboardImageTextRecognition`: a stored flag rather than a note, because the note belongs
    /// to the user, and rather than a display-time derivation, because provenance is not content.
    let isRecognizedText: Bool
    /// The app that was in front when this clip was noticed, as a bundle identifier. nil for every
    /// clip captured before the attribute existed, for a process with no identifier, and for an
    /// item the user made themselves. See `ClipboardSource`.
    let sourceBundleIdentifier: String?
    var associatedText: String?  // Optional text representation when clipboard item is image + text
    var rtfData: Data?   // The source app's RTF for a text item, written back on paste. See ClipboardRichText.
    var htmlData: Data?  // The source app's HTML, for the apps that write that instead of RTF.
    var isImageLoaded: Bool  // For lazy loading: false means image needs to be loaded from disk
    /// Shared by every copy of an image item, so its digest and row thumbnail are each made once.
    private let imageMemo: ClipboardImageMemo?

    init(id: UUID, content: Any, type: ClipboardContentType, timestamp: Date, displayText: String? = nil, isFavorite: Bool = false, isSensitive: Bool = false, isAutoSensitive: Bool = false, isPasswordLike: Bool = false, isManuallyUnsensitive: Bool = false, note: String? = nil, isRecognizedText: Bool = false, sourceBundleIdentifier: String? = nil, associatedText: String? = nil, rtfData: Data? = nil, htmlData: Data? = nil, isImageLoaded: Bool = true) {
        self.id = id
        self.content = content
        self.type = type
        self.timestamp = timestamp
        self.displayText = displayText
        self.isFavorite = isFavorite
        self.isSensitive = isSensitive
        self.isAutoSensitive = isAutoSensitive
        self.isPasswordLike = isPasswordLike
        self.isManuallyUnsensitive = isManuallyUnsensitive
        self.note = note
        // Text only, for the reason the flavours below are: the marker says this text was read out
        // of an image, and only a text item holds text.
        self.isRecognizedText = (type == .text) && isRecognizedText
        // Every kind of clip has a source, unlike the flavours and the recognition marker below and
        // above it: an image and a set of files were copied out of an app just as text was.
        self.sourceBundleIdentifier = ClipboardSource.storableBundleIdentifier(sourceBundleIdentifier)
        self.associatedText = associatedText
        // Formatting belongs to text. An image or a file carrying RTF or HTML would be a marker in
        // the row that no paste could honour, since neither writes a text flavour.
        self.rtfData = (type == .text) ? rtfData : nil
        self.htmlData = (type == .text) ? htmlData : nil
        self.isImageLoaded = (type != .image) || isImageLoaded  // Non-images are always "loaded"
        self.imageMemo = type == .image ? ClipboardImageMemo() : nil
    }

    /// The row's 20 pt picture of `image`, this item's own image.
    func rowThumbnail(of image: NSImage) -> NSImage? {
        imageMemo?.thumbnail(of: image)
    }

    /// Returns true if this is an image that needs to be loaded from disk
    var needsImageLoad: Bool {
        return type == .image && !isImageLoaded
    }

    /// Whether pasting this item can reproduce the formatting it was copied with.
    ///
    /// What the row marker and the plain-text action are both driven by, so the marker cannot
    /// appear on an item that would paste as plain text anyway.
    var carriesFormatting: Bool {
        return type == .text && (rtfData != nil || htmlData != nil)
    }
    
    var previewText: String {
        if let displayText = displayText {
            return displayText
        }
        
        switch type {
        case .text:
            if let text = content as? String {
                // Runs on every row render and search pass, so it never splits the whole clip.
                return String(text.prefix(100).prefix { !$0.isNewline })
            }
        case .image:
            return "📷 Image"
        case .file:
            if let urls = content as? [URL] {
                let preview = "📁 \(urls.count) file(s)"
                return preview
            }
        }
        return "Unknown content"
    }
    
    var fullText: String {
        switch type {
        case .text:
            return content as? String ?? ""
        case .image:
            return associatedText?.isEmpty == false ? associatedText! : "📷 Image content"
        case .file:
            if let urls = content as? [URL] {
                return urls.map { $0.path }.joined(separator: "\n")
            }
        }
        return ""
    }
    
    func contentEquals(_ other: ClipboardItem) -> Bool {
        guard self.type == other.type else { return false }
        
        switch type {
        case .text:
            // Plain text alone, deliberately: `rtfData` is not part of what makes two clips the
            // same clip. Copying the same sentence out of Word and then out of Terminal is one
            // entry that has stopped carrying formatting, not two entries, and dropping the
            // comparison here is also what keeps the RTF out of the byte comparison this runs on
            // every capture.
            guard let text1 = content as? String,
                  let text2 = other.content as? String else { return false }
            // Quick rejection: different lengths = different content
            if text1.count != text2.count { return false }
            return text1 == text2
        case .image:
            // For images, use dimension comparison first, then exact data match.
            // A sampled-prefix/suffix comparison caused false duplicates for similar screenshots.
            guard let image1 = content as? NSImage,
                  let image2 = other.content as? NSImage else { return false }

            // Quick rejection: different dimensions = different images
            if image1.size != image2.size {
                return false
            }

            // A digest of the full normalized TIFF data, made once per item, rather than a sample.
            guard let digest1 = imageMemo?.digest(of: image1),
                  let digest2 = other.imageMemo?.digest(of: image2) else { return false }
            return digest1 == digest2
        case .file:
            let urls1 = content as? [URL] ?? []
            let urls2 = other.content as? [URL] ?? []
            return urls1 == urls2
        }
    }
    
    static func == (lhs: ClipboardItem, rhs: ClipboardItem) -> Bool {
        return lhs.id == rhs.id &&
               lhs.isSensitive == rhs.isSensitive &&
               lhs.isFavorite == rhs.isFavorite &&
               lhs.isAutoSensitive == rhs.isAutoSensitive &&
               lhs.isPasswordLike == rhs.isPasswordLike &&
               lhs.isManuallyUnsensitive == rhs.isManuallyUnsensitive &&
               lhs.note == rhs.note &&
               lhs.isRecognizedText == rhs.isRecognizedText &&
               lhs.sourceBundleIdentifier == rhs.sourceBundleIdentifier &&
               lhs.associatedText == rhs.associatedText &&
               lhs.rtfData == rhs.rtfData &&
               lhs.htmlData == rhs.htmlData &&
               lhs.isImageLoaded == rhs.isImageLoaded
    }
}

enum ClipboardContentType: Int {
    case text = 0
    case image = 1
    case file = 2
}
