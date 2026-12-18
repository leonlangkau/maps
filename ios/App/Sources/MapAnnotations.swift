import MapKit
import RadarKit
import SwiftUI
import UIKit

// MARK: - Look of each kind of warning

/// Icon and colour for a threat, shared by the map pins and the banners.
struct ThreatStyle {
    let symbol: String
    let color: UIColor

    var swiftUIColor: Color { Color(uiColor: color) }

    static let red = UIColor(red: 0.89, green: 0.22, blue: 0.24, alpha: 1)
    static let orange = UIColor(red: 0.96, green: 0.52, blue: 0.13, alpha: 1)
    static let amber = UIColor(red: 0.95, green: 0.72, blue: 0.15, alpha: 1)
    static let blue = UIColor(red: 0.18, green: 0.45, blue: 0.95, alpha: 1)
    static let purple = UIColor(red: 0.55, green: 0.32, blue: 0.90, alpha: 1)
    static let teal = UIColor(red: 0.10, green: 0.64, blue: 0.68, alpha: 1)

    init(_ threat: Threat) {
        self.init(kind: threat.kind, isCamera: threat.isCamera)
    }

    init(kind: String, isCamera: Bool = false) {
        switch kind {
        case "fixed_speed", "red_light_speed":
            symbol = "camera.fill"; color = Self.red
        case "red_light":
            symbol = "camera.fill"; color = Self.orange
        case "average_speed_start", "average_speed_end":
            symbol = "camera.fill"; color = Self.purple
        case "mobile_zone", "trailer", "mobile_camera":
            symbol = "camera.fill"; color = Self.orange
        case "police":
            symbol = "shield.lefthalf.filled"; color = Self.blue
        case "crash":
            symbol = "car.fill"; color = Self.red
        case "closure":
            symbol = "xmark.octagon.fill"; color = Self.red
        case "flood":
            symbol = "drop.fill"; color = Self.blue
        case "fire":
            symbol = "flame.fill"; color = Self.red
        case "roadwork":
            symbol = "cone.fill"; color = Self.orange
        case "congestion":
            symbol = "car.2.fill"; color = Self.amber
        case "object_on_road":
            symbol = "shippingbox.fill"; color = Self.orange
        case "stopped_vehicle":
            symbol = "car.fill"; color = Self.orange
        case "event":
            symbol = "flag.fill"; color = Self.teal
        case "alpine":
            symbol = "snowflake"; color = Self.teal
        default:
            symbol = isCamera ? "camera.fill" : "exclamationmark.triangle.fill"
            color = isCamera ? Self.red : Self.orange
        }
    }
}

// MARK: - Annotations

final class ThreatAnnotation: NSObject, MKAnnotation {
    let threat: Threat
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(_ threat: Threat) {
        self.threat = threat
        coordinate = CLLocationCoordinate2D(latitude: threat.lat, longitude: threat.lon)
        title = AlertEngine.label(threat)
    }
}

final class StationAnnotation: NSObject, MKAnnotation {
    let station: FuelStation
    let highlighted: Bool
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(_ station: FuelStation, highlighted: Bool) {
        self.station = station
        self.highlighted = highlighted
        coordinate = CLLocationCoordinate2D(latitude: station.lat, longitude: station.lon)
        title = station.name
    }
}

final class DestinationAnnotation: NSObject, MKAnnotation {
    let place: Place
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(_ place: Place) {
        self.place = place
        coordinate = place.coordinate
        title = place.name
    }
}

/// The car. Moved by hand every fix, which MapKit animates.
final class PuckAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
}

/// A route line that knows how it should be drawn.
final class RouteLine: MKPolyline {
    enum Role {
        case casing
        case primary
        case alternate
    }

    var role: Role = .primary
}

// MARK: - Annotation views

final class ThreatAnnotationView: MKAnnotationView {
    static let reuseId = "threat"

    override var annotation: MKAnnotation? {
        didSet { configure() }
    }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        canShowCallout = false
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func configure() {
        guard let pin = annotation as? ThreatAnnotation else { return }
        let threat = pin.threat
        image = MapImages.threat(threat)
        clusteringIdentifier = threat.isCamera ? "camera" : nil
        displayPriority = threat.isCamera ? .defaultHigh : .required
        zPriority = threat.isCamera ? .defaultUnselected : .max
    }
}

final class CameraClusterView: MKAnnotationView {
    override var annotation: MKAnnotation? {
        didSet { configure() }
    }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        displayPriority = .defaultHigh
        canShowCallout = false
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func configure() {
        guard let cluster = annotation as? MKClusterAnnotation else { return }
        image = MapImages.cluster(count: cluster.memberAnnotations.count)
    }
}

final class StationAnnotationView: MKAnnotationView {
    static let reuseId = "station"

    override var annotation: MKAnnotation? {
        didSet { configure() }
    }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func configure() {
        guard let pin = annotation as? StationAnnotation else { return }
        let picture = MapImages.price(FuelFormat.price(pin.station.price), highlighted: pin.highlighted)
        image = picture
        // The pointer's tip sits on the servo.
        centerOffset = CGPoint(x: 0, y: -picture.size.height / 2)
        displayPriority = pin.highlighted ? .required : .defaultHigh
        zPriority = pin.highlighted ? .max : .defaultUnselected
    }
}

final class PuckView: MKAnnotationView {
    static let reuseId = "puck"

    private let arrow = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        let image = MapImages.puck()
        frame = CGRect(origin: .zero, size: image.size)
        arrow.image = image
        arrow.frame = bounds
        addSubview(arrow)
        canShowCallout = false
        isEnabled = false
        displayPriority = .required
        zPriority = .max
        collisionMode = .circle
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Point the arrow along the car's course, relative to the map's own turn.
    func setHeading(_ degrees: Double) {
        arrow.transform = CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180))
    }
}

// MARK: - Drawn images

/// Every pin is drawn once and cached, so a few thousand cameras cost a
/// handful of images.
@MainActor
enum MapImages {
    private static var cache: [String: UIImage] = [:]

    static func threat(_ threat: Threat) -> UIImage {
        let style = ThreatStyle(threat)
        let diameter: CGFloat = threat.isCamera ? 28 : 34
        let key = "threat|\(threat.kind)|\(threat.isCamera)"
        if let hit = cache[key] { return hit }
        let image = badge(symbol: style.symbol, color: style.color, diameter: diameter)
        cache[key] = image
        return image
    }

    static func cluster(count: Int) -> UIImage {
        let label = count > 99 ? "99+" : "\(count)"
        let key = "cluster|\(label)"
        if let hit = cache[key] { return hit }
        let diameter: CGFloat = 34
        let size = CGSize(width: diameter + 4, height: diameter + 4)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(x: 2, y: 2, width: diameter, height: diameter)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.45).cgColor)
            ThreatStyle.red.setFill()
            UIBezierPath(ovalIn: rect).fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.setStroke()
            let ring = UIBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .heavy),
                .foregroundColor: UIColor.white,
            ]
            let text = label as NSString
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                      withAttributes: attributes)
        }
        cache[key] = image
        return image
    }

    static func price(_ text: String, highlighted: Bool) -> UIImage {
        let key = "price|\(text)|\(highlighted)"
        if let hit = cache[key] { return hit }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold),
            .foregroundColor: UIColor.white,
        ]
        let label = text as NSString
        let textSize = label.size(withAttributes: attributes)
        let bubble = CGRect(x: 2, y: 2, width: ceil(textSize.width) + 18, height: 26)
        let pointer: CGFloat = 7
        let size = CGSize(width: bubble.width + 4, height: bubble.height + pointer + 4)
        let fill = highlighted ? UIColor(red: 0.13, green: 0.62, blue: 0.33, alpha: 1) : UIColor(white: 0.16, alpha: 0.95)

        let image = UIGraphicsImageRenderer(size: size).image { context in
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.4).cgColor)
            fill.setFill()
            let shape = UIBezierPath(roundedRect: bubble, cornerRadius: 13)
            shape.move(to: CGPoint(x: bubble.midX - 6, y: bubble.maxY))
            shape.addLine(to: CGPoint(x: bubble.midX, y: bubble.maxY + pointer))
            shape.addLine(to: CGPoint(x: bubble.midX + 6, y: bubble.maxY))
            shape.close()
            shape.fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.withAlphaComponent(0.85).setStroke()
            let rim = UIBezierPath(roundedRect: bubble.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 12.5)
            rim.lineWidth = 1.5
            rim.stroke()
            label.draw(
                at: CGPoint(x: bubble.midX - textSize.width / 2, y: bubble.midY - textSize.height / 2),
                withAttributes: attributes
            )
        }
        cache[key] = image
        return image
    }

    static func puck() -> UIImage {
        let key = "puck"
        if let hit = cache[key] { return hit }
        let diameter: CGFloat = 34
        let size = CGSize(width: diameter + 10, height: diameter + 10)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(x: 5, y: 5, width: diameter, height: diameter)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 5,
                                        color: UIColor.black.withAlphaComponent(0.5).cgColor)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: rect).fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor(red: 0.16, green: 0.50, blue: 1.0, alpha: 1).setFill()
            UIBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3)).fill()

            // An arrowhead pointing up: the direction of travel.
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: rect.midX, y: rect.minY + 7))
            arrow.addLine(to: CGPoint(x: rect.maxX - 9, y: rect.maxY - 8))
            arrow.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - 12))
            arrow.addLine(to: CGPoint(x: rect.minX + 9, y: rect.maxY - 8))
            arrow.close()
            UIColor.white.setFill()
            arrow.fill()
        }
        cache[key] = image
        return image
    }

    private static func badge(symbol: String, color: UIColor, diameter: CGFloat) -> UIImage {
        let size = CGSize(width: diameter + 4, height: diameter + 4)
        return UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(x: 2, y: 2, width: diameter, height: diameter)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.45).cgColor)
            color.setFill()
            UIBezierPath(ovalIn: rect).fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.setStroke()
            let ring = UIBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()

            let configuration = UIImage.SymbolConfiguration(pointSize: diameter * 0.42, weight: .bold)
            let glyph = (UIImage(systemName: symbol, withConfiguration: configuration)
                ?? UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: configuration))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            if let glyph {
                let g = glyph.size
                glyph.draw(in: CGRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2,
                                      width: g.width, height: g.height))
            }
        }
    }
}
