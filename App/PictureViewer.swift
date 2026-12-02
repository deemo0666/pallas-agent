import SwiftUI
#if os(iOS)
import Photos
import ImageIO
import UniformTypeIdentifiers
import UIKit

/// A picture opened full screen, over everything the app shows (in a window of its own, so it also
/// opens from a full-screen replay): it grows out of the place it was tapped, pinches and double-taps
/// to zoom, goes back to that place when flicked up or down, and offers copy, save and share on a
/// long press.
@MainActor final class PictureViewer: ObservableObject {
    static let shared = PictureViewer()

    struct Shown: Identifiable {
        let id: UUID
        var image: UIImage
        let title: String
        /// Where the picture sits in the chat, in window coordinates: it grows from there and goes back.
        let source: CGRect
        var original: Data?
        var load: (() async throws -> Data)?
        var page = 0
    }

    @Published private(set) var shown: Shown?
    struct Page {
        let title: String
        let thumbnail: UIImage?
        let load: () async throws -> Data
    }
    private var window: UIWindow?
    private weak var previousWindow: UIWindow?
    private var loading: Task<Void, Never>?
    private var pages: [Page] = []
    @Published fileprivate var issue: String?

    /// Opens `image` (a thumbnail will do) from `source`; `load`, when given, brings the full picture.
    func show(_ image: UIImage, title: String, from source: CGRect, id: UUID, pages: [Page] = [], index: Int = 0, load: (() async throws -> Data)? = nil) {
        guard shown == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        previousWindow = scene.keyWindow
        previousWindow?.endEditing(true)
        self.pages = pages
        issue = nil
        shown = Shown(id: id, image: image, title: title, source: source, load: load, page: index)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .statusBar - 1
        window.backgroundColor = .clear
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: PictureStage(viewer: self))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        loadCurrent()
    }

    fileprivate func move(_ delta: Int) {
        guard let current = shown, pages.indices.contains(current.page + delta) else { return }
        let index = current.page + delta, page = pages[index]
        shown = Shown(id: UUID(), image: page.thumbnail ?? UIImage(), title: page.title, source: .zero, load: page.load, page: index)
        loadCurrent()
    }

    fileprivate func loadCurrent() {
        loading?.cancel()
        issue = nil
        guard let current = shown, let load = current.load else { return }
        loading = Task {
            do {
                let data = try await load()
                guard let full = await HostImage.thumbnail(data, maxPixels: 4096) else { throw HostError(String(localized: "无法显示这张图片。")) }
                guard !Task.isCancelled, shown?.id == current.id else { return }
                shown?.original = data
                shown?.image = full
            } catch { if !Task.isCancelled && shown?.id == current.id { issue = error.localizedDescription } }
        }
    }

    fileprivate func closed() {
        loading?.cancel(); loading = nil
        shown = nil; issue = nil; pages = []
        let wasKey = window?.isKeyWindow == true
        window?.isHidden = true
        if wasKey { previousWindow?.makeKey() }
        previousWindow = nil; window = nil
    }

}

/// A context-menu action always uses the original bytes, even before the large preview arrives.
struct PictureMenuItems: View {
    let image: UIImage
    let title: String
    var load: (() async throws -> Data)? = nil

    var body: some View {
        Button { perform(.copy) } label: { Label("复制", systemImage: "doc.on.doc") }
        Button { perform(.save) } label: { Label("保存图片", systemImage: "square.and.arrow.down") }
        Button { perform(.share) } label: { Label("分享", systemImage: "square.and.arrow.up") }
    }

    private enum Action { case copy, save, share }

    private func perform(_ action: Action) {
        Task {
            do {
                let data: Data
                if let load { data = try await load() }
                else if let encoded = await Task.detached(operation: { image.pngData() }).value { data = encoded }
                else { throw HostError(String(localized: "无法显示这张图片。")) }
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) else {
                    throw HostError(String(localized: "无法显示这张图片。"))
                }
                switch action {
                case .copy:
                    UIPasteboard.general.setData(data, forPasteboardType: type as String)
                    ActionNotice.show(String(localized: "已复制"))
                case .save:
                    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    guard status == .authorized || status == .limited else { throw HostError(String(localized: "没有相册权限")) }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                    }
                    ActionNotice.show(String(localized: "已保存。"))
                case .share:
                    guard let presenter = await AppleData.settledPresenter() else { return }
                    let ext = UTType(type as String)?.preferredFilenameExtension ?? "png"
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
                    try await Task.detached { try data.write(to: file) }.value
                    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = presenter.view
                    sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                    sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
                    presenter.present(sheet, animated: true)
                }
            } catch { await notify(error.localizedDescription) }
        }
    }

    private func notify(_ message: String) async {
        guard let controller = await AppleData.settledPresenter() else { return }
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "好"), style: .default))
        controller.present(alert, animated: true)
    }
}

private struct PictureStage: View {
    @ObservedObject var viewer: PictureViewer
    /// The picture as a plain view while it grows or goes back; nil while the zoomable one is up.
    @State private var flying: CGRect?
    @State private var corner: CGFloat = 12
    @State private var backdrop: CGFloat = 0
    @State private var pulled: CGFloat = 0
    @State private var settled = false

    var body: some View {
        GeometryReader { bounds in
            let screen = CGRect(origin: .zero, size: bounds.size)
            ZStack {
                Color.black.opacity(backdrop * (1 - pulled)).ignoresSafeArea()
                if let shown = viewer.shown {
                    if let flying {
                        Image(uiImage: shown.image).resizable().scaledToFill()
                            .frame(width: flying.width, height: flying.height)
                            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                            .frame(width: flying.width, height: flying.height)
                            .position(x: flying.midX, y: flying.midY)
                    } else {
                        ZoomImage(image: shown.image, onPull: { value in
                            if value == 0 { withAnimation(Motion.std(Motion.standard)) { pulled = 0 } } else { pulled = value }
                        }, onClose: { frame in putBack(from: frame ?? fitted(shown.image, in: screen)) }, handsOver: true, onPage: viewer.move, animatedData: shown.original)
                        .id(shown.id)
                        .contextMenu {
                            PictureMenuItems(image: shown.image, title: shown.title, load: shown.original.map { data in { data } } ?? shown.load)
                        } preview: {
                            Image(uiImage: shown.image).resizable().scaledToFit()
                        }
                        .accessibilityLabel("图片预览")
                    }
                    if shown.image.size == .zero && viewer.issue == nil { ProgressView().tint(.white) }
                    chrome(shown, screen: screen)
                    if let issue = viewer.issue {
                        VStack { Spacer(); Text(issue); Button("重试图片") { viewer.loadCurrent() } }
                            .foregroundStyle(.white).safeAreaPadding(.bottom)
                    }
                }
            }
            .ignoresSafeArea()
            .onAppear {
                guard let shown = viewer.shown else { return }
                flying = shown.source
                DispatchQueue.main.async {
                withAnimation(.spring(duration: 0.38, bounce: 0.12)) {
                    flying = fitted(shown.image, in: screen)
                    corner = 0
                    backdrop = 1
                } completion: {
                    flying = nil
                    withAnimation(Motion.std(Motion.quick)) { settled = true }
                }
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(settled && pulled == 0)
    }

    private func chrome(_ shown: PictureViewer.Shown, screen: CGRect) -> some View {
        VStack {
            HStack {
                Button { putBack(from: fitted(shown.image, in: screen)) } label: {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                        .glassCircle()
                }
                .accessibilityLabel("关闭").accessibilityIdentifier("closePicture")
                Spacer()
                Menu {
                    PictureMenuItems(image: shown.image, title: shown.title, load: shown.original.map { data in { data } } ?? shown.load)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                        .glassCircle()
                }
                .accessibilityLabel("更多").accessibilityIdentifier("pictureMenu")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            Spacer()
        }
        .safeAreaPadding(.top)
        .opacity(settled && pulled == 0 && flying == nil ? 1 : 0)
        .allowsHitTesting(settled && flying == nil)
    }

    /// Back to its place in the chat from `frame` (window coordinates), then the window goes.
    private func putBack(from frame: CGRect) {
        guard let shown = viewer.shown else { return }
        settled = false
        guard !shown.source.isEmpty else { viewer.closed(); return }
        flying = frame
        DispatchQueue.main.async {
        withAnimation(.spring(duration: 0.32, bounce: 0)) {
            flying = shown.source
            corner = 12
            backdrop = 0
            pulled = 0
        } completion: {
            viewer.closed()
        }
        }
    }

    private func fitted(_ image: UIImage, in screen: CGRect) -> CGRect {
        let ratio = min(screen.width / max(1, image.size.width), screen.height / max(1, image.size.height))
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        return CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
    }
}

private extension View {
    func glassCircle() -> some View { background(.ultraThinMaterial, in: Circle()) }
}
#endif
