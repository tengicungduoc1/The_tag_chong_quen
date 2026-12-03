import 'dart:async';
import 'dart:typed_data' show ByteData, Endian;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

import 'nearby.dart';

import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;

import 'account.dart';
import 'history_queue.dart';
import 'inventory.dart';
import 'login_android.dart'
    if (dart.library.js_interop) 'login_web.dart'
    as platform;
import 'map_view.dart';
import 'monitor.dart';
import 'offline_inventory.dart';
import 'service.dart';
import 'tag_radio.dart';
import 'vehicle.dart';
import 'vehicle_wifi.dart';
import 'welcome.dart';

typedef _TagAccess = ({TagProfile profile, LocalTagGrant grant});

void main() => runApp(const MyApp());

class MyApp extends StatefulWidget {
  const MyApp({super.key, this.now = DateTime.now});
  final DateTime Function() now;
  @override
  State<MyApp> createState() => _AppState();
}

class _AppState extends State<MyApp> {
  ThemeMode mode = ThemeMode.system;
  ThemeData theme(Brightness b) {
    final dark = b == Brightness.dark;
    final primary = dark ? const Color(0xffffa37f) : const Color(0xffa8300b);
    final colors =
        ColorScheme.fromSeed(
          seedColor: const Color(0xffb63812),
          brightness: b,
        ).copyWith(
          primary: primary,
          onPrimary: dark ? const Color(0xff351006) : Colors.white,
          primaryContainer: dark
              ? const Color(0xff47251b)
              : const Color(0xffffe7dd),
          onPrimaryContainer: dark
              ? const Color(0xffffd9c8)
              : const Color(0xff682008),
          surface: dark ? const Color(0xff141619) : const Color(0xfff5f6f8),
          onSurface: dark ? const Color(0xfff3f4f6) : const Color(0xff171a20),
          surfaceContainerLow: dark ? const Color(0xff1e2126) : Colors.white,
          surfaceContainerHighest: dark
              ? const Color(0xff30353d)
              : const Color(0xffe3e6ec),
          onSurfaceVariant: dark
              ? const Color(0xffb9bec8)
              : const Color(0xff505862),
          outlineVariant: dark
              ? const Color(0xff393f49)
              : const Color(0xffd9dde4),
        );
    return ThemeData(
      colorScheme: colors,
      useMaterial3: true,
      scaffoldBackgroundColor: colors.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceContainerLow,
        indicatorColor: colors.primaryContainer,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Chống Quên',
    debugShowCheckedModeBanner: false,
    themeMode: mode,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    locale: const Locale('vi'),
    supportedLocales: const [Locale('vi')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Shell(
      mode: mode,
      setMode: (v) => setState(() => mode = v),
      now: widget.now,
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.mode,
    required this.setMode,
    this.now = DateTime.now,
  });
  final ThemeMode mode;
  final ValueChanged<ThemeMode> setMode;
  final DateTime Function() now;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  static const config = Config.environment();
  late final api = Api(config, http.Client());
  late final offlineStore = OfflineInventoryStore(
    read: () => platform.readOffline(config),
    write: (value) => platform.saveOffline(config, value),
  );
  late final auth = Account(
    api,
    read: () => platform.readRefresh(config),
    write: (v) async {
      try {
        await platform.saveRefresh(config, v);
      } finally {
        if (v == null && _canDiscover) await offlineStore.clear();
      }
    },
  );
  bool busy = false, recover = false, radioBusy = false;
  bool offline = false;
  String? message;
  String? accountProgress;
  Inventory? data;
  final _loadedParts = <InventoryPart, int>{};
  final _inventoryErrors = <InventoryPart, Object>{};
  bool refreshing = false;
  List<RowData> history = const [];
  DateTime? snapshotAt, observationsAt, historyAt;
  OfflineInventory? local;
  final readings = <String, GroupReading>{};
  final tagReadings = <String, GroupReading>{};
  final proximity = <String, LocalTagGrant>{};
  final _contextVerdicts = <String, int>{};
  int _contextRequest = 0;
  final _syncStages = <String, String>{};
  _Section tab = _Section.groups;
  int revision = 0, latest = 0, _nearbyEpoch = 0;

  void _selectTab(_Section section) => setState(() => tab = section);
  bool get configured => config.valid && platform.supportsLogin;

  String? get _owner {
    final copy = local;
    return auth.session?.id ??
        (copy != null && offlineGrantFresh(copy.at, widget.now())
            ? copy.owner
            : null);
  }

  static bool _unavailable(Object error) =>
      error is TimeoutException ||
      error is http.ClientException ||
      error is ServiceError && const {502, 503, 504}.contains(error.status);

  bool _ready(InventoryPart part) =>
      auth.session != null &&
      !offline &&
      _loadedParts.containsKey(part) &&
      !_inventoryErrors.containsKey(part);
  bool get _canManageTags =>
      _ready(InventoryPart.groups) && _ready(InventoryPart.tags);
  bool get _hasCore =>
      _loadedParts.containsKey(InventoryPart.groups) &&
      _loadedParts.containsKey(InventoryPart.tags);
  static bool _readDenied(Object? error) =>
      error is ServiceError && (error.status == 401 || error.status == 403);
  bool get _nearbyDenied =>
      _readDenied(_inventoryErrors[InventoryPart.groups]) ||
      _readDenied(_inventoryErrors[InventoryPart.tags]);
  String? _inventoryError(InventoryPart part) {
    final error = _inventoryErrors[part];
    return error == null ? null : inventoryFailure(part, error);
  }

  Future<OfflineInventory?> _loadLocal() async {
    if (!_canDiscover) return null;
    try {
      return await offlineStore.load(
        await platform.readRefresh(config),
        widget.now(),
      );
    } catch (_) {
      return null; // A damaged or unavailable cache cannot open private data.
    }
  }

  void _useLocal(OfflineInventory copy) {
    local = copy;
    data = copy.data;
    for (final part in InventoryPart.values) {
      _loadedParts[part] = 0;
    }
    history = copy.history;
    snapshotAt = copy.at;
    observationsAt = copy.observationsAt;
    historyAt = copy.historyAt;
    offline = true;
    proximity
      ..clear()
      ..addAll(copy.grants);
  }

  Future<void> _persistLocal() async {
    final session = auth.session, info = data, snapshot = snapshotAt;
    if (!_canDiscover ||
        session == null ||
        info == null ||
        snapshot == null ||
        !_hasCore ||
        _nearbyDenied) {
      return;
    }
    try {
      await offlineStore.save(
        session,
        info,
        proximity,
        widget.now(),
        snapshotAt: snapshot,
        observationsAt: observationsAt,
        history: history,
        historyAt: historyAt,
      );
    } catch (_) {
      // Online use is still available if Android cannot save the local copy.
    }
  }

  void _clearPrivate() {
    revision++;
    data = null;
    _loadedParts.clear();
    _inventoryErrors.clear();
    refreshing = false;
    history = const [];
    snapshotAt = null;
    observationsAt = null;
    historyAt = null;
    local = null;
    offline = false;
    readings.clear();
    tagReadings.clear();
    proximity.clear();
    _contextVerdicts.clear();
    _syncStages.clear();
  }

  @override
  void initState() {
    super.initState();
    if (configured) _start();
  }

  @override
  void dispose() {
    if (radioBusy) unawaited(TagRadio.cancel());
    api.client.close();
    super.dispose();
  }

  Future<void> _start() async {
    if (busy || radioBusy) return;
    final rev = revision;
    setState(() {
      busy = true;
      accountProgress = 'Đang mở tài khoản';
      message = null;
      recover = false;
    });
    OfflineInventory? copy;
    try {
      Session? s;
      try {
        s = await platform.callback(api);
      } catch (error) {
        if (mounted) setState(() => tab = _Section.account);
        message = googleSignInMessage(error);
        return;
      }
      if (!mounted) return;
      if (s == null) {
        copy = await _loadLocal();
        if (!mounted || rev != revision) return;
        await auth.restore();
      } else {
        await auth.accept(s);
      }
      if (!mounted || rev != revision) return;
      final session = auth.session;
      if (session != null) {
        if (copy != null && copy.owner == session.id) {
          _useLocal(copy);
          // Refresh may rotate the token before an inventory request can finish.
          await _persistLocal();
        } else if (local != null) {
          _closeDetails();
          setState(_clearPrivate);
        }
        if (!mounted) return;
        await _reload();
      } else if (local != null) {
        _closeDetails();
        setState(_clearPrivate);
      }
    } catch (error) {
      if (!mounted || rev != revision) return;
      final cached = copy;
      if (cached != null &&
          _unavailable(error) &&
          (auth.session == null || cached.owner == auth.session?.id) &&
          offlineGrantFresh(cached.at, widget.now())) {
        setState(() => _useLocal(cached));
        return;
      }
      _closeDetails();
      setState(() {
        _clearPrivate();
        recover = true;
        tab = _Section.account;
        message = 'Không khôi phục được phiên. Kiểm tra kết nối rồi thử lại.';
      });
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          accountProgress = null;
        });
      }
    }
  }

  Future<void> _login() async {
    if (!configured || busy) return;
    setState(() {
      busy = true;
      accountProgress = 'Đang kết nối với Google';
      message = null;
      recover = false;
    });
    try {
      final s = await platform.login(api);
      if (s != null && mounted) {
        setState(_clearPrivate);
        if (_canDiscover) await offlineStore.clear();
        await auth.accept(s);
        if (mounted) await _reload();
      }
    } catch (error) {
      message = googleSignInMessage(error);
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          accountProgress = null;
        });
      }
    }
  }

  Future<T> _request<T>(Future<T> Function(String) work) async {
    final generation = auth.generation, rev = revision;
    Future<T> send({bool force = false}) async {
      void check() {
        if (!mounted || generation != auth.generation || rev != revision) {
          throw const ServiceError(401);
        }
      }

      check();
      final before = auth.session?.refresh;
      final token = await auth.token(force: force);
      check();
      if (before != auth.session?.refresh) await _persistLocal();
      check();
      final value = await work(token);
      check();
      return value;
    }

    try {
      try {
        return await send();
      } on ServiceError catch (e) {
        if (e.status != 401 || generation != auth.generation) rethrow;
        return await send(force: true);
      }
    } finally {
      if (mounted &&
          rev == revision &&
          auth.session == null &&
          generation != auth.generation) {
        _closeDetails();
        setState(() {
          _clearPrivate();
          tab = _Section.account;
          message = 'Phiên đã hết hạn. Hãy đăng nhập lại.';
        });
      }
    }
  }

  void _closeDetails() {
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Future<void> _reload({bool retryHistory = false}) async {
    if (auth.session == null && local != null) return _start();
    final account = auth.session?.id,
        request = ++latest,
        rev = revision,
        generation = auth.generation;
    if (account == null) return;
    final reconnecting = offline || data == null || retryHistory;
    bool sameSession() =>
        mounted &&
        rev == revision &&
        generation == auth.generation &&
        account == auth.session?.id;
    bool current() => sameSession() && request == latest;
    setState(() => refreshing = true);

    Future<void> read(InventoryPart part) async {
      try {
        final rows = await _request((token) => api.loadPart(token, part));
        if (!current()) return;
        setState(() {
          _replaceInventoryPart(part, rows);
          _loadedParts[part] = request;
          _inventoryErrors.remove(part);
          if (part == InventoryPart.observations) {
            observationsAt = DateTime.now();
          } else {
            offline = false;
          }
        });
      } catch (error) {
        if (!sameSession()) return;
        final denied = _readDenied(error);
        if (denied) {
          // Ignore an old denial only after a newer successful read of this part.
          if ((_loadedParts[part] ?? 0) > request) return;
        } else if (!current() || _readDenied(_inventoryErrors[part])) {
          return;
        }
        final coreDenied = denied && part != InventoryPart.observations;
        if (coreDenied) _closeDetails();
        setState(() {
          _inventoryErrors[part] = error;
          if (denied) {
            _replaceInventoryPart(part, const []);
            _loadedParts.remove(part);
            if (coreDenied) {
              _nearbyEpoch++;
              offline = false;
              local = null;
              snapshotAt = null;
              readings.clear();
              tagReadings.clear();
              proximity.clear();
            }
            if (part == InventoryPart.observations) observationsAt = null;
            if (part == InventoryPart.tags) {
              history = const [];
              historyAt = null;
            }
          }
        });
        if (_canDiscover && denied) {
          if (coreDenied && radioBusy) unawaited(TagRadio.cancel());
          // A refusal is not a connection failure; don't reopen old private rows from disk.
          try {
            await offlineStore.clear();
          } catch (_) {
            /* Storage unavailable. */
          }
        }
      }
    }

    final evidence = read(InventoryPart.observations);
    await Future.wait([read(InventoryPart.groups), read(InventoryPart.tags)]);
    if (!current()) return;
    final coreReady = _canManageTags;
    bool failedConnection(InventoryPart part) {
      final error = _inventoryErrors[part];
      return error != null && _unavailable(error);
    }

    setState(() {
      refreshing = false;
      if (coreReady) {
        snapshotAt = widget.now();
        local = null;
      } else {
        offline =
            _canDiscover &&
            _hasCore &&
            failedConnection(InventoryPart.groups) &&
            failedConnection(InventoryPart.tags);
      }
    });
    if (coreReady) {
      await _persistLocal();
      if (_canDiscover && reconnecting && current()) {
        unawaited(_historyFeed(account, automatic: true));
      }
      unawaited(
        evidence.then((_) async {
          if (current() && _canManageTags) await _persistLocal();
        }),
      );
    }
  }

  void _replaceInventoryPart(InventoryPart part, List<RowData> rows) {
    final old = data ?? emptyInventory;
    if (part == InventoryPart.tags) {
      final active = {
        for (final row in rows)
          if (row['revoked_at'] == null) row['id']: row,
      };
      for (final tag in old.tags) {
        final next = active[tag['id']];
        if (next == null ||
            next['group_id'] != tag['group_id'] ||
            next['desired_version'] != tag['desired_version'] ||
            next['ble_id'] != tag['ble_id']) {
          readings.remove(tag['group_id']);
          readings.remove(next?['group_id']);
          tagReadings.remove(tag['id']);
        }
      }
      proximity.removeWhere(
        (id, grant) =>
            active[id]?['ble_id'] != grant.profile.id ||
            active[id]?['desired_version'] != grant.profile.version,
      );
    }
    data = (
      groups: part == InventoryPart.groups ? rows : old.groups,
      tags: part == InventoryPart.tags ? rows : old.tags,
      observations: part == InventoryPart.observations
          ? rows
          : old.observations,
    );
  }

  Future<void> _change(
    Future<void> Function(String) action, {
    bool groupsOnly = false,
  }) async {
    if (!(groupsOnly ? _ready(InventoryPart.groups) : _canManageTags)) {
      throw const ServiceError(503);
    }
    final rev = revision,
        part = groupsOnly ? InventoryPart.groups : InventoryPart.tags;
    try {
      await _request(action);
    } catch (error) {
      if (mounted &&
          rev == revision &&
          _unavailable(error) &&
          !_readDenied(_inventoryErrors[part])) {
        setState(() => _inventoryErrors[part] = error);
      }
      rethrow;
    }
    await _reload();
  }

  Future<void> _logout() async {
    _closeDetails();
    setState(() {
      _clearPrivate();
      tab = _Section.account;
      message = null;
      busy = true;
      accountProgress = 'Đang đăng xuất';
    });
    try {
      await Future.wait([auth.signOut(), if (radioBusy) TagRadio.cancel()]);
      await platform.endPlatformLogin();
    } catch (_) {
      message = 'Không xác nhận được việc đăng xuất. Kiểm tra kết nối trước khi dùng thiết bị chung.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          accountProgress = null;
        });
      }
    }
  }

  bool get _canDiscover =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  Future<void> _openNearby() =>
      Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => const NearbyPage()));

  Future<void> _addTag(String? suggestedGroup) async {
    if (!_canDiscover || !_canManageTags || radioBusy) return;
    final generation = auth.generation;
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => NearbyPage(account: auth)),
    );
    if (id == null || !mounted || generation != auth.generation) return;
    await _reload();
    if (!mounted || generation != auth.generation) return;
    final loaded = data;
    final tag = loaded?.tags
        .where((t) => t['id'] == id && t['revoked_at'] == null)
        .firstOrNull;
    if (tag == null || loaded == null) return;
    try {
      await _profile(tag);
    } catch (_) {
      // An online read can prepare nearby access if the server cannot do it now.
    }
    if (!mounted || !_canManageTags || generation != auth.generation) return;
    await openTagEditor(
      context,
      tag,
      loaded.groups,
      (id, name, group, appearance) =>
          _change((t) => api.editTag(t, id, name, group, appearance)),
      linked: true,
      suggestedGroup: suggestedGroup,
    );
  }

  Future<void> _addVehicle() async {
    if (!_canDiscover || auth.session == null || radioBusy) return;
    await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => NearbyPage(account: auth, vehicle: true),
      ),
    );
  }

  Future<void> _openVehicleWifi() async {
    if (!_canDiscover || offline || auth.session == null || radioBusy) return;
    final generation = auth.generation;
    final rev = revision;
    bool current() =>
        mounted &&
        !offline &&
        auth.session != null &&
        generation == auth.generation &&
        rev == revision;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => VehicleWifiPage(
          load: () async {
            if (!current()) throw const ServiceError(401);
            return _request(api.vehicles);
          },
          save: (id, ssid, password, visible) => _radio((check) async {
            void guard() {
              check();
              if (!current() || !visible()) {
                throw PlatformException(code: 'cancelled');
              }
            }

            guard();
            final access = await _request((t) => api.vehicleWifiContext(t, id));
            guard();
            final ble = access['ble_id'];
            if (ble is! String) throw const FormatException();
            final nearby = await TagRadio.discover([ble], vehicle: true);
            guard();
            final handle = nearby[ble];
            if (handle == null) {
              return 'Không thấy hộp đã chọn. Đưa hộp lại gần và thử lại.';
            }
            await TagRadio.vehicleWifi(handle, access['token'], ssid, password);
            guard();
            return ssid.isEmpty
                ? 'Hộp đã xóa mạng đã lưu.'
                : 'Hộp đã lưu Wi-Fi.';
          }),
        ),
      ),
    );
  }

  Future<void> _monitorTag(String id) async {
    final tag = _nearbyCandidates(null, id: id).firstOrNull;
    if (tag == null || !_canManageTags || radioBusy || busy) return;
    final generation = auth.generation, rev = revision;
    final ble = tag['ble_id'] as String;
    bool active() =>
        mounted &&
        generation == auth.generation &&
        rev == revision &&
        _canManageTags &&
        _nearbyCandidates(null, id: id).firstOrNull?['ble_id'] == ble;
    bool eligible() =>
        active() &&
        (data?.groups.any(
              (group) =>
                  group['id'] ==
                      _nearbyCandidates(
                        null,
                        id: id,
                      ).firstOrNull?['group_id'] &&
                  group['is_default'] == false,
            ) ??
            false);
    void requireActive() {
      if (!active()) throw const ServiceError(403);
    }

    late final MaterialPageRoute<void> route;
    route = MaterialPageRoute(
      builder: (_) => MonitorPage(
        account: auth,
        tag: tag,
        eligible: eligible,
        load: () {
          requireActive();
          return _request(api.vehicles);
        },
        assign: (box, assign) {
          requireActive();
          if (assign && !eligible()) throw const ServiceError(403);
          return _request(
            (t) => api.setVehicleMonitor(t, box, assign ? id : null),
          );
        },
        sync: !_canDiscover
            ? null
            : (clear) => _radio((check) async {
                requireActive();
                if (!route.isCurrent) throw const ServiceError(403);
                final found = await TagRadio.discover([ble]);
                check();
                requireActive();
                if (!route.isCurrent) throw const ServiceError(403);
                final handle = found[ble];
                if (handle == null) {
                  return 'Không thấy thẻ. Đưa thẻ lại gần rồi thử lại.';
                }
                final profile = await _request(
                  (t) => api.monitorContext(t, id),
                );
                check();
                requireActive();
                if (!route.isCurrent) throw const ServiceError(403);
                final reply = await TagRadio.applyMonitor(
                  handle,
                  ble,
                  profile,
                  clear: clear,
                );
                check();
                requireActive();
                await _request(
                  (t) => api.vehicleMonitorAck(
                    t,
                    id,
                    reply.ack,
                    version: reply.version,
                  ),
                );
                check();
                return clear
                    ? 'Thẻ đã xác nhận xóa khóa giám sát.'
                    : 'Thẻ đã xác nhận giám sát. Hộp xác nhận riêng.';
              }),
      ),
    );
    await Navigator.of(context).push(route);
  }

  Iterable<RowData> _nearbyCandidates(String? group, {String? id}) =>
      (data?.tags ?? const <RowData>[]).where(
        (t) =>
            isOrdinary(t) &&
            t['revoked_at'] == null &&
            t['ble_id'] is String &&
            t['id'] is String &&
            (id == null || t['id'] == id) &&
            (group == null || t['group_id'] == group),
      );

  Future<void> _radio(
    Future<String> Function(void Function()) operation,
  ) async {
    final owner = _owner;
    if (!_canDiscover || radioBusy || busy || owner == null || _nearbyDenied) {
      return;
    }
    final generation = auth.generation, rev = revision, epoch = _nearbyEpoch;
    bool active() =>
        mounted &&
        _owner == owner &&
        generation == auth.generation &&
        rev == revision &&
        epoch == _nearbyEpoch;
    void check() {
      if (!active()) throw const ServiceError(401);
    }

    setState(() => radioBusy = true);
    String? result;
    try {
      result = await operation(check);
    } on PlatformException catch (e) {
      result = switch (e.code) {
        'permission' => 'Cấp quyền Thiết bị ở gần để kết nối thẻ.',
        'disabled' => 'Bật Bluetooth rồi thử lại.',
        'cancelled' => null,
        'unconfirmed' => 'Hộp chưa xác nhận lưu Wi-Fi. Thử lại khi ở gần hộp.',
        'rejected' =>
          'Thẻ từ chối yêu cầu. Kiểm tra thẻ đã liên kết với tài khoản này.',
        'disconnected' || 'timeout' =>
          'Không kết nối được. Đưa thẻ lại gần điện thoại rồi thử lại.',
        _ => 'Không đọc được thẻ. Kiểm tra phiên bản firmware và Bluetooth.',
      };
    } on ServiceError catch (e) {
      result = switch (e.status) {
        401 || 403 => 'Tài khoản này không có quyền thao tác thẻ.',
        404 => 'Máy chủ chưa có bản cập nhật để đồng bộ thẻ.',
        409 => 'Cấu hình đã thay đổi. Tải lại danh sách rồi đồng bộ lại.',
        503 when e.code == 'offline_grant' => 'Chưa có quyền ngoại tuyến cho thẻ này. Kết nối mạng và đọc thẻ trước.',
        _ => 'Không liên lạc được máy chủ. Các thẻ vẫn tự theo dõi nhóm.',
      };
    } catch (_) {
      result = 'Chưa hoàn tất thao tác. Kiểm tra kết nối và thử lại.';
    } finally {
      if (mounted) setState(() => radioBusy = false);
    }
    if (mounted && active() && result != null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(result)));
    }
  }

  Future<_TagAccess> _profile(RowData row, {bool nearbyOnly = false}) async {
    if (_nearbyDenied) throw const ServiceError(403);
    final id = row['id'] as String;
    final generation = auth.generation, rev = revision, epoch = _nearbyEpoch;
    final request = ++_contextRequest;
    bool current() {
      if (!mounted ||
          rev != revision ||
          generation != auth.generation ||
          epoch != _nearbyEpoch ||
          (_contextVerdicts[id] ?? 0) > request) {
        return false;
      }
      final live = _nearbyCandidates(null, id: id).firstOrNull;
      return live?['ble_id'] == row['ble_id'] &&
          live?['desired_version'] == row['desired_version'];
    }

    _TagAccess? cached() {
      final grant = proximity[id];
      return grant != null &&
              grant.profile.id == row['ble_id'] &&
              grant.profile.version == row['desired_version'] &&
              offlineGrantFresh(grant.at, widget.now())
          ? (profile: grant.profile, grant: grant)
          : null;
    }

    if (offline) {
      final profile = nearbyOnly ? cached() : null;
      if (profile != null) return profile;
      throw const ServiceError(503, 'offline_grant');
    }
    try {
      final profile = TagProfile.parse(
        await _request((t) => api.tagContext(t, id)),
      );
      if (!current()) {
        throw const ServiceError(401);
      }
      if (profile.id != row['ble_id'] ||
          profile.version != row['desired_version']) {
        throw const ServiceError(409);
      }
      final grant = (
        profile: TagProfile.parse(profile.offlineContext(), offline: true),
        at: widget.now(),
      );
      _contextVerdicts[id] = request;
      proximity[id] = grant;
      await _persistLocal();
      return (profile: profile, grant: grant);
    } catch (e) {
      if (current()) {
        if (e is ServiceError &&
            const {401, 403, 404, 409}.contains(e.status)) {
          // A denial outranks older results, including a prefetch for an absent tag.
          _contextVerdicts[id] = request;
          proximity.remove(id);
          await _persistLocal();
        } else if (nearbyOnly && _unavailable(e)) {
          if (cached() case final profile?) return profile;
          throw const ServiceError(503, 'offline_grant');
        }
      }
      rethrow;
    }
  }

  TagProfile _profileForBle(RowData row, _TagAccess access) {
    final id = row['id'] as String;
    final current = _nearbyCandidates(null, id: id).firstOrNull;
    if (current?['ble_id'] != access.profile.id ||
        current?['desired_version'] != access.profile.version) {
      throw const ServiceError(409);
    }
    if (!identical(proximity[id]?.profile, access.grant.profile)) {
      throw const ServiceError(403);
    }
    if (!offlineGrantFresh(access.grant.at, widget.now())) {
      throw const ServiceError(503, 'offline_grant');
    }
    return access.profile;
  }

  Future<void> _syncNearby(String? group, {String? id}) => _radio((
    check,
  ) async {
    if (offline || auth.session == null) throw const ServiceError(503);
    await _reload();
    check();
    if (!_canManageTags) throw const ServiceError(503);
    final pending = _nearbyCandidates(
      group,
      id: id,
    ).where((t) => t['desired_version'] != t['applied_version']).toList();
    if (pending.isEmpty) {
      return 'Không có cấu hình chờ gửi cho thẻ tương thích.';
    }
    setState(() {
      for (final tag in pending) {
        _syncStages[tag['id'] as String] = 'Đang tìm thẻ qua Bluetooth…';
      }
    });
    try {
      final scan = TagRadio.discover(
        pending.map((tag) => tag['ble_id'] as String),
      );
      // Handle each fetch error on its own; it must not hide other available tags.
      Future<({_TagAccess? access, Object? error})> prepare(RowData tag) async {
        try {
          return (access: await _profile(tag), error: null);
        } catch (error) {
          return (access: null, error: error);
        }
      }

      // Only prefetch a single group's worth. The full inventory can be bigger.
      final profiles = pending.length <= 16
          ? pending.map(prepare).toList()
          : null;
      final handles = await scan;
      var applied = 0, absent = 0;
      for (final (index, tag) in pending.indexed) {
        check();
        final tagId = tag['id'] as String;
        void progress(String state) =>
            setState(() => _syncStages[tagId] = state);
        final handle = handles[tag['ble_id']];
        if (handle == null) {
          absent++;
          progress('Không tìm thấy thẻ');
          continue;
        }
        try {
          final entry = await (profiles?[index] ?? prepare(tag));
          check();
          if (entry.error case final error?) throw error;
          if (!_canManageTags || _nearbyCandidates(group, id: tagId).isEmpty) {
            throw const ServiceError(409);
          }
          final profile = _profileForBle(tag, entry.access!);
          progress('Đang gửi cấu hình qua Bluetooth…');
          final ack = await TagRadio.apply(handle, profile);
          check();
          progress('Đang chờ máy chủ xác nhận…');
          final confirmed = await _request(
            (t) => api.ownership(t, 'cq4_ack', {'tag_id': tagId, 'ack': ack}),
          );
          check();
          if (confirmed['step'] != 'applied' ||
              confirmed['version'] != profile.version) {
            throw const FormatException();
          }
          tagReadings.remove(tagId);
          applied++;
          progress('Máy chủ đã xác nhận cấu hình');
        } catch (_) {
          check();
          if (pending.length == 1) rethrow;
          progress('Chưa xác nhận cấu hình');
        }
      }
      await _reload();
      check();
      final failed = pending.length - applied - absent;
      return '$applied/${pending.length} thẻ đã xác nhận.${absent == 0 ? '' : ' Không tìm thấy $absent thẻ.'}${failed == 0 ? '' : ' $failed thẻ chưa xác nhận; đồng bộ lại.'}';
    } finally {
      if (mounted) setState(_syncStages.clear);
    }
  });

  Future<void> _readNearby(String group) => _radio((check) async {
    final candidates = _nearbyCandidates(group).toList();
    if (candidates.isEmpty) return 'Nhóm chưa có thẻ hỗ trợ đọc qua Bluetooth.';
    final handles = await TagRadio.discover(
      candidates.map((row) => row['ble_id'] as String),
    );
    var outdated = false, noGrant = false;
    for (final row in candidates) {
      check();
      final handle = handles[row['ble_id']];
      if (handle == null) continue;
      try {
        final access = await _profile(row, nearbyOnly: true);
        check();
        final snapshot = await TagRadio.read(
          handle,
          row['id'] as String,
          _profileForBle(row, access),
        );
        check();
        if (snapshot == null) {
          outdated = true;
          continue;
        }
        setState(() => readings[group] = snapshot);
        return 'Đã đọc trạng thái nhóm từ ${inventoryName(row)}.';
      } on PlatformException catch (e) {
        if (e.code != 'timeout' && e.code != 'disconnected') rethrow;
      } on ServiceError catch (e) {
        if (e.code != 'offline_grant') rethrow;
        noGrant = true;
      }
    }
    if (noGrant && !outdated) throw const ServiceError(503, 'offline_grant');
    return outdated
        ? 'Thẻ còn dùng cấu hình cũ. Đồng bộ thẻ rồi đọc lại.'
        : 'Chưa đọc được thẻ nào trong nhóm. Đưa một thẻ lại gần rồi thử lại.';
  });

  Future<(String, _TagAccess)?> _tagTarget(
    RowData row,
    void Function() check,
  ) async {
    final bleId = row['ble_id'] as String;
    final (Map<String, String>, _TagAccess) result;
    try {
      result = await (
        TagRadio.discover([bleId]),
        _profile(row, nearbyOnly: true),
      ).wait;
    } on ParallelWaitError<
      (Map<String, String>?, _TagAccess?),
      (AsyncError?, AsyncError?)
    > catch (failure) {
      final error = failure.errors.$1 ?? failure.errors.$2!;
      Error.throwWithStackTrace(error.error, error.stackTrace);
    }
    check();
    final (handles, access) = result;
    final handle = handles[bleId];
    return handle == null ? null : (handle, access);
  }

  Future<void> _readTag(String id) => _radio((check) async {
    final row = _nearbyCandidates(null, id: id).firstOrNull;
    if (row == null) return 'Thẻ không còn khả dụng.';
    final target = await _tagTarget(row, check);
    if (target == null) {
      return 'Không thấy thẻ đã chọn. Đưa thẻ lại gần rồi thử lại.';
    }
    final (handle, access) = target;
    check();
    final profile = _profileForBle(row, access);
    final snapshot = (await TagRadio.read(handle, id, profile, direct: true))!;
    check();
    setState(() => tagReadings[id] = snapshot);
    return snapshot.version == profile.version
        ? 'Đã đọc trạng thái từ ${inventoryName(row)}.'
        : 'Đã đọc thẻ. Cấu hình trên thẻ chưa khớp; hãy đồng bộ rồi đọc lại.';
  });

  Future<void> _ringNearby(String id) => _radio((check) async {
    final row = _nearbyCandidates(null, id: id).firstOrNull;
    if (row == null) return 'Thẻ không còn khả dụng.';
    final target = await _tagTarget(row, check);
    if (target == null) {
      return 'Không tìm thấy thẻ ở gần. Đưa điện thoại lại gần rồi thử lại.';
    }
    final (handle, access) = target;
    check();
    await TagRadio.ring(handle, _profileForBle(row, access));
    return 'Thẻ ${inventoryName(row)} đã xác nhận phát âm.';
  });

  HistoryQueue _historyQueue(String owner, bool Function() active) =>
      HistoryQueue(
        backendOrigin: config.url,
        accountId: owner,
        isCurrent: active,
      );

  Future<void> _receiveHistory(String id) => _radio((check) async {
    final owner = _owner!;
    final row = _nearbyCandidates(null, id: id).firstOrNull;
    if (row == null) return 'Thẻ không còn khả dụng.';
    final target = await _tagTarget(row, check);
    if (target == null) {
      return 'Không thấy thẻ đã chọn. Đưa thẻ lại gần rồi thử lại.';
    }
    final (handle, access) = target;
    final rev = revision, generation = auth.generation;
    final queue = _historyQueue(
      owner,
      () =>
          mounted &&
          rev == revision &&
          generation == auth.generation &&
          owner == _owner,
    );
    var count = 0, overflow = false;
    // ponytail: one pass of the five-record buffer. Retry manually if the tag is busy.
    try {
      for (; count < 5; count++) {
        check();
        final next = await TagRadio.readHistory(
          handle,
          _profileForBle(row, access),
        );
        check();
        overflow |= next.overflow;
        final report = next.report;
        if (report == null) break;
        await queue.storeAndAcknowledge(
          HistoryReport(tagId: id, report: report),
          (cursor) async {
            check();
            final key = ByteData.sublistView(cursor);
            await TagRadio.acknowledgeHistory(
              handle,
              _profileForBle(row, access),
              key.getUint32(0, Endian.little),
              key.getUint32(4, Endian.little),
            );
          },
        );
        check();
      }
    } finally {
      if (mounted && rev == revision && owner == _owner && !offline) {
        unawaited(_historyFeed(owner, automatic: true));
      }
    }
    return '${count == 0 ? 'Thẻ không có ghi nhận mới.' : 'Đã lưu $count ghi nhận trên điện thoại.'}'
        '${overflow ? ' Bộ nhớ thẻ đã tràn; lịch sử có thể thiếu.' : ''}';
  });

  Future<_HistoryFeed>? _historyInFlight;
  (String, int, int)? _historyScope;

  Future<_HistoryFeed> _historyFeed(
    String owner, {
    bool automatic = false,
  }) async {
    final key = (owner, revision, _nearbyEpoch);
    final ongoing = _historyInFlight;
    if (key == _historyScope && ongoing != null) {
      if (automatic) return ongoing;
      await ongoing;
      if (!mounted ||
          (owner, revision, _nearbyEpoch) != key ||
          owner != _owner) {
        return _emptyHistory;
      }
    }
    final job = _readHistoryFeed(owner, automatic: automatic);
    _historyInFlight = job;
    _historyScope = key;
    try {
      return await job;
    } finally {
      if (identical(_historyInFlight, job)) _historyInFlight = null;
    }
  }

  Future<_HistoryFeed> _readHistoryFeed(
    String owner, {
    required bool automatic,
  }) async {
    final generation = auth.generation, rev = revision, epoch = _nearbyEpoch;
    bool active() =>
        mounted &&
        owner == _owner &&
        generation == auth.generation &&
        rev == revision &&
        epoch == _nearbyEpoch;
    if (!active()) return _emptyHistory;
    HistoryQueue? queue;
    List<HistoryReport> pending = const [];
    String? problem;
    if (_canDiscover) {
      try {
        queue = _historyQueue(owner, active);
        pending = await queue.pending();
      } catch (_) {
        problem = 'Không mở được lịch sử lưu trên điện thoại.';
      }
    }
    if (!active()) return _emptyHistory;
    if (automatic && pending.isEmpty) {
      return (reports: history, pending: pending, problem: problem);
    }
    if (!offline && auth.session != null) {
      if (queue != null) {
        final activeTags = _nearbyCandidates(null)
            .map((row) => row['id'])
            .toSet();
        for (final entry
            in pending.where((row) => activeTags.contains(row.tagId)).take(8)) {
          if (!active() || offline) break;
          try {
            final receipt = await _request(
              (token) => api.ownership(token, 'cq4_history', {
                'tag_id': entry.tagId,
                'report': entry.report,
              }),
            );
            if (receipt['step'] != 'recorded' ||
                DateTime.tryParse('${receipt['received_at']}') == null) {
              throw const FormatException();
            }
            await queue.removeUploaded(entry);
          } catch (error) {
            problem = 'Còn ghi nhận chưa được máy chủ xác nhận. Bản trên điện thoại vẫn giữ.';
            if (error is! ServiceError ||
                !const {403, 409}.contains(error.status)) {
              break;
            }
          }
        }
        try {
          pending = await queue.pending();
        } catch (_) {
          problem = 'Không mở được danh sách ghi nhận chờ gửi.';
        }
      }
      if (!active()) return _emptyHistory;
      try {
        final reports = await _request(api.history);
        if (!active()) return _emptyHistory;
        history = reports;
        historyAt = DateTime.now();
        await _persistLocal();
      } catch (error) {
        if (active() && _readDenied(error)) {
          history = const [];
          historyAt = null;
          await _persistLocal();
          problem = 'Không có quyền đọc lịch sử từ máy chủ.';
        } else {
          problem ??= 'Chưa tải được lịch sử từ máy chủ. Kiểm tra mạng và bản cập nhật Supabase.';
        }
      }
    }
    return !active()
        ? _emptyHistory
        : (reports: history, pending: pending, problem: problem);
  }

  void _openHistory(Inventory info, String owner) {
    final rev = revision;
    var feed = _historyFeed(owner);
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Lịch sử')),
          body: SafeArea(
            child: StatefulBuilder(
              builder: (context, update) => FutureBuilder(
                future: feed,
                builder: (context, snapshot) {
                  if (!mounted || rev != revision || owner != _owner) {
                    return const SizedBox.shrink();
                  }
                  final loading =
                      snapshot.connectionState == ConnectionState.waiting;
                  final result =
                      snapshot.data ??
                      (
                        reports: history,
                        pending: const <HistoryReport>[],
                        problem: snapshot.hasError
                            ? 'Không tải được lịch sử.'
                            : null,
                      );
                  return HistoryView(
                    data: data ?? info,
                    reports: result.reports,
                    pending: result.pending,
                    problem: result.problem,
                    loading: loading,
                    offline: offline,
                    retry: loading || offline
                        ? null
                        : () => update(() => feed = _historyFeed(owner)),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _accountPage(BuildContext context) {
    final theme = Theme.of(context), cs = theme.colorScheme;
    final name = auth.session?.name ?? local?.name ?? '';
    final email = auth.session?.email ?? local?.email ?? '';
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Card.filled(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.account_circle_outlined,
                      color: cs.primary,
                      size: 40,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      name.isEmpty ? 'Tài khoản Google' : name,
                      style: theme.textTheme.titleLarge,
                    ),
                    if (email.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SelectableText(email),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      offline
                          ? 'Đang xem bản lưu trên Android. Với thẻ đã có quyền, có thể đọc, phát âm và nhận lịch sử.'
                          : 'Dùng cùng tài khoản để xem kho đồ trên điện thoại và web.',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 28),
            if (offline)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  onPressed: radioBusy
                      ? null
                      : () => _reload(retryHistory: true),
                  icon: const Icon(Icons.cloud_sync_outlined),
                  label: const Text('Kết nối lại'),
                ),
              ),
            Text('Giao diện', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            DropdownMenu<ThemeMode>(
              label: const Text('Chủ đề'),
              initialSelection: widget.mode,
              dropdownMenuEntries: const [
                DropdownMenuEntry(
                  value: ThemeMode.system,
                  label: 'Theo thiết bị',
                ),
                DropdownMenuEntry(value: ThemeMode.light, label: 'Sáng'),
                DropdownMenuEntry(value: ThemeMode.dark, label: 'Tối'),
              ],
              onSelected: (mode) {
                if (mode != null) widget.setMode(mode);
              },
            ),
            const SizedBox(height: 28),
            if (_canDiscover && auth.session != null && !offline) ...[
              Text('Thẻ đặc biệt', style: theme.textTheme.titleMedium),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.wifi),
                title: const Text('Wi-Fi cho thẻ đặc biệt'),
                subtitle: const Text('Quản lý mạng gửi dữ liệu qua Bluetooth'),
                trailing: const Icon(Icons.chevron_right),
                onTap: radioBusy || busy || _nearbyDenied
                    ? null
                    : _openVehicleWifi,
              ),
              const SizedBox(height: 16),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _logout,
                icon: const Icon(Icons.logout),
                label: const Text('Đăng xuất'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const sidebarWidth = 200.0;
    final wide = MediaQuery.sizeOf(context).width >= 940;
    final owner = _owner, signedIn = owner != null;
    final info = data ?? emptyInventory;
    final cs = Theme.of(context).colorScheme;
    Widget body;
    if (tab == _Section.account && (!signedIn || busy)) {
      body = WelcomeScreen(
        onGoogle: configured ? _login : null,
        onRetry: recover ? _start : null,
        progress: busy ? accountProgress ?? 'Đang xử lý tài khoản' : null,
        message: message,
      );
    } else if (tab == _Section.special) {
      body = auth.session == null
          ? const MapView()
          : VehiclePage(
              key: ValueKey(auth.session!.id),
              account: auth,
              tags: info.tags,
              android: _canDiscover,
              add: _canDiscover && !radioBusy ? _addVehicle : null,
            );
    } else if (tab == _Section.account) {
      body = _accountPage(context);
    } else if (!signedIn) {
      final ordinary = tab == _Section.ordinary;
      final nearby = ordinary && _canDiscover;
      body = _notice(
        context,
        ordinary ? 'Thẻ thường' : 'Nhóm của bạn',
        ordinary
            ? nearby
                  ? 'Quét chỉ xem tín hiệu Bluetooth. Đăng nhập để thêm thẻ hoặc chỉnh cài đặt.'
                  : 'Đăng nhập để quản lý thẻ. Dùng Android ở gần để thêm thẻ hoặc tìm bằng Bluetooth.'
            : 'Tạo nhóm cho các món hay mang cùng nhau. Khi nhóm đã đồng bộ, các thẻ tự nhắc nếu thiếu đồ.',
        nearby
            ? FilledButton.icon(
                onPressed: _openNearby,
                icon: const Icon(Icons.bluetooth_searching),
                label: const Text('Tìm thẻ ở gần'),
              )
            : null,
        icon: ordinary ? Icons.sell_outlined : Icons.folder_outlined,
        secondary: busy
            ? Semantics(
                liveRegion: true,
                child: Text(accountProgress ?? 'Đang xử lý tài khoản'),
              )
            : nearby
            ? TextButton(
                onPressed: () => _selectTab(_Section.account),
                child: const Text('Mở tài khoản'),
              )
            : FilledButton.icon(
                onPressed: () => _selectTab(_Section.account),
                icon: const Icon(Icons.person_outline),
                label: const Text('Mở tài khoản'),
              ),
      );
    } else {
      body = InventoryView(
        key: PageStorageKey((owner, tab)),
        tagsOnly: tab == _Section.ordinary,
        groups: info.groups,
        tags: info.tags,
        observations: info.observations,
        groupsLoaded: _loadedParts.containsKey(InventoryPart.groups),
        tagsLoaded: _loadedParts.containsKey(InventoryPart.tags),
        refreshing: refreshing,
        groupError: _inventoryError(InventoryPart.groups),
        tagError: _inventoryError(InventoryPart.tags),
        evidenceError: _inventoryError(InventoryPart.observations),
        allowGroupWrites: _ready(InventoryPart.groups),
        allowTagWrites: _canManageTags,
        offline: offline,
        readings: readings,
        tagReadings: tagReadings,
        syncStages: _syncStages,
        radioBusy: radioBusy || busy,
        onAddTag: _canDiscover ? _addTag : null,
        onFindNearby: _canDiscover ? _openNearby : null,
        onSync: _canDiscover && _canManageTags ? _syncNearby : null,
        onSyncTag: _canDiscover && _canManageTags
            ? (id) => _syncNearby(null, id: id)
            : null,
        onReadGroup: _canDiscover && !_nearbyDenied ? _readNearby : null,
        onReadTag: _canDiscover && !_nearbyDenied ? _readTag : null,
        onReceiveHistory: _canDiscover && !_nearbyDenied
            ? _receiveHistory
            : null,
        onRing: _canDiscover && !_nearbyDenied ? _ringNearby : null,
        onSetPower: (id, level) =>
            _change((t) => api.setTagPower(t, id, level)),
        onMonitor: _canManageTags && tab == _Section.ordinary
            ? _monitorTag
            : null,
        onReload: () => _reload(retryHistory: true),
        onEnableGroup: (id, value) => _change((t) => api.enable(t, id, value)),
        onCreateGroup: (n) =>
            _change((t) => api.create(t, n), groupsOnly: true),
        onRenameGroup: (id, n) =>
            _change((t) => api.rename(t, id, n), groupsOnly: true),
        onDeleteGroup: (id) => _change((t) => api.delete(t, id)),
        onRemoveTag: (id) {
          final tag = info.tags.firstWhere((tag) => tag['id'] == id);
          return _change(
            (t) => api.removeTag(
              t,
              id,
              protocol: tag['registered_device_id'] != null
                  ? null
                  : (tag['claim_protocol'] as int? ?? 2),
            ),
          );
        },
        onEditTag: (id, name, group, appearance) =>
            _change((t) => api.editTag(t, id, name, group, appearance)),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chống Quên'),
        actions: [
          if (signedIn && !busy)
            IconButton(
              tooltip: 'Lịch sử ghi nhận',
              onPressed: () => _openHistory(info, owner),
              icon: const Icon(Icons.history),
            ),
          if (tab == _Section.account && !signedIn)
            PopupMenuButton<ThemeMode>(
              tooltip: 'Chủ đề giao diện',
              initialValue: widget.mode,
              onSelected: widget.setMode,
              icon: const Icon(Icons.contrast),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: ThemeMode.system,
                  child: Text('Theo thiết bị'),
                ),
                PopupMenuItem(value: ThemeMode.light, child: Text('Sáng')),
                PopupMenuItem(value: ThemeMode.dark, child: Text('Tối')),
              ],
            ),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: tab.index,
              onDestinationSelected: (index) =>
                  _selectTab(_Section.values[index]),
              destinations: [
                for (final section in _Section.values)
                  NavigationDestination(
                    icon: Icon(section.icon),
                    label: section.label,
                  ),
              ],
            ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) ...[
              SizedBox(
                width: sidebarWidth,
                child: Material(
                  color: cs.surfaceContainerLow,
                  child: ListView(
                    padding: const EdgeInsets.all(8),
                    children: [
                      for (final section in _Section.values)
                        ListTile(
                          selected: tab == section,
                          selectedColor: cs.onSecondaryContainer,
                          selectedTileColor: cs.secondaryContainer,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          leading: Icon(section.icon),
                          title: Text(section.label),
                          onTap: () => _selectTab(section),
                        ),
                    ],
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
            ],
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

enum _Section {
  groups('Nhóm', Icons.folder_outlined),
  ordinary('Thẻ thường', Icons.sell_outlined),
  special('Thẻ đặc biệt', Icons.map_outlined),
  account('Tài khoản', Icons.person_outline);

  const _Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

Widget _notice(
  BuildContext context,
  String title,
  String description,
  Widget? action, {
  IconData? icon,
  Widget? secondary,
}) => Align(
  alignment: Alignment.topLeft,
  child: SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            CircleAvatar(
              radius: 24,
              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
              foregroundColor: Theme.of(context).colorScheme.onPrimaryContainer,
              child: Icon(icon),
            ),
            const SizedBox(height: 16),
          ],
          Text(
            title,
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (icon != null && action != null) ...[
            const SizedBox(height: 16),
            action,
          ],
          const SizedBox(height: 12),
          Text(description, style: Theme.of(context).textTheme.bodyLarge),
          if (icon == null && action != null) ...[
            const SizedBox(height: 24),
            action,
          ],
          if (secondary != null) ...[const SizedBox(height: 16), secondary],
        ],
      ),
    ),
  ),
);

typedef _HistoryFeed = ({
  List<RowData> reports,
  List<HistoryReport> pending,
  String? problem,
});
const _HistoryFeed _emptyHistory = (reports: [], pending: [], problem: null);

class HistoryView extends StatelessWidget {
  const HistoryView({
    super.key,
    required this.data,
    this.reports = const [],
    this.pending = const [],
    this.problem,
    this.retry,
    this.loading = false,
    this.offline = false,
  });
  final Inventory data;
  final List<RowData> reports;
  final List<HistoryReport> pending;
  final String? problem;
  final VoidCallback? retry;
  final bool loading, offline;

  static Widget? _receipt(
    BuildContext context,
    RowData row,
    Map<Object?, String> names,
  ) {
    final received = DateTime.tryParse('${row['received_at']}')?.toLocal();
    final observer = row['observer_id'], mask = row['missing_mask'];
    final members = row['members'], uptime = row['uptime_ms'];
    if (received == null ||
        observer is! String ||
        mask is! int ||
        mask < 0 ||
        members is! List ||
        uptime is! int ||
        uptime < 0) {
      return null;
    }
    final missing = <String>[];
    for (final member in members) {
      if (member is! Map || member['slot'] is! int || member['id'] is! String) {
        return null;
      }
      final slot = member['slot'] as int;
      if (slot < 0 || slot > 15) return null;
      if (mask & (1 << slot) != 0) {
        missing.add(names[member['id']] ?? 'Thẻ không rõ tên');
      }
    }
    if (mask != 0 && missing.isEmpty) return null;
    final locale = MaterialLocalizations.of(context);
    final clock = locale.formatTimeOfDay(
      TimeOfDay.fromDateTime(received),
      alwaysUse24HourFormat: true,
    );
    final seconds = Duration(milliseconds: uptime).inSeconds;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        missing.isEmpty ? Icons.check_circle_outline : Icons.info_outline,
      ),
      title: Text(
        missing.isEmpty
            ? 'Đã thấy lại đủ thành viên'
            : 'Chưa thấy: ${missing.join(', ')}',
      ),
      subtitle: Text(
        'Nguồn: ${names[observer] ?? 'Thẻ không rõ tên'} · Sau khi thẻ khởi động $seconds giây\n'
        'Máy chủ nhận: ${locale.formatShortDate(received)} lúc $clock',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final t in data.tags) t['id']: inventoryName(t)};
    final theme = Theme.of(context), cs = theme.colorScheme;
    final receipts = [
      for (final row in reports) ?_receipt(context, row, names),
    ];
    final rows = <Widget>[];
    String last = '';
    for (final row in data.observations) {
      final time = DateTime.tryParse('${row['observed_at']}')?.toLocal();
      if (time == null || !const {'seen', 'missing'}.contains(row['state'])) {
        continue;
      }
      final day = '${time.day}/${time.month}/${time.year}';
      if (last != day) {
        last = day;
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
            child: Text(day, style: Theme.of(context).textTheme.titleSmall),
          ),
        );
      }
      final t = names[row['tag_id']] ?? 'Thẻ không rõ tên',
          source = names[row['observer_id']] ?? 'Thẻ không rõ tên';
      final seen = row['state'] == 'seen';
      rows.add(
        ListTile(
          leading: CircleAvatar(
            backgroundColor: seen ? cs.primaryContainer : cs.errorContainer,
            foregroundColor: seen ? cs.onPrimaryContainer : cs.onErrorContainer,
            child: Icon(seen ? Icons.check : Icons.info_outline),
          ),
          title: Text('${seen ? 'Đã thấy' : 'Chưa thấy'} $t'),
          subtitle: Text('Nguồn: $source'),
          trailing: Text(
            '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
          children: [
            Text('Ghi nhận từ thẻ', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              'Ghi nhận từ Bluetooth, không phải vị trí trực tiếp. Giờ máy chủ nhận không phải giờ xảy ra.',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            if (offline)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('Đang xem lịch sử đã lưu.'),
              ),
            if (loading)
              const LinearProgressIndicator(semanticsLabel: 'Đang tải lịch sử'),
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(problem!, style: TextStyle(color: cs.error)),
              ),
            if (pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  'Chờ gửi: ${pending.length} ghi nhận đã lưu trên Android. Chưa được máy chủ xác nhận.',
                ),
              ),
            if (retry != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: retry,
                  child: const Text('Tải lại lịch sử'),
                ),
              ),
            ...receipts,
            if (rows.isEmpty &&
                receipts.isEmpty &&
                pending.isEmpty &&
                !loading) ...[
              const SizedBox(height: 24),
              Card.filled(
                margin: EdgeInsets.zero,
                child: ListTile(
                  leading: const Icon(Icons.history),
                  title: const Text('Chưa có ghi nhận'),
                  subtitle: const Text(
                    'Trên Android, mở chi tiết thẻ và chọn Nhận lịch sử từ thẻ.',
                  ),
                ),
              ),
            ] else
              ...rows,
          ],
        ),
      ),
    );
  }
}
