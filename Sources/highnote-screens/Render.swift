import AppKit
import SwiftUI

/// A window that says it is key, so controls draw active. It is never ordered in, so nothing shows on screen.
final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

enum RenderError: Error, CustomStringConvertible {
    case blank(String)
    case noImage

    var description: String {
        switch self {
        case .blank(let name): "\(name) rendered as one flat color"
        case .noImage: "the view produced no image"
        }
    }
}

/// A view laid out in an ordered-out borderless window. The window never shows and never becomes the active app, so
/// nothing here takes focus, and key events sent to it stay in it.
@MainActor
final class OffscreenWindow {
    let window: KeyWindow
    let host: NSHostingView<AnyView>

    /// A nil `appearance` leaves the window to follow the app's, as a real window does.
    init(_ view: some View, size: CGSize, appearance: NSAppearance.Name?) {
        let root = view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.controlActiveState, .key)
        host = NSHostingView(rootView: AnyView(root))
        host.frame = CGRect(origin: .zero, size: size)
        window = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.flatMap { NSAppearance(named: $0) }
        window.contentView = host
    }

    /// Lets layout, tasks, and drawing run, so state set by `.task` and focus set by `onAppear` has landed.
    func settle(passes: Int = 12) {
        for _ in 0..<passes {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    func capture() throws -> NSBitmapImageRep {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw RenderError.noImage }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Releases the window and everything it drew. Without this, a run of a few hundred renders holds on to every
    /// backing store it made.
    func close() {
        window.contentView = nil
        window.close()
    }
}

/// Lays `view` out in an offscreen window and captures what it draws.
@MainActor
func capture(_ view: some View, size: CGSize, appearance: NSAppearance.Name) throws -> NSBitmapImageRep {
    let offscreen = OffscreenWindow(view, size: size, appearance: appearance)
    defer { offscreen.close() }
    offscreen.settle()
    return try offscreen.capture()
}

/// The size `view` takes when it isn't given one.
@MainActor
func naturalSize(of view: some View) -> CGSize {
    NSHostingView(rootView: view).fittingSize
}

/// `rep` at a quarter of its size, which is what a contact sheet keeps of a render.
@MainActor
func quarterScale(_ rep: NSBitmapImageRep) -> NSBitmapImageRep? {
    let width = max(1, rep.pixelsWide / 4)
    let height = max(1, rep.pixelsHigh / 4)
    guard
        let small = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: small)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    rep.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return small
}

/// Whether every pixel of the image is the same color, which means nothing was drawn.
func isFlat(_ rep: NSBitmapImageRep) -> Bool {
    guard let data = rep.bitmapData else { return true }
    let pixel = rep.samplesPerPixel
    let rowBytes = rep.pixelsWide * pixel
    let first = (0..<pixel).map { data[$0] }
    for row in 0..<rep.pixelsHigh {
        let start = data + row * rep.bytesPerRow
        var offset = 0
        while offset < rowBytes {
            for channel in 0..<pixel where start[offset + channel] != first[channel] { return false }
            offset += pixel
        }
    }
    return true
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else { throw RenderError.noImage }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

/// Every state in a 4-column grid, each captioned with its name. The tiles are already at the size they are drawn
/// at, and a cell is as big as the biggest tile.
func contactSheet(_ tiles: [(name: String, image: NSBitmapImageRep)]) -> NSBitmapImageRep? {
    guard !tiles.isEmpty else { return nil }
    let columns = 4
    let gap = 12
    let caption = 24
    let tileWidth = tiles.map(\.image.pixelsWide).max() ?? 1
    let tileHeight = tiles.map(\.image.pixelsHigh).max() ?? 1
    let rows = (tiles.count + columns - 1) / columns
    let width = gap + columns * (tileWidth + gap)
    let height = gap + rows * (tileHeight + caption + gap)
    guard
        let sheet = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: sheet)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = NSImageInterpolation.high
    NSColor(white: 0.45, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white,
    ]
    for (index, tile) in tiles.enumerated() {
        let column = index % columns
        let row = index / columns
        let x = gap + column * (tileWidth + gap)
        // The sheet's origin is its bottom-left, so the first row sits at the top.
        let top = height - gap - row * (tileHeight + caption + gap)
        tile.image.draw(
            in: NSRect(
                x: x, y: top - caption - tile.image.pixelsHigh, width: tile.image.pixelsWide, height: tile.image.pixelsHigh))
        NSAttributedString(string: tile.name, attributes: attributes).draw(at: NSPoint(x: x, y: top - 18))
    }
    NSGraphicsContext.restoreGraphicsState()
    return sheet
}
