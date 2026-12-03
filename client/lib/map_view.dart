import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart' as vector;

const _timeout = Duration(seconds: 10);

Future<vector.Style> _fetchStyle(Brightness brightness) {
  final palette = brightness == Brightness.dark ? 'dark' : 'positron';
  return vector.StyleReader(
    uri: 'https://tiles.openfreemap.org/styles/$palette',
    httpHeaders: kIsWeb
        ? null
        : const {'User-Agent': 'ChongQuen/0.1 (vn.chongquen.chong_quen)'},
  ).read().timeout(_timeout);
}

class _CheckedTiles extends vector.VectorTileProvider {
  _CheckedTiles(this.source, this.onFailure);
  final vector.VectorTileProvider source;
  final VoidCallback onFailure;

  @override
  int get maximumZoom => source.maximumZoom;
  @override
  int get minimumZoom => source.minimumZoom;
  @override
  vector.TileOffset get tileOffset => source.tileOffset;

  @override
  Future<Uint8List> provide(vector.TileIdentity tile) async {
    try {
      return await source.provide(tile).timeout(_timeout);
    } catch (e) {
      if (e is vector.ProviderException) {
        if (e.statusCode == 404 || e.statusCode == 204) rethrow;
      } else if (e is! TimeoutException) {
        rethrow;
      }
      onFailure();
      // The renderer handles 204 as a missing tile without caching the error.
      throw vector.ProviderException(
        statusCode: 204,
        message: 'Map tile unavailable',
        retryable: vector.Retryable.none,
      );
    }
  }
}

class MapView extends StatefulWidget {
  const MapView({
    super.key,
    this.loadStyle = _fetchStyle,
    this.marker,
    this.eventMarker,
    this.accuracyM,
    this.eventAccuracyM,
    this.stale = false,
    this.focus,
    this.track = const [],
    this.detail,
  });
  final Future<vector.Style> Function(Brightness) loadStyle;
  final LatLng? marker, eventMarker;
  final int? accuracyM, eventAccuracyM;
  final bool stale;
  final Object? focus;
  final List<LatLng> track;
  final Widget? detail;
  @override
  State<MapView> createState() => _MapState();
}

class _MapState extends State<MapView> {
  final camera = MapController();
  late final overview = loadOverview();
  late Future<vector.Style> style;
  Brightness? brightness;
  bool tileError = false;
  int attempt = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Theme.of(context).brightness;
    if (brightness == next) return;
    brightness = next;
    loadMap();
  }

  void loadMap() {
    final current = ++attempt;
    final palette = brightness!;
    tileError = false;
    style = widget
        .loadStyle(palette)
        .then(
          (map) => vector.Style(
            // OpenFreeMap omits the style ID; rendered tiles are keyed by it.
            theme: map.theme.copyWith(id: 'cq-openfreemap-${palette.name}'),
            sprites: map.sprites,
            providers: vector.TileProviders({
              for (final entry in map.providers.tileProviderBySource.entries)
                entry.key: entry.value.type == vector.TileProviderType.vector
                    ? _CheckedTiles(entry.value, () => reportTileError(current))
                    : entry.value,
            }),
          ),
        );
  }

  static Future<List<List<List<LatLng>>>> loadOverview() async {
    final data = jsonDecode(
      await rootBundle.loadString('assets/natural-earth-land.geojson'),
    ) as Map<String, dynamic>;
    return [
      for (final feature in data['features'] as List)
        [
          for (final ring in feature['geometry']['coordinates'] as List)
            [
              for (final point in ring as List)
                LatLng(
                  (point[1] as num).toDouble(),
                  (point[0] as num).toDouble(),
                ),
            ],
        ],
    ];
  }

  void reportTileError(int current) {
    if (!mounted || tileError || current != attempt) return;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || tileError || current != attempt) return;
      setState(() => tileError = true);
    });
  }

  @override
  void didUpdateWidget(covariant MapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focus != oldWidget.focus ||
        widget.marker != null && oldWidget.marker == null ||
        widget.track.isNotEmpty && oldWidget.track.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final track = widget.track;
        final point = widget.eventMarker ?? track.lastOrNull ?? widget.marker;
        if (track.length > 1 && track.any((p) => p != track.first)) {
          camera.fitCamera(
            CameraFit.coordinates(
              coordinates: track,
              padding: const EdgeInsets.all(40),
              maxZoom: 17,
            ),
          );
        } else if (point != null) {
          camera.move(point, 14);
        } else if (oldWidget.marker != null || oldWidget.eventMarker != null) {
          camera.move(const LatLng(16.0, 106.0), 5);
        }
      });
    }
  }

  @override
  void dispose() {
    camera.dispose();
    super.dispose();
  }

  void zoom(double by) {
    final view = camera.camera;
    camera.move(view.center, (view.zoom + by).clamp(2, 19).toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final detail =
        widget.detail ??
        Material(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(24),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  backgroundColor: colors.primaryContainer,
                  foregroundColor: colors.onPrimaryContainer,
                  child: const Icon(Icons.directions_car_outlined),
                ),
                const SizedBox(height: 12),
                Semantics(
                  header: true,
                  child: Text(
                    'Thẻ đặc biệt',
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Chưa có dữ liệu từ hộp xe',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                const Divider(),
                const SizedBox(height: 8),
                Text(
                  'Chưa có tọa độ thiết bị',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Bản đồ hiện chỉ hiển thị nền, không phải vị trí của thiết bị.',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
    final map = FutureBuilder<vector.Style>(
      future: style,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState == ConnectionState.waiting;
        final base = loading ? null : snapshot.data;
        final failed = !loading && (tileError || snapshot.hasError);
        return Stack(
          fit: StackFit.expand,
          children: [
            FlutterMap(
              mapController: camera,
              options: MapOptions(
                initialCenter: widget.marker ?? const LatLng(16.0, 106.0),
                initialZoom: widget.marker == null ? 5 : 14,
                initialCameraFit: widget.marker == null
                    ? CameraFit.bounds(
                        bounds: LatLngBounds(
                          const LatLng(8.4, 102.0),
                          const LatLng(23.4, 109.5),
                        ),
                        padding: const EdgeInsets.all(16),
                      )
                    : null,
                minZoom: 2,
                maxZoom: 19,
                backgroundColor: dark
                    ? const Color(0xff1d303b)
                    : const Color(0xffd8e7ee),
              ),
              children: [
                // Keep the bundled coastlines under the live map, even during loading.
                FutureBuilder(
                  future: overview,
                  builder: (context, snapshot) {
                    final land = snapshot.data;
                    return land == null
                        ? const SizedBox.shrink()
                        : PolygonLayer(
                            polygons: [
                              for (final rings in land)
                                Polygon(
                                  points: rings.first,
                                  holePointsList: rings.skip(1).toList(),
                                  color: dark
                                      ? const Color(0xff354638)
                                      : const Color(0xffeceadb),
                                  borderColor: dark
                                      ? const Color(0xff71877a)
                                      : const Color(0xff92a9a0),
                                  borderStrokeWidth: 1,
                                ),
                            ],
                          );
                  },
                ),
                if (base != null)
                  Offstage(
                    offstage: failed,
                    child: vector.VectorTileLayer(
                      key: ValueKey(attempt),
                      tileProviders: base.providers,
                      theme: base.theme,
                      sprites: base.sprites,
                      layerMode: vector.VectorTileLayerMode.vector,
                      concurrency: 2,
                    ),
                  ),
                if (widget.accuracyM != null || widget.eventAccuracyM != null)
                  CircleLayer(
                    circles: [
                      if ((widget.marker, widget.accuracyM) case (
                        final point?,
                        final meters?,
                      ))
                        CircleMarker(
                          point: point,
                          radius: meters.toDouble(),
                          useRadiusInMeter: true,
                          color: colors.primary.withValues(alpha: .13),
                          borderColor: colors.primary,
                          borderStrokeWidth: 1.5,
                        ),
                      if ((widget.eventMarker, widget.eventAccuracyM)
                          case (final point?, final meters?)
                          when point != widget.marker ||
                              meters != widget.accuracyM)
                        CircleMarker(
                          point: point,
                          radius: meters.toDouble(),
                          useRadiusInMeter: true,
                          color: colors.tertiary.withValues(alpha: .15),
                          borderColor: colors.tertiary,
                          borderStrokeWidth: 1.5,
                        ),
                    ],
                  ),
                if (widget.track.length > 1)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: widget.track,
                        color: colors.primary,
                        strokeWidth: 4,
                      ),
                    ],
                  ),
                if (widget.marker != null || widget.eventMarker != null)
                  MarkerLayer(
                    markers: [
                      if (widget.marker case final marker?)
                        Marker(
                          point: marker,
                          width: 42,
                          height: 42,
                          child: Icon(
                            Icons.location_on,
                            size: 42,
                            color: widget.stale
                                ? colors.onSurfaceVariant
                                : colors.primary,
                            semanticLabel: switch (widget.accuracyM) {
                              final int m =>
                                'Vị trí ước lượng, bán kính $m mét${widget.stale ? ', đã cũ' : ''}',
                              _ =>
                                widget.stale
                                    ? 'Vị trí cuối đã cũ'
                                    : 'Vị trí cuối của hộp',
                            },
                          ),
                        ),
                      if (widget.eventMarker case final point?
                          when point != widget.marker)
                        Marker(
                          point: point,
                          width: 36,
                          height: 36,
                          child: Icon(
                            Icons.place,
                            color: colors.tertiary,
                            semanticLabel: switch (widget.eventAccuracyM) {
                              final int m =>
                                'Vị trí ước lượng của bản ghi, bán kính $m mét',
                              _ => 'Vị trí của bản ghi đã chọn',
                            },
                          ),
                        ),
                    ],
                  ),
              ],
            ),
            Positioned(
              top: 12,
              right: 12,
              child: Material(
                color: colors.surface,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    IconButton(
                      tooltip: 'Phóng to',
                      onPressed: () => zoom(1),
                      icon: const Icon(Icons.add),
                    ),
                    IconButton(
                      tooltip: 'Thu nhỏ',
                      onPressed: () => zoom(-1),
                      icon: const Icon(Icons.remove),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              bottom: 0,
              right: 0,
              left: 0,
              child: Align(
                alignment: Alignment.bottomRight,
                child: Material(
                  color: colors.surface,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(12),
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (base == null || failed)
                        const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Text('Nền tổng quan · Natural Earth'),
                        ),
                      if (base != null && !failed)
                        for (final (name, url) in const [
                          ('OpenFreeMap', 'https://openfreemap.org/'),
                          ('© OpenMapTiles', 'https://www.openmaptiles.org/'),
                          (
                            '© OpenStreetMap',
                            'https://www.openstreetmap.org/copyright',
                          ),
                        ])
                          TextButton(
                            onPressed: () => launchUrl(Uri.parse(url)),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              textStyle: theme.textTheme.labelSmall,
                            ),
                            child: Text(name),
                          ),
                    ],
                  ),
                ),
              ),
            ),
            if (loading || failed)
              Positioned(
                left: 12,
                right: 68,
                top: 12,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Material(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Semantics(
                        liveRegion: true,
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                loading
                                    ? 'Đang tải bản đồ chi tiết…'
                                    : snapshot.hasError
                                    ? 'Không tải được bản đồ chi tiết'
                                    : 'Bản đồ chi tiết tải chưa đủ',
                              ),
                            ),
                            if (failed)
                              TextButton(
                                onPressed: () => setState(loadMap),
                                child: const Text('Thử lại'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth >= 700
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: map),
                SizedBox(
                  height: box.maxHeight,
                  width: widget.detail == null ? 300 : 372,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: detail,
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: map),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight:
                        box.maxHeight * (widget.detail == null ? .46 : .58),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: detail,
                  ),
                ),
              ],
            ),
    );
  }
}
