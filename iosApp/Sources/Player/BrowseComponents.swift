import SwiftUI

struct BrowseCover: View {
    let manga: PlayerManga
    let client: PlayerClient
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedCornerShape(cornerRadius: 4)
        Color.clear.aspectRatio(0.7, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } else {
                        GeneratedCover(title: manga.fields.title)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(Chika.ink, lineWidth: 2))
            .comicShadow(offset: 4, corner: 4)
            .accessibilityHidden(true)
            .task(id: manga.fields.cover) {
                image = nil
                guard let cover = manga.fields.cover, !cover.isEmpty,
                      let data = try? await client.image(cover), !Task.isCancelled else { return }
                image = UIImage(data: data)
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
