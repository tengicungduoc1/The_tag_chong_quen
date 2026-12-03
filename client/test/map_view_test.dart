import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chong_quen/map_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart'
    show Style, StyleReader, VectorTileLayer;

final _overview = find.byWidgetPredicate((widget) => widget is PolygonLayer);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Bản cài đóng gói nền địa lý Natural Earth', () async {
    final map = jsonDecode(
      await rootBundle.loadString('assets/natural-earth-land.geojson'),
    ) as Map<String, dynamic>;
    expect(map['type'], 'FeatureCollection');
    final features = map['features'] as List<dynamic>;
    expect(features.length, greaterThan(100));
    expect(
      features.every((feature) => feature['geometry']['type'] == 'Polygon'),
      isTrue,
    );
  });

  testWidgets('Có nền tổng quan dù nguồn chi tiết chưa trả về', (t) async {
    final pending = Completer<Style>();
    await t.runAsync(() async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MapView(loadStyle: (_) => pending.future)),
        ),
      );
      for (var i = 0; i < 30 && _overview.evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        await t.pump(const Duration(milliseconds: 15));
      }
    });
    expect(_overview, findsOneWidget);
    expect(t.widget<PolygonLayer>(_overview).polygons, isNotEmpty);
    expect(find.text('Đang tải bản đồ chi tiết…'), findsOneWidget);
    expect(find.byType(MarkerLayer), findsNothing);
  });

  testWidgets('Ảnh tile sáng không dùng chung bộ nhớ đệm với chế độ tối', (
    t,
  ) async {
    final local = Platform.environment['LOCALAPPDATA'];
    final scratch = local != null
        ? Directory('$local/hermes/cache/scratch')
        : Directory.systemTemp;
    scratch.createSync(recursive: true);
    final cache = scratch.createTempSync('chong-quen-map-test-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => cache.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      cache.deleteSync(recursive: true);
    });
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.pbf')) {
        return http.Response.bytes([], 200);
      }
      return http.Response(
        jsonEncode({
          'version': 8,
          'sources': {
            'base': {
              'type': 'vector',
              'tiles': ['https://example.test/{z}/{x}/{y}.pbf'],
            },
          },
          'layers': [
            {
              'id': 'land',
              'type': 'fill',
              'source': 'base',
              'source-layer': 'land',
              'paint': {'fill-color': '#565656'},
            },
          ],
        }),
        200,
      );
    });
    await t.runAsync(
      () => http.runWithClient(() async {
        final mode = ValueNotifier(Brightness.light);
        addTearDown(mode.dispose);
        final map = MapView(
          loadStyle: (brightness) =>
              StyleReader(uri: 'https://example.test/${brightness.name}.json')
                  .read(),
        );
        await t.pumpWidget(
          ValueListenableBuilder(
            valueListenable: mode,
            builder: (context, brightness, _) => MaterialApp(
              theme: ThemeData(brightness: brightness),
              themeAnimationDuration: Duration.zero,
              home: Scaffold(body: map),
            ),
          ),
        );
        final layer = find.byType(VectorTileLayer);
        Future<VectorTileLayer> currentLayer() async {
          for (var i = 0; i < 30 && layer.evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 15));
            await t.pump();
          }
          expect(layer, findsOneWidget);
          return t.widget<VectorTileLayer>(layer);
        }

        final light = (await currentLayer()).theme.id;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        mode.value = Brightness.dark;
        await t.pump();
        final dark = (await currentLayer()).theme.id;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        await t.pumpWidget(const SizedBox());
        expect(dark, isNot(light));
      }, () => client),
    );
  });

  testWidgets(
    'Nguồn chi tiết lỗi vẫn có nền; thử lại giữ vị trí và độ thu phóng',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(375, 667);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      var calls = 0;
      final pending = Completer<Style>();
      await t.runAsync(() async {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: MapView(
                loadStyle: (brightness) {
                  expect(brightness, Brightness.dark);
                  return ++calls == 1
                      ? Future.error(StateError('mất mạng'))
                      : pending.future;
                },
              ),
            ),
          ),
        );
        for (var i = 0; i < 30 && _overview.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          await t.pump(const Duration(milliseconds: 15));
        }
      });
      expect(t.widget<PolygonLayer>(_overview).polygons, isNotEmpty);
      expect(find.text('Thẻ đặc biệt'), findsOneWidget);
      expect(find.text('Nền tổng quan · Natural Earth'), findsOneWidget);
      expect(find.text('Chưa có tọa độ thiết bị'), findsOneWidget);
      expect(find.text('Chưa có dữ liệu từ hộp xe'), findsOneWidget);
      expect(find.byType(MarkerLayer), findsNothing);
      expect(find.text('Định vị ngay'), findsNothing);
      expect(find.byType(VectorTileLayer), findsNothing);
      final camera = t
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!;
      final initial = camera.camera.zoom;
      await t.tap(find.byTooltip('Phóng to'));
      await t.pump();
      final view = camera.camera;
      expect(view.zoom, closeTo(initial + 1, .001));
      final retry = find.widgetWithText(TextButton, 'Thử lại');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      expect(calls, 2);
      expect(find.text('Đang tải bản đồ chi tiết…'), findsOneWidget);
      expect(camera.camera.center, view.center);
      expect(camera.camera.zoom, view.zoom);
      expect(t.takeException(), isNull);
    },
  );
}
