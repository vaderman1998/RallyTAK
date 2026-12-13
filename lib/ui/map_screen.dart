import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_event.dart';
import '../core/cot/shapes.dart';
import '../core/geo.dart';
import '../core/map/map_source.dart';
import '../core/map/tile_store.dart';
import '../core/settings.dart';
import '../core/tak/tak_connection.dart';
import 'item_sheet.dart';
import 'layers_sheet.dart';
import 'mil_symbol.dart';
import 'select_send.dart';

/// Colour for a MIL-STD-2525 affiliation letter.
Color affiliationColor(String a) {
  switch (a) {
    case 'f':
    case 'a':
      return const Color(0xFF80E0FF);
    case 'h':
    case 's':
    case 'j':
    case 'k':
      return const Color(0xFFFF5252);
    case 'n':
      return const Color(0xFF7CFC8A);
    default:
      return const Color(0xFFFFEB3B);
  }
}

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => MapScreenState();
}

class MapScreenState extends State<MapScreen> {
  final MapController _map = MapController();
  late final AppState _app;
  bool _follow = true;
  bool _headingUp = false;
  bool _ready = false;
  bool _centredOnce = false;

  /// The route or shape being drawn, if any.
  _Draft? _draft;

  /// The next tap on the map places a new point.
  bool _placing = false;
  DateTime _pointTapped = DateTime.fromMillisecondsSinceEpoch(0);

  /// The map items picked to send together; null when not picking.
  Set<String>? _selected;

  /// While true, a finger drawn across the map circles items to pick
  /// instead of moving the map.
  bool _lasso = false;
  final List<Offset> _lassoPath = [];

  /// A tap on a map item: picks it while selecting, otherwise opens it.
  void _tapItem(String uid) {
    final picked = _selected;
    if (_draft != null) return;
    if (picked == null) {
      showItemSheet(context, uid);
      return;
    }
    setState(() => picked.contains(uid) ? picked.remove(uid) : picked.add(uid));
  }

  void _toggleSelecting() {
    if (_draft != null) return;
    setState(() {
      _placing = false;
      _lasso = false;
      _lassoPath.clear();
      _selected = _selected == null ? <String>{} : null;
    });
  }

  /// Picks every item inside the loop just drawn.
  void _finishLasso() {
    final picked = _selected;
    if (picked != null && _lassoPath.length >= 3) {
      final camera = _map.camera;
      for (final m in _app.markers.values) {
        final at = camera.latLngToScreenOffset(LatLng(m.lat, m.lon));
        if (_inside(at, _lassoPath)) picked.add(m.uid);
      }
    }
    setState(() {
      _lasso = false;
      _lassoPath.clear();
    });
  }

  static bool _inside(Offset p, List<Offset> loop) {
    var inside = false;
    for (var i = 0, j = loop.length - 1; i < loop.length; j = i++) {
      final a = loop[i], b = loop[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) && p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  void _selectInView() {
    final picked = _selected;
    if (picked == null) return;
    final bounds = _map.camera.visibleBounds;
    setState(() {
      for (final m in _app.markers.values) {
        if (bounds.contains(LatLng(m.lat, m.lon))) picked.add(m.uid);
      }
    });
  }

  Future<void> _sendSelection() async {
    final picked = _selected;
    if (picked == null || picked.isEmpty) return;
    final done = await showSelectionActions(context, picked);
    if (done && mounted) setState(() => _selected = null);
  }

  /// Controls while map items are being picked.
  Widget _selectionBar(Set<String> picked) {
    // Items deleted meanwhile, by me or by whoever shared them, drop out.
    picked.removeWhere((uid) => !_app.markers.containsKey(uid));
    return Material(
      color: const Color(0xF212161A),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${picked.length} selected',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    _lasso ? 'Draw a loop around the items' : 'Tap items to pick them',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(Icons.gesture, color: _lasso ? Theme.of(context).colorScheme.primary : null),
              tooltip: 'Draw around items',
              onPressed: () => setState(() {
                _lasso = !_lasso;
                _lassoPath.clear();
              }),
            ),
            IconButton(
              icon: const Icon(Icons.select_all),
              tooltip: 'Pick everything in view',
              onPressed: _selectInView,
            ),
            IconButton(icon: const Icon(Icons.close), tooltip: 'Stop selecting', onPressed: _toggleSelecting),
            FilledButton(onPressed: picked.isEmpty ? null : _sendSelection, child: const Text('Send')),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _app.addListener(_onAppChanged);
    _app.onEditShape = _editShape;
  }

  /// Opens a saved route or shape for changing.
  void _editShape(String uid) {
    final e = _app.markers[uid];
    final s = e == null ? null : MapShape.fromEvent(e);
    if (e == null || s == null || !mounted) return;
    final d = _Draft(s.kind, editUid: uid, name: e.displayName, color: s.strokeArgb & 0xFFFFFFFF);
    if (s.kind == ShapeKind.circle) {
      final edge = MapShape.destination(s.points.first, s.radiusM, 90);
      d.points.addAll([LatLng(s.points.first.lat, s.points.first.lon), LatLng(edge.lat, edge.lon)]);
    } else {
      d.points.addAll(s.points.map((p) => LatLng(p.lat, p.lon)));
    }
    setState(() {
      _follow = false;
      _draft = d;
    });
  }

  @override
  void dispose() {
    _app.removeListener(_onAppChanged);
    if (_app.onEditShape == _editShape) _app.onEditShape = null;
    super.dispose();
  }

  void _onAppChanged() {
    if (!_ready) return;
    final f = _app.fix;
    if (f == null) return;
    if (_follow) {
      // First fix: jump in from the world view to a useful zoom.
      final zoom = !_centredOnce && _map.camera.zoom < 10 ? 15.0 : _map.camera.zoom;
      _centredOnce = true;
      _map.move(LatLng(f.latitude, f.longitude), zoom);
    }
    if (_headingUp && _app.heading != null) _map.rotate(-_app.heading!);
  }

  /// Centres the map on a point and stops following our own position.
  void goTo(double lat, double lon) {
    setState(() => _follow = false);
    _map.move(LatLng(lat, lon), math.max(_map.camera.zoom, 15));
  }

  void _toggleFollow() {
    setState(() => _follow = !_follow);
    if (_follow) _onAppChanged();
  }

  void _toggleOrientation() {
    setState(() => _headingUp = !_headingUp);
    if (_headingUp) {
      if (_app.heading != null) _map.rotate(-_app.heading!);
    } else {
      _map.rotate(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final settings = app.settings;
    final base = app.baseSource;
    final fix = app.fix;
    final nav = app.navTarget;
    final self = fix == null ? null : LatLng(fix.latitude, fix.longitude);
    final draft = _draft;
    final picked = _selected;
    final shapes = [
      for (final m in app.markers.values)
        // The one being edited is shown as the draft instead.
        if (m.uid != draft?.editUid)
          if (MapShape.fromEvent(m) case final s?) (m, s),
    ];
    LatLng ll(GeoPoint p) => LatLng(p.lat, p.lon);
    Color argb(int v) => Color(v & 0xFFFFFFFF);

    return Stack(
      children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: LatLng(settings.lastLat, settings.lastLon),
            initialZoom: settings.lastZoom,
            minZoom: 2,
            maxZoom: 21,
            backgroundColor: const Color(0xFF1B1F23),
            onMapReady: () {
              _ready = true;
              _onAppChanged();
            },
            onTap: (_, point) {
              // A tap that picked up a point must not also count as a tap on the map.
              if (DateTime.now().difference(_pointTapped) < const Duration(milliseconds: 150)) return;
              if (_selected != null) return;
              if (_placing) {
                setState(() => _placing = false);
                _showDropSheet(point);
                return;
              }
              if (_draft != null) setState(() => _draft!.add(point));
            },
            onLongPress: (_, point) {
              if (_draft == null && _selected == null) _showDropSheet(point);
            },
            onPositionChanged: (camera, hasGesture) {
              if (hasGesture && _follow) setState(() => _follow = false);
              settings.saveCamera(camera.center.latitude, camera.center.longitude, camera.zoom);
            },
          ),
          children: [
            _tiles(app.tiles, base),
            for (final o in app.overlays)
              if (o.id != base.id) _tiles(app.tiles, o),
            if (app.imageOverlays.any((o) => o.visible))
              OverlayImageLayer(
                overlayImages: [
                  for (final o in app.imageOverlays)
                    if (o.visible)
                      RotatedOverlayImage(
                        // Large scans are shown at a size a phone can hold in memory.
                        imageProvider: ResizeImage(
                          FileImage(File(app.imageOverlayPath(o))),
                          width: 2048,
                          height: 2048,
                          policy: ResizeImagePolicy.fit,
                        ),
                        topLeftCorner: ll(o.topLeft),
                        bottomLeftCorner: ll(o.bottomLeft),
                        bottomRightCorner: ll(o.bottomRight),
                        opacity: o.opacity,
                        gaplessPlayback: true,
                      ),
                ],
              ),
            PolygonLayer(
              polygons: [
                for (final (_, s) in shapes)
                  if (s.isClosed)
                    Polygon(
                      points: s.outline.map(ll).toList(),
                      color: s.fillArgb == null ? null : argb(s.fillArgb!),
                      borderColor: argb(s.strokeArgb),
                      borderStrokeWidth: s.strokeWidth.clamp(1, 8).toDouble(),
                    ),
                if (draft != null && draft.isArea && draft.outline.length >= 3)
                  Polygon(
                    points: draft.outline,
                    color: const Color(0x33FFA726),
                    borderColor: const Color(0xFFFFA726),
                    borderStrokeWidth: 3,
                  ),
              ],
            ),
            PolylineLayer(
              polylines: [
                for (final (_, s) in shapes)
                  if (!s.isClosed)
                    Polyline(
                      points: s.points.map(ll).toList(),
                      strokeWidth: s.strokeWidth.clamp(1, 8).toDouble(),
                      color: argb(s.strokeArgb),
                      borderStrokeWidth: 1,
                      borderColor: Colors.black54,
                    ),
                if (draft != null && draft.points.length >= 2 && !(draft.isArea && draft.outline.length >= 3))
                  Polyline(points: draft.points, strokeWidth: 3, color: const Color(0xFFFFA726)),
              ],
            ),
            if (self != null && nav != null)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: [self, LatLng(nav.lat, nav.lon)],
                    strokeWidth: 3,
                    color: const Color(0xFFFFA726),
                    pattern: StrokePattern.dashed(segments: const [12, 8]),
                  ),
                ],
              ),
            MarkerLayer(
              rotate: true,
              markers: [
                for (final (m, s) in shapes) ...[
                  if (s.kind == ShapeKind.route)
                    for (var i = 0; i < s.points.length; i++)
                      Marker(
                        point: ll(s.points[i]),
                        width: 12,
                        height: 12,
                        child: IgnorePointer(
                          child: Container(
                            decoration: BoxDecoration(
                              color: nav?.uid == m.uid && nav?.leg == i ? const Color(0xFFFFA726) : argb(s.strokeArgb),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.black, width: 1.5),
                            ),
                          ),
                        ),
                      ),
                  Marker(
                    point: ll(s.anchor),
                    width: 120,
                    height: 30,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _tapItem(m.uid),
                      child: Center(child: _Label(m.displayName, picked: picked?.contains(m.uid) ?? false)),
                    ),
                  ),
                ],
                for (final m in app.markers.values)
                  if (!isShapeType(m.type))
                    _pointMarker(app, m, nav?.uid == m.uid, picked?.contains(m.uid) ?? false),
                for (final c in app.contacts.values) _contactMarker(app, c, nav?.uid == c.uid),
              ],
            ),
            // The draft's points, on top so they can be picked up.
            if (draft != null)
              MarkerLayer(
                markers: [
                  for (var i = 0; i < draft.points.length; i++)
                    Marker(
                      point: draft.points[i],
                      width: 36,
                      height: 36,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() {
                          _pointTapped = DateTime.now();
                          draft.selected = draft.selected == i ? null : i;
                        }),
                        child: Center(
                          child: Container(
                            width: draft.selected == i ? 22 : 16,
                            height: draft.selected == i ? 22 : 16,
                            decoration: BoxDecoration(
                              color: draft.selected == i ? Colors.white : const Color(0xFFFFA726),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: draft.selected == i ? const Color(0xFFFFA726) : Colors.black,
                                width: draft.selected == i ? 4 : 2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            if (self != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: self,
                    width: 44,
                    height: 44,
                    child: _SelfMarker(heading: app.heading, color: teamColor(settings.team)),
                  ),
                ],
              ),
            if (base.attribution.isNotEmpty)
              Align(
                alignment: Alignment.bottomLeft,
                child: Container(
                  // Clear of the position readout along the bottom.
                  margin: const EdgeInsets.fromLTRB(8, 4, 4, 46),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4)),
                  child: Text(base.attribution, style: const TextStyle(fontSize: 10, color: Colors.white70)),
                ),
              ),
          ],
        ),
        if (_lasso && picked != null)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) => setState(() {
                _lassoPath
                  ..clear()
                  ..add(d.localPosition);
              }),
              onPanUpdate: (d) => setState(() => _lassoPath.add(d.localPosition)),
              onPanEnd: (_) => _finishLasso(),
              child: CustomPaint(painter: _LassoPainter(List.of(_lassoPath))),
            ),
          ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (nav != null) ...[_NavCard(app: app, target: nav), const SizedBox(height: 6)],
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: _IdentityPanel(app: app),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // A second column forms to the left when the screen is
                      // too short for one, as it is in landscape.
                      Wrap(
                        direction: Axis.vertical,
                        textDirection: TextDirection.rtl,
                        runSpacing: 8,
                        children: [
                          _MapButton(
                            icon: Icons.layers_outlined,
                            tooltip: 'Maps and offline areas',
                            onTap: () => showLayersSheet(context, () => _map.camera),
                          ),
                          _MapButton(
                            icon: _follow ? Icons.my_location : Icons.location_searching,
                            tooltip: _follow ? 'Following my position' : 'Centre on my position',
                            active: _follow,
                            onTap: _toggleFollow,
                          ),
                          _MapButton(
                            icon: _headingUp ? Icons.navigation : Icons.explore_outlined,
                            tooltip: _headingUp ? 'Heading up' : 'North up',
                            active: _headingUp,
                            onTap: _toggleOrientation,
                          ),
                          _MapButton(
                            icon: Icons.add_location_alt_outlined,
                            tooltip: 'Add a point',
                            active: _placing,
                            onTap: () {
                              if (_draft == null && _selected == null) setState(() => _placing = !_placing);
                            },
                          ),
                          _MapButton(
                            icon: Icons.draw_outlined,
                            tooltip: 'Draw a route or shape',
                            active: draft != null,
                            onTap: _chooseDrawing,
                          ),
                          _MapButton(
                            icon: Icons.checklist,
                            tooltip: 'Select items to send together',
                            active: picked != null,
                            onTap: _toggleSelecting,
                          ),
                          _MapButton(
                            icon: Icons.add,
                            tooltip: 'Zoom in',
                            onTap: () => _map.move(_map.camera.center, _map.camera.zoom + 1),
                          ),
                          _MapButton(
                            icon: Icons.remove,
                            tooltip: 'Zoom out',
                            onTap: () => _map.move(_map.camera.center, _map.camera.zoom - 1),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (draft != null) ...[_draftBar(app, draft), const SizedBox(height: 6)],
                if (picked != null) ...[_selectionBar(picked), const SizedBox(height: 6)],
                if (_placing) ...[
                  Material(
                    color: const Color(0xE6101C24),
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
                      child: Row(
                        children: [
                          const Icon(Icons.add_location_alt_outlined, size: 18),
                          const SizedBox(width: 8),
                          const Expanded(child: Text('Tap the map where the point goes')),
                          TextButton(onPressed: () => setState(() => _placing = false), child: const Text('Cancel')),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                _PositionBar(app: app),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _chooseDrawing() async {
    if (_draft != null || _selected != null) return;
    final kind = await showModalBottomSheet<ShapeKind>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (kind, icon, title, hint) in const [
              (ShapeKind.route, Icons.route, 'Route', 'Waypoints to follow in order'),
              (ShapeKind.line, Icons.polyline, 'Line', 'A boundary, phase line or path'),
              (ShapeKind.polygon, Icons.pentagon_outlined, 'Area', 'A closed shape with any number of corners'),
              (ShapeKind.circle, Icons.circle_outlined, 'Circle', 'A centre and a radius'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(title),
                subtitle: Text(hint),
                onTap: () => Navigator.pop(sheet, kind),
              ),
          ],
        ),
      ),
    );
    if (kind != null && mounted) {
      setState(() {
        _placing = false;
        _draft = _Draft(kind);
      });
    }
  }

  /// Progress and controls while a route or shape is being drawn.
  Widget _draftBar(AppState app, _Draft d) {
    final units = app.settings.units;
    final String status;
    if (d.selected != null) {
      status = 'Tap the map to move this point';
    } else if (d.kind == ShapeKind.circle) {
      status = d.points.isEmpty
          ? 'Tap the centre of the circle'
          : (d.radiusM <= 0 ? 'Tap where its edge should be' : 'Radius ${formatDistance(d.radiusM, units)}');
    } else if (d.points.isEmpty) {
      status = 'Tap the map to add the first point';
    } else {
      status =
          '${d.points.length} point${d.points.length == 1 ? '' : 's'}'
          '${d.points.length > 1 ? ' · ${formatDistance(d.lengthM, units)}' : ''}';
    }
    return Material(
      color: const Color(0xF212161A),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    d.editUid == null ? 'New ${d.label.toLowerCase()}' : 'Editing ${d.name ?? d.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  Text(
                    status,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            if (d.selected != null)
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Remove this point',
                onPressed: d.canRemoveSelected ? () => setState(d.removeSelected) : null,
              )
            else
              IconButton(
                icon: const Icon(Icons.undo),
                tooltip: 'Remove the last point',
                onPressed: d.points.isEmpty ? null : () => setState(d.undo),
              ),
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: 'Cancel',
              onPressed: () => setState(() => _draft = null),
            ),
            FilledButton(onPressed: d.isComplete ? () => _finishDrawing(d) : null, child: const Text('Done')),
          ],
        ),
      ),
    );
  }

  static const List<(int, String)> _shapeColors = [
    (0xFFFFFFFF, 'White'),
    (0xFFFF0000, 'Red'),
    (0xFFFF7700, 'Orange'),
    (0xFFFFFF00, 'Yellow'),
    (0xFF00FF00, 'Green'),
    (0xFF00FFFF, 'Cyan'),
    (0xFF0000FF, 'Blue'),
    (0xFFFF00FF, 'Magenta'),
  ];

  Future<void> _finishDrawing(_Draft d) async {
    final app = context.read<AppState>();
    final existing = app.markers.values.where((m) => MapShape.fromEvent(m)?.kind == d.kind).length;
    final name = TextEditingController(text: d.name ?? '${d.label} ${existing + 1}');
    var color = d.color ?? (d.kind == ShapeKind.route ? 0xFF00FFFF : 0xFFFF0000);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setDialog) => AlertDialog(
          title: Text('Save ${d.label.toLowerCase()}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final (value, label) in _shapeColors)
                    Tooltip(
                      message: label,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => setDialog(() => color = value),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: Color(value),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: color == value ? Theme.of(dialog).colorScheme.primary : Colors.black,
                              width: color == value ? 4 : 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Keep drawing')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(app.canShareShapes ? 'Save & share' : 'Save')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    app.addShape(
      uid: d.editUid,
      kind: d.kind,
      name: name.text.trim().isEmpty ? d.label : name.text.trim(),
      points: [
        for (final p in d.points.take(d.kind == ShapeKind.circle ? 1 : d.points.length))
          (lat: p.latitude, lon: p.longitude),
      ],
      radiusM: d.radiusM,
      colorArgb: color.toSigned(32),
    );
    setState(() => _draft = null);
  }

  Widget _tiles(TileStore store, MapSource s) => TileLayer(
    key: ValueKey('tiles-${s.id}'),
    tileProvider: StoreTileProvider(s, store),
    minNativeZoom: s.minZoom,
    maxNativeZoom: s.maxZoom,
    maxZoom: 22,
    // Two rings of tiles beyond the screen are loaded ahead, so dragging
    // moves onto map that is already there.
    panBuffer: 2,
    keepBuffer: 3,
    tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 60)),
    evictErrorTileStrategy: EvictErrorTileStrategy.notVisibleRespectMargin,
  );

  Marker _contactMarker(AppState app, CotEvent c, bool isTarget) {
    final color = teamColor(c.team);
    final stale = c.isStale;
    return Marker(
      point: LatLng(c.lat, c.lon),
      width: 120,
      height: 54,
      alignment: Alignment.center,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showItemSheet(context, c.uid),
        child: Opacity(
          opacity: stale ? 0.45 : 1,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 15),
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(color: isTarget ? const Color(0xFFFFA726) : Colors.black, width: isTarget ? 3 : 2),
                ),
                alignment: Alignment.center,
                child: c.source.isRadio
                    ? const Icon(Icons.settings_input_antenna, size: 12, color: Colors.black)
                    : null,
              ),
              _Label(c.displayName),
            ],
          ),
        ),
      ),
    );
  }

  Marker _pointMarker(AppState app, CotEvent m, bool isTarget, bool isPicked) {
    final argb = m.colorArgb;
    final color = argb != null ? Color(argb & 0xFFFFFFFF) : affiliationColor(m.affiliation);
    final Widget symbol;
    if (m.isAtom) {
      // A military symbol: its shape and colour come from the type, not
      // from any colour the sender attached.
      symbol = MilSymbol(type: m.type);
    } else {
      symbol = Icon(
        m.type.startsWith('b-m-p-w') ? Icons.flag : Icons.place,
        size: 28,
        color: color,
        shadows: const [Shadow(blurRadius: 3, color: Colors.black)],
      );
    }
    return Marker(
      point: LatLng(m.lat, m.lon),
      width: 120,
      height: 58,
      alignment: Alignment.center,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _tapItem(m.uid),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 13),
            Container(
              decoration: isPicked || isTarget
                  ? BoxDecoration(
                      shape: BoxShape.circle,
                      color: isPicked ? const Color(0x664FC3F7) : null,
                      border: Border.all(
                          color: isPicked ? const Color(0xFF4FC3F7) : const Color(0xFFFFA726), width: 2),
                    )
                  : null,
              child: symbol,
            ),
            _Label(m.displayName, picked: isPicked),
          ],
        ),
      ),
    );
  }

  Future<void> _showDropSheet(LatLng point) async {
    final app = context.read<AppState>();
    final name = TextEditingController(text: 'OBJ ${app.markers.length + 1}');
    final remarks = TextEditingController();
    var kind = 'u';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) {
          void drop({required bool navigate, bool share = true}) {
            final label = name.text.trim().isEmpty ? 'Point' : name.text.trim();
            final e = app.dropMarker(
              name: label,
              lat: point.latitude,
              lon: point.longitude,
              affiliation: kind.length == 1 ? kind : 'u',
              type: kind.length == 1 ? null : kind,
              remarks: remarks.text.trim(),
              share: share,
            );
            if (navigate) app.navigateTo(NavTarget(uid: e.uid, name: label, lat: e.lat, lon: e.lon));
            Navigator.pop(sheet);
          }

          final rb = app.rangeAndBearing(point.latitude, point.longitude);
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(sheet).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('New point', style: Theme.of(sheet).textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  [
                    formatCoord(point.latitude, point.longitude, app.settings.coordFormat),
                    if (rb != null) '${formatDistance(rb.$1, app.settings.units)} at ${formatBearing(rb.$2)}',
                  ].join('   '),
                  style: Theme.of(sheet).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Name', isDense: true),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (value, label) in const [
                      ('u', 'Unknown'),
                      ('f', 'Friendly'),
                      ('h', 'Hostile'),
                      ('n', 'Neutral'),
                      ('b-m-p-s-m', 'Spot'),
                      ('b-m-p-w', 'Waypoint'),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: kind == value,
                        onSelected: (_) => setSheet(() => kind = value),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: remarks,
                  decoration: const InputDecoration(labelText: 'Remarks (optional)', isDense: true),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.add_location_alt_outlined),
                        label: const Text('Drop only'),
                        onPressed: () => drop(navigate: false, share: false),
                      ),
                    ),
                    if (app.canSharePoints) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          icon: const Icon(Icons.share_location),
                          label: const Text('Drop & share'),
                          onPressed: () => drop(navigate: false),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.near_me_outlined),
                        label: const Text('Navigate only'),
                        onPressed: () {
                          app.navigateTo(
                            NavTarget(
                              name: formatCoord(point.latitude, point.longitude, app.settings.coordFormat),
                              lat: point.latitude,
                              lon: point.longitude,
                            ),
                          );
                          Navigator.pop(sheet);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.flag_outlined),
                        label: Text(app.canSharePoints ? 'Share & navigate' : 'Drop & navigate'),
                        onPressed: () => drop(navigate: true),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A route or shape while it is being drawn.
class _Draft {
  _Draft(this.kind, {this.editUid, this.name, this.color});
  final ShapeKind kind;

  /// The saved shape this replaces, with its name and colour, when editing.
  final String? editUid;
  final String? name;
  final int? color;

  /// The point picked up to be moved or removed.
  int? selected;

  /// Points tapped so far; for a circle, the centre and then a point on its
  /// edge.
  final List<LatLng> points = [];

  String get label => MapShape(kind: kind, points: const []).kindLabel;
  bool get isArea => kind == ShapeKind.polygon || kind == ShapeKind.circle;

  void add(LatLng p) {
    final i = selected;
    if (i != null) {
      // Moving a circle's centre takes its edge along.
      if (kind == ShapeKind.circle && i == 0 && points.length == 2) {
        points[1] = LatLng(
          points[1].latitude + p.latitude - points[0].latitude,
          points[1].longitude + p.longitude - points[0].longitude,
        );
      }
      points[i] = p;
      selected = null;
      return;
    }
    // A circle's second point is its edge; tapping again moves the edge.
    if (kind == ShapeKind.circle && points.length == 2) points.removeLast();
    points.add(p);
  }

  void undo() => points.removeLast();

  /// A circle keeps its centre; its edge can go, to be placed again.
  bool get canRemoveSelected => selected != null && !(kind == ShapeKind.circle && selected == 0);

  void removeSelected() {
    points.removeAt(selected!);
    selected = null;
  }

  double get radiusM => kind == ShapeKind.circle && points.length == 2
      ? distanceM(points[0].latitude, points[0].longitude, points[1].latitude, points[1].longitude)
      : 0;

  double get lengthM {
    var total = 0.0;
    for (var i = 1; i < points.length; i++) {
      total += distanceM(points[i - 1].latitude, points[i - 1].longitude, points[i].latitude, points[i].longitude);
    }
    return total;
  }

  /// The area's boundary as drawn so far.
  List<LatLng> get outline {
    if (kind != ShapeKind.circle) return points;
    if (radiusM <= 0) return const [];
    final centre = (lat: points[0].latitude, lon: points[0].longitude);
    return [
      for (var i = 0; i < 72; i++)
        () {
          final p = MapShape.destination(centre, radiusM, i * 5.0);
          return LatLng(p.lat, p.lon);
        }(),
    ];
  }

  bool get isComplete => switch (kind) {
    ShapeKind.circle => radiusM > 0,
    ShapeKind.polygon || ShapeKind.rectangle => points.length >= 3,
    ShapeKind.route || ShapeKind.line => points.length >= 2,
  };
}

/// The loop being drawn around items to pick.
class _LassoPainter extends CustomPainter {
  _LassoPainter(this.path);
  final List<Offset> path;

  @override
  void paint(Canvas canvas, Size size) {
    if (path.length < 2) return;
    final loop = ui.Path()..addPolygon(path, true);
    canvas.drawPath(loop, Paint()..color = const Color(0x334FC3F7));
    canvas.drawPath(
      loop,
      Paint()
        ..color = const Color(0xFF4FC3F7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(_LassoPainter old) => old.path.length != path.length;
}

class _Label extends StatelessWidget {
  const _Label(this.text, {this.picked = false});
  final String text;
  final bool picked;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 1),
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
    decoration: BoxDecoration(
      color: picked ? const Color(0xFF4FC3F7) : Colors.black.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(3),
    ),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: 11, color: picked ? Colors.black : Colors.white, fontWeight: FontWeight.w600, height: 1.1),
    ),
  );
}

class _SelfMarker extends StatelessWidget {
  const _SelfMarker({required this.heading, required this.color});
  final double? heading;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (heading == null) {
      return Center(
        child: Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
          ),
        ),
      );
    }
    return Transform.rotate(
      angle: heading! * math.pi / 180,
      child: Stack(
        alignment: Alignment.center,
        children: [
          const Icon(Icons.navigation, size: 42, color: Colors.white),
          Icon(Icons.navigation, size: 32, color: color),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({required this.icon, required this.tooltip, required this.onTap, this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: const Color(0xE612161A),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        icon: Icon(icon, color: active ? Theme.of(context).colorScheme.primary : Colors.white),
        tooltip: tooltip,
        onPressed: onTap,
      ),
    ),
  );
}

/// Who I am and which links are up, in the map's top corner.
class _IdentityPanel extends StatelessWidget {
  const _IdentityPanel({required this.app});
  final AppState app;

  static const _up = Color(0xFF66BB6A);
  static const _busy = Color(0xFFFFCA28);
  static const _down = Color(0xFFEF5350);

  static Color _linkColor(Iterable<LinkState> states) {
    if (states.any((s) => s == LinkState.connected)) return _up;
    if (states.any((s) => s == LinkState.connecting)) return _busy;
    return _down;
  }

  Widget _chip(String label, Color color, String tooltip) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0xE612161A),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 10, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final servers = app.connections.values.map((c) => c.state.value).toList();
    final radio = app.meshtastic.state.value;
    final beartooth = app.beartooth.state.value;
    final meshOn = app.meshSa.running.value;
    final chips = [
      if (servers.isNotEmpty)
        _chip(
          servers.length == 1 ? 'Server' : 'Servers ${app.connectedServers}/${servers.length}',
          _linkColor(servers),
          'TAK servers: ${app.connectedServers} of ${servers.length} connected',
        ),
      if (meshOn) _chip('WiFi mesh', _up, 'Network mesh: on'),
      if (radio != LinkState.disabled)
        _chip(beartooth == LinkState.disabled ? 'Radio' : 'Meshtastic', _linkColor([radio]), 'Meshtastic radio'),
      if (beartooth != LinkState.disabled) _chip('Beartooth', _linkColor([beartooth]), 'Beartooth radio'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            // The team colour runs down the edge.
            decoration: BoxDecoration(
              color: const Color(0xE612161A),
              border: Border(left: BorderSide(color: teamColor(s.team), width: 5)),
            ),
            padding: const EdgeInsets.fromLTRB(9, 6, 12, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    s.callsign,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: Colors.white),
                  ),
                ),
                if (!s.broadcastPosition) ...[
                  const SizedBox(width: 8),
                  const Tooltip(
                    message: 'Not sharing my position',
                    child: Icon(Icons.visibility_off, size: 16, color: _busy),
                  ),
                ],
              ],
            ),
          ),
        ),
        ...chips,
        if (chips.isEmpty) _chip('No links', Colors.white24, 'No server, network mesh or radio is in use'),
      ],
    );
  }
}

/// Own position, along the bottom of the map.
class _PositionBar extends StatelessWidget {
  const _PositionBar({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final f = app.fix;
    return Material(
      color: const Color(0xE612161A),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: f == null
            ? Row(
                children: [
                  Expanded(
                    child: Text(
                      app.locationError ?? 'Waiting for GPS…',
                      style: const TextStyle(color: Color(0xFFFFCA28), fontSize: 13),
                    ),
                  ),
                  if (app.locationError != null) TextButton(onPressed: app.retryLocation, child: const Text('Retry')),
                ],
              )
            : DefaultTextStyle(
                style: const TextStyle(color: Colors.white, fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  children: [
                    Text(
                      formatCoord(f.latitude, f.longitude, s.coordFormat),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text('±${formatDistance(f.accuracy, s.units)}'),
                    Text(formatAltitude(f.altitude, s.units)),
                    Text(formatSpeed(f.speed < 0 ? 0 : f.speed, s.units)),
                    if (app.heading != null) Text(formatBearing(app.heading!)),
                  ],
                ),
              ),
      ),
    );
  }
}

/// Range, bearing and a steering arrow to the current target.
class _NavCard extends StatelessWidget {
  const _NavCard({required this.app, required this.target});
  final AppState app;
  final NavTarget target;

  @override
  Widget build(BuildContext context) {
    final rb = app.rangeAndBearing(target.lat, target.lon);
    final heading = app.heading;
    final speed = app.fix?.speed ?? 0;
    String? eta;
    if (rb != null && speed > 0.7) {
      final secs = (rb.$1 / speed).round();
      eta = secs < 3600 ? '${(secs / 60).ceil()} min' : '${secs ~/ 3600} h ${(secs % 3600) ~/ 60} min';
    }
    return Material(
      color: const Color(0xF2261A05),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 2, 6),
        child: Row(
          children: [
            // Points where to turn: straight up means dead ahead.
            Transform.rotate(
              angle: rb == null ? 0 : ((rb.$2 - (heading ?? 0)) * math.pi / 180),
              child: Icon(Icons.arrow_upward, size: 34, color: rb == null ? Colors.white30 : const Color(0xFFFFA726)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    target.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  Text(
                    rb == null
                        ? 'Waiting for GPS…'
                        : '${formatDistance(rb.$1, app.settings.units)}   ${formatBearing(rb.$2)}${eta == null ? '' : '   $eta'}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white70),
              tooltip: 'Stop navigating',
              onPressed: () => app.navigateTo(null),
            ),
          ],
        ),
      ),
    );
  }
}
