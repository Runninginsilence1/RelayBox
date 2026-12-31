import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Pure CoreImage QR code view shared between iOS and macOS (zero third-party dependencies).
public struct QRCodeView: View {
    public let content: String
    public let size: CGFloat

    public init(content: String, size: CGFloat = 220) {
        self.content = content
        self.size = size
    }

    public var body: some View {
        Group {
            if let cgImage = Self.generateCGImage(from: content) {
                #if os(iOS)
                Image(uiImage: UIImage(cgImage: cgImage))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                #elseif os(macOS)
                Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: size, height: size)))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                #endif
            } else {
                Text("二维码生成失败").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
    }

    private static func generateCGImage(from string: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        return context.createCGImage(scaled, from: scaled.extent)
    }
}
