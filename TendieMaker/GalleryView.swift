import SwiftUI

// MARK: - Gallery (premade tendies)

struct GalleryTendie: Identifiable, Decodable {
    let id: String
    let name: String
    let description: String
    let preview: String
    let file: String
    let size: String
}

struct GalleryManifest: Decodable {
    let version: Int
    let tendies: [GalleryTendie]
}

struct GalleryView: View {
    @Binding var previewURL: URL?
    @Binding var selectedTab: Int
    @Environment(\.openURL) private var openURL
    
    @State private var tendies: [GalleryTendie] = []
    @State private var isLoading = true
    @State private var errorMessage = ""
    @State private var downloadingID: String?
    @State private var downloadProgress: Double = 0
    
    private let manifestURL = URL(string: "https://raw.githubusercontent.com/mikevillarroel/tendiemaker/main/gallery/manifest.json")!
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 16) {
                Image("nav-icon")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .cornerRadius(14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TendieMaker")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Free premade tendies")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(Color(.systemGray6))
            .cornerRadius(16)
            .padding(.horizontal)
            .padding(.top, 8)
            
            if isLoading {
                Spacer()
                ProgressView("Loading gallery...")
                Spacer()
            } else if !errorMessage.isEmpty {
                Spacer()
                Text(errorMessage)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .padding()
                Button("Retry") { loadGallery() }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding()
                    .background(Color.blue)
                    .contentShape(Rectangle())
                    .cornerRadius(14)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(tendies) { tendie in
                            GalleryCard(tendie: tendie) {
                                download(tendie)
                            }
                        }
                    }
                    .padding()
                    // Space for floating tab bar
                    Color.clear.frame(height: 84)
                }
            }
        }
        .onAppear { loadGallery() }
    }
    
    private func loadGallery() {
        isLoading = true
        errorMessage = ""
        URLSession.shared.dataTask(with: manifestURL) { data, _, error in
            DispatchQueue.main.async {
                isLoading = false
                if let error = error {
                    errorMessage = "Couldn't load gallery: \(error.localizedDescription)"
                    return
                }
                guard let data = data else {
                    errorMessage = "Couldn't load gallery: no data"
                    return
                }
                do {
                    let manifest = try JSONDecoder().decode(GalleryManifest.self, from: data)
                    tendies = manifest.tendies
                } catch {
                    errorMessage = "Couldn't parse gallery: \(error.localizedDescription)"
                }
            }
        }.resume()
    }
    
    private func download(_ tendie: GalleryTendie) {
        // Open in Safari — user downloads from there, then imports via Viewer.
        // (In-app download was unreliable; revisiting separately.)
        if let url = URL(string: tendie.file) {
            openURL(url)
        }
    }


}

struct GalleryCard: View {
    let tendie: GalleryTendie
    let onDownload: () -> Void
    
    @State private var previewImage: UIImage?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Preview image
            ZStack {
                Color(.systemGray5)
                if let img = previewImage {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ProgressView()
                }
            }
            .frame(height: 180)
            .clipped()
            .cornerRadius(14, corners: [.topLeft, .topRight])
            .onAppear { loadPreview() }
            
            // Info
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tendie.name)
                        .font(.headline)
                    Spacer()
                    Text(tendie.size)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text(tendie.description)
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                Button(action: { onDownload() }) {
                    Text("Download")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                }
                .background(Color.blue)
                .cornerRadius(10)
                .contentShape(Rectangle())
                .padding(.top, 4)
            }
            .padding(12)
        }
        .background(Color(.systemBackground))
        .cornerRadius(14)
        .shadow(radius: 2)
    }
    
    private func loadPreview() {
        guard let url = URL(string: tendie.preview) else { return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            if let data = data, let img = UIImage(data: data) {
                DispatchQueue.main.async { previewImage = img }
            }
        }.resume()
    }
}

// Helper for rounded corners on specific corners
extension View {
    func cornerRadius(_ radius: CGFloat, corners: UIRectCorner) -> some View {
        clipShape(RoundedCorner(radius: radius, corners: corners))
    }
}

struct RoundedCorner: Shape {
    var radius: CGFloat = .infinity
    var corners: UIRectCorner = .allCorners
    
    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(roundedRect: rect, byRoundingCorners: corners,
                                cornerRadii: CGSize(width: radius, height: radius))
        return Path(path.cgPath)
    }
}
