import AVFoundation
import AppKit
let root = FileManager.default.currentDirectoryPath
let asset = AVURLAsset(url: URL(fileURLWithPath: "\(root)/static/video/hero.mp4"))
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
let cg = try gen.copyCGImage(at: CMTime(seconds: 2, preferredTimescale: 600), actualTime: nil)
// Bake a blue grade: black -> lighter blue, so no warm tones survive.
let ci = CIImage(cgImage: cg)
let f = CIFilter(name: "CIFalseColor")!
f.setValue(ci, forKey: kCIInputImageKey)
f.setValue(CIColor(red: 0, green: 0, blue: 0), forKey: "inputColor0")
f.setValue(CIColor(red: 0x3d / 255, green: 0x8b / 255, blue: 1), forKey: "inputColor1")
let ctx = CIContext()
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let data = ctx.jpegRepresentation(of: f.outputImage!, colorSpace: cs,
                                  options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])!
try data.write(to: URL(fileURLWithPath: "\(root)/ios/SilentHelp/Resources/brain-bg.jpg"))
print("ok \(cg.width)x\(cg.height)")
