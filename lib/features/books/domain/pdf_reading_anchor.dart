/// Viewport center in page-relative coordinates, at the saved PDF zoom.
final class PdfReadingAnchor {
  const PdfReadingAnchor(this.x, this.y, this.zoom);

  final double x, y, zoom;

  Map<String, double> toJson() => {'x': x, 'y': y, 'zoom': zoom};

  static PdfReadingAnchor? decode(Object? raw) {
    if (raw is! Map) return null;
    final x = raw['x'], y = raw['y'], zoom = raw['zoom'];
    if (x is! num ||
        !x.isFinite ||
        x < 0 ||
        x > 1 ||
        y is! num ||
        !y.isFinite ||
        y < 0 ||
        y > 1 ||
        zoom is! num ||
        !zoom.isFinite ||
        zoom <= 0) {
      return null;
    }
    return PdfReadingAnchor(x.toDouble(), y.toDouble(), zoom.toDouble());
  }
}
