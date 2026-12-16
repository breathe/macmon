import XCTest
import SwiftUI
import Kit

// Renders a popup view to a PNG in the temporary directory for visual review.
@MainActor
func renderSnapshot<V: View>(_ view: V, name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let renderer = ImageRenderer(content: view.background(Color(nsColor: .windowBackgroundColor)))
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.nsImage, file: file, line: line)
    XCTAssertEqual(image.size.width, Constants.Popup.width, accuracy: 1, file: file, line: line)
    let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)), file: file, line: line)
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(name).png")
    try XCTUnwrap(rep.representation(using: .png, properties: [:]), file: file, line: line).write(to: url)
    print("snapshot: \(url.path) (\(Int(image.size.width))x\(Int(image.size.height)))")
}

// Renders an AppKit view (e.g. hosted settings, whose controls ImageRenderer can't draw) to a PNG,
// inside an offscreen window so controls get their real appearance.
@MainActor
func renderViewSnapshot(_ view: NSView, width: CGFloat, name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    window.contentView = container
    view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(view)
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
        view.topAnchor.constraint(equalTo: container.topAnchor, constant: 16)
    ])
    container.layoutSubtreeIfNeeded()
    let height = view.fittingSize.height + 32
    window.setContentSize(NSSize(width: width, height: height))
    container.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(container.bitmapImageRepForCachingDisplay(in: container.bounds), file: file, line: line)
    container.cacheDisplay(in: container.bounds, to: rep)
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(name).png")
    try XCTUnwrap(rep.representation(using: .png, properties: [:]), file: file, line: line).write(to: url)
    print("snapshot: \(url.path) (\(Int(width))x\(Int(height)))")
}
