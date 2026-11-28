import AppKit

// 앱 아이콘 SVG 를 iconutil 에 필요한 크기의 PNG 로 그린다.
// 다시 만들 때(프로젝트 안에서만):
//   swiftc -O -o build/svg2png Resources/icon-src/svg2png.swift
//   build/svg2png Resources/icon-src/icon-A2.svg Resources/icon-src/AppIcon.iconset
//   iconutil -c icns Resources/icon-src/AppIcon.iconset -o Resources/AppIcon.icns
// 사용법: svg2png <svg> <iconset 폴더>
let arguments = CommandLine.arguments
guard arguments.count == 3, let image = NSImage(contentsOf: URL(fileURLWithPath: arguments[1])) else {
    print("SVG 를 읽지 못했다")
    exit(1)
}
let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for (name, pixels) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        print("\(name): 비트맵을 만들지 못했다")
        exit(1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        print("\(name): PNG 로 저장하지 못했다")
        exit(1)
    }
    do {
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    } catch {
        print("\(name): \(error)")
        exit(1)
    }
}
print("PNG 10개를 \(folder.path) 에 그렸다")
