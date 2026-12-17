/// GeoJSON overlays: the coordinate order, the styling keys, and that one
/// bad feature does not cost the file.
library;

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/data/geojson.dart';

const _doc = '''
{"type": "FeatureCollection", "features": [
  {"type": "Feature",
   "properties": {"name": "County", "stroke": "#ff0000", "fill": "#00ff00",
                  "fill-opacity": 0.25, "stroke-width": 3},
   "geometry": {"type": "Polygon", "coordinates": [
     [[-98, 35], [-97, 35], [-97, 36], [-98, 36], [-98, 35]],
     [[-97.6, 35.4], [-97.4, 35.4], [-97.4, 35.6], [-97.6, 35.4]]]}},
  {"type": "Feature", "properties": {"title": "I-35"},
   "geometry": {"type": "MultiLineString", "coordinates": [
     [[-97.5, 35], [-97.5, 36]], [[-97.4, 35], [-97.4, 36]]]}},
  {"type": "Feature", "properties": {"name": "Tower", "marker-color": "#00f"},
   "geometry": {"type": "Point", "coordinates": [-97.5, 35.5]}},
  {"type": "Feature", "properties": {},
   "geometry": {"type": "Point", "coordinates": ["bad"]}},
  {"type": "Feature", "properties": null,
   "geometry": {"type": "GeometryCollection", "geometries": [
     {"type": "Point", "coordinates": [-96, 34]}]}}
]}
''';

void main() {
  late GeoShapes g;
  setUp(() => g = parseGeoJson(_doc));

  test('longitude comes first in GeoJSON', () {
    final p = g.points.first.pos;
    expect(p.latitude, 35.5);
    expect(p.longitude, -97.5);
  });

  test('polygons keep their holes', () {
    final poly = g.polygons.single;
    expect(poly.outer, hasLength(5));
    expect(poly.holes.single, hasLength(4));
  });

  test('simplestyle keys style the feature', () {
    final s = g.polygons.single.style;
    expect(s.stroke, const Color(0xFFFF0000));
    expect(s.fill!.a, closeTo(0.25, 0.01));
    expect(s.width, 3);
    expect(s.label, 'County');
    expect(g.points.first.style.stroke, const Color(0xFF0000FF),
        reason: 'marker-color colours a point');
  });

  test('multi-geometries split, collections recurse', () {
    expect(g.lines, hasLength(2));
    expect(g.lines.first.style.label, 'I-35', reason: 'title is a label too');
    expect(g.points.map((p) => p.pos.longitude), [-97.5, -96]);
  });

  test('a malformed feature is skipped, the rest kept', () {
    expect(g.count, 1 + 2 + 2);
  });

  test('a bare geometry is a document too', () {
    final one = parseGeoJson('{"type": "Point", "coordinates": [1, 2]}');
    expect(one.points.single.pos.latitude, 2);
  });

  test('something that is not GeoJSON is refused', () {
    expect(() => parseGeoJson('[1, 2]'), throwsFormatException);
    expect(() => parseGeoJson('{"a": 1}'), throwsFormatException);
  });

  group('colours', () {
    test('the forms addon files use', () {
      expect(parseColor('#abc'), const Color(0xFFAABBCC));
      expect(parseColor('#AABBCC'), const Color(0xFFAABBCC));
      expect(parseColor('AABBCC'), const Color(0xFFAABBCC));
      expect(parseColor('#AABBCC80'), const Color(0x80AABBCC),
          reason: 'alpha last, as CSS writes it');
    });

    test('anything else is null', () {
      expect(parseColor('red'), isNull);
      expect(parseColor('#12345'), isNull);
      expect(parseColor(3), isNull);
    });
  });

  group('simplifyShapes', () {
    // A 0.1° square fire with a large unburned hole, a speck of a hole, a
    // speck of a spot fire beside it, and a wobbly edge.
    final text = '''
{"type": "MultiPolygon", "coordinates": [
  [[[0, 0], [0.05, 0.00001], [0.1, 0], [0.1, 0.1], [0, 0.1], [0, 0]],
   [[0.02, 0.02], [0.06, 0.02], [0.06, 0.06], [0.02, 0.06], [0.02, 0.02]],
   [[0.08, 0.08], [0.08001, 0.08], [0.08001, 0.08001], [0.08, 0.08]]],
  [[[1, 1], [1.0001, 1], [1.0001, 1.0001], [1, 1]]]
]}
''';

    test('drops specks and thins edges, keeps the shape', () {
      final s = simplifyShapes(parseGeoJson(text), 0.001);
      expect(s.polygons, hasLength(1), reason: 'the spot fire is gone');
      final p = s.polygons.single;
      expect(p.holes, hasLength(1), reason: 'the big hole stays');
      expect(p.outer, hasLength(5), reason: 'the wobble vertex is gone');
    });

    test('zero tolerance changes nothing', () {
      final raw = parseGeoJson(text);
      expect(identical(simplifyShapes(raw, 0), raw), isTrue);
    });
  });

  test('point icons, sizes and rotation', () {
    final s = parseGeoJson('''
{"type": "FeatureCollection", "features": [
 {"type": "Feature", "properties": {"marker-symbol": "arrow",
   "marker-size": "large", "marker-rotation": -90},
  "geometry": {"type": "Point", "coordinates": [-97, 35]}},
 {"type": "Feature", "properties": {"heading": "350", "marker-size": 500},
  "geometry": {"type": "Point", "coordinates": [-97, 35]}},
 {"type": "Feature", "properties": {"heading": "north"},
  "geometry": {"type": "Point", "coordinates": [-97, 35]}}]}
''');
    final [a, b, c] = s.points;
    expect(a.style.icon, 'arrow');
    expect(a.style.size, 28);
    expect(pointRotation(a), 270);
    expect(pointRotation(a, key: 'heading', offset: 180), 90,
        reason: 'marker-rotation wins; the offset still applies');
    expect(b.style.icon, isNull);
    expect(b.style.size, 64, reason: 'capped');
    expect(pointRotation(b), isNull, reason: 'no key, no direction');
    expect(pointRotation(b, key: 'heading'), 350);
    expect(pointRotation(b, key: 'heading', offset: 180), 170);
    expect(pointRotation(c, key: 'heading'), isNull);
  });
}
