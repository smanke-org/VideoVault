// Prints what the square code in a picture says: swift Tools/readcode.swift <picture>
import AppKit
import CoreImage
let i = CIImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!, d = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])!
for f in d.features(in: i) { if let s = (f as? CIQRCodeFeature)?.messageString { print(s) } }
