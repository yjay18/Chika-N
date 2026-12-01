import SwiftUI

struct ScrollComic<Footer: View>: View {
    let loader: PageLoader
    let width: CGFloat
    let start: Int
    let onPage: (Int) -> Void
    @ViewBuilder let footer: () -> Footer
    @State private var tracking = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<loader.pageCount, id: \.self) { index in
                        ScrollComicPage(loader: loader, index: index, width: width)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(key: ScrollPageFrames.self,
                                    value: [index: geometry.frame(in: .named("comicStrip"))])
                            })
                            .id(index)
                    }
                    footer()
                        .padding(.bottom, 32)
                }
                .padding(.top, 56)
            }
            .coordinateSpace(name: "comicStrip")
            .task {
                proxy.scrollTo(start, anchor: .top)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in tracking = true })
            .onPreferenceChange(ScrollPageFrames.self) { frames in
                guard tracking,
                      let top = frames.filter({ $0.value.maxY > 0 }).min(by: { $0.value.minY < $1.value.minY })
                else { return }
                onPage(top.key)
            }
        }
    }
}

private struct ScrollPageFrames: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct ScrollComicPage: View {
    let loader: PageLoader
    let index: Int
    let width: CGFloat
    @State private var image: UIImage?
    @State private var aspect: CGFloat = 0.7

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() }
            else { Color.clear }
        }
        .frame(width: width, height: width / aspect)
        .task {
            let loaded = await Task.detached(priority: .userInitiated) { [loader, index] in
                loader.loadPage(index)
            }.value
            guard !Task.isCancelled, let loaded, loaded.size.height > 0, loaded.size.width > 0 else { return }
            aspect = loaded.size.width / loaded.size.height
            image = loaded
        }
        .onDisappear { image = nil }
    }
}
