import SwiftUI

struct BrowseCover: View {
    let title: String
    let url: String?
    var site: String? = nil
    let client: PlayerClient?
    private static let directImages = NSCache<NSString, UIImage>()

    init(manga: PlayerManga, client: PlayerClient) {
        self.init(title: manga.fields.title, url: manga.fields.cover, client: client)
    }

    init(title: String, url: String?, site: String? = nil, client: PlayerClient?) {
        self.title = title
        self.url = url
        self.site = site
        self.client = client
    }

    private struct ImageRequest: Equatable {
        let url, site: String?
        let client: ObjectIdentifier?
    }
    @State private var image: UIImage?
    @State private var finishedLoading = false

    var body: some View {
        let shape = RoundedCornerShape(cornerRadius: 4)
        Color.clear.aspectRatio(0.7, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } else if !finishedLoading, let url, !url.isEmpty {
                        Chika.inkSoft.overlay { Halftone(color: Chika.crimson, alpha: 0.18) }
                    } else {
                        GeneratedCover(title: title)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(Chika.ink, lineWidth: 3))
            .comicShadow(offset: 5, color: .black.opacity(0.70), corner: 4)
            .accessibilityHidden(true)
            .task(id: ImageRequest(url: url, site: site, client: client.map(ObjectIdentifier.init))) {
                image = nil
                finishedLoading = false
                defer {
                    if !Task.isCancelled { finishedLoading = true }
                }
                guard let url, !url.isEmpty else { return }
                if let client {
                    guard let data = try? await client.image(url), !Task.isCancelled else { return }
                    image = UIImage(data: data)
                } else if site == nil {
                    if let cached = Self.directImages.object(forKey: url as NSString) {
                        image = cached
                        return
                    }
                    guard let address = URL(string: url), address.scheme == "https" || address.scheme == "http",
                          let (data, response) = try? await URLSession.shared.data(from: address),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let loaded = UIImage(data: data), !Task.isCancelled else { return }
                    Self.directImages.countLimit = 96
                    Self.directImages.totalCostLimit = 16 * 1024 * 1024
                    Self.directImages.setObject(loaded, forKey: url as NSString, cost: data.count)
                    image = loaded
                }
            }
    }
}

struct BrowseSearch: View {
    let prompt: String
    var identifier = ""
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Chika.creamMuted)
            TextField(prompt, text: $text).textFieldStyle(.plain).accessibilityLabel(prompt)
                .accessibilityIdentifier(identifier.isEmpty ? prompt : identifier)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.archivo(14))
        .padding(10)
        .background(Chika.inkSoft, in: RoundedCornerShape(cornerRadius: 4))
    }
}

struct BrowseButton: ButtonStyle {
    var color: Color = Chika.crimson
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.archivo(13, weight: 800))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(minHeight: 44)
            .foregroundStyle(color == Chika.ochre ? Chika.ink : Chika.cream)
            .background(color, in: RoundedCornerShape(cornerRadius: 4))
            .comicShadow(offset: 2, corner: 4)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}

struct BrowseError: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.archivo(13)).foregroundStyle(Chika.cream)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Chika.inkSoft)
            .overlay(RoundedCornerShape(cornerRadius: 4).stroke(Chika.crimson, lineWidth: 1.5))
    }
}

struct AddonIcon: View {
    let url: String?
    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0) }) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else { Image(systemName: "books.vertical.fill").foregroundStyle(Chika.ochre) }
        }
        .frame(width: 34, height: 34)
        .background(Chika.ink)
        .clipShape(RoundedCornerShape(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
