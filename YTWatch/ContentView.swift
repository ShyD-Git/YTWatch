import SwiftUI

struct ContentView: View {
    @StateObject private var controller = YTWatchController()

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Kênh YouTube")) {
                    TextField("Handle (@tenkenh) hoặc Channel ID", text: $controller.channelInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(controller.isRunning)
                    SecureField("YouTube Data API key", text: $controller.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(controller.isRunning)
                }

                Section(header: Text("Tự làm mới")) {
                    Picker("Chu kỳ", selection: $controller.refreshIntervalMinutes) {
                        Text("1 phút").tag(1)
                        Text("5 phút").tag(5)
                        Text("15 phút").tag(15)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    if controller.isRunning {
                        Button("Stop", role: .destructive) {
                            controller.stop()
                        }
                    } else {
                        Button(controller.isLoading ? "Đang lấy số liệu..." : "Start") {
                            Task { await controller.start() }
                        }
                        .disabled(controller.isLoading)
                    }
                }

                if let stats = controller.stats {
                    Section(header: Text("Now Playing")) {
                        Text("Sub: \(stats.subText)")
                        Text("View: \(stats.viewText)")
                        Text("Video: \(stats.videoText)")
                    }
                }

                if let lastUpdated = controller.lastUpdated {
                    Section {
                        Text("Cập nhật gần nhất: \(Self.timeFormatter.string(from: lastUpdated))")
                    }
                }

                if let errorMessage = controller.errorMessage {
                    Section(header: Text("Lỗi")) {
                        Text(errorMessage)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("YTWatch")
        }
        .navigationViewStyle(.stack)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "HH:mm:ss dd/MM/yyyy"
        return formatter
    }()
}
