//
//  UIImage+ColorExtraction.swift
//  Audia
//

import UIKit
import SwiftUI

extension UIImage {
    /// Extracts a list of dominant vibrant colors from the image.
    /// Returns a fallback set if extraction fails.
    func extractDominantColors() -> [Color] {
        let fallback = [Color(red: 0.16, green: 0.22, blue: 0.34), Color(red: 0.10, green: 0.14, blue: 0.24)]
        guard let cgImage = self.cgImage else { return fallback }

        let width = 24
        let height = 24
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        let bitsPerComponent = 8

        var rawData = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return fallback
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))

        struct Bucket {
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var weightSum: Double = 0
            var count: Int = 0
        }

        let levels = 12
        var buckets: [Int: Bucket] = [:]

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * bytesPerRow) + (x * bytesPerPixel)
                let a = Double(rawData[offset + 3]) / 255.0
                guard a > 0.8 else { continue }

                // Un-premultiply alpha for accurate color values
                let r = min(1.0, (Double(rawData[offset]) / 255.0) / a)
                let g = min(1.0, (Double(rawData[offset + 1]) / 255.0) / a)
                let b = min(1.0, (Double(rawData[offset + 2]) / 255.0) / a)

                let maxC = max(r, g, b)
                let minC = min(r, g, b)
                let sat = maxC == 0 ? 0 : (maxC - minC) / maxC
                let lum = 0.299 * r + 0.587 * g + 0.114 * b

                // Weight area strongly, slightly favoring lower/edge regions where the fade happens,
                // while penalizing near-white / near-black pixels so actual cover colors win.
                var w = 1.0
                if y >= height / 2 { w *= 1.25 }
                if lum > 0.86 || lum < 0.08 {
                    w *= 0.12
                } else {
                    w *= (0.35 + sat * 1.15)
                }

                let rq = min(levels - 1, Int(r * Double(levels - 1)))
                let gq = min(levels - 1, Int(g * Double(levels - 1)))
                let bq = min(levels - 1, Int(b * Double(levels - 1)))
                let key = (rq * levels * levels) + (gq * levels) + bq

                var bucket = buckets[key] ?? Bucket()
                bucket.rSum += r * w
                bucket.gSum += g * w
                bucket.bSum += b * w
                bucket.weightSum += w
                bucket.count += 1
                buckets[key] = bucket
            }
        }

        let ranked = buckets.values
            .filter { $0.weightSum > 0 }
            .sorted { $0.weightSum > $1.weightSum }

        guard let top = ranked.first else { return fallback }

        func normalizedRGB(from bucket: Bucket) -> (r: Double, g: Double, b: Double) {
            (bucket.rSum / bucket.weightSum, bucket.gSum / bucket.weightSum, bucket.bSum / bucket.weightSum)
        }

        func tunedPrimary(_ rgb: (r: Double, g: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
            var hue: CGFloat = 0
            var sat: CGFloat = 0
            var bri: CGFloat = 0
            var alpha: CGFloat = 0
            UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
            if sat > 0.12 {
                sat = max(sat, 0.55)
                bri = min(max(bri, 0.44), 0.76)
            } else {
                bri = min(max(bri, 0.22), 0.36)
            }
            var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0
            UIColor(hue: hue, saturation: sat, brightness: bri, alpha: 1).getRed(&rr, green: &gg, blue: &bb, alpha: &alpha)
            return (Double(rr), Double(gg), Double(bb))
        }

        func deeperShade(of rgb: (r: Double, g: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
            var hue: CGFloat = 0
            var sat: CGFloat = 0
            var bri: CGFloat = 0
            var alpha: CGFloat = 0
            UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
            let nextSat = sat > 0.12 ? min(1.0, sat * 1.08) : sat
            let nextBri = max(0.14, bri * 0.76)
            var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0
            UIColor(hue: hue, saturation: nextSat, brightness: nextBri, alpha: 1).getRed(&rr, green: &gg, blue: &bb, alpha: &alpha)
            return (Double(rr), Double(gg), Double(bb))
        }

        let primaryRaw = normalizedRGB(from: top)
        let primary = tunedPrimary(primaryRaw)

        var secondary = deeperShade(of: primary)
        for candidate in ranked.dropFirst() {
            // Only adopt a second distinct color if it has substantial presence in the artwork
            guard candidate.weightSum >= top.weightSum * 0.35 else { break }
            let c = normalizedRGB(from: candidate)
            let dist = abs(c.r - primaryRaw.r) + abs(c.g - primaryRaw.g) + abs(c.b - primaryRaw.b)
            if dist > 0.35 {
                secondary = tunedPrimary(c)
                break
            }
        }

        return [
            Color(red: primary.r, green: primary.g, blue: primary.b),
            Color(red: secondary.r, green: secondary.g, blue: secondary.b)
        ]
    }

    func centerCroppedSquare() -> UIImage {
        guard let cgImage = self.cgImage else { return self }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        guard size.width > 0, size.height > 0 else { return self }

        let contentRect = trimmedContentRect(of: cgImage, size: size)
        let side = min(contentRect.width, contentRect.height)
        let square = CGRect(
            x: contentRect.origin.x + (contentRect.width - side) / 2,
            y: contentRect.origin.y + (contentRect.height - side) / 2,
            width: side,
            height: side
        )

        guard let cropped = cgImage.cropping(to: square) else { return self }
        return UIImage(cgImage: cropped, scale: self.scale, orientation: self.imageOrientation)
    }

    /// Scans the image at reduced resolution to find the bounding box of non-black content,
    /// removing uniform (black) borders
    private func trimmedContentRect(of cgImage: CGImage, size: CGSize) -> CGRect {
        let maxDim = 160
        let scale = min(1, CGFloat(maxDim) / max(size.width, size.height))
        let w = max(1, Int(size.width * scale))
        let h = max(1, Int(size.height * scale))

        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * w
        var raw = [UInt8](repeating: 0, count: w * h * bytesPerPixel)
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return CGRect(origin: .zero, size: size) }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let isBlack: (Int, Int) -> Bool = { x, y in
            let o = y * bytesPerRow + x * bytesPerPixel
            let r = Double(raw[o]) / 255
            let g = Double(raw[o + 1]) / 255
            let b = Double(raw[o + 2]) / 255
            return (r + g + b) / 3 < 0.08
        }

        let blackRatioThreshold = 0.9

        func columnIsBorder(_ x: Int) -> Bool {
            var black = 0
            for y in 0..<h where isBlack(x, y) { black += 1 }
            return Double(black) / Double(h) >= blackRatioThreshold
        }
        func rowIsBorder(_ y: Int) -> Bool {
            var black = 0
            for x in 0..<w where isBlack(x, y) { black += 1 }
            return Double(black) / Double(w) >= blackRatioThreshold
        }

        var minX = 0
        while minX < w && columnIsBorder(minX) { minX += 1 }
        var maxX = w - 1
        while maxX > minX && columnIsBorder(maxX) { maxX -= 1 }
        var minY = 0
        while minY < h && rowIsBorder(minY) { minY += 1 }
        var maxY = h - 1
        while maxY > minY && rowIsBorder(maxY) { maxY -= 1 }

        guard maxX > minX, maxY > minY else { return CGRect(origin: .zero, size: size) }

        let rx = CGFloat(minX) / scale
        let ry = CGFloat(minY) / scale
        let rw = CGFloat(maxX - minX + 1) / scale
        let rh = CGFloat(maxY - minY + 1) / scale
        return CGRect(x: rx, y: ry, width: rw, height: rh)
    }
}
