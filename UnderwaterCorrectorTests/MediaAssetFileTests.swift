//
//  MediaAssetFileTests.swift
//  UnderwaterCorrectorTests
//
//  File-backed MediaAsset: type inference, import copy, full-size photo decode
//  (with EXIF orientation baked in), video frame extraction and AVAsset access.
//

import XCTest
import AVFoundation
import UIKit
@testable import UnderwaterCorrector

final class MediaAssetFileTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaAssetFileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
        MediaAsset.clearImportedFiles()
    }

    // MARK: - Fixtures

    /// 640×480 JPEG tagged with EXIF orientation 6 (rotate 90° CW), so a correct
    /// decode yields a 480×640 upright image.
    private func writeRotatedJPEG() throws -> URL {
        let size = CGSize(width: 640, height: 480)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let base = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let rotated = UIImage(cgImage: base.cgImage!, scale: 1, orientation: .right)
        let url = scratch.appendingPathComponent("reef.jpg")
        try XCTUnwrap(rotated.jpegData(compressionQuality: 0.9)).write(to: url)
        return url
    }

    /// Ten-frame 320×240 H.264 .mov.
    private func writeShortMovie() async throws -> URL {
        let url = scratch.appendingPathComponent("dive.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 240
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pb)
            let buffer = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0x60, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    // MARK: - Tests

    func testPhotoFileDecodesFullSizeUpright() async throws {
        let url = try writeRotatedJPEG()
        let asset = MediaAsset(fileURL: url)
        XCTAssertEqual(asset.mediaType, .photo)
        XCTAssertEqual(asset.displayName, "reef.jpg")
        XCTAssertNil(asset.phAsset)

        let loaded = await asset.loadFullImage()
        let image = try XCTUnwrap(loaded)
        XCTAssertEqual(image.imageOrientation, .up)
        XCTAssertEqual(image.pixelSize, CGSize(width: 480, height: 640), "EXIF rotation not applied")
        let avAsset = await asset.loadAVAsset()
        XCTAssertNil(avAsset)
    }

    func testImportCopiesFileSoOriginalCanDisappear() async throws {
        let url = try writeRotatedJPEG()
        let asset = try MediaAsset.importFile(from: url)
        try FileManager.default.removeItem(at: url)

        let copy = try XCTUnwrap(asset.fileURL)
        XCTAssertNotEqual(copy, url)
        XCTAssertTrue(copy.path.hasPrefix(MediaAsset.importDirectory.path))
        let image = await asset.loadFullImage()
        XCTAssertNotNil(image)

        MediaAsset.clearImportedFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testVideoFileProvidesFramesAndAVAsset() async throws {
        let url = try await writeShortMovie()
        let asset = MediaAsset(fileURL: url)
        XCTAssertEqual(asset.mediaType, .video)

        let durationValue = await asset.getVideoDuration()
        let duration = try XCTUnwrap(durationValue)
        XCTAssertEqual(duration, 10.0 / 30.0, accuracy: 0.05)
        let frameRateValue = await asset.getVideoFrameRate()
        let frameRate = try XCTUnwrap(frameRateValue)
        XCTAssertEqual(frameRate, 30, accuracy: 0.5)

        let extracted = await asset.extractFrame(at: CMTime(seconds: 0.1, preferredTimescale: 600))
        let frame = try XCTUnwrap(extracted)
        XCTAssertEqual(frame.pixelSize, CGSize(width: 320, height: 240))
        let poster = await asset.loadFullImage()
        XCTAssertNotNil(poster, "loadFullImage should return a poster frame for videos")

        let avAssetValue = await asset.loadAVAsset()
        let avAsset = try XCTUnwrap(avAssetValue)
        let tracks = try await avAsset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }

    func testUnknownExtensionDefaultsToPhoto() {
        let url = scratch.appendingPathComponent("mystery.bin")
        XCTAssertEqual(MediaAsset(fileURL: url).mediaType, .photo)
        XCTAssertEqual(MediaAsset(fileURL: scratch.appendingPathComponent("clip.mp4")).mediaType, .video)
    }
}
