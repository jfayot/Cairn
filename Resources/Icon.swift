import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count > 3 else {
    fatalError("Usage: Icon.swift <source.png> <iconset directory> <output.icns>")
}
let source = URL(fileURLWithPath:CommandLine.arguments[1])
let dir = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
let icnsURL = URL(fileURLWithPath:CommandLine.arguments[3])
guard let file = CGImageSourceCreateWithURL(source as CFURL,nil),
      let image = CGImageSourceCreateImageAtIndex(file,0,nil),
      image.width == image.height, image.width >= 1024 else {
    fatalError("Expected a square icon source of at least 1024 pixels at \(source.path)")
}

// Start from a clean iconset so stale or invalid files cannot poison the bundle.
let fm = FileManager.default
if fm.fileExists(atPath:dir.path) { try fm.removeItem(at:dir) }
try fm.createDirectory(at:dir,withIntermediateDirectories:true)
let colorSpace = CGColorSpace(name:CGColorSpace.sRGB)!
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let size = points * scale
        let suffix = scale == 2 ? "@2x" : ""
        let url = dir.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        let context = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,
                                space:colorSpace,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        // The source tile occupies 90% of the canvas. Allow extra padding in the Dock.
        let bounds = CGRect(x:0,y:0,width:size,height:size)
        let inset = (CGFloat(size) * 0.05).rounded()
        context.interpolationQuality = .high
        context.draw(image,in:bounds.insetBy(dx:inset,dy:inset))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(destination,context.makeImage()!,nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(url.path)") }
    }
}

// Package the ten PNGs into a .icns file with the system iconset assembler.
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath:"/usr/bin/iconutil")
iconutil.arguments = ["-c","icns",dir.path,"-o",icnsURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(iconutil.terminationStatus) while writing \(icnsURL.path)")
}
