import AVFoundation
import Foundation
import MediaPlayer
import UIKit

struct ChannelStats {
    let subText: String
    let viewText: String
    let videoText: String
    let subValue: Int64?
    let viewValue: Int64?
    let channelTitle: String?
    let channelHandle: String?
}

enum YTWatchError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

private struct ChannelsResponse: Decodable {
    struct Item: Decodable {
        struct Statistics: Decodable {
            let viewCount: String?
            let subscriberCount: String?
            let hiddenSubscriberCount: Bool?
            let videoCount: String?
        }
        struct Snippet: Decodable {
            let title: String?
            let customUrl: String?
        }
        let statistics: Statistics
        let snippet: Snippet?
    }
    let items: [Item]?
}

private struct APIErrorResponse: Decodable {
    struct APIError: Decodable {
        let message: String?
    }
    let error: APIError?
}

@MainActor
final class YTWatchController: ObservableObject {
    @Published var channelInput: String
    @Published var apiKey: String
    @Published private(set) var isRunning = false
    @Published private(set) var isLoading = false
    @Published private(set) var stats: ChannelStats?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?
    @Published var refreshIntervalMinutes: Int {
        didSet {
            let clamped = min(max(refreshIntervalMinutes, 0), 1440)
            if clamped != refreshIntervalMinutes {
                refreshIntervalMinutes = clamped
                return
            }
            UserDefaults.standard.set(refreshIntervalMinutes, forKey: Self.intervalKey)
            if isRunning {
                scheduleAutoRefresh()
                if let stats {
                    updateNowPlaying(with: stats)
                }
            }
        }
    }
    @Published var mergeAllIntoTitle: Bool {
        didSet {
            UserDefaults.standard.set(mergeAllIntoTitle, forKey: Self.mergeTitleKey)
            if isRunning, let stats {
                updateNowPlaying(with: stats)
            }
        }
    }

    @Published var showSubLine: Bool { didSet { saveDisplayOptions() } }
    @Published var showViewLine: Bool { didSet { saveDisplayOptions() } }
    @Published var showVideoLine: Bool { didSet { saveDisplayOptions() } }
    @Published var subLabel: String { didSet { saveDisplayOptions() } }
    @Published var viewLabel: String { didSet { saveDisplayOptions() } }
    @Published var videoLabel: String { didSet { saveDisplayOptions() } }
    @Published var showChannelName: Bool { didSet { saveDisplayOptions() } }
    @Published var showDelta: Bool { didSet { saveDisplayOptions() } }
    @Published var showArtwork: Bool { didSet { saveDisplayOptions() } }
    @Published var showUpdatedTime: Bool { didSet { saveDisplayOptions() } }
    @Published private(set) var nextRefreshDate: Date?
    @Published private(set) var quotaUsedToday: Int
    @Published private(set) var hasCustomArtwork: Bool
    @Published private(set) var customArtworkPreview: UIImage?
    @Published var overlayOnCustomArtwork: Bool { didSet { saveDisplayOptions() } }
    private var customArtworkImage: UIImage?

    private var baselineSub: Int64?
    private var baselineView: Int64?

    private var player: AVAudioPlayer?
    private var refreshTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var remoteCommandsConfigured = false

    private static let channelKey = "ytwatch.channel"
    private static let apiKeyKey = "ytwatch.apiKey"
    private static let intervalKey = "ytwatch.refreshIntervalMinutes"
    private static let mergeTitleKey = "ytwatch.mergeAllIntoTitle"
    private static let showSubKey = "ytwatch.showSubLine"
    private static let showViewKey = "ytwatch.showViewLine"
    private static let showVideoKey = "ytwatch.showVideoLine"
    private static let subLabelKey = "ytwatch.subLabel"
    private static let viewLabelKey = "ytwatch.viewLabel"
    private static let videoLabelKey = "ytwatch.videoLabel"
    private static let showChannelNameKey = "ytwatch.showChannelName"
    private static let showDeltaKey = "ytwatch.showDelta"
    private static let showArtworkKey = "ytwatch.showArtwork"
    private static let showUpdatedTimeKey = "ytwatch.showUpdatedTime"
    private static let quotaCountKey = "ytwatch.quotaCount"
    private static let quotaDateKey = "ytwatch.quotaDate"
    private static let overlayCustomKey = "ytwatch.overlayOnCustomArtwork"

    private static var customArtworkURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("custom-artwork.jpg")
    }

    init() {
        channelInput = UserDefaults.standard.string(forKey: Self.channelKey) ?? ""
        apiKey = UserDefaults.standard.string(forKey: Self.apiKeyKey) ?? ""
        if UserDefaults.standard.object(forKey: Self.intervalKey) == nil {
            refreshIntervalMinutes = 15
        } else {
            let savedInterval = UserDefaults.standard.integer(forKey: Self.intervalKey)
            refreshIntervalMinutes = min(max(savedInterval, 0), 1440)
        }
        if UserDefaults.standard.object(forKey: Self.mergeTitleKey) == nil {
            mergeAllIntoTitle = true
        } else {
            mergeAllIntoTitle = UserDefaults.standard.bool(forKey: Self.mergeTitleKey)
        }
        let defaults = UserDefaults.standard
        showSubLine = defaults.object(forKey: Self.showSubKey) == nil ? true : defaults.bool(forKey: Self.showSubKey)
        showViewLine = defaults.object(forKey: Self.showViewKey) == nil ? true : defaults.bool(forKey: Self.showViewKey)
        showVideoLine = defaults.object(forKey: Self.showVideoKey) == nil ? true : defaults.bool(forKey: Self.showVideoKey)
        subLabel = defaults.string(forKey: Self.subLabelKey) ?? "Sub"
        viewLabel = defaults.string(forKey: Self.viewLabelKey) ?? "View"
        videoLabel = defaults.string(forKey: Self.videoLabelKey) ?? "Video"
        showChannelName = defaults.bool(forKey: Self.showChannelNameKey)
        showDelta = defaults.bool(forKey: Self.showDeltaKey)
        showArtwork = defaults.object(forKey: Self.showArtworkKey) == nil
            ? true : defaults.bool(forKey: Self.showArtworkKey)
        showUpdatedTime = defaults.object(forKey: Self.showUpdatedTimeKey) == nil
            ? true : defaults.bool(forKey: Self.showUpdatedTimeKey)
        if defaults.string(forKey: Self.quotaDateKey) == Self.pacificDateString() {
            quotaUsedToday = defaults.integer(forKey: Self.quotaCountKey)
        } else {
            quotaUsedToday = 0
        }
        overlayOnCustomArtwork = defaults.object(forKey: Self.overlayCustomKey) == nil
            ? true : defaults.bool(forKey: Self.overlayCustomKey)
        if let data = try? Data(contentsOf: Self.customArtworkURL),
           let image = UIImage(data: data) {
            customArtworkImage = image
            customArtworkPreview = image
            hasCustomArtwork = true
        } else {
            customArtworkImage = nil
            customArtworkPreview = nil
            hasCustomArtwork = false
        }
    }

    func setCustomArtwork(image: UIImage) {
        let resized = Self.resized(image, maxDimension: 1000)
        if let jpeg = resized.jpegData(compressionQuality: 0.85) {
            try? jpeg.write(to: Self.customArtworkURL, options: .atomic)
        }
        customArtworkImage = resized
        customArtworkPreview = resized
        hasCustomArtwork = true
        // Choosing an image means wanting it shown.
        if !showArtwork { showArtwork = true }
        errorMessage = nil
        forceRefreshNowPlaying()
    }

    /// Clear then re-set Now Playing so Control Center / the watch
    /// drop their cached artwork instead of keeping the old image.
    private func forceRefreshNowPlaying() {
        guard isRunning, let stats else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isRunning else { return }
            self.updateNowPlaying(with: stats)
        }
    }

    func reportArtworkLoadFailure() {
        errorMessage = "Không tải được ảnh đã chọn (có thể ảnh đang ở iCloud). Thử ảnh khác hoặc mở ảnh trong Ảnh trước."
    }

    func removeCustomArtwork() {
        try? FileManager.default.removeItem(at: Self.customArtworkURL)
        customArtworkImage = nil
        customArtworkPreview = nil
        hasCustomArtwork = false
        forceRefreshNowPlaying()
    }

    private static func resized(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension else { return image }
        let scale = maxDimension / longest
        let newSize = CGSize(width: image.size.width * scale,
                             height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: newSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private static func pacificDateString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private func countQuotaUnit() {
        let defaults = UserDefaults.standard
        let today = Self.pacificDateString()
        if defaults.string(forKey: Self.quotaDateKey) != today {
            quotaUsedToday = 0
            defaults.set(today, forKey: Self.quotaDateKey)
        }
        quotaUsedToday += 1
        defaults.set(quotaUsedToday, forKey: Self.quotaCountKey)
    }

    private func saveDisplayOptions() {
        let defaults = UserDefaults.standard
        defaults.set(showSubLine, forKey: Self.showSubKey)
        defaults.set(showViewLine, forKey: Self.showViewKey)
        defaults.set(showVideoLine, forKey: Self.showVideoKey)
        defaults.set(subLabel, forKey: Self.subLabelKey)
        defaults.set(viewLabel, forKey: Self.viewLabelKey)
        defaults.set(videoLabel, forKey: Self.videoLabelKey)
        defaults.set(showChannelName, forKey: Self.showChannelNameKey)
        defaults.set(showDelta, forKey: Self.showDeltaKey)
        defaults.set(showArtwork, forKey: Self.showArtworkKey)
        defaults.set(overlayOnCustomArtwork, forKey: Self.overlayCustomKey)
        defaults.set(showUpdatedTime, forKey: Self.showUpdatedTimeKey)
        if isRunning, let stats {
            updateNowPlaying(with: stats)
        }
    }

    func start() async {
        let channel = channelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !channel.isEmpty else {
            errorMessage = "Chưa nhập handle hoặc Channel ID."
            return
        }
        guard !key.isEmpty else {
            errorMessage = "Chưa nhập API key."
            return
        }

        UserDefaults.standard.set(channel, forKey: Self.channelKey)
        UserDefaults.standard.set(key, forKey: Self.apiKeyKey)

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let fetched = try await fetchStats(channel: channel, apiKey: key)
            configureRemoteCommands()
            configureInterruptionObserver()
            try startSilentPlayback()
            stats = fetched
            baselineSub = fetched.subValue
            baselineView = fetched.viewValue
            lastUpdated = Date()
            isRunning = true
            setRemoteCommandsEnabled(true)
            updateNowPlaying(with: fetched)
            scheduleAutoRefresh()
        } catch {
            errorMessage = error.localizedDescription
            stopPlayback()
            isRunning = false
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        nextRefreshDate = nil
        setRemoteCommandsEnabled(false)
        stopPlayback()
        isRunning = false
    }

    /// Fetch again and update Now Playing. On error the old numbers stay,
    /// the error shows in the app, and nothing retries until the next
    /// scheduled refresh or a remote next/previous press.
    func refresh() async {
        guard isRunning, !isLoading else { return }
        let channel = channelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !channel.isEmpty, !key.isEmpty else { return }

        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await fetchStats(channel: channel, apiKey: key)
            stats = fetched
            lastUpdated = Date()
            errorMessage = nil
            updateNowPlaying(with: fetched)
        } catch {
            errorMessage = error.localizedDescription
            if let stats {
                updateNowPlaying(with: stats)
            }
        }
    }

    private func scheduleAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        let minutes = refreshIntervalMinutes
        guard minutes > 0 else {
            nextRefreshDate = nil
            return
        }
        nextRefreshDate = Date().addingTimeInterval(Double(minutes * 60))
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
                guard !Task.isCancelled else { break }
                await self?.refresh()
                if let self, self.isRunning, self.refreshIntervalMinutes > 0 {
                    self.nextRefreshDate = Date()
                        .addingTimeInterval(Double(self.refreshIntervalMinutes * 60))
                }
            }
        }
    }

    // MARK: - YouTube Data API v3

    private func fetchStats(channel: String, apiKey: String) async throws -> ChannelStats {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.googleapis.com"
        components.path = "/youtube/v3/channels"

        var queryItems = [
            URLQueryItem(name: "part", value: "statistics,snippet"),
            URLQueryItem(name: "key", value: apiKey)
        ]
        if let channelID = Self.channelID(from: channel) {
            queryItems.append(URLQueryItem(name: "id", value: channelID))
        } else {
            queryItems.append(URLQueryItem(name: "forHandle", value: Self.handle(from: channel)))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw YTWatchError.message("Không tạo được địa chỉ gọi API.")
        }

        countQuotaUnit()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(from: url)
        } catch {
            throw YTWatchError.message("Lỗi mạng: \(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw YTWatchError.message("Phản hồi API không hợp lệ.")
        }
        guard http.statusCode == 200 else {
            let apiMessage = (try? JSONDecoder().decode(APIErrorResponse.self, from: data))?
                .error?.message
            if let apiMessage, !apiMessage.isEmpty {
                throw YTWatchError.message("HTTP \(http.statusCode): \(apiMessage)")
            }
            throw YTWatchError.message("HTTP \(http.statusCode) khi gọi YouTube API.")
        }

        let decoded: ChannelsResponse
        do {
            decoded = try JSONDecoder().decode(ChannelsResponse.self, from: data)
        } catch {
            throw YTWatchError.message("Không đọc được dữ liệu kênh từ API.")
        }
        guard let item = decoded.items?.first else {
            throw YTWatchError.message("Không tìm thấy kênh. Kiểm tra lại handle hoặc Channel ID.")
        }
        let statistics = item.statistics

        let subText: String
        if statistics.hiddenSubscriberCount == true {
            subText = "hidden"
        } else {
            subText = Self.formatted(statistics.subscriberCount)
        }
        return ChannelStats(
            subText: subText,
            viewText: Self.formatted(statistics.viewCount),
            videoText: Self.formatted(statistics.videoCount),
            subValue: statistics.subscriberCount.flatMap { Int64($0) },
            viewValue: statistics.viewCount.flatMap { Int64($0) },
            channelTitle: item.snippet?.title,
            channelHandle: item.snippet?.customUrl
        )
    }

    private static func channelID(from input: String) -> String? {
        var value = input
        if let range = value.range(of: "/channel/") {
            value = String(value[range.upperBound...])
        }
        value = value.split(separator: "/").first.map(String.init) ?? value
        value = value.split(separator: "?").first.map(String.init) ?? value
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        if value.hasPrefix("UC"), value.count == 24,
           value.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
            return value
        }
        return nil
    }

    private static func handle(from input: String) -> String {
        var value = input
        if let range = value.range(of: "/@") {
            value = "@" + String(value[range.upperBound...])
        }
        value = value.split(separator: "/").first.map(String.init) ?? value
        value = value.split(separator: "?").first.map(String.init) ?? value
        if !value.hasPrefix("@") {
            value = "@" + value
        }
        return value
    }

    private static func formatted(_ raw: String?) -> String {
        guard let raw, let number = Int64(raw) else {
            return raw ?? "--"
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: number)) ?? raw
    }

    // MARK: - Silent background playback + Now Playing

    private func startSilentPlayback() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let audioPlayer = try AVAudioPlayer(data: Self.silentWAVData())
            audioPlayer.numberOfLoops = -1
            audioPlayer.volume = 1.0
            audioPlayer.prepareToPlay()
            guard audioPlayer.play() else {
                throw YTWatchError.message("Không phát được vòng lặp im lặng.")
            }
            player = audioPlayer
        } catch let error as YTWatchError {
            throw error
        } catch {
            throw YTWatchError.message("Lỗi âm thanh: \(error.localizedDescription)")
        }
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func line(label: String, value: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? value : "\(trimmed): \(value)"
    }

    private func deltaText(current: Int64?, baseline: Int64?) -> String {
        guard showDelta, let current, let baseline, current != baseline else { return "" }
        let delta = current - baseline
        let sign = delta > 0 ? "+" : "-"
        return " (\(sign)\(Self.formatted(String(abs(delta)))))"
    }

    private func displayLines(for stats: ChannelStats) -> [String] {
        var lines: [String] = []
        if showSubLine {
            lines.append(line(label: subLabel, value: stats.subText)
                + deltaText(current: stats.subValue, baseline: baselineSub))
        }
        if showViewLine {
            lines.append(line(label: viewLabel, value: stats.viewText)
                + deltaText(current: stats.viewValue, baseline: baselineView))
        }
        if showVideoLine {
            lines.append(line(label: videoLabel, value: stats.videoText))
        }
        return lines
    }

    private func updateNowPlaying(with stats: ChannelStats) {
        let isPlaying = player?.isPlaying ?? false
        let duration = Double(max(refreshIntervalMinutes, 60) * 60)
        let lines = displayLines(for: stats)
        let title = mergeAllIntoTitle
            ? (lines.isEmpty ? "YTWatch" : lines.joined(separator: " | "))
            : (lines.first ?? "YTWatch")
        let artist: String
        let album: String
        if showChannelName, let channelTitle = stats.channelTitle, !channelTitle.isEmpty {
            artist = channelTitle
            album = stats.channelHandle ?? line(label: videoLabel, value: stats.videoText)
        } else {
            artist = showViewLine ? line(label: viewLabel, value: stats.viewText) : (stats.channelTitle ?? "")
            album = showVideoLine ? line(label: videoLabel, value: stats.videoText) : (stats.channelHandle ?? "")
        }
        let elapsed: Double
        if let lastUpdated {
            elapsed = min(max(Date().timeIntervalSince(lastUpdated), 0), duration)
        } else {
            elapsed = 0
        }
        var albumText = album
        if showUpdatedTime, let lastUpdated {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "vi_VN")
            formatter.dateFormat = "HH:mm"
            let timeText = formatter.string(from: lastUpdated)
            albumText = albumText.isEmpty ? timeText : "\(albumText) | \(timeText)"
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: albumText,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if showArtwork {
            info[MPMediaItemPropertyArtwork] = makeArtwork(for: stats)
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Artwork is redrawn from the current numbers on every update,
    /// never a fixed image.
    private func makeArtwork(for stats: ChannelStats) -> MPMediaItemArtwork {
        let size = CGSize(width: 600, height: 600)
        let lines = displayLines(for: stats)
        let channelTitle = stats.channelTitle ?? "YTWatch"
        let updatedText: String
        if let lastUpdated {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "vi_VN")
            formatter.dateFormat = "HH:mm:ss dd/MM"
            updatedText = formatter.string(from: lastUpdated)
        } else {
            updatedText = ""
        }
        let customImage = customArtworkImage
        let overlay = overlayOnCustomArtwork
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let rect = CGRect(origin: .zero, size: size)
            if let customImage {
                // Aspect-fill crop to square.
                let scale = max(size.width / customImage.size.width,
                                size.height / customImage.size.height)
                let drawSize = CGSize(width: customImage.size.width * scale,
                                      height: customImage.size.height * scale)
                customImage.draw(in: CGRect(
                    x: (size.width - drawSize.width) / 2,
                    y: (size.height - drawSize.height) / 2,
                    width: drawSize.width, height: drawSize.height))
                if overlay {
                    UIColor.black.withAlphaComponent(0.45).setFill()
                    context.fill(rect)
                }
            } else {
                UIColor(red: 0.04, green: 0.07, blue: 0.16, alpha: 1).setFill()
                context.fill(rect)
                UIColor(red: 0.0, green: 0.85, blue: 0.65, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: size.width, height: 14))
            }
            guard customImage == nil || overlay else { return }

            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 34),
                .foregroundColor: UIColor.white
            ]
            (channelTitle as NSString).draw(
                in: CGRect(x: 42, y: 42, width: size.width - 84, height: 46),
                withAttributes: titleAttributes
            )

            let shownLines = lines.isEmpty ? ["YTWatch"] : lines
            let lineHeight = min(145.0, 420.0 / Double(shownLines.count))
            let fontSize = min(72.0, lineHeight * 0.62)
            let lineAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: UIColor.white
            ]
            for (index, text) in shownLines.enumerated() {
                (text as NSString).draw(
                    in: CGRect(x: 42, y: 112 + Double(index) * lineHeight,
                               width: size.width - 84, height: lineHeight),
                    withAttributes: lineAttributes
                )
            }

            let footerAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28),
                .foregroundColor: UIColor(white: 1, alpha: 0.75)
            ]
            (updatedText as NSString).draw(
                in: CGRect(x: 42, y: size.height - 72, width: size.width - 84, height: 38),
                withAttributes: footerAttributes
            )
        }
        // Return exactly the size the system asks for; some iOS versions
        // drop artwork whose handler ignores the requested size.
        return MPMediaItemArtwork(boundsSize: size) { requestedSize in
            guard requestedSize.width > 0, requestedSize.height > 0,
                  requestedSize != size else { return image }
            let requestFormat = UIGraphicsImageRendererFormat()
            requestFormat.scale = 1
            requestFormat.opaque = true
            return UIGraphicsImageRenderer(size: requestedSize, format: requestFormat)
                .image { _ in
                    image.draw(in: CGRect(origin: .zero, size: requestedSize))
                }
        }
    }

    // MARK: - Remote commands (watch / Control Center)

    private func configureRemoteCommands() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.resumePlayback() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pausePlayback() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.player?.isPlaying == true {
                    self.pausePlayback()
                } else {
                    self.resumePlayback()
                }
            }
            return .success
        }
        // Next / previous on the watch or in Control Center = refresh now.
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
            return .success
        }
    }

    private func setRemoteCommandsEnabled(_ enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = enabled
        center.pauseCommand.isEnabled = enabled
        center.togglePlayPauseCommand.isEnabled = enabled
        center.nextTrackCommand.isEnabled = enabled
        center.previousTrackCommand.isEnabled = enabled
    }

    private func resumePlayback() {
        guard isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
        if let stats {
            updateNowPlaying(with: stats)
        }
    }

    private func pausePlayback() {
        player?.pause()
        if let stats {
            updateNowPlaying(with: stats)
        }
    }

    // MARK: - Audio interruptions (calls, Siri, ...)

    private func configureInterruptionObserver() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue)
            else { return }
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                .contains(.shouldResume)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                switch type {
                case .began:
                    if let stats = self.stats {
                        self.updateNowPlaying(with: stats)
                    }
                case .ended:
                    if shouldResume {
                        self.resumePlayback()
                    } else if let stats = self.stats {
                        self.updateNowPlaying(with: stats)
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    /// One second of 8 kHz 16-bit mono silence, generated in code (no audio file).
    private static func silentWAVData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sampleCount = Int(sampleRate)
        let dataSize = UInt32(sampleCount * Int(channels) * Int(bitsPerSample) / 8)
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample) / 8
        let blockAlign = channels * bitsPerSample / 8

        var data = Data()
        func appendString(_ string: String) {
            data.append(contentsOf: Array(string.utf8))
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        appendString("RIFF")
        appendUInt32(36 + dataSize)
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(channels)
        appendUInt32(sampleRate)
        appendUInt32(byteRate)
        appendUInt16(blockAlign)
        appendUInt16(bitsPerSample)
        appendString("data")
        appendUInt32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
