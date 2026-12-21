import AVFoundation
import Foundation
import MediaPlayer

struct ChannelStats {
    let subText: String
    let viewText: String
    let videoText: String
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
        let statistics: Statistics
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

    private var player: AVAudioPlayer?

    private static let channelKey = "ytwatch.channel"
    private static let apiKeyKey = "ytwatch.apiKey"

    init() {
        channelInput = UserDefaults.standard.string(forKey: Self.channelKey) ?? ""
        apiKey = UserDefaults.standard.string(forKey: Self.apiKeyKey) ?? ""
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
            try startSilentPlayback()
            stats = fetched
            lastUpdated = Date()
            isRunning = true
            updateNowPlaying(with: fetched)
        } catch {
            errorMessage = error.localizedDescription
            stopPlayback()
            isRunning = false
        }
    }

    func stop() {
        stopPlayback()
        isRunning = false
    }

    // MARK: - YouTube Data API v3

    private func fetchStats(channel: String, apiKey: String) async throws -> ChannelStats {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.googleapis.com"
        components.path = "/youtube/v3/channels"

        var queryItems = [
            URLQueryItem(name: "part", value: "statistics"),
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
        guard let statistics = decoded.items?.first?.statistics else {
            throw YTWatchError.message("Không tìm thấy kênh. Kiểm tra lại handle hoặc Channel ID.")
        }

        let subText: String
        if statistics.hiddenSubscriberCount == true {
            subText = "hidden"
        } else {
            subText = Self.formatted(statistics.subscriberCount)
        }
        return ChannelStats(
            subText: subText,
            viewText: Self.formatted(statistics.viewCount),
            videoText: Self.formatted(statistics.videoCount)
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
        formatter.groupingSeparator = ","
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

    private func updateNowPlaying(with stats: ChannelStats) {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Sub: \(stats.subText)",
            MPMediaItemPropertyArtist: "View: \(stats.viewText)",
            MPMediaItemPropertyAlbumTitle: "Video: \(stats.videoText)",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
        center.playbackState = .playing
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
