import PhotosUI
import SwiftUI

struct ContentView: View {
    @StateObject private var controller = YTWatchController()
    @State private var artworkPickerItem: PhotosPickerItem?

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

                Section(header: Text("Hiển thị")) {
                    Toggle("Gộp các dòng vào tên bài", isOn: $controller.mergeAllIntoTitle)
                    Toggle("Hiện tên kênh (nghệ sĩ)", isOn: $controller.showChannelName)
                    Toggle("Hiện thay đổi từ lúc Start", isOn: $controller.showDelta)
                    Toggle("Ảnh bìa vẽ số tự động", isOn: $controller.showArtwork)
                    Toggle("Hiện giờ cập nhật ở album", isOn: $controller.showUpdatedTime)
                    PhotosPicker(selection: $artworkPickerItem, matching: .images) {
                        Text(controller.hasCustomArtwork
                             ? "Đổi ảnh bìa của anh" : "Chọn ảnh bìa của anh")
                    }
                    if controller.hasCustomArtwork {
                        Toggle("Vẽ số lên ảnh của anh",
                               isOn: $controller.overlayOnCustomArtwork)
                        Button("Xóa ảnh bìa của anh", role: .destructive) {
                            controller.removeCustomArtwork()
                        }
                    }
                }

                Section(header: Text("Các dòng (sửa chữ + bật/tắt)")) {
                    HStack {
                        Toggle("", isOn: $controller.showSubLine).labelsHidden()
                        TextField("Sub", text: $controller.subLabel)
                            .autocorrectionDisabled()
                    }
                    HStack {
                        Toggle("", isOn: $controller.showViewLine).labelsHidden()
                        TextField("View", text: $controller.viewLabel)
                            .autocorrectionDisabled()
                    }
                    HStack {
                        Toggle("", isOn: $controller.showVideoLine).labelsHidden()
                        TextField("Video", text: $controller.videoLabel)
                            .autocorrectionDisabled()
                    }
                }

                Section(header: Text("Tự làm mới (0 = tắt)")) {
                    HStack {
                        Text("Chu kỳ (phút)")
                        Spacer()
                        TextField("15", value: $controller.refreshIntervalMinutes, formatter: Self.minutesFormatter)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Stepper("", value: $controller.refreshIntervalMinutes, in: 0...1440)
                            .labelsHidden()
                    }
                    Picker("Nhanh", selection: $controller.refreshIntervalMinutes) {
                        Text("1").tag(1)
                        Text("5").tag(5)
                        Text("15").tag(15)
                        Text("60").tag(60)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    if controller.isRunning {
                        Button(controller.isLoading ? "Đang làm mới..." : "Làm mới ngay") {
                            Task { await controller.refresh() }
                        }
                        .disabled(controller.isLoading)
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
                        if controller.showSubLine {
                            Text("\(controller.subLabel): \(stats.subText)")
                        }
                        if controller.showViewLine {
                            Text("\(controller.viewLabel): \(stats.viewText)")
                        }
                        if controller.showVideoLine {
                            Text("\(controller.videoLabel): \(stats.videoText)")
                        }
                        if let channelTitle = stats.channelTitle {
                            Text("Kênh: \(channelTitle)")
                        }
                    }
                }

                Section(header: Text("Trạng thái")) {
                    if let lastUpdated = controller.lastUpdated {
                        Text("Cập nhật gần nhất: \(Self.timeFormatter.string(from: lastUpdated))")
                    }
                    if controller.isRunning, let nextRefreshDate = controller.nextRefreshDate {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, Int(nextRefreshDate.timeIntervalSince(context.date)))
                            Text(String(format: "Làm mới sau: %02d:%02d", remaining / 60, remaining % 60))
                        }
                    }
                    Text("Quota hôm nay (ước tính): \(controller.quotaUsedToday)/10.000 điểm")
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

    private static let minutesFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = 0
        formatter.maximum = 1440
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "HH:mm:ss dd/MM/yyyy"
        return formatter
    }()
}
