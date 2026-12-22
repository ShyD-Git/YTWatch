import PhotosUI
import SwiftUI

struct ContentView: View {
    @StateObject private var controller = YTWatchController()
    @State private var artworkPickerItem: PhotosPickerItem?
    @State private var pendingArtworkImage: UIImage?
    @State private var showArtworkCrop = false
    @State private var showArtworkPicker = false
    @State private var artworkStatus: String?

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
                    Button(controller.hasCustomArtwork
                           ? "Đổi ảnh bìa của anh" : "Chọn ảnh bìa của anh") {
                        showArtworkPicker = true
                    }
                    if let artworkStatus {
                        Text(artworkStatus)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if let preview = controller.customArtworkPreview {
                        HStack {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            Text("Ảnh bìa của anh đang dùng")
                        }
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
                    Text("Ảnh bìa Now Playing: \(controller.showArtwork ? "BẬT" : "TẮT")\(controller.hasCustomArtwork ? ", ảnh của anh" : ", ảnh tự vẽ")")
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
        .photosPicker(isPresented: $showArtworkPicker,
                      selection: $artworkPickerItem, matching: .images)
        .onChange(of: artworkPickerItem) { item in
            guard let item else { return }
            artworkStatus = "Đang tải ảnh đã chọn..."
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await MainActor.run {
                    artworkPickerItem = nil
                    if let data, let image = UIImage(data: data) {
                        pendingArtworkImage = image
                        artworkStatus = "Đã tải ảnh, đang mở màn hình cắt..."
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            showArtworkCrop = true
                        }
                    } else {
                        artworkStatus = "Không tải được ảnh này. Thử ảnh khác, hoặc mở ảnh trong app Ảnh trước rồi chọn lại."
                        controller.reportArtworkLoadFailure()
                    }
                }
            }
        }
        .sheet(isPresented: $showArtworkCrop) {
            if let pendingArtworkImage {
                ArtworkCropView(image: pendingArtworkImage) { cropped in
                    controller.setCustomArtwork(image: cropped)
                    artworkStatus = "Đã dùng ảnh bìa của anh."
                    showArtworkCrop = false
                } onCancel: {
                    artworkStatus = "Đã hủy cắt ảnh."
                    showArtworkCrop = false
                }
            }
        }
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


/// Square crop: drag to move, pinch or slider to zoom.
struct ArtworkCropView: View {
    let image: UIImage
    let onConfirm: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var pinchStartScale: CGFloat = 1

    private let box: CGFloat = 320

    private var baseScale: CGFloat {
        max(box / image.size.width, box / image.size.height)
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Cắt ảnh bìa vuông")
                .font(.headline)
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * baseScale * scale,
                           height: image.size.height * baseScale * scale)
                    .offset(offset)
            }
            .frame(width: box, height: box)
            .clipped()
            .gesture(
                DragGesture()
                    .onChanged { value in
                        offset = CGSize(
                            width: dragStartOffset.width + value.translation.width,
                            height: dragStartOffset.height + value.translation.height)
                    }
                    .onEnded { _ in dragStartOffset = offset }
            )
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(pinchStartScale * value, 1), 4)
                    }
                    .onEnded { _ in pinchStartScale = scale }
            )
            HStack {
                Text("Thu phóng")
                Slider(value: $scale, in: 1...4)
            }
            .padding(.horizontal)
            HStack {
                Button("Hủy", role: .cancel) { onCancel() }
                Spacer()
                Button("Dùng ảnh này") { onConfirm(renderCropped()) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal)
        }
        .padding(.vertical)
    }

    private func renderCropped() -> UIImage {
        let output: CGFloat = 1000
        let factor = output / box
        let drawSize = CGSize(width: image.size.width * baseScale * scale * factor,
                              height: image.size.height * baseScale * scale * factor)
        let drawOrigin = CGPoint(
            x: (output - drawSize.width) / 2 + offset.width * factor,
            y: (output - drawSize.height) / 2 + offset.height * factor)
        return UIGraphicsImageRenderer(size: CGSize(width: output, height: output))
            .image { _ in
                image.draw(in: CGRect(origin: drawOrigin, size: drawSize))
            }
    }
}
