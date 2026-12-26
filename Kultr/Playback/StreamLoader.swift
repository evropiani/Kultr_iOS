import AVFoundation
import Foundation
import UniformTypeIdentifiers

/**
 * Recently streamed audio, kept on disk so replays and seeks do not refetch.
 * Least recently used files go first once the cache is over its size.
 */
final class StreamCache: @unchecked Sendable {
    static let shared = StreamCache()

    let directory: URL
    private let lock = NSLock()
    private var limitBytes: Int64 = 1024 * 1024 * 1024

    private init() {
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("stream", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func setLimit(megabytes: Int) {
        lock.lock()
        limitBytes = Int64(min(16_384, max(64, megabytes))) * 1024 * 1024
        lock.unlock()
    }

    func location(for key: String, fileExtension: String) -> URL {
        directory.appendingPathComponent("\(md5Hex(key)).\(fileExtension)")
    }

    /** A complete cached copy, touched so it counts as recently used. */
    func hit(for key: String, fileExtension: String) -> URL? {
        let url = location(for: key, fileExtension: fileExtension)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /** Keeps [file], all [bytes] of it, as [target]. It gets that name only once it is whole: a full disk must not leave half a song. */
    func store(_ file: URL, as target: URL, bytes: Int64) {
        let manager = FileManager.default
        let copy = directory.appendingPathComponent("new-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: copy) }
        guard (try? manager.copyItem(at: file, to: copy)) != nil,
              (try? manager.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value == bytes
        else { return }
        try? manager.removeItem(at: target)
        guard (try? manager.moveItem(at: copy, to: target)) != nil else { return }
        trim()
    }

    func trim() {
        lock.lock()
        let limit = limitBytes
        lock.unlock()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > limit {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    func clear() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
}

/** The uniform type AVFoundation needs for a file with this suffix or MIME type. */
func audioTypeIdentifier(suffix: String?, mimeType: String?) -> String {
    if let suffix, !suffix.isEmpty {
        switch suffix.lowercased() {
        case "mp3": return UTType.mp3.identifier
        case "m4a", "m4b", "mp4", "alac": return UTType.mpeg4Audio.identifier
        case "aac": return "public.aac-audio"
        case "flac": return "org.xiph.flac"
        case "wav": return UTType.wav.identifier
        case "aif", "aiff": return UTType.aiff.identifier
        default: if let type = UTType(filenameExtension: suffix) { return type.identifier }
        }
    }
    if let mimeType, let type = UTType(mimeType: mimeType) { return type.identifier }
    return UTType.mp3.identifier
}

/**
 * Streams one track to AVPlayer through a resource loader: the file is
 * fetched from the start once, written to a temporary file as it arrives,
 * and AVPlayer's range requests are answered from it. Requests far ahead of
 * the download (a seek, or a peek at the end of the file) get a ranged fetch
 * of their own. When the whole file has arrived it goes into [StreamCache].
 */
final class StreamingResource: NSObject, AudioResource, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let scheme = "kultr-stream"

    let asset: AVURLAsset
    private let remoteURL: URL
    private let contentType: String
    private let cacheTarget: URL?
    private let userAgent: String

    private let queue = DispatchQueue(label: "kultr.stream")
    private var session: URLSession?
    private var mainTask: URLSessionDataTask?
    private let tempURL: URL
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var received: Int64 = 0
    private var expected: Int64 = -1
    private var headersSeen = false
    private var finished = false
    private var failure: Error?
    private var invalidated = false
    private var pending: [AVAssetResourceLoadingRequest] = []

    private final class RangeFetch {
        let request: AVAssetResourceLoadingRequest
        let start: Int64
        var skip: Int64 = 0
        var checked = false
        init(request: AVAssetResourceLoadingRequest, start: Int64) {
            self.request = request
            self.start = start
        }
    }

    private var ranges: [Int: RangeFetch] = [:]
    /** How often in a row the server refused a ranged fetch; after a few, Kultr waits for the download instead. */
    private var refusedRanges = 0
    private var rangesPaused = false
    private static let mostRefusals = 3
    /** The disk is full: what comes after the bytes that are written goes straight from the server to the player. */
    private var diskFull = false
    /** The complete copy in the cache, once the whole stream has arrived. */
    private var cachedFile: URL?
    private var onCached: [@Sendable (URL) -> Void] = []

    /** Requests this far beyond the download get a ranged fetch instead of waiting. */
    private static let farAhead: Int64 = 768 * 1024

    init(remoteURL: URL, contentType: String, cacheTarget: URL?, userAgent: String) {
        self.remoteURL = remoteURL
        self.contentType = contentType
        self.cacheTarget = cacheTarget
        self.userAgent = userAgent
        tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("stream-\(UUID().uuidString)")
        var components = URLComponents(url: remoteURL, resolvingAgainstBaseURL: false)
        components?.scheme = Self.scheme
        asset = AVURLAsset(url: components?.url ?? remoteURL)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    /** Stop everything and delete the partial file. */
    func invalidate() {
        queue.async { [self] in
            guard !invalidated else { return }
            invalidated = true
            session?.invalidateAndCancel()
            session = nil
            for request in pending where !request.isFinished && !request.isCancelled {
                request.finishLoading(with: URLError(.cancelled))
            }
            pending = []
            ranges = [:]
            onCached = []
            try? writer?.close()
            try? reader?.close()
            writer = nil
            reader = nil
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    // ------------------------------------------------------------ loader --

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if invalidated { return false }
        startIfNeeded()
        pending.append(loadingRequest)
        serve()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === loadingRequest }
        for (id, fetch) in ranges where fetch.request === loadingRequest {
            ranges[id] = nil
            session?.getAllTasks { tasks in tasks.first { $0.taskIdentifier == id }?.cancel() }
        }
    }

    private func makeRequest(range: Int64? = nil) -> URLRequest {
        var request = URLRequest(url: remoteURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let range { request.setValue("bytes=\(range)-", forHTTPHeaderField: "Range") }
        return request
    }

    private func startIfNeeded() {
        guard session == nil, !invalidated else { return }
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        writer = try? FileHandle(forWritingTo: tempURL)
        reader = try? FileHandle(forReadingFrom: tempURL)
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        let config = URLSessionConfiguration.default
        // A connection that stalls without failing would otherwise hang for a
        // minute; in the background iOS suspends a quiet app long before that.
        // Failing sooner lets the deck try again while Kultr is still running.
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: self, delegateQueue: operations)
        self.session = session
        let task = session.dataTask(with: makeRequest())
        mainTask = task
        task.resume()
    }

    private func fillContentInfo(_ request: AVAssetResourceLoadingRequest) -> Bool {
        guard let info = request.contentInformationRequest else { return true }
        guard headersSeen, expected > 0 || finished else { return false }
        info.contentType = contentType
        info.contentLength = expected > 0 ? expected : received
        info.isByteRangeAccessSupported = true
        return true
    }

    private func readFile(_ offset: Int64, _ length: Int) -> Data? {
        guard let reader, length > 0 else { return nil }
        do {
            try reader.seek(toOffset: UInt64(offset))
            return try reader.read(upToCount: length)
        } catch {
            return nil
        }
    }

    /** Answer whatever can be answered from the downloaded bytes. */
    private func serve() {
        guard !invalidated else { return }
        var done: [AVAssetResourceLoadingRequest] = []
        for request in pending {
            if request.isCancelled || request.isFinished {
                done.append(request)
                continue
            }
            if let failure {
                request.finishLoading(with: failure)
                done.append(request)
                continue
            }
            guard fillContentInfo(request) else { continue }
            guard let data = request.dataRequest else {
                request.finishLoading()
                done.append(request)
                continue
            }
            if ranges.values.contains(where: { $0.request === request }) { continue }
            let length = expected > 0 ? expected : (finished ? received : Int64.max)
            let end = data.requestsAllDataToEndOfResource ? length : min(length, data.requestedOffset + Int64(data.requestedLength))
            while data.currentOffset < min(end, received) {
                let count = Int(min(min(end, received) - data.currentOffset, 512 * 1024))
                guard let chunk = readFile(data.currentOffset, count), !chunk.isEmpty else { break }
                data.respond(with: chunk)
            }
            if data.currentOffset >= end || (finished && data.currentOffset >= received) {
                request.finishLoading()
                done.append(request)
            } else if !finished && (diskFull || data.currentOffset > received + Self.farAhead) {
                if refusedRanges < Self.mostRefusals {
                    if !rangesPaused { startRange(for: request, at: data.currentOffset) }
                } else if diskFull {
                    request.finishLoading(with: NetworkError(message: "There is no room left on this iPhone to load this track."))
                    done.append(request)
                }
            }
        }
        if !done.isEmpty { pending.removeAll { req in done.contains { $0 === req } } }
    }

    private func startRange(for request: AVAssetResourceLoadingRequest, at offset: Int64) {
        guard let session else { return }
        let task = session.dataTask(with: makeRequest(range: offset))
        ranges[task.taskIdentifier] = RangeFetch(request: request, start: offset)
        task.resume()
    }

    // ----------------------------------------------------------- network --

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
        let refused = !(200..<300).contains(status) || type.contains("json") || type.contains("xml")
        if dataTask === mainTask {
            headersSeen = true
            if refused {
                failure = NetworkError(message: "The server refused to stream this track (HTTP \(status)).")
                completionHandler(.cancel)
                serve()
                return
            }
            expected = response.expectedContentLength
            completionHandler(.allow)
            serve()
            return
        }
        if let fetch = ranges[dataTask.taskIdentifier] {
            if refused {
                ranges[dataTask.taskIdentifier] = nil
                completionHandler(.cancel)
                // Not again at once: a server that refuses would be asked without end.
                refusedRanges += 1
                rangesPaused = true
                queue.asyncAfter(deadline: .now() + .seconds(2 * refusedRanges)) { [weak self] in
                    self?.rangesPaused = false
                    self?.serve()
                }
                return
            }
            refusedRanges = 0
            // A server that ignores Range sends the whole file again; skip to our offset.
            fetch.skip = status == 206 ? 0 : fetch.start
            completionHandler(.allow)
            return
        }
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask === mainTask {
            guard !diskFull else { return }
            do {
                guard let writer else { throw CocoaError(.fileWriteUnknown) }
                try writer.seek(toOffset: UInt64(received))
                try writer.write(contentsOf: data)
                received += Int64(data.count)
            } catch {
                diskFull = true
                PlaybackLog.note("The stream couldn't be kept after \(received / 1024) KB: \((error as NSError).domain) \((error as NSError).code)")
                dataTask.cancel()
            }
            serve()
            return
        }
        guard let fetch = ranges[dataTask.taskIdentifier], let dataRequest = fetch.request.dataRequest else { return }
        var chunk = data
        if fetch.skip > 0 {
            let drop = Int(min(fetch.skip, Int64(chunk.count)))
            chunk = chunk.dropFirst(drop)
            fetch.skip -= Int64(drop)
            if chunk.isEmpty { return }
        }
        if fetch.request.isCancelled || fetch.request.isFinished {
            ranges[dataTask.taskIdentifier] = nil
            dataTask.cancel()
            return
        }
        dataRequest.respond(with: Data(chunk))
        let end = dataRequest.requestsAllDataToEndOfResource
            ? (expected > 0 ? expected : Int64.max)
            : dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
        if dataRequest.currentOffset >= end {
            fetch.request.finishLoading()
            pending.removeAll { $0 === fetch.request }
            ranges[dataTask.taskIdentifier] = nil
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if task === mainTask {
            if let error {
                if failure == nil && (error as? URLError)?.code != .cancelled {
                    failure = error
                    let ns = error as NSError
                    let of = expected > 0 ? " of \(expected / 1024) KB" : ""
                    PlaybackLog.note("Stream download stopped after \(received / 1024) KB\(of): \(ns.domain) \(ns.code)")
                }
            } else {
                finished = true
                if expected <= 0 { expected = received }
                commitToCache()
            }
            serve()
            return
        }
        guard let fetch = ranges.removeValue(forKey: task.taskIdentifier) else { return }
        if !fetch.request.isFinished && !fetch.request.isCancelled {
            if let error, (error as? URLError)?.code != .cancelled {
                fetch.request.finishLoading(with: error)
            } else {
                fetch.request.finishLoading()
            }
            pending.removeAll { $0 === fetch.request }
        }
    }

    private func commitToCache() {
        guard let cacheTarget, received > 0, received == expected else { return }
        try? writer?.synchronize()
        // On this queue, so the file cannot be deleted by invalidate() mid-copy.
        StreamCache.shared.store(tempURL, as: cacheTarget, bytes: received)
        guard FileManager.default.fileExists(atPath: cacheTarget.path) else { return }
        cachedFile = cacheTarget
        let waiting = onCached
        onCached = []
        for handler in waiting { handler(cacheTarget) }
    }

    /**
     * Calls [handler] with the complete cached copy once the whole stream has
     * arrived, or at once if it already has. Never called when the stream
     * cache is off or the download fails.
     */
    func whenCached(_ handler: @escaping @Sendable (URL) -> Void) {
        queue.async { [self] in
            guard !invalidated else { return }
            if let cachedFile { handler(cachedFile) } else { onCached.append(handler) }
        }
    }
}

/**
 * A song that comes straight from somebody else's device, for AVPlayer: what
 * it asks for is read from the file the song is arriving in.
 */
final class VisitorResource: NSObject, AudioResource, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    private let song: IncomingSong
    private let size: Int64
    private let contentType: String
    private let queue = DispatchQueue(label: "kultr.visitor")
    private var reading: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var invalidated = false

    /** `song` has said its size and what it is by now. */
    init(_ song: IncomingSong, size: Int64, suffix: String?) {
        self.song = song
        self.size = size
        contentType = audioTypeIdentifier(suffix: Self.kind(song.type) ?? suffix, mimeType: nil)
        asset = AVURLAsset(url: URL(string: "kultr-visitor://song/\(UUID().uuidString)")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    /** `audio/mpeg`, or `audio/` and the file's ending. */
    private static func kind(_ type: String?) -> String? {
        guard let name = type?.lowercased().split(separator: "/").last.map(String.init) else { return nil }
        switch name.hasPrefix("x-") ? String(name.dropFirst(2)) : name {
        case "mpeg", "mp3": return "mp3"
        case "mp4", "m4a", "m4b", "alac": return "m4a"
        case "aac": return "aac"
        case "flac": return "flac"
        case "wav", "wave", "vnd.wave": return "wav"
        case "aif", "aiff": return "aiff"
        default: return nil
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if invalidated { return false }
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else {
            request.finishLoading()
            return true
        }
        let end = data.requestsAllDataToEndOfResource ? size : min(size, data.requestedOffset + Int64(data.requestedLength))
        let begin = data.currentOffset
        reading[ObjectIdentifier(request)] = Task { [song, queue, weak self] in
            var at = begin
            do {
                while at < end {
                    let piece = try await song.read(from: at, count: Int(min(end - at, 128 * 1024)))
                    if piece.isEmpty || Task.isCancelled { break }
                    at += Int64(piece.count)
                    queue.sync { if !request.isCancelled { data.respond(with: piece) } }
                }
                queue.async { self?.done(request, nil) }
            } catch {
                queue.async { self?.done(request, error) }
            }
        }
        return true
    }

    private func done(_ request: AVAssetResourceLoadingRequest, _ error: Error?) {
        reading[ObjectIdentifier(request)] = nil
        if request.isCancelled || request.isFinished { return }
        if let error { request.finishLoading(with: error) } else { request.finishLoading() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        reading.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    /** The song itself stays with its visit, for hearing it again. */
    func invalidate() {
        queue.async { [self] in
            invalidated = true
            for task in reading.values { task.cancel() }
            reading = [:]
        }
    }
}
