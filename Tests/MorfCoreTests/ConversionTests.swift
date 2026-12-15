import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MorfCore

final class ConversionTests: XCTestCase {
    func testFileCategoryDetection() {
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/photo.PNG")), .image)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/photo.heic")), .image)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/clip.mkv")), .video)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/clip.MOV")), .video)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/song.flac")), .audio)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/song.mp3")), .audio)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/doc.docx")), .document)
        XCTAssertEqual(FileCategory.category(for: URL(fileURLWithPath: "/tmp/invoice.PDF")), .pdf)
        XCTAssertNil(FileCategory.category(for: URL(fileURLWithPath: "/tmp/folder/", isDirectory: true)))
        XCTAssertNil(FileCategory.category(for: URL(fileURLWithPath: "/tmp/archive.zip")))
        XCTAssertNil(FileCategory.category(for: URL(fileURLWithPath: "/tmp/README")))
    }

    func testMenuPlanFiltersCurrentFormatAndGroupsVideoAudioExtraction() throws {
        let singleJpeg = [URL(fileURLWithPath: "/tmp/photo.jpeg")]
        let imageGroups = try XCTUnwrap(ConversionMenuPlan.menuGroups(for: singleJpeg))
        XCTAssertEqual(imageGroups.count, 1)
        let imageFormats = imageGroups[0].map(\.format)
        XCTAssertFalse(imageFormats.contains(.jpeg))
        XCTAssertTrue(imageFormats.contains(.png))
        XCTAssertTrue(imageFormats.contains(.webp))
        XCTAssertTrue(imageFormats.contains(.pdf))

        // Mixed extensions in same category keep both formats so the batch can be unified.
        let mixedImages = [URL(fileURLWithPath: "/tmp/a.jpg"), URL(fileURLWithPath: "/tmp/b.png")]
        let mixedGroups = try XCTUnwrap(ConversionMenuPlan.menuGroups(for: mixedImages))
        XCTAssertTrue(mixedGroups[0].map(\.format).contains(.jpeg))
        XCTAssertTrue(mixedGroups[0].map(\.format).contains(.png))

        // Video menu has video formats in group 0 and audio extraction in group 1.
        let video = [URL(fileURLWithPath: "/tmp/movie.mp4")]
        let videoGroups = try XCTUnwrap(ConversionMenuPlan.menuGroups(for: video))
        XCTAssertEqual(videoGroups.count, 2)
        XCTAssertFalse(videoGroups[0].map(\.format).contains(.mp4))
        XCTAssertTrue(videoGroups[0].map(\.format).contains(.mov))
        XCTAssertTrue(videoGroups[0].map(\.format).contains(.gif))
        XCTAssertEqual(videoGroups[1].map(\.format), [.mp3, .m4a, .wav])

        // PDF menu offers image formats and excludes PDF.
        let pdf = [URL(fileURLWithPath: "/tmp/slides.pdf")]
        let pdfGroups = try XCTUnwrap(ConversionMenuPlan.menuGroups(for: pdf))
        XCTAssertEqual(pdfGroups.count, 1)
        XCTAssertEqual(pdfGroups[0].map(\.format), [.png, .jpeg, .webp, .heic, .tiff])

        // Mixed categories return nil.
        XCTAssertNil(ConversionMenuPlan.menuGroups(for: [
            URL(fileURLWithPath: "/tmp/a.png"),
            URL(fileURLWithPath: "/tmp/b.mp4"),
        ]))
        XCTAssertNil(ConversionMenuPlan.menuGroups(for: []))
    }

    func testConvertRequestRoundTripAndValidation() throws {
        let urls = [
            URL(fileURLWithPath: "/tmp/a #?&%=+ café/photo\"'\n.png"),
            URL(fileURLWithPath: "/tmp/second.heic"),
        ]
        let request = try XCTUnwrap(ConvertRequest.url(for: urls, format: .webp))
        let parsed = try XCTUnwrap(ConvertRequest.parse(from: request))
        XCTAssertEqual(parsed.format, .webp)
        XCTAssertEqual(parsed.urls.map(\.path), urls.map(\.path))

        for malformed in [
            "open-in-ghostty://convert?path=/tmp/a.png",
            "open-in-ghostty://convert?format=unknown&path=/tmp/a.png",
            "open-in-ghostty://convert?format=png",
            "open-in-ghostty://convert?format=png&path=relative.jpg",
            "open-in-ghostty://convert?format=png&format=jpeg&path=/tmp/a.jpg",
            "open-in-ghostty://convert?format=png&path=/tmp/a.jpg&extra=1",
            "https://convert?format=png&path=/tmp/a.jpg",
        ] {
            XCTAssertNil(ConvertRequest.parse(from: URL(string: malformed)!), "Expected nil for \(malformed)")
        }
    }

    func testOutputPathResolverAvoidsOverwritingExistingFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("photo.png")
        let first = OutputPathResolver.uniqueOutputURL(for: input, format: .jpeg)
        XCTAssertEqual(first.lastPathComponent, "photo.jpg")

        try Data("existing".utf8).write(to: first)
        let second = OutputPathResolver.uniqueOutputURL(for: input, format: .jpeg)
        XCTAssertEqual(second.lastPathComponent, "photo (2).jpg")

        try Data("existing 2".utf8).write(to: second)
        let third = OutputPathResolver.uniqueOutputURL(for: input, format: .jpeg)
        XCTAssertEqual(third.lastPathComponent, "photo (3).jpg")

        // Multi-page PDF page naming and collision avoidance.
        let pdfInput = dir.appendingPathComponent("deck.pdf")
        let pages3 = OutputPathResolver.uniquePageOutputURLs(for: pdfInput, pageCount: 3, format: .png)
        XCTAssertEqual(pages3.map(\.lastPathComponent), [
            "deck - Page 1.png",
            "deck - Page 2.png",
            "deck - Page 3.png",
        ])
        try Data("page 2".utf8).write(to: pages3[1])
        let pages3Retry = OutputPathResolver.uniquePageOutputURLs(for: pdfInput, pageCount: 3, format: .png)
        XCTAssertEqual(pages3Retry.map(\.lastPathComponent), [
            "deck (2) - Page 1.png",
            "deck (2) - Page 2.png",
            "deck (2) - Page 3.png",
        ])

        let pages10 = OutputPathResolver.uniquePageOutputURLs(for: pdfInput, pageCount: 10, format: .jpeg)
        XCTAssertEqual(pages10.first?.lastPathComponent, "deck - Page 01.jpg")
        XCTAssertEqual(pages10.last?.lastPathComponent, "deck - Page 10.jpg")
    }

    func testMenuTagAndTitleLookup() {
        for format in ConversionFormat.allCases {
            XCTAssertEqual(ConversionFormat.from(menuTag: format.menuTag), format)
            XCTAssertEqual(ConversionFormat.from(menuTitle: format.displayName), format)
        }
        XCTAssertEqual(ConversionFormat.from(menuTitle: "MP3 (Audio)"), .mp3)
        XCTAssertNil(ConversionFormat.from(menuTag: 0))
    }

    func testConvertImageFormatsEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngURL = dir.appendingPathComponent("sample.png")
        try writeSamplePNG(to: pngURL)

        let converter = FileConverter()
        for target: ConversionFormat in [.jpeg, .tiff, .gif, .heic, .pdf] {
            let converted = try await converter.convert(inputURL: pngURL, to: target)
            let output = try XCTUnwrap(converted)
            XCTAssertEqual(output.pathExtension, target.fileExtension)
            let data = try Data(contentsOf: output)
            XCTAssertGreaterThan(data.count, 0, "Expected non-empty output for \(target)")
        }

        if converter.cwebpURL != nil || converter.ffmpegURL != nil {
            let convertedWebP = try await converter.convert(inputURL: pngURL, to: .webp)
            let webp = try XCTUnwrap(convertedWebP)
            XCTAssertEqual(webp.pathExtension, "webp")
            XCTAssertGreaterThan(try Data(contentsOf: webp).count, 0)
        }

        // Skipping when already in target format.
        let skipped = try await converter.convert(inputURL: pngURL, to: .png, skipIfAlreadyInFormat: true)
        XCTAssertNil(skipped)
    }

    func testConvertPDFToImagesEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let singlePagePDF = dir.appendingPathComponent("single.pdf")
        try writeSamplePDF(to: singlePagePDF, pageCount: 1)

        let converter = FileConverter()
        for target: ConversionFormat in [.png, .jpeg, .tiff, .heic] {
            let outputs = try await converter.convertAll(inputURL: singlePagePDF, to: target)
            XCTAssertEqual(outputs.count, 1)
            let output = try XCTUnwrap(outputs.first)
            XCTAssertEqual(output.lastPathComponent, "single.\(target.fileExtension)")
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
            let rendered = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(rendered.width, 200)
            XCTAssertEqual(rendered.height, 100)
        }

        let multiPagePDF = dir.appendingPathComponent("slides.pdf")
        try writeSamplePDF(to: multiPagePDF, pageCount: 3)
        let pageOutputs = try await converter.convertAll(inputURL: multiPagePDF, to: .png)
        XCTAssertEqual(pageOutputs.map(\.lastPathComponent), [
            "slides - Page 1.png",
            "slides - Page 2.png",
            "slides - Page 3.png",
        ])
        for output in pageOutputs {
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
        }

        if converter.cwebpURL != nil || converter.ffmpegURL != nil {
            let webpOutputs = try await converter.convertAll(inputURL: singlePagePDF, to: .webp)
            XCTAssertEqual(webpOutputs.count, 1)
            XCTAssertEqual(webpOutputs[0].pathExtension, "webp")
            XCTAssertGreaterThan(try Data(contentsOf: webpOutputs[0]).count, 0)
        }
    }

    func testConvertDocumentEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txtURL = dir.appendingPathComponent("note.txt")
        try Data("Hello musfixes conversion!".utf8).write(to: txtURL)

        let converter = FileConverter()
        for target: ConversionFormat in [.html, .rtf, .docx] {
            let converted = try await converter.convert(inputURL: txtURL, to: target)
            let output = try XCTUnwrap(converted)
            XCTAssertEqual(output.pathExtension, target.fileExtension)
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
        }
    }

    func testConvertAudioAndVideoEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("tone.wav")
        try writeSilentWAV(to: wavURL)

        let converter = FileConverter()
        // Native afconvert / ffmpeg audio targets
        for target: ConversionFormat in [.m4a, .aiff, .flac] {
            let converted = try await converter.convert(inputURL: wavURL, to: target)
            let output = try XCTUnwrap(converted)
            XCTAssertEqual(output.pathExtension, target.fileExtension)
            XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
        }

        if let ffmpeg = converter.ffmpegURL {
            // Audio targets requiring ffmpeg
            for target: ConversionFormat in [.mp3, .ogg] {
                let converted = try await converter.convert(inputURL: wavURL, to: target)
                let output = try XCTUnwrap(converted)
                XCTAssertEqual(output.pathExtension, target.fileExtension)
                XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
            }

            // Generate a tiny 0.5s synthetic MP4 video and convert it.
            let mp4URL = dir.appendingPathComponent("clip.mp4")
            let proc = Process()
            proc.executableURL = ffmpeg
            proc.arguments = [
                "-v", "error", "-y",
                "-f", "lavfi", "-i", "color=c=blue:s=64x64:d=0.5",
                "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono",
                "-t", "0.5",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                mp4URL.path,
            ]
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)

            for target: ConversionFormat in [.mov, .webm, .mkv, .gif, .mp3, .m4a, .wav] {
                let converted = try await converter.convert(inputURL: mp4URL, to: target)
                let output = try XCTUnwrap(converted)
                XCTAssertEqual(output.pathExtension, target.fileExtension)
                XCTAssertGreaterThan(try Data(contentsOf: output).count, 0)
            }
        }
    }

    func testConversionPreferencesPersistenceAndClamping() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let raw = ConversionPreferences(
            jpegQuality: 1.5,
            webpQuality: 0.01,
            heicQuality: 0.80,
            compressQuality: 0.99,
            customResizeMaxDimension: 4,
            pdfDPI: 900,
            stripMetadataOnConvert: true,
            moveOriginalsToTrash: true,
            revealConvertedFiles: true
        )
        let fileURL = dir.appendingPathComponent("conversion-preferences.json")
        try raw.save(to: [fileURL])

        let loaded = ConversionPreferences.load(from: fileURL)
        XCTAssertEqual(loaded.jpegQuality, 1.0)
        XCTAssertEqual(loaded.webpQuality, 0.1)
        XCTAssertEqual(loaded.heicQuality, 0.80)
        XCTAssertEqual(loaded.compressQuality, 0.95)
        XCTAssertEqual(loaded.customResizeMaxDimension, 16)
        XCTAssertEqual(loaded.pdfDPI, 600)
        XCTAssertTrue(loaded.stripMetadataOnConvert)
        XCTAssertTrue(loaded.moveOriginalsToTrash)
        XCTAssertTrue(loaded.revealConvertedFiles)
        XCTAssertEqual(loaded.quality(for: .jpeg), 1.0)
        XCTAssertNil(loaded.quality(for: .png))
    }

    func testImageActionAndOptionsRequestsRoundTrip() throws {
        let urls = [
            URL(fileURLWithPath: "/tmp/folder with spaces/photo.jpg"),
            URL(fileURLWithPath: "/tmp/second.png"),
        ]
        for action: ImageAction in [
            .compress(quality: nil),
            .compress(quality: 0.65),
            .stripMetadata,
            .resize(.scalePercent(50)),
            .resize(.maxDimension(1920)),
            .resize(.exact(width: 800, height: 600)),
        ] {
            let url = try XCTUnwrap(ImageActionRequest.url(for: urls, action: action))
            let parsed = try XCTUnwrap(ImageActionRequest.parse(from: url))
            XCTAssertEqual(parsed.action, action)
            XCTAssertEqual(parsed.urls.map(\.path), urls.map(\.path))
        }

        for kind: ImageDialogKind in [.resize, .compress] {
            let url = try XCTUnwrap(ImageDialogRequest.url(for: urls, kind: kind))
            let parsed = try XCTUnwrap(ImageDialogRequest.parse(from: url))
            XCTAssertEqual(parsed.kind, kind)
            XCTAssertEqual(parsed.urls.map(\.path), urls.map(\.path))
        }
        XCTAssertNil(ImageDialogRequest.parse(from: URL(string: "morf://image-dialog?kind=bogus&path=/tmp/a.jpg")!))

        for malformed in [
            "morf://image-action?path=/tmp/a.jpg",
            "morf://image-action?action=bogus&path=/tmp/a.jpg",
            "morf://image-action?action=resize-percent:0&path=/tmp/a.jpg",
            "morf://image-action?action=resize-max:5&path=/tmp/a.jpg",
            "morf://image-action?action=resize-exact:10x10&path=/tmp/a.jpg",
            "morf://image-action?action=compress&path=relative.jpg",
        ] {
            XCTAssertNil(ImageActionRequest.parse(from: URL(string: malformed)!), "Expected nil for \(malformed)")
        }

        let optionsURL = try XCTUnwrap(ConvertRequest.optionsURL(for: urls))
        let parsedOptions = try XCTUnwrap(ConvertRequest.parseOptions(from: optionsURL))
        XCTAssertNil(parsedOptions.format)
        XCTAssertEqual(parsedOptions.urls.map(\.path), urls.map(\.path))

        let optionsWithFormatURL = try XCTUnwrap(ConvertRequest.optionsURL(for: urls, format: .webp))
        let parsedWithFormat = try XCTUnwrap(ConvertRequest.parseOptions(from: optionsWithFormatURL))
        XCTAssertEqual(parsedWithFormat.format, .webp)
        XCTAssertEqual(parsedWithFormat.urls.map(\.path), urls.map(\.path))

        XCTAssertTrue(ConvertRequest.isSettingsRequest(try XCTUnwrap(ConvertRequest.settingsURL)))
        XCTAssertFalse(ConvertRequest.isSettingsRequest(optionsURL))
    }

    func testImageActionMenuPlanAndResizeCalculations() throws {
        let images = [URL(fileURLWithPath: "/tmp/a.jpg"), URL(fileURLWithPath: "/tmp/b.png")]
        let defaultGroups = try XCTUnwrap(ImageActionMenuPlan.menuGroups(for: images, preferences: ConversionPreferences()))
        XCTAssertEqual(defaultGroups.count, 2)
        XCTAssertEqual(defaultGroups[0].map(\.action), [.compress(quality: nil), .stripMetadata])
        XCTAssertEqual(defaultGroups[1].map(\.action), [
            .resize(.scalePercent(50)),
            .resize(.scalePercent(25)),
            .resize(.maxDimension(1920)),
            .resize(.maxDimension(1280)),
            .resize(.maxDimension(800)),
        ])

        var customPrefs = ConversionPreferences()
        customPrefs.customResizeMaxDimension = 2560
        let customGroups = try XCTUnwrap(ImageActionMenuPlan.menuGroups(for: images, preferences: customPrefs))
        XCTAssertEqual(customGroups[1].map(\.action), [
            .resize(.scalePercent(50)),
            .resize(.scalePercent(25)),
            .resize(.maxDimension(2560)),
            .resize(.maxDimension(1920)),
            .resize(.maxDimension(1280)),
            .resize(.maxDimension(800)),
        ])

        XCTAssertNil(ImageActionMenuPlan.menuGroups(for: [URL(fileURLWithPath: "/tmp/doc.pdf")]))

        let half = ImageResizeMode.scalePercent(50).targetSize(forWidth: 200, height: 100)
        XCTAssertEqual(half.width, 100)
        XCTAssertEqual(half.height, 50)

        let capped = ImageResizeMode.maxDimension(100).targetSize(forWidth: 400, height: 200)
        XCTAssertEqual(capped.width, 100)
        XCTAssertEqual(capped.height, 50)

        let noUpscale = ImageResizeMode.maxDimension(1920).targetSize(forWidth: 400, height: 200)
        XCTAssertEqual(noUpscale.width, 400)
        XCTAssertEqual(noUpscale.height, 200)
    }

    func testImageResizeCompressAndStripMetadataEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegURL = dir.appendingPathComponent("camera.jpg")
        try writeSampleJPEGWithMetadata(to: jpegURL, width: 200, height: 100, orientation: 6)

        // Oriented image info accounts for orientation 6 (200x100 -> 100x200).
        let info = try XCTUnwrap(FileConverter.imageInfo(for: jpegURL))
        XCTAssertEqual(info.width, 100)
        XCTAssertEqual(info.height, 200)
        XCTAssertGreaterThan(info.fileSizeBytes, 0)

        let converter = FileConverter()

        // Strip metadata: removes EXIF/GPS and bakes orientation 6 (200x100 -> 100x200).
        let cleaned = try await converter.performImageAction(.stripMetadata, on: jpegURL)
        XCTAssertEqual(cleaned.lastPathComponent, "camera (clean).jpg")
        let cleanedSource = try XCTUnwrap(CGImageSourceCreateWithURL(cleaned as CFURL, nil))
        let cleanedProps = CGImageSourceCopyPropertiesAtIndex(cleanedSource, 0, nil) as? [CFString: Any]
        XCTAssertNil(cleanedProps?[kCGImagePropertyGPSDictionary])
        let cleanedExif = cleanedProps?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(cleanedExif?[kCGImagePropertyExifUserComment])
        let cleanedImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(cleanedSource, 0, nil))
        XCTAssertEqual(cleanedImage.width, 100)
        XCTAssertEqual(cleanedImage.height, 200)

        // Resize 50% (after orientation 6 -> 100x200 -> 50x100).
        let resizedHalf = try await converter.performImageAction(.resize(.scalePercent(50)), on: jpegURL)
        XCTAssertEqual(resizedHalf.lastPathComponent, "camera (50%).jpg")
        let halfImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            try XCTUnwrap(CGImageSourceCreateWithURL(resizedHalf as CFURL, nil)), 0, nil
        ))
        XCTAssertEqual(halfImage.width, 50)
        XCTAssertEqual(halfImage.height, 100)

        // Resize max dimension 100px (100x200 -> 50x100).
        let resizedMax = try await converter.performImageAction(.resize(.maxDimension(100)), on: jpegURL)
        XCTAssertEqual(resizedMax.lastPathComponent, "camera (100px).jpg")
        let maxImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            try XCTUnwrap(CGImageSourceCreateWithURL(resizedMax as CFURL, nil)), 0, nil
        ))
        XCTAssertEqual(maxImage.width, 50)
        XCTAssertEqual(maxImage.height, 100)

        // Compress JPEG at low quality shrinks file size compared to high-quality original.
        let compressed = try await converter.performImageAction(.compress(quality: 0.25), on: jpegURL)
        XCTAssertEqual(compressed.lastPathComponent, "camera (compressed).jpg")
        let originalSize = try Data(contentsOf: jpegURL).count
        let compressedSize = try Data(contentsOf: compressed).count
        XCTAssertLessThan(compressedSize, originalSize)

        // Compress PNG outputs JPEG with (compressed) suffix.
        let pngURL = dir.appendingPathComponent("shot.png")
        try writeSamplePNG(to: pngURL)
        let compressedPNG = try await converter.performImageAction(.compress(quality: 0.7), on: pngURL)
        XCTAssertEqual(compressedPNG.lastPathComponent, "shot (compressed).jpg")
        XCTAssertGreaterThan(try Data(contentsOf: compressedPNG).count, 0)
    }

    func testConvertWithCustomPreferencesEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("card.pdf")
        try writeSamplePDF(to: pdfURL, pageCount: 1)

        let converter = FileConverter()
        let lowDPIPrefs = ConversionPreferences(pdfDPI: 72)
        let lowOutputs = try await converter.convertAll(
            inputURL: pdfURL,
            to: .png,
            options: ConversionOptions(preferences: lowDPIPrefs)
        )
        let lowImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            try XCTUnwrap(CGImageSourceCreateWithURL(try XCTUnwrap(lowOutputs.first) as CFURL, nil)), 0, nil
        ))
        XCTAssertEqual(lowImage.width, 100)
        XCTAssertEqual(lowImage.height, 50)

        let highDPIPrefs = ConversionPreferences(pdfDPI: 216)
        let highOutputs = try await converter.convertAll(
            inputURL: pdfURL,
            to: .png,
            options: ConversionOptions(preferences: highDPIPrefs)
        )
        let highImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            try XCTUnwrap(CGImageSourceCreateWithURL(try XCTUnwrap(highOutputs.first) as CFURL, nil)), 0, nil
        ))
        XCTAssertEqual(highImage.width, 300)
        XCTAssertEqual(highImage.height, 150)

        // Convert JPEG with custom resize + strip metadata override.
        let jpegURL = dir.appendingPathComponent("photo.jpg")
        try writeSampleJPEGWithMetadata(to: jpegURL, width: 200, height: 100, orientation: 1)
        let customConverted = try await converter.convert(
            inputURL: jpegURL,
            to: .jpeg,
            skipIfAlreadyInFormat: true,
            options: ConversionOptions(
                preferences: ConversionPreferences(),
                qualityOverride: 0.6,
                resize: .maxDimension(80),
                stripMetadataOverride: true
            )
        )
        let customOutput = try XCTUnwrap(customConverted)
        let outSource = try XCTUnwrap(CGImageSourceCreateWithURL(customOutput as CFURL, nil))
        let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any]
        XCTAssertNil(outProps?[kCGImagePropertyGPSDictionary])
        let outImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(outSource, 0, nil))
        XCTAssertEqual(outImage.width, 80)
        XCTAssertEqual(outImage.height, 40)
    }

    // MARK: - Helpers

    private func writeSampleJPEGWithMetadata(
        to url: URL,
        width: Int,
        height: Int,
        orientation: Int
    ) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                let r = CGFloat((x * 13 + y * 7) % 255) / 255.0
                let g = CGFloat((x * 5 + y * 19) % 255) / 255.0
                let b = CGFloat((x * 23 + y * 3) % 255) / 255.0
                context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: "Secret camera comment",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.3318,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.0312,
                kCGImagePropertyGPSLongitudeRef: "W",
            ],
        ]
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeSamplePNG(to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 0.8))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeSamplePDF(to url: URL, pageCount: Int) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 100, height: 50)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
        for page in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0.1 * CGFloat(page + 1), green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 10, y: 10, width: 80, height: 30))
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func writeSilentWAV(to url: URL) throws {
        // Minimal 0.25s 16-bit mono 44.1kHz PCM WAV file.
        let sampleRate: UInt32 = 44100
        let numSamples: UInt32 = sampleRate / 4
        let dataSize: UInt32 = numSamples * 2
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian, Array.init))
        data.append(contentsOf: "WAVEfmt ".utf8)
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init)) // PCM
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init)) // mono
        data.append(contentsOf: withUnsafeBytes(of: sampleRate.littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: (sampleRate * 2).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian, Array.init))
        data.append(contentsOf: "data".utf8)
        data.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian, Array.init))
        data.append(Data(count: Int(dataSize)))
        try data.write(to: url)
    }
}
