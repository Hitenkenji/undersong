// Frames from a screen recording, as small JPEGs: frames.swift <video> <start s> <step s> <count> <out dir>
import AppKit
import AVFoundation

let args = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let start = Double(args[2])!, step = Double(args[3])!, count = Int(args[4])!
let generator = AVAssetImageGenerator(asset: asset)
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero
generator.maximumSize = CGSize(width: 160, height: 400)
for i in 0..<count {
    let time = CMTime(seconds: start + Double(i) * step, preferredTimescale: 600)
    guard let image = try? generator.copyCGImage(at: time, actualTime: nil),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    else { continue }
    try? data.write(to: URL(fileURLWithPath: "\(args[5])/frame-\(String(format: "%02d", i)).jpg"))
}
