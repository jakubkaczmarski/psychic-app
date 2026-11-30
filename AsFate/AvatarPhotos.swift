import SwiftUI
import UIKit

/// Avatar photos: your own, kept on the phone, and other people's, fetched from the server as needed.
///
/// A photo you choose is cropped to a square and shrunk to 256 pixels before it leaves the phone.
/// Re-encoding it also drops whatever the original carried with it, such as where it was taken.
@MainActor
final class AvatarPhotos: ObservableObject {
    static let shared = AvatarPhotos()

    /// Your own photo, if you've chosen one.
    @Published private(set) var own: UIImage?
    /// Other people's photos by server path. Changes redraw whoever is showing them.
    @Published private var fetched: [String: UIImage] = [:]
    private var loading: Set<String> = []
    /// The reading server. Set by the app; photos can't be fetched without it.
    var baseURL: URL?

    static let side: CGFloat = 256

    private static var file: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("avatar.jpg")
    }

    private init() {
        own = (try? Data(contentsOf: Self.file)).flatMap(UIImage.init(data:))
    }

    /// The JPEG of your own photo, ready to upload.
    var ownData: Data? { try? Data(contentsOf: Self.file) }

    /// Makes `data` (any image) your photo: a centred square, 256 pixels, JPEG. Returns false if it isn't an image.
    @discardableResult
    func setOwn(from data: Data) -> Bool {
        guard let image = UIImage(data: data) else { return false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = CGSize(width: Self.side, height: Self.side)
        let small = UIGraphicsImageRenderer(size: square, format: format).image { _ in
            // Fill the square, keeping the middle of the picture.
            let scale = max(square.width / image.size.width, square.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (square.width - size.width) / 2, y: (square.height - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        guard let jpeg = small.jpegData(compressionQuality: 0.82) else { return false }
        try? jpeg.write(to: Self.file, options: .atomic)
        own = small
        return true
    }

    func removeOwn() {
        try? FileManager.default.removeItem(at: Self.file)
        own = nil
    }

    /// Someone's photo, by the path the server gave for it. Nil until it has arrived; asking starts the fetch.
    func image(for path: String?) -> UIImage? {
        guard let path, path.hasPrefix("/v1/avatars/") else { return nil }
        if let image = fetched[path] { return image }
        guard !loading.contains(path), let baseURL, let url = URL(string: path, relativeTo: baseURL) else { return nil }
        loading.insert(path)
        Task {
            if let (data, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) {
                fetched[path] = image
            }
            // A failed fetch can be tried again later: the person may be offline, or the photo gone.
            loading.remove(path)
        }
        return nil
    }
}
