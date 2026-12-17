//
//  RegressionGridTests.swift
//  UnderwaterCorrectorTests
//
//  Renders before / after / mask-overlay rows for every image in RegressionImages/
//  and writes them (plus a contact sheet) to $UW_REGRESSION_OUTPUT. Run via
//  scripts/regression_grid.sh. Images are processed through the exact editor path
//  (normalise → Vision mask → FilterProcessor.processImage) at the default settings
//  and at two alternative depths, so coefficient changes can be judged side by side.
//

import XCTest
import CoreImage
import UIKit
@testable import UnderwaterCorrector

final class RegressionGridTests: XCTestCase {
    private struct Variant {
        let label: String
        let settings: SimpleFilterSettings
    }

    func testRenderRegressionGrid() async throws {
        let bundle = Bundle(for: RegressionGridTests.self)
        let urls = Self.referenceImageURLs(in: bundle)
        try XCTSkipIf(urls.isEmpty, "No reference images in RegressionImages/ (see RegressionImages/README.md)")

        let outputDir = Self.outputDirectory()
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var rows: [UIImage] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url), let source = UIImage(data: data) else {
                XCTFail("Unreadable image \(url.lastPathComponent)")
                continue
            }
            let row = try await Self.renderRow(for: source, name: url.deletingPathExtension().lastPathComponent)
            rows.append(row)
            let rowURL = outputDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "_grid.png")
            try row.pngData()?.write(to: rowURL)
            add(XCTAttachment(image: row))
        }

        let sheet = Self.stack(rows, spacing: 16, background: .black)
        let sheetURL = outputDir.appendingPathComponent("contact_sheet.png")
        try sheet.pngData()?.write(to: sheetURL)
        let attachment = XCTAttachment(image: sheet)
        attachment.name = "contact_sheet"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("RegressionGrid: wrote \(rows.count) rows to \(outputDir.path)")
    }

    // MARK: - Rendering

    private static func renderRow(for source: UIImage, name: String) async throws -> UIImage {
        let input = source.normalizedUp(maxPixelDimension: 1024)
        let processor = FilterProcessor.shared

        var rawMask: CIImage?
        var maskLabel = "no mask"
        do {
            let result = try await SemanticMaskProvider.shared.generateMask(from: input)
            rawMask = result.mask
            maskLabel = "\(result.source.rawValue) ×\(result.instanceCount)"
        } catch {
            maskLabel = "mask: \(error.localizedDescription)"
        }

        let variants: [Variant] = [
            Variant(label: "default 40 ft", settings: .fromDepth(40, profile: .caribbeanWarm)),
            Variant(label: "15 ft", settings: .fromDepth(15, profile: .caribbeanWarm)),
            Variant(label: "80 ft", settings: .fromDepth(80, profile: .caribbeanWarm)),
        ]

        var tiles: [(String, UIImage)] = [("original", input)]
        for variant in variants {
            let params = variant.settings.toFilterParameters()
            let options = variant.settings.toFilterOptions()
            let output = try await processor.processImage(
                input,
                parameters: params,
                options: options,
                semanticMask: rawMask
            )
            tiles.append((variant.label, output))
        }
        if let rawMask, let ciSource = input.ciImageForPipeline() {
            let composite = SemanticMaskProvider.compositeMask(from: ciSource, rawMask: rawMask, refineMask: true)
            if let overlay = SemanticMaskProvider.shared.makeDebugOverlay(source: input, mask: composite) {
                tiles.append((maskLabel, overlay))
            }
        }

        let labelled = tiles.map { label(tile: $0.1, text: $0.0) }
        return label(
            tile: stackHorizontally(labelled, spacing: 8, background: .black),
            text: "\(name) · \(maskLabel)",
            atTop: true
        )
    }

    private static func label(tile: UIImage, text: String, atTop: Bool = false) -> UIImage {
        let padding: CGFloat = 28
        let size = CGSize(width: tile.size.width, height: tile.size.height + padding)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let imageY: CGFloat = atTop ? padding : 0
            tile.draw(in: CGRect(x: 0, y: imageY, width: tile.size.width, height: tile.size.height))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 16, weight: .medium),
                .foregroundColor: UIColor.white
            ]
            let textY: CGFloat = atTop ? 4 : tile.size.height + 4
            (text as NSString).draw(at: CGPoint(x: 8, y: textY), withAttributes: attributes)
        }
    }

    private static func stackHorizontally(_ images: [UIImage], spacing: CGFloat, background: UIColor) -> UIImage {
        let height = images.map(\.size.height).max() ?? 1
        let width = images.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, images.count - 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            background.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var x: CGFloat = 0
            for image in images {
                image.draw(in: CGRect(x: x, y: 0, width: image.size.width, height: image.size.height))
                x += image.size.width + spacing
            }
        }
    }

    private static func stack(_ images: [UIImage], spacing: CGFloat, background: UIColor) -> UIImage {
        let width = images.map(\.size.width).max() ?? 1
        let height = images.reduce(0) { $0 + $1.size.height } + spacing * CGFloat(max(0, images.count - 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            background.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var y: CGFloat = 0
            for image in images {
                image.draw(in: CGRect(x: 0, y: y, width: image.size.width, height: image.size.height))
                y += image.size.height + spacing
            }
        }
    }

    // MARK: - Locations

    private static func referenceImageURLs(in bundle: Bundle) -> [URL] {
        let extensions = ["jpg", "jpeg", "png", "heic", "HEIC", "JPG", "JPEG", "PNG"]
        var urls: [URL] = []
        for ext in extensions {
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: "RegressionImages") ?? []
            urls += bundle.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []
        }
        var seen = Set<String>()
        return urls
            .filter { seen.insert($0.lastPathComponent).inserted }
            .filter { !$0.lastPathComponent.hasPrefix("AppIcon") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func outputDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["UW_REGRESSION_OUTPUT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("UnderwaterCorrectorRegression", isDirectory: true)
    }
}
