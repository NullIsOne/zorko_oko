import SwiftUI

/// Полукруг «вид сверху на Kinect»: точка — откуда звук, сектор — куда смотрит луч. 0° — прямо вверх.
struct DirectionIndicatorView: View {
    let soundDegrees: Double?
    /// Видимость точки звука 0…1 (в паузе плавно гаснет).
    var soundOpacity: Double = 1
    let beamDegrees: Double?
    /// Сектор луча шире, когда луч шире (0…1).
    let beamWidth: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height - 4)
            let radius = min(size.width / 2, size.height) - 6
            var arc = Path()
            arc.addArc(center: center, radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            context.stroke(arc, with: .color(.secondary.opacity(0.4)), lineWidth: 1)
            if let beamDegrees {
                let spread = 15 + 40 * beamWidth
                var sector = Path()
                sector.move(to: center)
                sector.addArc(center: center, radius: radius,
                              startAngle: .degrees(-90 + beamDegrees - spread), endAngle: .degrees(-90 + beamDegrees + spread),
                              clockwise: false)
                sector.closeSubpath()
                context.fill(sector, with: .color(.accentColor.opacity(0.25)))
            }
            if let soundDegrees {
                let angle = (soundDegrees - 90) * .pi / 180
                let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)),
                             with: .color(.orange.opacity(soundOpacity)))
            }
            context.fill(Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)), with: .color(.primary))
        }
        .frame(height: 70)
        .accessibilityLabel("Направление звука")
    }
}
