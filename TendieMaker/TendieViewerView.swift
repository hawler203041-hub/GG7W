import Compression
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static var tendies: UTType {
        UTType(filenameExtension: "tendies", conformingTo: .zip) ?? .zip
    }
}

// MARK: - Minimal ZIP reader (stored + deflated entries)

struct ZipReader {
    struct Entry {
        let name: String
        let localHeaderOffset: Int
        let compressedSize: Int
        let method: Int
    }

    let data: Data
    let entries: [Entry]

    init(data: Data) throws {
        self.data = data
        self.entries = try Self.parseCentralDirectory(data: data)
    }

    private static func u16(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 2 <= d.count else { return 0 }
        // Read bytes individually to avoid misaligned pointer crash on ARM.
        return Int(d[o]) | (Int(d[o + 1]) << 8)
    }

    private static func u32(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 4 <= d.count else { return 0 }
        // Read bytes individually to avoid misaligned pointer crash on ARM.
        return Int(d[o]) | (Int(d[o + 1]) << 8) | (Int(d[o + 2]) << 16) | (Int(d[o + 3]) << 24)
    }

    private static func parseCentralDirectory(data: Data) throws -> [Entry] {
        // Find EOCD (0x06054b50) scanning from the end.
        let n = data.count
        var eocd = -1
        var i = max(0, n - 22 - 65536)
        while i <= n - 22 {
            if u32(data, i) == 0x0605_4B50 { eocd = i; break }
            i += 1
        }
        guard eocd >= 0 else { throw TendieError.step("Not a valid ZIP archive.") }
        let cdOffset = u32(data, eocd + 16)
        let cdCount = u16(data, eocd + 10)
        guard cdOffset >= 0, cdOffset < n else { throw TendieError.step("Not a valid ZIP archive.") }
        guard cdCount >= 0, cdCount < 100000 else { throw TendieError.step("Not a valid ZIP archive.") }
        var entries: [Entry] = []
        var p = cdOffset
        for _ in 0 ..< cdCount {
            guard p >= 0, p + 46 <= n else { break }
            guard u32(data, p) == 0x0201_4B50 else { break }
            let method = u16(data, p + 10)
            let compSize = u32(data, p + 20)
            let nameLen = u16(data, p + 28)
            let extraLen = u16(data, p + 30)
            let commentLen = u16(data, p + 32)
            let lhOffset = u32(data, p + 42)
            let nameData = data[p + 46 ..< p + 46 + nameLen]
            let name = String(data: nameData, encoding: .utf8) ?? ""
            entries.append(Entry(name: name, localHeaderOffset: lhOffset,
                                 compressedSize: compSize, method: method))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    func extract(_ entry: Entry) throws -> Data {
        let p = entry.localHeaderOffset
        let n = data.count
        guard p >= 0, p + 30 <= n else {
            throw TendieError.step("Corrupt ZIP entry.")
        }
        guard Self.u32(data, p) == 0x0403_4B50 else {
            throw TendieError.step("Corrupt ZIP entry.")
        }
        let nameLen = Self.u16(data, p + 26)
        let extraLen = Self.u16(data, p + 28)
        let dataStart = p + 30 + nameLen + extraLen
        guard dataStart >= 0, entry.compressedSize >= 0,
              dataStart + entry.compressedSize <= n else {
            throw TendieError.step("Corrupt ZIP entry.")
        }
        let comp = data[dataStart ..< dataStart + entry.compressedSize]
        if entry.method == 0 { return Data(comp) }
        guard entry.method == 8 else {
            throw TendieError.step("Unsupported ZIP compression.")
        }
        return try Self.inflate(comp)
    }

    private static func inflate(_ comp: Data) throws -> Data {
        // ZIP stores raw deflate; Apple's ZLIB decoder wants a zlib wrapper.
        // Synthesize the 2-byte header + Adler32 checksum around it.
        var wrapped = Data([0x78, 0x9C])
        wrapped.append(comp)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in comp {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        wrapped.append(contentsOf: [
            UInt8((adler >> 24) & 0xFF), UInt8((adler >> 16) & 0xFF),
            UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF),
        ])

        var output = Data()
        let chunkSize = 1 << 20 // 1 MB chunks
        var status: compression_status = COMPRESSION_STATUS_OK
        try wrapped.withUnsafeBytes { (srcRaw: UnsafeRawBufferPointer) in
            guard let srcBase = srcRaw.baseAddress else {
                throw TendieError.step("Decompression failed.")
            }
            // Newer Swift imports dst_ptr as non-optional, so we seed it with a
            // 1-byte dummy that gets replaced with the real chunk buffer before
            // every process call below (init never dereferences it).
            let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummyPtr.deallocate() }
            var stream = compression_stream(
                dst_ptr: dummyPtr, dst_size: 0,
                src_ptr: srcBase.assumingMemoryBound(to: UInt8.self),
                src_size: wrapped.count, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE,
                                          COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR
            else { throw TendieError.step("Decompression failed.") }
            defer { compression_stream_destroy(&stream) }
            var done = false
            while !done {
                var chunk = Data(count: chunkSize)
                let outCount: Int = chunk.withUnsafeMutableBytes { (dstRaw: UnsafeMutableRawBufferPointer) in
                    stream.dst_ptr = dstRaw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    stream.dst_size = chunkSize
                    // Signal FINALIZE when all input is consumed so the
                    // decompressor knows no more data is coming.
                    // Signal FINALIZE (0x01) when all input is consumed.
                    let flags: Int32 = (stream.src_size == 0) ? 0x01 : 0x00
                    status = compression_stream_process(&stream, flags)
                    return chunkSize - stream.dst_size
                }
                if outCount > 0 {
                    chunk.count = outCount
                    output.append(chunk)
                }
                if status == COMPRESSION_STATUS_END { done = true }
                else if status == COMPRESSION_STATUS_ERROR {
                    throw TendieError.step("Decompression failed.")
                }
                else if outCount == 0 && stream.src_size == 0 {
                    // No more input and no output: decompressor is stalled,
                    // bail out instead of spinning forever.
                    throw TendieError.step("Decompression failed.")
                }
            }
        }
        return output
    }
}

private extension FixedWidthInteger {
    var intValue: Int { Int(self) }
}

// MARK: - Tendie viewer

struct TendieViewerView: View {
    @Binding var previewURL: URL?
    @State private var showImporter = false
    @State private var tendieName = ""
    @State private var frameData: [Data] = []
    @State private var frameSize: CGSize = .zero
    @State private var fileBytes: Int = 0
    @State private var loopDuration: Double = 0
    @State private var currentFrame = 0
    @State private var isPlaying = false
    @State private var status = ""
    @State private var isLoading = false
    @State private var timer: Timer?
    @State private var loadedURL: URL?
    @State private var showShare = false

    private var fps: Double {
        guard loopDuration > 0, !frameData.isEmpty else { return 15 }
        return Double(frameData.count) / loopDuration
    }

    var body: some View {
        VStack(spacing: 0) {
            // Shared horizontal header card
            HStack(spacing: 16) {
                Image("nav-icon")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .cornerRadius(14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TendieMaker")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Preview before you flash")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(Color(.systemGray6))
            .cornerRadius(16)
            .padding(.horizontal)
            .padding(.top, 8)

            ScrollView {
                VStack(spacing: 0) {
            if frameData.isEmpty {
                // Empty state
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.secondary)
                Text("Preview a .tendies file\nbefore you flash it.")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
                Button("Import .tendies") { showImporter = true }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color.blue)
                    .contentShape(Rectangle())
                    .cornerRadius(14)
                    .padding(.horizontal, 32)
                if !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.top, 8)
                }
                Spacer()
            } else {
                // Loaded state
                Text(tendieName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.top, 8)

                // Phone-frame preview
                ZStack {
                    RoundedRectangle(cornerRadius: 28)
                        .fill(Color.black)
                    if let img = currentImage {
                        Image(uiImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 170, height: 368)
                            .clipped()
                            .cornerRadius(24)
                    }
                    VStack {
                        Spacer()
                        Button {
                            togglePlay()
                        } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Circle())
                        }
                        .padding(.bottom, 12)
                    }
                }
                .frame(width: 178, height: 376)
                .padding(.vertical, 10)

                // Scrubber
                Slider(value: Binding(
                    get: { Double(currentFrame) },
                    set: { currentFrame = Int($0) }
                ), in: 0 ... Double(max(frameData.count - 1, 0)), step: 1)
                    .padding(.horizontal)
                    .disabled(frameData.isEmpty)

                // Stats
                VStack(spacing: 0) {
                    statRow("Frames", "\(frameData.count)")
                    statRow("Duration", String(format: "%.1fs loop", loopDuration))
                    statRow("Size", "\(Int(frameSize.width)) × \(Int(frameSize.height))")
                    statRow("File", ByteCountFormatter.string(fromByteCount: Int64(fileBytes), countStyle: .file))
                }
                .background(Color(.systemBackground))
                .cornerRadius(14)
                .padding(.horizontal)
                .padding(.vertical, 8)

                HStack(spacing: 12) {
                    Button("Import another") { showImporter = true }
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color.blue)
                        .contentShape(Rectangle())
                        .cornerRadius(14)
                    if loadedURL != nil {
                        Button("Share") { showShare = true }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color.blue)
                            .contentShape(Rectangle())
                            .cornerRadius(14)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
                }
            }
            // Space for floating tab bar
            Color.clear.frame(height: 84)
        }
        .sheet(isPresented: $showShare) {
            if let loadedURL {
                ShareSheet(url: loadedURL)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.tendies, .zip],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                loadTendie(from: url)
            case .failure(let err):
                status = "Import failed: \(err.localizedDescription)"
            }
        }
        .onDisappear { stopPlayback() }
        .onChange(of: previewURL) { _, newURL in
            if let newURL {
                loadTendie(from: newURL)
                previewURL = nil
            }
        }
    }

    private func statRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundColor(.secondary)
            Spacer()
            Text(v).fontWeight(.semibold)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var currentImage: UIImage? {
        guard !frameData.isEmpty,
              currentFrame >= 0, currentFrame < frameData.count else { return nil }
        return UIImage(data: frameData[currentFrame])
    }

    private func togglePlay() {
        isPlaying ? stopPlayback() : startPlayback()
    }

    private func startPlayback() {
        guard !frameData.isEmpty else { return }
        stopPlayback()
        isPlaying = true
        let interval = 1.0 / max(fps, 1)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            currentFrame = (currentFrame + 1) % frameData.count
        }
    }

    private func stopPlayback() {
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }

    private func loadTendie(from url: URL) {
        isLoading = true
        status = ""
        stopPlayback()
        // Heavy file I/O and decompression run on a background thread so the
        // UI never freezes, even on large .tendies files.
        DispatchQueue.global(qos: .userInitiated).async {
            let secure = url.startAccessingSecurityScopedResource()
            defer { if secure { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let byteCount = data.count
                let baseName = url.deletingPathExtension().lastPathComponent
                let zip = try ZipReader(data: data)

                // Find frame JPEGs under assets/
                let frameEntries = zip.entries
                    .filter { $0.name.contains("assets/") && $0.name.hasSuffix(".jpg") }
                    .sorted {
                        let a = Int($0.name.components(separatedBy: "/").last?
                            .replacingOccurrences(of: ".jpg", with: "") ?? "") ?? 0
                        let b = Int($1.name.components(separatedBy: "/").last?
                            .replacingOccurrences(of: ".jpg", with: "") ?? "") ?? 0
                        return a < b
                    }
                guard !frameEntries.isEmpty else {
                    throw TendieError.step("No frames found in this .tendies file.")
                }
                var frames: [Data] = []
                frames.reserveCapacity(frameEntries.count)
                for e in frameEntries {
                    frames.append(try zip.extract(e))
                }

                // Parse loop duration from main.caml
                var dur = Double(frames.count) / 15.0
                if let camlEntry = zip.entries.first(where: { $0.name.hasSuffix("main.caml") }),
                   let camlData = try? zip.extract(camlEntry),
                   let caml = String(data: camlData, encoding: .utf8),
                   let m = caml.range(of: #"duration="([0-9.]+)"#,
                                      options: .regularExpression) {
                    let num = caml[m].replacingOccurrences(of: #"duration=""#,
                        with: "", options: .regularExpression)
                        .replacingOccurrences(of: "\"", with: "")
                    if let d = Double(num), d > 0 { dur = d }
                }

                let firstSize: CGSize
                if let first = frames.first, let img = UIImage(data: first) {
                    firstSize = img.size
                } else {
                    firstSize = .zero
                }

                DispatchQueue.main.async {
                    self.fileBytes = byteCount
                    self.tendieName = baseName
                    self.frameData = frames
                    self.loadedURL = url
                    self.loopDuration = dur
                    self.frameSize = firstSize
                    self.currentFrame = 0
                    self.isLoading = false
                    self.startPlayback()
                }
            } catch {
                DispatchQueue.main.async {
                    self.status = "Couldn\'t open: \(error.localizedDescription)"
                    self.frameData = []
                    self.isLoading = false
                }
            }
        }
    }
}
