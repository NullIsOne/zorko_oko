/// Какой источник выбран в панели.
public enum SourceSelection: Hashable, Codable, Sendable {
    case kinect
    case camera(id: String)
}
