import ZorkoVision

/// Какой источник выбран в панели.
public enum SourceSelection: Hashable, Codable, Sendable {
    case kinect
    case camera(id: String)
}

extension PostureSource {
    init(_ selection: SourceSelection) {
        switch selection {
        case .kinect: self = .kinect
        case let .camera(id): self = .camera(id: id)
        }
    }
}
