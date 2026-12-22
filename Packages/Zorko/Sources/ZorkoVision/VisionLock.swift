import Foundation

/// Общая блокировка для тяжёлых запросов Vision из разных анализаторов. Сегментация одновременно из нескольких
/// анализаторов падала при первом запуске в процессе: `+[VNGenerateSemanticSegmentationCompoundRequest
/// detectorTypeForSemanticSegmentationRequest]` гоняется между потоками (EXC_BAD_ACCESS в xctest на CI 21.12,
/// прогон 50744460314). Позы рук и тела идут под той же блокировкой: в приложении запросы и так по очереди,
/// в тестах анализаторов несколько параллельно.
enum VisionLock {
    static let perform = NSLock()
}
