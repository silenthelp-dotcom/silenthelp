import AVFoundation
import AppKit
let root = FileManager.default.currentDirectoryPath
let asset = AVURLAsset(url: URL(fileURLWithPath: "\(root)/static/video/hero.mp4"))
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
let cg = try gen.copyCGImage(at: CMTime(seconds: 2, preferredTimescale: 600), actualTime: nil)
let rep = NSBitmapImageRep(cgImage: cg)
let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
try data.write(to: URL(fileURLWithPath: "\(root)/ios/SilentHelp/Resources/brain-bg.jpg"))
print("ok \(cg.width)x\(cg.height)")
