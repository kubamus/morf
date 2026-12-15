import SwiftUI

struct ConversionSettingsView: View {
    @ObservedObject var model: AppModel

    private var prefs: ConversionPreferences {
        model.conversionPreferences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Conversion Defaults").font(.headline)
                Spacer()
                Button("Reset Defaults") {
                    model.resetConversionPreferences()
                }
                .controlSize(.small)
            }

            Text("Starting values for per-file Resize, Compress, and Convert dialogs, and defaults for one-click Convert to actions.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Always show options before converting",
                    isOn: Binding(
                        get: { prefs.alwaysPromptConvertOptions },
                        set: { value in model.updateConversionPreferences { $0.alwaysPromptConvertOptions = value } }
                    )
                )
                Text("When enabled, clicking any format in Convert to opens the per-file options dialog pre-selected to that format.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 12) {
                Text("Default Image Quality").font(.subheadline.weight(.semibold))

                qualitySlider(
                    label: "JPEG",
                    value: Binding(
                        get: { prefs.jpegQuality },
                        set: { value in model.updateConversionPreferences { $0.jpegQuality = value } }
                    ),
                    range: 0.1...1.0
                )

                qualitySlider(
                    label: "WebP",
                    value: Binding(
                        get: { prefs.webpQuality },
                        set: { value in model.updateConversionPreferences { $0.webpQuality = value } }
                    ),
                    range: 0.1...1.0
                )

                qualitySlider(
                    label: "HEIC",
                    value: Binding(
                        get: { prefs.heicQuality },
                        set: { value in model.updateConversionPreferences { $0.heicQuality = value } }
                    ),
                    range: 0.1...1.0
                )

                Divider()

                qualitySlider(
                    label: "Compress",
                    value: Binding(
                        get: { prefs.compressQuality },
                        set: { value in model.updateConversionPreferences { $0.compressQuality = value } }
                    ),
                    range: 0.1...0.95
                )

                HStack(spacing: 10) {
                    Text("Default resize max edge")
                    Spacer()
                    TextField(
                        "1920",
                        value: Binding(
                            get: { prefs.customResizeMaxDimension },
                            set: { value in model.updateConversionPreferences { $0.customResizeMaxDimension = value } }
                        ),
                        format: .number.grouping(.never)
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .multilineTextAlignment(.trailing)
                    Text("px")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 12) {
                Text("PDF & Output Defaults").font(.subheadline.weight(.semibold))

                HStack {
                    Text("PDF export resolution")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { prefs.pdfDPI },
                            set: { value in model.updateConversionPreferences { $0.pdfDPI = value } }
                        )
                    ) {
                        Text("72 DPI (1×)").tag(72)
                        Text("144 DPI (2×)").tag(144)
                        Text("216 DPI (3×)").tag(216)
                        Text("300 DPI (Print)").tag(300)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                Toggle(
                    "Strip EXIF & GPS metadata when converting images",
                    isOn: Binding(
                        get: { prefs.stripMetadataOnConvert },
                        set: { value in model.updateConversionPreferences { $0.stripMetadataOnConvert = value } }
                    )
                )

                Toggle(
                    "Move originals to Trash after conversion",
                    isOn: Binding(
                        get: { prefs.moveOriginalsToTrash },
                        set: { value in model.updateConversionPreferences { $0.moveOriginalsToTrash = value } }
                    )
                )

                Toggle(
                    "Reveal converted files in Finder",
                    isOn: Binding(
                        get: { prefs.revealConvertedFiles },
                        set: { value in model.updateConversionPreferences { $0.revealConvertedFiles = value } }
                    )
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func qualitySlider(label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .frame(width: 66, alignment: .leading)
            Slider(value: value, in: range, step: 0.05)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
    }
}

// MARK: - Per-File Resize Dialog

struct ImageResizeDialogView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case percent = "Percent"
        case maxEdge = "Max Edge"
        case exact = "Exact"

        var id: String { rawValue }
    }

    let urls: [URL]
    let onCancel: () -> Void
    let onResize: (ImageResizeMode, ConversionPreferences) -> Void

    private let singleImageInfo: FileConverter.ImageInfo?
    private let initialPreferences: ConversionPreferences

    @State private var mode: Mode = .maxEdge
    @State private var percent: Double = 50
    @State private var maxEdge: Int
    @State private var exactWidth: Int
    @State private var exactHeight: Int
    @State private var lockAspectRatio: Bool = true
    @State private var stripMetadata: Bool
    @State private var moveOriginalsToTrash: Bool
    @State private var revealConvertedFiles: Bool

    init(
        urls: [URL],
        initialPreferences: ConversionPreferences,
        onCancel: @escaping () -> Void,
        onResize: @escaping (ImageResizeMode, ConversionPreferences) -> Void
    ) {
        self.urls = urls
        self.initialPreferences = initialPreferences.normalized()
        self.onCancel = onCancel
        self.onResize = onResize

        let info = urls.count == 1 ? urls.first.flatMap(FileConverter.imageInfo(for:)) : nil
        self.singleImageInfo = info

        _maxEdge = State(initialValue: initialPreferences.customResizeMaxDimension)
        _exactWidth = State(initialValue: info?.width ?? 1920)
        _exactHeight = State(initialValue: info?.height ?? 1080)
        _stripMetadata = State(initialValue: initialPreferences.stripMetadataOnConvert)
        _moveOriginalsToTrash = State(initialValue: initialPreferences.moveOriginalsToTrash)
        _revealConvertedFiles = State(initialValue: initialPreferences.revealConvertedFiles)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Resize Image\(urls.count > 1 ? "s" : "")")
                    .font(.headline)
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 6) {
                presetButton("50%") {
                    mode = .percent
                    percent = 50
                }
                presetButton("25%") {
                    mode = .percent
                    percent = 25
                }
                presetButton("1920 px") {
                    mode = .maxEdge
                    maxEdge = 1920
                }
                presetButton("1280 px") {
                    mode = .maxEdge
                    maxEdge = 1280
                }
                presetButton("800 px") {
                    mode = .maxEdge
                    maxEdge = 800
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch mode {
                case .percent:
                    HStack(spacing: 10) {
                        Text("Scale")
                        Slider(value: $percent, in: 10...100, step: 5)
                        Text("\(Int(percent.rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }

                case .maxEdge:
                    HStack {
                        Text("Max width or height")
                        Spacer()
                        TextField("1920", value: $maxEdge, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 86)
                            .multilineTextAlignment(.trailing)
                        Text("px")
                            .foregroundStyle(.secondary)
                    }

                case .exact:
                    HStack(spacing: 10) {
                        Text("Width")
                        TextField("1920", value: $exactWidth, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 76)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: exactWidth) { newWidth in
                                guard lockAspectRatio, let info = singleImageInfo, info.width > 0 else { return }
                                let computed = max(16, Int((Double(newWidth) * Double(info.height) / Double(info.width)).rounded()))
                                if computed != exactHeight {
                                    exactHeight = computed
                                }
                            }

                        Text("×").foregroundStyle(.secondary)

                        Text("Height")
                        TextField("1080", value: $exactHeight, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 76)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: exactHeight) { newHeight in
                                guard lockAspectRatio, let info = singleImageInfo, info.height > 0 else { return }
                                let computed = max(16, Int((Double(newHeight) * Double(info.width) / Double(info.height)).rounded()))
                                if computed != exactWidth {
                                    exactWidth = computed
                                }
                            }
                    }

                    if singleImageInfo != nil {
                        Toggle("Lock aspect ratio", isOn: $lockAspectRatio)
                            .font(.callout)
                    }
                }

                if let preview = dimensionPreviewText {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundStyle(.secondary)
                        Text(preview)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }

                Divider()

                Toggle("Strip EXIF & GPS metadata", isOn: $stripMetadata)
                Toggle("Move originals to Trash", isOn: $moveOriginalsToTrash)
                Toggle("Reveal resized files in Finder", isOn: $revealConvertedFiles)
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Resize") {
                    var prefs = initialPreferences
                    prefs.stripMetadataOnConvert = stripMetadata
                    prefs.moveOriginalsToTrash = moveOriginalsToTrash
                    prefs.revealConvertedFiles = revealConvertedFiles
                    onResize(currentResizeMode, prefs)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.small)
    }

    private var currentResizeMode: ImageResizeMode {
        switch mode {
        case .percent:
            return .scalePercent(Int(percent.rounded())).normalized
        case .maxEdge:
            return .maxDimension(maxEdge).normalized
        case .exact:
            return .exact(width: exactWidth, height: exactHeight).normalized
        }
    }

    private var headerSubtitle: String {
        if let info = singleImageInfo, let first = urls.first {
            return "\(first.lastPathComponent) · \(info.width) × \(info.height) px"
        }
        if urls.count == 1, let first = urls.first {
            return first.lastPathComponent
        }
        return "\(urls.count) images selected"
    }

    private var dimensionPreviewText: String? {
        guard let info = singleImageInfo else { return nil }
        let target = currentResizeMode.targetSize(forWidth: info.width, height: info.height)
        if target.width == info.width && target.height == info.height {
            return "Output: \(target.width) × \(target.height) px (unchanged)"
        }
        return "Output: \(info.width) × \(info.height) → \(target.width) × \(target.height) px"
    }
}

// MARK: - Per-File Compress Dialog

struct ImageCompressDialogView: View {
    let urls: [URL]
    let onCancel: () -> Void
    let onCompress: (Double, ConversionFormat, ConversionPreferences) -> Void

    private let initialPreferences: ConversionPreferences
    private let singleURL: URL?
    private let totalOriginalBytes: Int64

    @State private var selectedFormat: ConversionFormat
    @State private var quality: Double
    @State private var stripMetadata: Bool
    @State private var moveOriginalsToTrash: Bool
    @State private var revealConvertedFiles: Bool
    @State private var estimatedBytes: Int64?
    @State private var isEstimating = false

    private static let compressFormats: [ConversionFormat] = [.jpeg, .webp, .heic]

    init(
        urls: [URL],
        initialPreferences: ConversionPreferences,
        onCancel: @escaping () -> Void,
        onCompress: @escaping (Double, ConversionFormat, ConversionPreferences) -> Void
    ) {
        self.urls = urls
        self.initialPreferences = initialPreferences.normalized()
        self.onCancel = onCancel
        self.onCompress = onCompress
        self.singleURL = urls.count == 1 ? urls.first : nil

        let total = urls.reduce(Int64(0)) { sum, url in
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return sum + bytes
        }
        self.totalOriginalBytes = total

        let defaultFormat = urls.first.map(FileConverter.preferredCompressFormat(for:)) ?? .jpeg
        _selectedFormat = State(initialValue: defaultFormat)
        _quality = State(initialValue: initialPreferences.compressQuality)
        _stripMetadata = State(initialValue: initialPreferences.stripMetadataOnConvert)
        _moveOriginalsToTrash = State(initialValue: initialPreferences.moveOriginalsToTrash)
        _revealConvertedFiles = State(initialValue: initialPreferences.revealConvertedFiles)
    }

    private var estimateTaskID: String {
        "\(selectedFormat.rawValue)-\(Int((quality * 100).rounded()))-\(stripMetadata)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Compress Image\(urls.count > 1 ? "s" : "")")
                    .font(.headline)
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Format")
                    Spacer()
                    Picker("", selection: $selectedFormat) {
                        ForEach(Self.compressFormats, id: \.self) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                HStack(spacing: 10) {
                    Text("Quality")
                    Slider(value: $quality, in: 0.1...0.95, step: 0.05)
                    Text("\(Int((quality * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }

                if singleURL != nil {
                    HStack(spacing: 6) {
                        if isEstimating {
                            ProgressView()
                                .controlSize(.small)
                            Text("Estimating size…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else if let estimatedBytes, totalOriginalBytes > 0 {
                            let delta = Double(estimatedBytes - totalOriginalBytes) / Double(totalOriginalBytes) * 100.0
                            let deltaText = delta <= 0
                                ? "\(Int(delta.rounded()))%"
                                : "+\(Int(delta.rounded()))%"
                            Image(systemName: "doc.zipper")
                                .foregroundStyle(.secondary)
                            Text("\(Self.formatBytes(totalOriginalBytes)) → ~\(Self.formatBytes(estimatedBytes)) (\(deltaText))")
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(delta <= 0 ? Color.secondary : Color.orange)
                        }
                    }
                }

                Divider()

                Toggle("Strip EXIF & GPS metadata", isOn: $stripMetadata)
                Toggle("Move originals to Trash", isOn: $moveOriginalsToTrash)
                Toggle("Reveal compressed files in Finder", isOn: $revealConvertedFiles)
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Compress") {
                    var prefs = initialPreferences
                    prefs.stripMetadataOnConvert = stripMetadata
                    prefs.moveOriginalsToTrash = moveOriginalsToTrash
                    prefs.revealConvertedFiles = revealConvertedFiles
                    onCompress(quality, selectedFormat, prefs)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
        .task(id: estimateTaskID) {
            guard let url = singleURL else { return }
            isEstimating = true
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let format = selectedFormat
            let currentQuality = quality
            let strip = stripMetadata
            let bytes = await Task.detached(priority: .utility) {
                await FileConverter().estimateCompressedSize(
                    inputURL: url,
                    format: format,
                    quality: currentQuality,
                    stripMetadata: strip
                )
            }.value
            guard !Task.isCancelled else { return }
            estimatedBytes = bytes
            isEstimating = false
        }
    }

    private var headerSubtitle: String {
        let sizeText = totalOriginalBytes > 0 ? " · \(Self.formatBytes(totalOriginalBytes))" : ""
        if let first = singleURL {
            return "\(first.lastPathComponent)\(sizeText)"
        }
        return "\(urls.count) images selected\(sizeText)"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Per-File Convert with Options Dialog

struct CustomConvertView: View {
    enum ResizeChoice: String, CaseIterable, Identifiable {
        case original = "Original Size"
        case half = "50%"
        case quarter = "25%"
        case maxDimension = "Max Edge (px)"

        var id: String { rawValue }
    }

    let urls: [URL]
    let category: FileCategory
    let onCancel: () -> Void
    let onConvert: (ConversionFormat, ConversionOptions) -> Void

    @State private var selectedFormat: ConversionFormat
    @State private var quality: Double
    @State private var resizeChoice: ResizeChoice = .original
    @State private var maxDimension: Int
    @State private var pdfDPI: Int
    @State private var stripMetadata: Bool
    @State private var moveOriginalsToTrash: Bool
    @State private var revealConvertedFiles: Bool
    @State private var savedDefaultsFeedback = false

    private let initialPreferences: ConversionPreferences
    private let availableFormats: [ConversionFormat]
    private let singleImageInfo: FileConverter.ImageInfo?
    private let totalBytes: Int64

    init(
        urls: [URL],
        category: FileCategory,
        preferredFormat: ConversionFormat? = nil,
        initialPreferences: ConversionPreferences,
        onCancel: @escaping () -> Void,
        onConvert: @escaping (ConversionFormat, ConversionOptions) -> Void
    ) {
        self.urls = urls
        self.category = category
        self.initialPreferences = initialPreferences.normalized()
        self.onCancel = onCancel
        self.onConvert = onConvert

        let formats = Self.formats(for: category)
        self.availableFormats = formats
        self.singleImageInfo = (category == .image && urls.count == 1)
            ? urls.first.flatMap(FileConverter.imageInfo(for:))
            : nil
        self.totalBytes = urls.reduce(Int64(0)) { sum, url in
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return sum + bytes
        }

        let inputExts = Set(urls.map { $0.pathExtension.lowercased() })
        let defaultFormat: ConversionFormat
        if let preferredFormat, formats.contains(preferredFormat) {
            defaultFormat = preferredFormat
        } else {
            defaultFormat = formats.first { format in
                !inputExts.isSubset(of: format.sourceAliases)
            } ?? formats.first ?? .png
        }

        _selectedFormat = State(initialValue: defaultFormat)
        _quality = State(initialValue: initialPreferences.quality(for: defaultFormat) ?? 0.90)
        _maxDimension = State(initialValue: initialPreferences.customResizeMaxDimension)
        _pdfDPI = State(initialValue: initialPreferences.pdfDPI)
        _stripMetadata = State(initialValue: initialPreferences.stripMetadataOnConvert)
        _moveOriginalsToTrash = State(initialValue: initialPreferences.moveOriginalsToTrash)
        _revealConvertedFiles = State(initialValue: initialPreferences.revealConvertedFiles)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Convert with Options")
                    .font(.headline)
                Text(selectionSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Format")
                    Spacer()
                    Picker("", selection: $selectedFormat) {
                        ForEach(availableFormats, id: \.self) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    .onChange(of: selectedFormat) { newFormat in
                        if let defaultQuality = initialPreferences.quality(for: newFormat) {
                            quality = defaultQuality
                        }
                    }
                }

                if initialPreferences.quality(for: selectedFormat) != nil {
                    HStack(spacing: 10) {
                        Text("Quality")
                        Slider(value: $quality, in: 0.1...1.0, step: 0.05)
                        Text("\(Int((quality * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                if category == .image {
                    HStack {
                        Text("Resize")
                        Spacer()
                        Picker("", selection: $resizeChoice) {
                            ForEach(ResizeChoice.allCases) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }

                    if resizeChoice == .maxDimension {
                        HStack {
                            Text("Max width / height")
                            Spacer()
                            TextField("1920", value: $maxDimension, format: .number.grouping(.never))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 82)
                                .multilineTextAlignment(.trailing)
                            Text("px")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let preview = resizePreview {
                        Text(preview)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Strip EXIF & GPS metadata", isOn: $stripMetadata)
                }

                if category == .pdf {
                    HStack {
                        Text("Resolution")
                        Spacer()
                        Picker("", selection: $pdfDPI) {
                            Text("72 DPI (1×)").tag(72)
                            Text("144 DPI (2×)").tag(144)
                            Text("216 DPI (3×)").tag(216)
                            Text("300 DPI (Print)").tag(300)
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                }

                Divider()

                Toggle("Move originals to Trash", isOn: $moveOriginalsToTrash)
                Toggle("Reveal converted files in Finder", isOn: $revealConvertedFiles)
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Button(savedDefaultsFeedback ? "Saved as Defaults" : "Save as Defaults") {
                    saveCurrentAsDefaults()
                }
                .controlSize(.small)
                .disabled(savedDefaultsFeedback)

                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Convert") {
                    var prefs = initialPreferences
                    prefs.pdfDPI = pdfDPI
                    let options = ConversionOptions(
                        preferences: prefs,
                        qualityOverride: initialPreferences.quality(for: selectedFormat) != nil ? quality : nil,
                        resize: category == .image ? activeResizeMode : nil,
                        stripMetadataOverride: category == .image ? stripMetadata : nil,
                        moveOriginalsToTrashOverride: moveOriginalsToTrash,
                        revealConvertedFilesOverride: revealConvertedFiles
                    )
                    onConvert(selectedFormat, options)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var activeResizeMode: ImageResizeMode? {
        switch resizeChoice {
        case .original: return nil
        case .half: return .scalePercent(50)
        case .quarter: return .scalePercent(25)
        case .maxDimension: return .maxDimension(maxDimension).normalized
        }
    }

    private var resizePreview: String? {
        guard let info = singleImageInfo, let mode = activeResizeMode else { return nil }
        let target = mode.targetSize(forWidth: info.width, height: info.height)
        return "Output: \(info.width) × \(info.height) → \(target.width) × \(target.height) px"
    }

    private var selectionSummary: String {
        let sizePart = totalBytes > 0 ? " · \(ImageCompressDialogView.formatBytes(totalBytes))" : ""
        if urls.count == 1, let first = urls.first {
            if let info = singleImageInfo {
                return "\(first.lastPathComponent) · \(info.width) × \(info.height) px\(sizePart)"
            }
            return "\(first.lastPathComponent)\(sizePart)"
        }
        return "\(urls.count) files selected\(sizePart)"
    }

    private func saveCurrentAsDefaults() {
        AppModel.shared.updateConversionPreferences { prefs in
            switch selectedFormat {
            case .jpeg: prefs.jpegQuality = quality
            case .webp: prefs.webpQuality = quality
            case .heic: prefs.heicQuality = quality
            default: break
            }
            if category == .image {
                prefs.customResizeMaxDimension = maxDimension
                prefs.stripMetadataOnConvert = stripMetadata
            }
            if category == .pdf {
                prefs.pdfDPI = pdfDPI
            }
            prefs.moveOriginalsToTrash = moveOriginalsToTrash
            prefs.revealConvertedFiles = revealConvertedFiles
        }
        savedDefaultsFeedback = true
    }

    private static func formats(for category: FileCategory) -> [ConversionFormat] {
        switch category {
        case .image: return [.png, .jpeg, .webp, .heic, .tiff, .gif, .pdf]
        case .pdf: return [.png, .jpeg, .webp, .heic, .tiff]
        case .video: return [.mp4, .mov, .webm, .mkv, .gif, .mp3, .m4a, .wav]
        case .audio: return [.mp3, .m4a, .wav, .flac, .ogg, .aiff]
        case .document: return [.docx, .rtf, .html, .txt, .odt]
        }
    }
}
