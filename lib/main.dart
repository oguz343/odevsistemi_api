// ignore_for_file: use_build_context_synchronously

import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const _configuredApiBaseUrl = String.fromEnvironment('API_BASE_URL');

String defaultApiBaseUrl() {
  if (_configuredApiBaseUrl.trim().isNotEmpty) {
    return _configuredApiBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  }

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    return 'http://10.0.2.2:5165';
  }

  return 'http://localhost:5165';
}

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final AppState _state;

  @override
  void initState() {
    super.initState();
    _state = AppState()..load();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: _state,
      child: AnimatedBuilder(
        animation: _state,
        builder: (context, _) {
          return MaterialApp(
            title: 'Odev Sistemi',
            debugShowCheckedModeBanner: false,
            theme: _buildTheme(),
            home: _state.isReady ? const RootPage() : const SplashPage(),
          );
        },
      ),
    );
  }
}

ThemeData _buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF26736D),
    brightness: Brightness.light,
  );

  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: const Color(0xFFF7F8FA),
    appBarTheme: const AppBarTheme(centerTitle: false),
    cardTheme: CardThemeData(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Color(0xFFE2E7EA)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      filled: true,
      fillColor: Colors.white,
    ),
  );
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({required AppState state, required super.child, super.key})
    : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found');
    return scope!.notifier!;
  }
}

class AppState extends ChangeNotifier {
  static const _baseUrlKey = 'apiBaseUrl';
  static const _tokenKey = 'accessToken';
  static const _expiresKey = 'tokenExpiresAt';
  static const _profileKey = 'profile';

  late ApiClient api;
  bool isReady = false;
  bool isBusy = false;
  String apiBaseUrl = defaultApiBaseUrl();
  String? accessToken;
  DateTime? expiresAt;
  UserProfile? profile;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    apiBaseUrl = prefs.getString(_baseUrlKey) ?? defaultApiBaseUrl();
    accessToken = prefs.getString(_tokenKey);
    expiresAt = DateTime.tryParse(prefs.getString(_expiresKey) ?? '');
    final profileJson = prefs.getString(_profileKey);
    if (profileJson != null) {
      try {
        profile = UserProfile.fromJson(asMap(jsonDecode(profileJson)));
      } catch (_) {
        profile = null;
      }
    }

    api = ApiClient(baseUrl: apiBaseUrl, token: accessToken);

    if (accessToken != null &&
        expiresAt != null &&
        expiresAt!.isAfter(DateTime.now())) {
      try {
        profile = UserProfile.fromJson(
          asMap(await api.getJson('/api/account/me')),
        );
      } catch (_) {
        await _clearSession();
      }
    } else if (accessToken != null) {
      await _clearSession();
    }

    isReady = true;
    notifyListeners();
  }

  Future<void> login(String identifier, String password) async {
    _setBusy(true);
    try {
      final data = asMap(
        await api.postJson('/api/account/login', {
          'userNameOrStudentNumber': identifier,
          'password': password,
        }),
      );
      await _storeAuth(data);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    _setBusy(true);
    try {
      final data = asMap(
        await api.postJson('/api/account/change-password', {
          'currentPassword': currentPassword,
          'newPassword': newPassword,
        }),
      );
      await _storeAuth(data);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> forgotPassword(String identifier) async {
    await api.postJson('/api/account/forgot-password', {
      'identifier': identifier,
    });
  }

  Future<void> updateBaseUrl(String value) async {
    final cleanValue = value.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanValue.isEmpty) {
      throw ApiException(0, 'API adresi bos olamaz.');
    }

    apiBaseUrl = cleanValue;
    api = ApiClient(baseUrl: apiBaseUrl, token: accessToken);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_baseUrlKey, apiBaseUrl);
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      if (accessToken != null) {
        await api.postJson('/api/account/logout', {});
      }
    } catch (_) {
      // Local session is cleared even if the server is not reachable.
    }

    await _clearSession();
    notifyListeners();
  }

  Future<void> _storeAuth(Map<String, dynamic> data) async {
    final profileData = profilePayloadOf(data);
    final token = cleanBearerToken(
      firstTextOf(data, const [
        'accessToken',
        'token',
        'jwtToken',
        'jwt',
        'bearerToken',
      ]),
    );
    final expiresText = firstTextOf(data, const [
      'expiresAt',
      'expiration',
      'expires',
      'tokenExpiresAt',
    ]);

    if (token.isEmpty) {
      throw ApiException(0, 'Sunucu token dondurmedi.');
    }

    accessToken = token;
    expiresAt =
        DateTime.tryParse(expiresText)?.toLocal() ??
        DateTime.now().add(const Duration(hours: 12));
    profile = UserProfile.fromJson(profileData);
    api = ApiClient(baseUrl: apiBaseUrl, token: accessToken);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, accessToken!);
    await prefs.setString(_expiresKey, expiresAt!.toIso8601String());
    await prefs.setString(_profileKey, jsonEncode(profile!.toJson()));
    notifyListeners();
  }

  Future<void> _clearSession() async {
    accessToken = null;
    expiresAt = null;
    profile = null;
    api = ApiClient(baseUrl: apiBaseUrl);

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_expiresKey);
    await prefs.remove(_profileKey);
  }

  void _setBusy(bool value) {
    isBusy = value;
    notifyListeners();
  }
}

class UserProfile {
  const UserProfile({
    required this.id,
    required this.fullName,
    required this.userName,
    required this.roles,
    required this.requiresPasswordChange,
    this.studentNumber,
    this.className,
    this.defaultRoute,
  });

  final String id;
  final String fullName;
  final String userName;
  final String? studentNumber;
  final String? className;
  final List<String> roles;
  final String? defaultRoute;
  final bool requiresPasswordChange;

  bool get isAdmin => roles.contains('Admin');
  bool get isTeacher => roles.contains('Teacher');
  bool get isStudent => roles.contains('Student');
  bool get isParent => roles.contains('Parent');

  String get roleLabel {
    if (isAdmin) return 'Yonetici';
    if (isTeacher) return 'Ogretmen';
    if (isStudent) return 'Ogrenci';
    if (isParent) return 'Veli';
    return 'Kullanici';
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final roles = <String>{
      for (final role in asList(json['roles'])) normalizeRole(role),
      normalizeRole(json['role']),
      normalizeRole(json['roleName']),
    }..removeWhere((role) => role.isEmpty);

    return UserProfile(
      id: textOf(json['id']),
      fullName: textOf(json['fullName'], textOf(json['userName'], 'Kullanici')),
      userName: textOf(json['userName']),
      studentNumber: nullableText(json['studentNumber']),
      className: nullableText(json['className']),
      roles: roles.toList(),
      defaultRoute: nullableText(json['defaultRoute']),
      requiresPasswordChange: boolOf(json['requiresPasswordChange']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'fullName': fullName,
      'userName': userName,
      'studentNumber': studentNumber,
      'className': className,
      'roles': roles,
      'defaultRoute': defaultRoute,
      'requiresPasswordChange': requiresPasswordChange,
    };
  }
}

class ApiClient {
  ApiClient({required this.baseUrl, this.token, http.Client? client})
    : _client = client ?? http.Client();

  static const _requestTimeout = Duration(seconds: 20);

  final String baseUrl;
  final String? token;
  final http.Client _client;

  Uri uri(String path, [Map<String, String?> query = const {}]) {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final params = <String, String>{};
    query.forEach((key, value) {
      if (value != null && value.isNotEmpty) {
        params[key] = value;
      }
    });
    return Uri.parse(
      '$cleanBase$cleanPath',
    ).replace(queryParameters: params.isEmpty ? null : params);
  }

  Map<String, String> headers({bool json = true}) {
    return {
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Future<dynamic> getJson(
    String path, [
    Map<String, String?> query = const {},
  ]) async {
    return _handle(
      await _send(() => _client.get(uri(path, query), headers: headers())),
    );
  }

  Future<dynamic> postJson(String path, Object body) async {
    return _handle(
      await _send(
        () =>
            _client.post(uri(path), headers: headers(), body: jsonEncode(body)),
      ),
    );
  }

  Future<dynamic> putJson(String path, Object body) async {
    return _handle(
      await _send(
        () =>
            _client.put(uri(path), headers: headers(), body: jsonEncode(body)),
      ),
    );
  }

  Future<dynamic> deleteJson(String path) async {
    return _handle(
      await _send(() => _client.delete(uri(path), headers: headers())),
    );
  }

  Future<void> probe() async {
    final response = await _send(
      () => _client.post(
        uri('/api/account/login'),
        headers: headers(),
        body: '{}',
      ),
    );
    if (response.statusCode >= 500) {
      throw ApiException(
        response.statusCode,
        'API sunucusu yanıt verdi ama hata döndürdü (${response.statusCode}).',
      );
    }
  }

  Future<dynamic> multipart(
    String method,
    String path, {
    Map<String, String> fields = const {},
    Map<String, PickedUploadFile> files = const {},
  }) async {
    final request = http.MultipartRequest(method, uri(path));
    request.headers.addAll(headers(json: false));
    fields.forEach((key, value) {
      request.fields[key] = value;
    });
    files.forEach((key, file) {
      request.files.add(
        http.MultipartFile.fromBytes(key, file.bytes, filename: file.name),
      );
    });

    try {
      final streamed = await _client.send(request).timeout(_requestTimeout);
      return _handle(
        await http.Response.fromStream(streamed).timeout(_requestTimeout),
      );
    } on TimeoutException {
      throw ApiException(
        0,
        'API zamanında yanıt vermedi. Adresi ve sunucunun çalıştığını kontrol edin.',
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      throw ApiException(
        0,
        'API adresine bağlanılamadı. Sunucunun açık olduğundan ve adresin doğru olduğundan emin olun.',
      );
    }
  }

  Future<http.Response> _send(Future<http.Response> Function() send) async {
    try {
      return await send().timeout(_requestTimeout);
    } on TimeoutException {
      throw ApiException(
        0,
        'API zamanında yanıt vermedi. Adresi ve sunucunun çalıştığını kontrol edin.',
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      throw ApiException(
        0,
        'API adresine bağlanılamadı. Sunucunun açık olduğundan ve adresin doğru olduğundan emin olun.',
      );
    }
  }

  dynamic _handle(http.Response response) {
    final decoded = _decode(response.body);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }

    var message = 'İşlem tamamlanamadı (${response.statusCode}).';
    if (decoded is Map) {
      final map = asMap(decoded);
      message = localizeServerText(textOf(map['message'], message));
      final errors = asList(map['errors'])
          .map((error) => localizeServerText(textOf(error)))
          .where((error) => error.isNotEmpty)
          .toList();
      if (errors.isNotEmpty) {
        message = '$message\n${errors.join('\n')}';
      }
    } else if (decoded is String && decoded.trim().isNotEmpty) {
      message = localizeServerText(decoded);
    }

    throw ApiException(response.statusCode, message);
  }

  dynamic _decode(String body) {
    if (body.trim().isEmpty) {
      return null;
    }

    try {
      return jsonDecode(body);
    } catch (_) {
      return body;
    }
  }
}

class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

class PickedUploadFile {
  const PickedUploadFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

class RootPage extends StatelessWidget {
  const RootPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return const LoginPage();
    }

    if (profile.requiresPasswordChange) {
      return const ChangePasswordPage();
    }

    return const HomeShell();
  }
}

class SplashPage extends StatelessWidget {
  const SplashPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: SizedBox.square(
          dimension: 40,
          child: CircularProgressIndicator(),
        ),
      ),
    );
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _identifier = TextEditingController();
  final _password = TextEditingController();
  bool _hidePassword = true;

  @override
  void dispose() {
    _identifier.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.school_outlined,
                        size: 44,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Odev Sistemi',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Admin, ogretmen, ogrenci ve veli girisi',
                        textAlign: TextAlign.center,
                        style: Theme.of(
                          context,
                        ).textTheme.bodyMedium?.copyWith(color: Colors.black54),
                      ),
                      const SizedBox(height: 24),
                      TextFormField(
                        controller: _identifier,
                        decoration: const InputDecoration(
                          labelText: 'Kullanici adi / ogrenci no / e-posta',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                        validator: requiredValidator,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _password,
                        obscureText: _hidePassword,
                        decoration: InputDecoration(
                          labelText: 'Sifre',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            tooltip: _hidePassword ? 'Goster' : 'Gizle',
                            icon: Icon(
                              _hidePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                            onPressed: () =>
                                setState(() => _hidePassword = !_hidePassword),
                          ),
                        ),
                        validator: requiredValidator,
                        onFieldSubmitted: (_) => _submit(),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: state.isBusy ? null : _submit,
                        icon: state.isBusy
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.login),
                        label: const Text('Giris yap'),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          TextButton.icon(
                            onPressed: _forgotPassword,
                            icon: const Icon(Icons.help_outline),
                            label: const Text('Sifremi unuttum'),
                          ),
                          TextButton.icon(
                            onPressed: () => showApiSettingsDialog(context),
                            icon: const Icon(Icons.tune),
                            label: Text(state.apiBaseUrl),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    try {
      await AppScope.of(context).login(_identifier.text.trim(), _password.text);
      if (mounted) showSnack(context, 'Giris basarili.');
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _forgotPassword() async {
    final controller = TextEditingController(text: _identifier.text.trim());
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sifre talebi'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Ogrenci no / kullanici adi / e-posta',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Vazgec'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Gonder'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (value == null || value.isEmpty) return;
    try {
      await AppScope.of(context).forgotPassword(value);
      if (mounted) showSnack(context, 'Sifre talebi iletildi.');
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class ChangePasswordPage extends StatefulWidget {
  const ChangePasswordPage({super.key});

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Yeni sifre belirle')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Gecici sifreyi degistir',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _current,
                        decoration: const InputDecoration(
                          labelText: 'Mevcut sifre',
                        ),
                        obscureText: true,
                        validator: requiredValidator,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _next,
                        decoration: const InputDecoration(
                          labelText: 'Yeni sifre',
                        ),
                        obscureText: true,
                        validator: passwordValidator,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _confirm,
                        decoration: const InputDecoration(
                          labelText: 'Yeni sifre tekrar',
                        ),
                        obscureText: true,
                        validator: (value) => value == _next.text
                            ? null
                            : 'Sifreler ayni olmali.',
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: state.isBusy ? null : _submit,
                        icon: const Icon(Icons.check_circle_outline),
                        label: const Text('Sifreyi kaydet'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    try {
      await AppScope.of(context).changePassword(_current.text, _next.text);
      if (mounted) showSnack(context, 'Sifre guncellendi.');
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.profile!;
    final items = _destinations(profile);
    final safeIndex = _index.clamp(0, items.length - 1);
    final selected = items[safeIndex];

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 860;
        return Scaffold(
          appBar: AppBar(
            title: Text(selected.label),
            actions: [
              Tooltip(
                message: 'API: ${state.apiBaseUrl}',
                child: IconButton(
                  icon: const Icon(Icons.cloud_outlined),
                  onPressed: () => showApiSettingsDialog(context),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Center(child: Text(profile.roleLabel)),
              ),
            ],
          ),
          body: Row(
            children: [
              if (wide)
                NavigationRail(
                  extended: constraints.maxWidth >= 1100,
                  selectedIndex: safeIndex,
                  onDestinationSelected: (value) =>
                      setState(() => _index = value),
                  labelType: constraints.maxWidth >= 1100
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.all,
                  destinations: [
                    for (final item in items)
                      NavigationRailDestination(
                        icon: Icon(item.icon),
                        selectedIcon: Icon(item.selectedIcon),
                        label: Text(item.label),
                      ),
                  ],
                ),
              Expanded(child: selected.page),
            ],
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: safeIndex,
                  onDestinationSelected: (value) =>
                      setState(() => _index = value),
                  destinations: [
                    for (final item in items)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        selectedIcon: Icon(item.selectedIcon),
                        label: item.shortLabel ?? item.label,
                      ),
                  ],
                ),
        );
      },
    );
  }

  List<ShellDestination> _destinations(UserProfile profile) {
    if (profile.isAdmin) {
      return const [
        ShellDestination(
          'Panel',
          Icons.dashboard_outlined,
          Icons.dashboard,
          DashboardPage(),
        ),
        ShellDestination(
          'Dersler',
          Icons.menu_book_outlined,
          Icons.menu_book,
          AdminSubjectsPage(),
        ),
        ShellDestination(
          'Ogretmenler',
          Icons.badge_outlined,
          Icons.badge,
          AdminTeachersPage(),
          shortLabel: 'Ogretmen',
        ),
        ShellDestination(
          'Sifreler',
          Icons.key_outlined,
          Icons.key,
          AdminPasswordsPage(),
        ),
        ShellDestination(
          'Ayarlar',
          Icons.settings_outlined,
          Icons.settings,
          SettingsPage(),
        ),
      ];
    }

    if (profile.isTeacher) {
      return const [
        ShellDestination(
          'Panel',
          Icons.dashboard_outlined,
          Icons.dashboard,
          DashboardPage(),
        ),
        ShellDestination(
          'Odevler',
          Icons.assignment_outlined,
          Icons.assignment,
          TeacherAssignmentsPage(),
        ),
        ShellDestination(
          'Ogrenciler',
          Icons.groups_outlined,
          Icons.groups,
          TeacherStudentsPage(),
        ),
        ShellDestination(
          'Sifre Talepleri',
          Icons.key_outlined,
          Icons.key,
          TeacherPasswordRequestsPage(),
          shortLabel: 'Talepler',
        ),
        ShellDestination(
          'Duyurular',
          Icons.campaign_outlined,
          Icons.campaign,
          TeacherAnnouncementsPage(),
        ),
        ShellDestination(
          'Ayarlar',
          Icons.settings_outlined,
          Icons.settings,
          SettingsPage(),
        ),
      ];
    }

    if (profile.isStudent) {
      return const [
        ShellDestination(
          'Odevler',
          Icons.assignment_outlined,
          Icons.assignment,
          StudentAssignmentsPage(),
        ),
        ShellDestination(
          'Duyurular',
          Icons.campaign_outlined,
          Icons.campaign,
          StudentAnnouncementsPage(),
        ),
        ShellDestination(
          'Ayarlar',
          Icons.settings_outlined,
          Icons.settings,
          SettingsPage(),
        ),
      ];
    }

    return const [
      ShellDestination(
        'Veli Paneli',
        Icons.family_restroom_outlined,
        Icons.family_restroom,
        DashboardPage(),
        shortLabel: 'Panel',
      ),
      ShellDestination(
        'Ayarlar',
        Icons.settings_outlined,
        Icons.settings,
        SettingsPage(),
      ),
    ];
  }
}

class ShellDestination {
  const ShellDestination(
    this.label,
    this.icon,
    this.selectedIcon,
    this.page, {
    this.shortLabel,
  });

  final String label;
  final String? shortLabel;
  final IconData icon;
  final IconData selectedIcon;
  final Widget page;
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  late Future<Map<String, dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<Map<String, dynamic>> _load() async {
    return asMap(await AppScope.of(context).api.getJson('/api/dashboard'));
  }

  @override
  Widget build(BuildContext context) {
    return FutureView<Map<String, dynamic>>(
      future: _future,
      onRefresh: () => setState(() => _future = _load()),
      builder: (context, data) {
        final role = textOf(data['role']);
        if (normalizeRole(role) == 'Admin') return _AdminDashboard(data: data);
        if (normalizeRole(role) == 'Teacher') {
          return _TeacherDashboard(data: data);
        }
        if (normalizeRole(role) == 'Student') {
          return _StudentDashboard(data: data);
        }
        if (normalizeRole(role) == 'Parent') {
          return _ParentDashboard(data: data);
        }
        return const EmptyState(
          icon: Icons.dashboard_outlined,
          title: 'Panel hazir degil',
        );
      },
    );
  }
}

class _AdminDashboard extends StatelessWidget {
  const _AdminDashboard({required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: ListView(
        children: [
          StatGrid(
            cards: [
              StatData(
                'Ders',
                textOf(data['subjectCount'], '0'),
                Icons.menu_book_outlined,
              ),
              StatData(
                'Ogretmen',
                textOf(data['teacherCount'], '0'),
                Icons.badge_outlined,
              ),
              StatData(
                'Ogrenci',
                textOf(data['studentCount'], '0'),
                Icons.groups_outlined,
              ),
              StatData(
                'Sifre talebi',
                textOf(data['pendingPasswordRequestCount'], '0'),
                Icons.key_outlined,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TeacherDashboard extends StatelessWidget {
  const _TeacherDashboard({required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final assignments = asList(data['recentAssignments']);
    return PagePadding(
      child: ListView(
        children: [
          StatGrid(
            cards: [
              StatData(
                'Odev',
                textOf(data['assignmentCount'], '0'),
                Icons.assignment_outlined,
              ),
              StatData(
                'Ogrenci',
                textOf(data['studentCount'], '0'),
                Icons.groups_outlined,
              ),
              StatData(
                'Teslim',
                textOf(data['submissionCount'], '0'),
                Icons.upload_file_outlined,
              ),
              StatData(
                'Notsuz',
                textOf(data['ungradedSubmissionCount'], '0'),
                Icons.rate_review_outlined,
              ),
            ],
          ),
          const SizedBox(height: 20),
          SectionTitle(
            title: 'Son odevler',
            trailing: '${assignments.length} kayit',
          ),
          const SizedBox(height: 8),
          if (assignments.isEmpty)
            const EmptyState(
              icon: Icons.assignment_outlined,
              title: 'Henuz odev yok',
            )
          else
            ...assignments.map(
              (item) => AssignmentSummaryCard(item: asMap(item)),
            ),
        ],
      ),
    );
  }
}

class _StudentDashboard extends StatelessWidget {
  const _StudentDashboard({required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final assignments = asList(data['assignments']);
    final announcements = asList(data['announcements']);
    return PagePadding(
      child: ListView(
        children: [
          SectionTitle(
            title: textOf(data['fullName'], 'Ogrenci'),
            trailing: textOf(data['className']),
          ),
          const SizedBox(height: 12),
          SectionTitle(
            title: 'Duyurular',
            trailing: '${announcements.length} kayit',
          ),
          const SizedBox(height: 8),
          if (announcements.isEmpty)
            const EmptyState(
              icon: Icons.campaign_outlined,
              title: 'Aktif duyuru yok',
            )
          else
            ...announcements
                .take(4)
                .map((item) => AnnouncementCard(item: asMap(item))),
          const SizedBox(height: 20),
          SectionTitle(
            title: 'Odevler',
            trailing: '${assignments.length} kayit',
          ),
          const SizedBox(height: 8),
          if (assignments.isEmpty)
            const EmptyState(
              icon: Icons.assignment_outlined,
              title: 'Odev bulunmuyor',
            )
          else
            ...assignments.map(
              (item) =>
                  AssignmentSummaryCard(item: asMap(item), showStatus: true),
            ),
        ],
      ),
    );
  }
}

class _ParentDashboard extends StatelessWidget {
  const _ParentDashboard({required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final children = asList(data['children']);
    return PagePadding(
      child: ListView(
        children: [
          SectionTitle(
            title: textOf(data['fullName'], 'Veli'),
            trailing: '${children.length} ogrenci',
          ),
          const SizedBox(height: 12),
          if (children.isEmpty)
            const EmptyState(
              icon: Icons.family_restroom_outlined,
              title: 'Bagli ogrenci yok',
            )
          else
            ...children.map((child) {
              final childMap = asMap(child);
              final assignments = asList(childMap['assignments']);
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SectionTitle(
                          title: textOf(childMap['fullName'], 'Ogrenci'),
                          trailing:
                              '${textOf(childMap['studentNumber'])} - ${textOf(childMap['className'])}',
                        ),
                        const SizedBox(height: 8),
                        if (assignments.isEmpty)
                          const Text('Bu ogrenci icin odev bulunmuyor.')
                        else
                          ...assignments.map(
                            (item) => AssignmentSummaryCard(
                              item: asMap(item),
                              showStatus: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class AdminSubjectsPage extends StatefulWidget {
  const AdminSubjectsPage({super.key});

  @override
  State<AdminSubjectsPage> createState() => _AdminSubjectsPageState();
}

class _AdminSubjectsPageState extends State<AdminSubjectsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async =>
      asList(await AppScope.of(context).api.getJson('/api/admin/subjects'));

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      action: FilledButton.icon(
        onPressed: () => _editSubject(),
        icon: const Icon(Icons.add),
        label: const Text('Ders ekle'),
      ),
      onRefresh: _refresh,
      builder: (context, subjects) {
        if (subjects.isEmpty) {
          return const EmptyState(
            icon: Icons.menu_book_outlined,
            title: 'Ders yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: subjects.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(subjects[index]);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(textOf(item['name'])),
                subtitle: Text(
                  '${textOf(item['assignmentCount'], '0')} odev, ${textOf(item['teacherCount'], '0')} ogretmen',
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Duzenle',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _editSubject(item: item),
                    ),
                    IconButton(
                      tooltip: 'Sil',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteSubject(item),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _editSubject({Map<String, dynamic>? item}) async {
    final controller = TextEditingController(text: textOf(item?['name']));
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item == null ? 'Ders ekle' : 'Dersi duzenle'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Ders adi'),
          autofocus: true,
        ),
        actions: dialogActions(
          context,
          okLabel: 'Kaydet',
          value: () => controller.text.trim(),
        ),
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    try {
      final api = AppScope.of(context).api;
      if (item == null) {
        await api.postJson('/api/admin/subjects', {'name': name});
      } else {
        await api.putJson('/api/admin/subjects/${item['id']}', {'name': name});
      }
      if (mounted) showSnack(context, 'Ders kaydedildi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _deleteSubject(Map<String, dynamic> item) async {
    final ok = await confirm(context, '${textOf(item['name'])} silinsin mi?');
    if (!ok) return;
    try {
      await AppScope.of(
        context,
      ).api.deleteJson('/api/admin/subjects/${item['id']}');
      if (mounted) showSnack(context, 'Ders silindi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class AdminTeachersPage extends StatefulWidget {
  const AdminTeachersPage({super.key});

  @override
  State<AdminTeachersPage> createState() => _AdminTeachersPageState();
}

class _AdminTeachersPageState extends State<AdminTeachersPage> {
  late Future<AdminTeacherData> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<AdminTeacherData> _load() async {
    final api = AppScope.of(context).api;
    final results = await Future.wait([
      api.getJson('/api/admin/teachers'),
      api.getJson('/api/lookups/subjects'),
    ]);
    return AdminTeacherData(asList(results[0]), asList(results[1]));
  }

  @override
  Widget build(BuildContext context) {
    return FutureView<AdminTeacherData>(
      future: _future,
      onRefresh: _refresh,
      action: FilledButton.icon(
        onPressed: () => _openForm(),
        icon: const Icon(Icons.person_add_alt_1_outlined),
        label: const Text('Ogretmen ekle'),
      ),
      builder: (context, data) {
        if (data.teachers.isEmpty) {
          return const EmptyState(
            icon: Icons.badge_outlined,
            title: 'Ogretmen yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: data.teachers.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(data.teachers[index]);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: Text(textOf(item['fullName'])),
                subtitle: Text(
                  '${textOf(item['userName'])} - ${textOf(item['branchSubjectName'])}',
                ),
                trailing: IconButton(
                  tooltip: 'Duzenle',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _openForm(item: item),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _openForm({Map<String, dynamic>? item}) async {
    final data = await _future;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) =>
          TeacherFormDialog(subjects: data.subjects, item: item),
    );
    if (result == null) return;

    try {
      final api = AppScope.of(context).api;
      if (item == null) {
        await api.postJson('/api/admin/teachers', result);
      } else {
        await api.putJson('/api/admin/teachers/${item['id']}', result);
      }
      if (mounted) showSnack(context, 'Ogretmen kaydedildi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class AdminTeacherData {
  const AdminTeacherData(this.teachers, this.subjects);

  final List<dynamic> teachers;
  final List<dynamic> subjects;
}

class TeacherFormDialog extends StatefulWidget {
  const TeacherFormDialog({required this.subjects, this.item, super.key});

  final List<dynamic> subjects;
  final Map<String, dynamic>? item;

  @override
  State<TeacherFormDialog> createState() => _TeacherFormDialogState();
}

class _TeacherFormDialogState extends State<TeacherFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController firstName;
  late final TextEditingController lastName;
  late final TextEditingController userName;
  late final TextEditingController email;
  late final TextEditingController password;
  int? subjectId;

  bool get isEdit => widget.item != null;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    firstName = TextEditingController(text: textOf(item?['firstName']));
    lastName = TextEditingController(text: textOf(item?['lastName']));
    userName = TextEditingController(text: textOf(item?['userName']));
    email = TextEditingController(text: textOf(item?['email']));
    password = TextEditingController();
    subjectId = intOf(item?['branchSubjectId']);
  }

  @override
  void dispose() {
    firstName.dispose();
    lastName.dispose();
    userName.dispose();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(isEdit ? 'Ogretmeni duzenle' : 'Ogretmen ekle'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: firstName,
                        decoration: const InputDecoration(labelText: 'Ad'),
                        validator: requiredValidator,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        controller: lastName,
                        decoration: const InputDecoration(labelText: 'Soyad'),
                        validator: requiredValidator,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: userName,
                  decoration: const InputDecoration(labelText: 'Kullanici adi'),
                  validator: requiredValidator,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: email,
                  decoration: const InputDecoration(labelText: 'E-posta'),
                  validator: requiredValidator,
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int?>(
                  initialValue: subjectId,
                  decoration: const InputDecoration(labelText: 'Brans dersi'),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Brans atanmadi'),
                    ),
                    ...widget.subjects.map((subject) {
                      final map = asMap(subject);
                      return DropdownMenuItem<int?>(
                        value: intOf(map['id']),
                        child: Text(textOf(map['name'])),
                      );
                    }),
                  ],
                  onChanged: (value) => setState(() => subjectId = value),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: password,
                  decoration: InputDecoration(
                    labelText: isEdit ? 'Yeni sifre (opsiyonel)' : 'Ilk sifre',
                  ),
                  obscureText: true,
                  validator: isEdit ? null : passwordValidator,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgec'),
        ),
        FilledButton(onPressed: _save, child: const Text('Kaydet')),
      ],
    );
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, {
      'firstName': firstName.text.trim(),
      'lastName': lastName.text.trim(),
      'userName': userName.text.trim(),
      'email': email.text.trim(),
      'password': password.text.trim().isEmpty ? null : password.text.trim(),
      'branchSubjectId': subjectId,
    });
  }
}

class AdminPasswordsPage extends StatefulWidget {
  const AdminPasswordsPage({super.key});

  @override
  State<AdminPasswordsPage> createState() => _AdminPasswordsPageState();
}

class _AdminPasswordsPageState extends State<AdminPasswordsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async =>
      asList(await AppScope.of(context).api.getJson('/api/admin/passwords'));

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: _refresh,
      builder: (context, users) {
        return ListView.separated(
          padding: pageInsets,
          itemCount: users.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(users[index]);
            return Card(
              child: ListTile(
                leading: Icon(
                  boolOf(item['hasPendingRequest'])
                      ? Icons.notification_important_outlined
                      : Icons.key_outlined,
                ),
                title: Text(textOf(item['fullName'])),
                subtitle: Text(
                  '${textOf(item['roleName'])} - ${textOf(item['userName'])} ${textOf(item['className']).isEmpty ? '' : ' - ${textOf(item['className'])}'}',
                ),
                trailing: FilledButton.tonalIcon(
                  onPressed: () => _reset(item),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Sifirla'),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _reset(Map<String, dynamic> item) async {
    final ok = await confirm(
      context,
      '${textOf(item['fullName'])} icin gecici sifre olusturulsun mu?',
    );
    if (!ok) return;
    try {
      final data = asMap(
        await AppScope.of(
          context,
        ).api.postJson('/api/admin/passwords/${item['id']}/reset', {}),
      );
      if (mounted) {
        await showInfoDialog(
          context,
          title: 'Gecici sifre',
          message:
              'Kullanici: ${textOf(item['fullName'])}\nSifre: ${textOf(data['temporaryPassword'])}',
        );
      }
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class TeacherAssignmentsPage extends StatefulWidget {
  const TeacherAssignmentsPage({super.key});

  @override
  State<TeacherAssignmentsPage> createState() => _TeacherAssignmentsPageState();
}

class _TeacherAssignmentsPageState extends State<TeacherAssignmentsPage> {
  late Future<TeacherAssignmentData> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<TeacherAssignmentData> _load() async {
    final api = AppScope.of(context).api;
    final results = await Future.wait([
      api.getJson('/api/teacher/assignments'),
      api.getJson('/api/lookups/subjects'),
      api.getJson('/api/lookups/classes'),
    ]);
    return TeacherAssignmentData(
      assignments: asList(results[0]),
      subjects: asList(results[1]),
      classes: asMap(results[2]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureView<TeacherAssignmentData>(
      future: _future,
      onRefresh: _refresh,
      action: FilledButton.icon(
        onPressed: () => _openForm(),
        icon: const Icon(Icons.add),
        label: const Text('Odev olustur'),
      ),
      builder: (context, data) {
        if (data.assignments.isEmpty) {
          return const EmptyState(
            icon: Icons.assignment_outlined,
            title: 'Odev yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: data.assignments.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(data.assignments[index]);
            return Card(
              child: ListTile(
                leading: Icon(
                  boolOf(item['hasFile'])
                      ? Icons.attach_file
                      : Icons.assignment_outlined,
                ),
                title: Text(textOf(item['title'])),
                subtitle: Text(
                  '${textOf(item['subjectName'])} - ${textOf(item['className'])} - ${formatDate(item['dueDate'])}',
                ),
                trailing: Wrap(
                  spacing: 2,
                  children: [
                    IconButton(
                      tooltip: 'Detay',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => TeacherAssignmentDetailsPage(
                            id: intOf(item['id']) ?? 0,
                          ),
                        ),
                      ).then((_) => _refresh()),
                    ),
                    IconButton(
                      tooltip: 'Duzenle',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _openForm(item: item),
                    ),
                    IconButton(
                      tooltip: 'Sil',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _delete(item),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _openForm({Map<String, dynamic>? item}) async {
    final data = await _future;
    final result = await showDialog<AssignmentFormResult>(
      context: context,
      builder: (context) =>
          AssignmentFormDialog(subjects: data.subjects, item: item),
    );
    if (result == null) return;

    try {
      final fields = result.fields;
      final files = result.file == null
          ? <String, PickedUploadFile>{}
          : {'AssignmentFile': result.file!};
      final api = AppScope.of(context).api;
      if (item == null) {
        await api.multipart(
          'POST',
          '/api/teacher/assignments',
          fields: fields,
          files: files,
        );
      } else {
        await api.multipart(
          'PUT',
          '/api/teacher/assignments/${item['id']}',
          fields: fields,
          files: files,
        );
      }
      if (mounted) showSnack(context, 'Odev kaydedildi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final ok = await confirm(context, '${textOf(item['title'])} silinsin mi?');
    if (!ok) return;
    try {
      await AppScope.of(
        context,
      ).api.deleteJson('/api/teacher/assignments/${item['id']}');
      if (mounted) showSnack(context, 'Odev silindi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class TeacherAssignmentData {
  const TeacherAssignmentData({
    required this.assignments,
    required this.subjects,
    required this.classes,
  });

  final List<dynamic> assignments;
  final List<dynamic> subjects;
  final Map<String, dynamic> classes;
}

class AssignmentFormResult {
  const AssignmentFormResult(this.fields, this.file);

  final Map<String, String> fields;
  final PickedUploadFile? file;
}

class AssignmentFormDialog extends StatefulWidget {
  const AssignmentFormDialog({required this.subjects, this.item, super.key});

  final List<dynamic> subjects;
  final Map<String, dynamic>? item;

  @override
  State<AssignmentFormDialog> createState() => _AssignmentFormDialogState();
}

class _AssignmentFormDialogState extends State<AssignmentFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController title;
  late final TextEditingController description;
  int? subjectId;
  String grade = '9';
  String branch = 'A';
  DateTime dueDate = DateTime.now().add(const Duration(days: 7));
  PickedUploadFile? file;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    title = TextEditingController(text: textOf(item?['title']));
    description = TextEditingController(text: textOf(item?['description']));
    subjectId =
        intOf(item?['subjectId']) ??
        (widget.subjects.isNotEmpty
            ? intOf(asMap(widget.subjects.first)['id'])
            : null);
    final className = textOf(item?['className']);
    final split = splitClassName(className);
    grade = split.$1.isEmpty ? '9' : split.$1;
    branch = split.$2.isEmpty ? 'A' : split.$2;
    dueDate =
        dateOf(item?['dueDate']) ?? DateTime.now().add(const Duration(days: 7));
  }

  @override
  void dispose() {
    title.dispose();
    description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.item == null ? 'Odev olustur' : 'Odevi duzenle'),
      content: SizedBox(
        width: 560,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: title,
                  decoration: const InputDecoration(labelText: 'Baslik'),
                  validator: requiredValidator,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: description,
                  decoration: const InputDecoration(labelText: 'Aciklama'),
                  minLines: 3,
                  maxLines: 5,
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: subjectId,
                  decoration: const InputDecoration(labelText: 'Ders'),
                  items: widget.subjects.map((subject) {
                    final map = asMap(subject);
                    return DropdownMenuItem<int>(
                      value: intOf(map['id']),
                      child: Text(textOf(map['name'])),
                    );
                  }).toList(),
                  validator: (value) => value == null ? 'Ders secin.' : null,
                  onChanged: (value) => setState(() => subjectId = value),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ClassDropdown(
                        label: 'Sinif',
                        values: grades,
                        value: grade,
                        onChanged: (value) => setState(() => grade = value),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ClassDropdown(
                        label: 'Sube',
                        values: branches,
                        value: branch,
                        onChanged: (value) => setState(() => branch = value),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.event_outlined),
                  title: Text(formatDate(dueDate)),
                  subtitle: const Text('Son teslim tarihi'),
                  trailing: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.edit_calendar),
                    label: const Text('Sec'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.attach_file),
                  title: Text(
                    file?.name ??
                        textOf(
                          widget.item?['assignmentOriginalFileName'],
                          'Dosya yok',
                        ),
                  ),
                  subtitle: const Text(
                    'PDF, Office, gorsel veya arsiv dosyasi',
                  ),
                  trailing: OutlinedButton.icon(
                    onPressed: _pickFile,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Dosya'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgec'),
        ),
        FilledButton(onPressed: _save, child: const Text('Kaydet')),
      ],
    );
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: dueDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(dueDate),
    );
    if (time == null) return;
    setState(() {
      dueDate = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  Future<void> _pickFile() async {
    try {
      final picked = await pickUploadFile();
      if (picked != null) setState(() => file = picked);
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      AssignmentFormResult({
        'Title': title.text.trim(),
        'Description': description.text.trim(),
        'SubjectId': subjectId.toString(),
        'Grade': grade,
        'Branch': branch,
        'DueDate': dueDate.toIso8601String(),
      }, file),
    );
  }
}

class TeacherAssignmentDetailsPage extends StatefulWidget {
  const TeacherAssignmentDetailsPage({required this.id, super.key});

  final int id;

  @override
  State<TeacherAssignmentDetailsPage> createState() =>
      _TeacherAssignmentDetailsPageState();
}

class _TeacherAssignmentDetailsPageState
    extends State<TeacherAssignmentDetailsPage> {
  late Future<Map<String, dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<Map<String, dynamic>> _load() async {
    return asMap(
      await AppScope.of(
        context,
      ).api.getJson('/api/teacher/assignments/${widget.id}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Odev detayi')),
      body: FutureView<Map<String, dynamic>>(
        future: _future,
        onRefresh: () => setState(() => _future = _load()),
        builder: (context, data) {
          final rows = asList(data['rows']);
          return ListView(
            padding: pageInsets,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        title: textOf(data['title']),
                        trailing: textOf(data['className']),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${textOf(data['subjectName'])} - ${formatDate(data['dueDate'])}',
                      ),
                      if (textOf(data['description']).isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(textOf(data['description'])),
                      ],
                      if (boolOf(data['hasFile'])) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () =>
                              openDownload(context, 'assignment', widget.id),
                          icon: const Icon(Icons.download_outlined),
                          label: Text(
                            textOf(
                              data['assignmentOriginalFileName'],
                              'Odev dosyasini indir',
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SectionTitle(
                title: 'Teslimler',
                trailing: '${rows.length} ogrenci',
              ),
              const SizedBox(height: 8),
              if (rows.isEmpty)
                const EmptyState(
                  icon: Icons.groups_outlined,
                  title: 'Bu sinifta ogrenci yok',
                )
              else
                ...rows.map(
                  (row) => SubmissionRowCard(
                    row: asMap(row),
                    onGrade: () => _grade(asMap(row)),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _grade(Map<String, dynamic> row) async {
    final submissionId = intOf(row['submissionId']);
    if (submissionId == null) {
      showSnack(context, 'Bu ogrenci henuz teslim yapmamis.');
      return;
    }
    final grade = TextEditingController(text: textOf(row['grade']));
    final feedback = TextEditingController(
      text: textOf(row['teacherFeedback']),
    );
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(textOf(row['studentFullName'])),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: grade,
              decoration: const InputDecoration(labelText: 'Not'),
              keyboardType: TextInputType.number,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: feedback,
              decoration: const InputDecoration(labelText: 'Geri bildirim'),
              minLines: 2,
              maxLines: 4,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Vazgec'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, {
              'grade': grade.text.trim(),
              'teacherFeedback': feedback.text.trim(),
            }),
            child: const Text('Kaydet'),
          ),
        ],
      ),
    );
    grade.dispose();
    feedback.dispose();
    if (result == null) return;
    try {
      await AppScope.of(
        context,
      ).api.postJson('/api/teacher/submissions/$submissionId/grade', result);
      if (mounted) showSnack(context, 'Not kaydedildi.');
      setState(() => _future = _load());
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class SubmissionRowCard extends StatelessWidget {
  const SubmissionRowCard({
    required this.row,
    required this.onGrade,
    super.key,
  });

  final Map<String, dynamic> row;
  final VoidCallback onGrade;

  @override
  Widget build(BuildContext context) {
    final submitted = row['submissionId'] != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: ListTile(
          leading: Icon(submitted ? Icons.task_alt : Icons.hourglass_empty),
          title: Text(textOf(row['studentFullName'])),
          subtitle: Text(
            submitted
                ? 'Teslim: ${formatDate(row['submittedAt'])} - Not: ${textOf(row['grade'], 'Yok')}'
                : 'Teslim bekleniyor',
          ),
          trailing: Wrap(
            spacing: 4,
            children: [
              if (submitted)
                IconButton(
                  tooltip: 'Dosya indir',
                  icon: const Icon(Icons.download_outlined),
                  onPressed: () => openDownload(
                    context,
                    'submission',
                    intOf(row['submissionId']) ?? 0,
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: submitted ? onGrade : null,
                icon: const Icon(Icons.rate_review_outlined),
                label: const Text('Not'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TeacherStudentsPage extends StatefulWidget {
  const TeacherStudentsPage({super.key});

  @override
  State<TeacherStudentsPage> createState() => _TeacherStudentsPageState();
}

class _TeacherStudentsPageState extends State<TeacherStudentsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async =>
      asList(await AppScope.of(context).api.getJson('/api/teacher/students'));

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: _refresh,
      action: Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: _import,
            icon: const Icon(Icons.table_view_outlined),
            label: const Text('Excel aktar'),
          ),
          FilledButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.person_add_alt_1),
            label: const Text('Ogrenci ekle'),
          ),
        ],
      ),
      builder: (context, students) {
        return ListView.separated(
          padding: pageInsets,
          itemCount: students.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(students[index]);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.person_outline),
                title: Text(textOf(item['fullName'])),
                subtitle: Text(
                  '${textOf(item['studentNumber'])} - ${textOf(item['className'])} - Veli: ${textOf(item['parentUserName'])}',
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Öğrenci şifresi sıfırla',
                      icon: const Icon(Icons.password_outlined),
                      onPressed: () => _resetStudentPassword(item),
                    ),
                    IconButton(
                      tooltip: 'Veli şifresi sıfırla',
                      icon: const Icon(Icons.family_restroom_outlined),
                      onPressed: () => _resetParentPassword(item),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _create() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const StudentFormDialog(),
    );
    if (result == null) return;
    try {
      final data = asMap(
        await AppScope.of(
          context,
        ).api.postJson('/api/teacher/students', result),
      );
      if (mounted) {
        await showInfoDialog(
          context,
          title: 'Ogrenci olusturuldu',
          message:
              'Ogrenci sifresi: ${textOf(data['temporaryStudentPassword'])}\nVeli kullanici adi: ${textOf(data['parentUserName'])}\nVeli sifresi: ${textOf(data['temporaryParentPassword'], 'Mevcut veli')}',
        );
      }
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _resetStudentPassword(Map<String, dynamic> item) async {
    final ok = await confirm(
      context,
      '${textOf(item['fullName'])} için yeni geçici öğrenci şifresi oluşturulsun mu?',
    );
    if (!ok) return;

    try {
      final data = asMap(
        await AppScope.of(context).api.postJson(
          '/api/teacher/students/${item['id']}/reset-password',
          {},
        ),
      );
      if (mounted) {
        await showInfoDialog(
          context,
          title: 'Öğrenci geçici şifresi',
          message:
              'Öğrenci: ${textOf(item['fullName'])}\nŞifre: ${textOf(data['temporaryPassword'])}',
        );
      }
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _resetParentPassword(Map<String, dynamic> item) async {
    final ok = await confirm(
      context,
      '${textOf(item['fullName'])} velisi için yeni geçici şifre oluşturulsun mu?',
    );
    if (!ok) return;

    try {
      final data = asMap(
        await AppScope.of(context).api.postJson(
          '/api/teacher/students/${item['id']}/parent/reset-password',
          {},
        ),
      );
      if (mounted) {
        await showInfoDialog(
          context,
          title: 'Veli geçici şifresi',
          message:
              'Veli kullanıcı adı: ${textOf(data['parentUserName'], textOf(item['parentUserName']))}\nŞifre: ${textOf(data['temporaryPassword'])}',
        );
      }
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _import() async {
    final file = await pickUploadFile(allowedExtensions: ['xlsx', 'xls']);
    if (file == null || !mounted) return;
    final classResult = await showDialog<(String, String)>(
      context: context,
      builder: (context) => const ClassPickDialog(title: 'Varsayilan sinif'),
    );
    if (classResult == null) return;
    try {
      final data = asMap(
        await AppScope.of(context).api.multipart(
          'POST',
          '/api/teacher/students/import',
          fields: {'Grade': classResult.$1, 'Branch': classResult.$2},
          files: {'ExcelFile': file},
        ),
      );
      final results = asList(data['results']);
      final success = results
          .where((item) => boolOf(asMap(item)['isSuccess']))
          .length;
      if (mounted) {
        await showInfoDialog(
          context,
          title: 'Excel sonucu',
          message: buildStudentImportReport(results, success),
        );
      }
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class StudentFormDialog extends StatefulWidget {
  const StudentFormDialog({super.key});

  @override
  State<StudentFormDialog> createState() => _StudentFormDialogState();
}

class _StudentFormDialogState extends State<StudentFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final firstName = TextEditingController();
  final lastName = TextEditingController();
  final number = TextEditingController();
  final password = TextEditingController();
  final parentName = TextEditingController();
  String grade = '9';
  String branch = 'A';

  @override
  void dispose() {
    firstName.dispose();
    lastName.dispose();
    number.dispose();
    password.dispose();
    parentName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ogrenci ekle'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: firstName,
                        decoration: const InputDecoration(labelText: 'Ad'),
                        validator: requiredValidator,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        controller: lastName,
                        decoration: const InputDecoration(labelText: 'Soyad'),
                        validator: requiredValidator,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: number,
                  decoration: const InputDecoration(labelText: 'Ogrenci no'),
                  validator: requiredValidator,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ClassDropdown(
                        label: 'Sinif',
                        values: grades,
                        value: grade,
                        onChanged: (value) => setState(() => grade = value),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ClassDropdown(
                        label: 'Sube',
                        values: branches,
                        value: branch,
                        onChanged: (value) => setState(() => branch = value),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: password,
                  decoration: const InputDecoration(
                    labelText: 'Öğrenci şifresi (opsiyonel)',
                    helperText: 'Boş bırakırsan sistem geçici şifre üretir.',
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: parentName,
                  decoration: const InputDecoration(
                    labelText: 'Veli adı (opsiyonel)',
                    helperText: 'Boşsa veli hesabı öğrenci adına göre açılır.',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgec'),
        ),
        FilledButton(onPressed: _save, child: const Text('Kaydet')),
      ],
    );
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, {
      'firstName': firstName.text.trim(),
      'lastName': lastName.text.trim(),
      'studentNumber': number.text.trim(),
      'grade': grade,
      'branch': branch,
      'password': password.text.trim().isEmpty ? null : password.text.trim(),
      'parentName': parentName.text.trim().isEmpty
          ? null
          : parentName.text.trim(),
    });
  }
}

class TeacherPasswordRequestsPage extends StatefulWidget {
  const TeacherPasswordRequestsPage({super.key});

  @override
  State<TeacherPasswordRequestsPage> createState() =>
      _TeacherPasswordRequestsPageState();
}

class _TeacherPasswordRequestsPageState
    extends State<TeacherPasswordRequestsPage> {
  bool includeCompleted = false;
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async => asList(
    await AppScope.of(context).api.getJson('/api/teacher/password-requests', {
      'includeCompleted': includeCompleted.toString(),
    }),
  );

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: _refresh,
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Tamamlananlar'),
          Switch(
            value: includeCompleted,
            onChanged: (value) => setState(() {
              includeCompleted = value;
              _future = _load();
            }),
          ),
        ],
      ),
      builder: (context, requests) {
        if (requests.isEmpty) {
          return const EmptyState(
            icon: Icons.key_outlined,
            title: 'Sifre talebi yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: requests.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(requests[index]);
            final done = boolOf(item['isCompleted']);
            return Card(
              child: ListTile(
                leading: Icon(
                  done ? Icons.check_circle_outline : Icons.key_outlined,
                ),
                title: Text(textOf(item['studentFullName'])),
                subtitle: Text(
                  '${textOf(item['studentNumber'])} - ${textOf(item['className'])} - ${formatDate(item['requestedAt'])}',
                ),
                trailing: FilledButton.tonalIcon(
                  onPressed: done ? null : () => _setPassword(item),
                  icon: const Icon(Icons.password_outlined),
                  label: const Text('Sifre ver'),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _setPassword(Map<String, dynamic> item) async {
    final controller = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(textOf(item['studentFullName'])),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Yeni gecici sifre'),
          obscureText: true,
        ),
        actions: dialogActions(
          context,
          okLabel: 'Kaydet',
          value: () => controller.text.trim(),
        ),
      ),
    );
    controller.dispose();
    if (password == null || password.isEmpty) return;
    try {
      await AppScope.of(context).api.postJson(
        '/api/teacher/password-requests/${item['id']}/set-password',
        {'newPassword': password},
      );
      if (mounted) showSnack(context, 'Sifre kaydedildi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class TeacherAnnouncementsPage extends StatefulWidget {
  const TeacherAnnouncementsPage({super.key});

  @override
  State<TeacherAnnouncementsPage> createState() =>
      _TeacherAnnouncementsPageState();
}

class _TeacherAnnouncementsPageState extends State<TeacherAnnouncementsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async => asList(
    await AppScope.of(context).api.getJson('/api/teacher/announcements'),
  );

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: _refresh,
      action: FilledButton.icon(
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('Duyuru ekle'),
      ),
      builder: (context, announcements) {
        if (announcements.isEmpty) {
          return const EmptyState(
            icon: Icons.campaign_outlined,
            title: 'Duyuru yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: announcements.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(announcements[index]);
            return Card(
              child: ListTile(
                leading: const Icon(Icons.campaign_outlined),
                title: Text(textOf(item['message'])),
                subtitle: Text(
                  '${textOf(item['className'])} - ${formatDate(item['createdAt'])}',
                ),
                trailing: IconButton(
                  tooltip: 'Sil',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _delete(item),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());

  Future<void> _create() async {
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => const AnnouncementFormDialog(),
    );
    if (result == null) return;
    try {
      await AppScope.of(
        context,
      ).api.postJson('/api/teacher/announcements', result);
      if (mounted) showSnack(context, 'Duyuru yayinlandi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final ok = await confirm(context, 'Duyuru silinsin mi?');
    if (!ok) return;
    try {
      await AppScope.of(
        context,
      ).api.deleteJson('/api/teacher/announcements/${item['id']}');
      if (mounted) showSnack(context, 'Duyuru silindi.');
      _refresh();
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class AnnouncementFormDialog extends StatefulWidget {
  const AnnouncementFormDialog({super.key});

  @override
  State<AnnouncementFormDialog> createState() => _AnnouncementFormDialogState();
}

class _AnnouncementFormDialogState extends State<AnnouncementFormDialog> {
  final message = TextEditingController();
  String grade = '9';
  String branch = 'A';

  @override
  void dispose() {
    message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Duyuru ekle'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: ClassDropdown(
                    label: 'Sinif',
                    values: grades,
                    value: grade,
                    onChanged: (value) => setState(() => grade = value),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ClassDropdown(
                    label: 'Sube',
                    values: branches,
                    value: branch,
                    onChanged: (value) => setState(() => branch = value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: message,
              decoration: const InputDecoration(labelText: 'Duyuru'),
              minLines: 3,
              maxLines: 5,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgec'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, {
            'grade': grade,
            'branch': branch,
            'message': message.text.trim(),
          }),
          child: const Text('Yayinla'),
        ),
      ],
    );
  }
}

class StudentAssignmentsPage extends StatefulWidget {
  const StudentAssignmentsPage({super.key});

  @override
  State<StudentAssignmentsPage> createState() => _StudentAssignmentsPageState();
}

class _StudentAssignmentsPageState extends State<StudentAssignmentsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async => asList(
    await AppScope.of(context).api.getJson('/api/student/assignments'),
  );

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: _refresh,
      builder: (context, assignments) {
        if (assignments.isEmpty) {
          return const EmptyState(
            icon: Icons.assignment_outlined,
            title: 'Odev bulunmuyor',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: assignments.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = asMap(assignments[index]);
            return Card(
              child: ListTile(
                leading: Icon(
                  boolOf(item['hasSubmission'])
                      ? Icons.task_alt
                      : Icons.assignment_outlined,
                ),
                title: Text(textOf(item['title'])),
                subtitle: Text(
                  '${textOf(item['subjectName'])} - ${formatDate(item['dueDate'])} - Not: ${textOf(item['grade'], 'Yok')}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => StudentAssignmentDetailsPage(
                      id: intOf(item['id']) ?? 0,
                    ),
                  ),
                ).then((_) => _refresh()),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _refresh() async => setState(() => _future = _load());
}

class StudentAssignmentDetailsPage extends StatefulWidget {
  const StudentAssignmentDetailsPage({required this.id, super.key});

  final int id;

  @override
  State<StudentAssignmentDetailsPage> createState() =>
      _StudentAssignmentDetailsPageState();
}

class _StudentAssignmentDetailsPageState
    extends State<StudentAssignmentDetailsPage> {
  late Future<Map<String, dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<Map<String, dynamic>> _load() async => asMap(
    await AppScope.of(
      context,
    ).api.getJson('/api/student/assignments/${widget.id}'),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Odev detayi')),
      body: FutureView<Map<String, dynamic>>(
        future: _future,
        onRefresh: () => setState(() => _future = _load()),
        builder: (context, data) {
          final expired = boolOf(data['isExpired']);
          final submissionId = intOf(data['submissionId']);
          return ListView(
            padding: pageInsets,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        title: textOf(data['title']),
                        trailing: expired ? 'Suresi gecti' : 'Acik',
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${textOf(data['subjectName'])} - ${formatDate(data['dueDate'])}',
                      ),
                      if (textOf(data['description']).isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(textOf(data['description'])),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (boolOf(data['hasAssignmentFile']))
                            OutlinedButton.icon(
                              onPressed: () => openDownload(
                                context,
                                'assignment',
                                widget.id,
                              ),
                              icon: const Icon(Icons.download_outlined),
                              label: Text(
                                textOf(
                                  data['assignmentOriginalFileName'],
                                  'Odev dosyasi',
                                ),
                              ),
                            ),
                          if (submissionId != null)
                            OutlinedButton.icon(
                              onPressed: () => openDownload(
                                context,
                                'submission',
                                submissionId,
                              ),
                              icon: const Icon(Icons.download_done_outlined),
                              label: Text(
                                textOf(
                                  data['submissionOriginalFileName'],
                                  'Teslim dosyasi',
                                ),
                              ),
                            ),
                          FilledButton.icon(
                            onPressed: expired ? null : () => _submit(data),
                            icon: const Icon(Icons.upload_file),
                            label: Text(
                              submissionId == null
                                  ? 'Teslim et'
                                  : 'Yeniden teslim et',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.rate_review_outlined),
                  title: Text('Not: ${textOf(data['grade'], 'Yok')}'),
                  subtitle: Text(
                    textOf(data['teacherFeedback'], 'Geri bildirim yok'),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _submit(Map<String, dynamic> data) async {
    final description = TextEditingController(
      text: textOf(data['submissionDescription']),
    );
    PickedUploadFile? file;
    final result = await showDialog<SubmitResult>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Odev teslimi'),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: description,
                  decoration: const InputDecoration(labelText: 'Aciklama'),
                  minLines: 2,
                  maxLines: 4,
                ),
                const SizedBox(height: 10),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.attach_file),
                  title: Text(file?.name ?? 'Dosya secilmedi'),
                  trailing: OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await pickUploadFile();
                      if (picked != null) setDialogState(() => file = picked);
                    },
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Dosya'),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Vazgec'),
            ),
            FilledButton(
              onPressed: file == null
                  ? null
                  : () => Navigator.pop(
                      context,
                      SubmitResult(description.text.trim(), file!),
                    ),
              child: const Text('Gonder'),
            ),
          ],
        ),
      ),
    );
    description.dispose();
    if (result == null) return;
    try {
      await AppScope.of(context).api.multipart(
        'POST',
        '/api/student/assignments/${widget.id}/submit',
        fields: {'Description': result.description},
        files: {'SubmissionFile': result.file},
      );
      if (mounted) showSnack(context, 'Teslim kaydedildi.');
      setState(() => _future = _load());
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }
}

class SubmitResult {
  const SubmitResult(this.description, this.file);

  final String description;
  final PickedUploadFile file;
}

class StudentAnnouncementsPage extends StatefulWidget {
  const StudentAnnouncementsPage({super.key});

  @override
  State<StudentAnnouncementsPage> createState() =>
      _StudentAnnouncementsPageState();
}

class _StudentAnnouncementsPageState extends State<StudentAnnouncementsPage> {
  late Future<List<dynamic>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _future = _load();
      _loaded = true;
    }
  }

  Future<List<dynamic>> _load() async => asList(
    await AppScope.of(context).api.getJson('/api/student/announcements'),
  );

  @override
  Widget build(BuildContext context) {
    return FutureView<List<dynamic>>(
      future: _future,
      onRefresh: () => setState(() => _future = _load()),
      builder: (context, announcements) {
        if (announcements.isEmpty) {
          return const EmptyState(
            icon: Icons.campaign_outlined,
            title: 'Duyuru yok',
          );
        }
        return ListView.separated(
          padding: pageInsets,
          itemCount: announcements.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) =>
              AnnouncementCard(item: asMap(announcements[index])),
        );
      },
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.profile!;
    return PagePadding(
      child: ListView(
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(profile.fullName),
              subtitle: Text('${profile.userName} - ${profile.roleLabel}'),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: const Text('API adresi'),
              subtitle: Text(state.apiBaseUrl),
              trailing: OutlinedButton.icon(
                onPressed: () => showApiSettingsDialog(context),
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Duzenle'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => state.logout(),
            icon: const Icon(Icons.logout),
            label: const Text('Cikis yap'),
          ),
        ],
      ),
    );
  }
}

class FutureView<T> extends StatelessWidget {
  const FutureView({
    required this.future,
    required this.builder,
    this.onRefresh,
    this.action,
    super.key,
  });

  final Future<T> future;
  final Widget Function(BuildContext context, T data) builder;
  final VoidCallback? onRefresh;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<T>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return ErrorPane(error: snapshot.error, onRetry: onRefresh);
        }
        final content = builder(context, snapshot.data as T);
        if (action == null) return content;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(alignment: Alignment.centerRight, child: action),
            ),
            Expanded(child: content),
          ],
        );
      },
    );
  }
}

class ErrorPane extends StatelessWidget {
  const ErrorPane({required this.error, this.onRetry, super.key});

  final Object? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 42,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 12),
            Text(error.toString(), textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Tekrar dene'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({required this.icon, required this.title, super.key});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 46, color: Colors.black38),
            const SizedBox(height: 10),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}

class PagePadding extends StatelessWidget {
  const PagePadding({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: pageInsets, child: child);
}

class SectionTitle extends StatelessWidget {
  const SectionTitle({required this.title, this.trailing, super.key});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        if (trailing != null && trailing!.isNotEmpty)
          Text(
            trailing!,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Colors.black54),
          ),
      ],
    );
  }
}

class StatGrid extends StatelessWidget {
  const StatGrid({required this.cards, super.key});

  final List<StatData> cards;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth < 720
            ? constraints.maxWidth
            : (constraints.maxWidth - 36) / 4;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: cards
              .map(
                (card) => SizedBox(
                  width: width < 180 ? constraints.maxWidth : width,
                  child: StatCard(data: card),
                ),
              )
              .toList(),
        );
      },
    );
  }
}

class StatData {
  const StatData(this.label, this.value, this.icon);

  final String label;
  final String value;
  final IconData icon;
}

class StatCard extends StatelessWidget {
  const StatCard({required this.data, super.key});

  final StatData data;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
              child: Icon(
                data.icon,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    data.value,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(data.label, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AssignmentSummaryCard extends StatelessWidget {
  const AssignmentSummaryCard({
    required this.item,
    this.showStatus = false,
    super.key,
  });

  final Map<String, dynamic> item;
  final bool showStatus;

  @override
  Widget build(BuildContext context) {
    final done = boolOf(item['hasSubmission']);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: ListTile(
          leading: Icon(done ? Icons.task_alt : Icons.assignment_outlined),
          title: Text(textOf(item['title'])),
          subtitle: Text(
            '${textOf(item['subjectName'])} - ${textOf(item['className'])} - ${formatDate(item['dueDate'])}',
          ),
          trailing: showStatus
              ? Chip(
                  label: Text(
                    done
                        ? 'Teslim'
                        : boolOf(item['isExpired'])
                        ? 'Gecti'
                        : 'Bekliyor',
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

class AnnouncementCard extends StatelessWidget {
  const AnnouncementCard({required this.item, super.key});

  final Map<String, dynamic> item;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: ListTile(
          leading: const Icon(Icons.campaign_outlined),
          title: Text(textOf(item['message'])),
          subtitle: Text(
            '${textOf(item['teacherFullName'], textOf(item['className']))} - ${formatDate(item['createdAt'])}',
          ),
        ),
      ),
    );
  }
}

class ClassDropdown extends StatelessWidget {
  const ClassDropdown({
    required this.label,
    required this.values,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String label;
  final List<String> values;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<String>(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      items: values
          .map((value) => DropdownMenuItem(value: value, child: Text(value)))
          .toList(),
      onChanged: (value) {
        if (value != null) onChanged(value);
      },
    );
  }
}

class ClassPickDialog extends StatefulWidget {
  const ClassPickDialog({required this.title, super.key});

  final String title;

  @override
  State<ClassPickDialog> createState() => _ClassPickDialogState();
}

class _ClassPickDialogState extends State<ClassPickDialog> {
  String grade = '9';
  String branch = 'A';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 120,
            child: ClassDropdown(
              label: 'Sinif',
              values: grades,
              value: grade,
              onChanged: (value) => setState(() => grade = value),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 120,
            child: ClassDropdown(
              label: 'Sube',
              values: branches,
              value: branch,
              onChanged: (value) => setState(() => branch = value),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgec'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, (grade, branch)),
          child: const Text('Sec'),
        ),
      ],
    );
  }
}

const pageInsets = EdgeInsets.all(16);
const grades = ['9', '10', '11', '12'];
const branches = ['A', 'B', 'C', 'D', 'E', 'F'];

String? requiredValidator(String? value) {
  return value == null || value.trim().isEmpty ? 'Zorunlu alan.' : null;
}

String? passwordValidator(String? value) {
  if (value == null || value.length < 6) {
    return 'Sifre en az 6 karakter olmali.';
  }
  return null;
}

Future<void> showApiSettingsDialog(BuildContext context) async {
  final state = AppScope.of(context);
  final controller = TextEditingController(text: state.apiBaseUrl);
  final value = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('API adresi'),
      content: TextField(
        controller: controller,
        decoration: const InputDecoration(
          labelText: 'Base URL',
          hintText: 'http://localhost:5165',
          helperText:
              'Android emülatörde genelde http://10.0.2.2:5165 kullanılır.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Vazgeç'),
        ),
        TextButton.icon(
          onPressed: () async {
            try {
              await ApiClient(
                baseUrl: controller.text.trim().replaceAll(RegExp(r'/+$'), ''),
              ).probe();
              if (context.mounted) {
                showSnack(context, 'API bağlantısı başarılı.');
              }
            } catch (error) {
              if (context.mounted) showError(context, error);
            }
          },
          icon: const Icon(Icons.wifi_tethering),
          label: const Text('Test et'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('Kaydet'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (value == null) return;
  try {
    await state.updateBaseUrl(value);
    if (context.mounted) showSnack(context, 'API adresi kaydedildi.');
  } catch (error) {
    if (context.mounted) showError(context, error);
  }
}

Future<PickedUploadFile?> pickUploadFile({
  List<String>? allowedExtensions,
}) async {
  final result = await FilePicker.platform.pickFiles(
    withData: true,
    type: allowedExtensions == null ? FileType.any : FileType.custom,
    allowedExtensions: allowedExtensions,
  );
  if (result == null || result.files.isEmpty) return null;
  final file = result.files.first;
  final bytes = file.bytes;
  if (bytes == null) {
    throw ApiException(0, 'Dosya okunamadi.');
  }
  return PickedUploadFile(name: file.name, bytes: bytes);
}

Future<void> openDownload(BuildContext context, String kind, int id) async {
  if (id <= 0) return;
  try {
    final data = asMap(
      await AppScope.of(context).api.postJson('/api/files/$kind/$id/link', {}),
    );
    final url = Uri.parse(textOf(data['url']));
    final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!opened && context.mounted) {
      showError(context, ApiException(0, 'Indirme baglantisi acilamadi.'));
    }
  } catch (error) {
    if (context.mounted) showError(context, error);
  }
}

List<Widget> dialogActions(
  BuildContext context, {
  required String okLabel,
  required String Function() value,
}) {
  return [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('Vazgec'),
    ),
    FilledButton(
      onPressed: () => Navigator.pop(context, value()),
      child: Text(okLabel),
    ),
  ];
}

Future<bool> confirm(BuildContext context, String message) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Onay'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Vazgec'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Evet'),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> showInfoDialog(
  BuildContext context, {
  required String title,
  required String message,
}) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SelectableText(message),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Tamam'),
        ),
      ],
    ),
  );
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

void showError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        localizeServerText(
          error is ApiException ? error.message : error.toString(),
        ),
      ),
      backgroundColor: Theme.of(context).colorScheme.error,
    ),
  );
}

String buildStudentImportReport(List<dynamic> results, int success) {
  final buffer = StringBuffer()
    ..writeln('$success/${results.length} öğrenci kaydedildi.');

  if (results.isEmpty) {
    buffer.writeln('Excel içinde okunabilir öğrenci satırı bulunamadı.');
    return buffer.toString().trim();
  }

  for (final item in results) {
    final row = asMap(item);
    final isSuccess = boolOf(row['isSuccess']);
    final rowNumber = intOf(row['rowNumber']);
    final prefix = rowNumber != null && rowNumber > 0
        ? 'Satır $rowNumber'
        : 'Satır';
    buffer
      ..writeln()
      ..writeln(
        '$prefix: ${isSuccess ? 'Kaydedildi' : 'Kaydedilemedi'} - '
        '${textOf(row['studentFullName'], 'Öğrenci')} '
        '(${textOf(row['studentNumber'], '-')})',
      )
      ..writeln(localizeServerText(textOf(row['message'])));

    if (isSuccess) {
      buffer.writeln(
        'Öğrenci geçici şifresi: ${textOf(row['temporaryStudentPassword'], '-')}',
      );
      buffer.writeln(
        'Veli kullanıcı adı: ${textOf(row['parentUserName'], '-')}',
      );
      final parentPassword = textOf(row['temporaryParentPassword']);
      buffer.writeln(
        parentPassword.isEmpty
            ? 'Veli şifresi: mevcut veli hesabı kullanıldı'
            : 'Veli geçici şifresi: $parentPassword',
      );
    }
  }

  return buffer.toString().trim();
}

String localizeServerText(String value) {
  var text = value;
  final replacements = <String, String>{
    'KullanÄ±cÄ± adÄ± ve ÅŸifre zorunludur.':
        'Kullanıcı adı ve şifre zorunludur.',
    'GiriÅŸ bilgileri hatalÄ±dÄ±r.': 'Giriş bilgileri hatalıdır.',
    'HesabÄ±nÄ±z geÃ§ici olarak kilitlendi. LÃ¼tfen daha sonra tekrar deneyin.':
        'Hesabınız geçici olarak kilitlendi. Lütfen daha sonra tekrar deneyin.',
    'Mevcut ÅŸifre ve yeni ÅŸifre zorunludur.':
        'Mevcut şifre ve yeni şifre zorunludur.',
    'Åifre deÄŸiÅŸtirilemedi.': 'Şifre değiştirilemedi.',
    'Ã‡Ä±kÄ±ÅŸ yapÄ±ldÄ±.': 'Çıkış yapıldı.',
    'Devam etmek iÃ§in yeni ÅŸifre oluÅŸturulmalÄ±dÄ±r.':
        'Devam etmek için yeni şifre oluşturulmalıdır.',
    'Ogrenci ve veli hesabi olusturuldu.':
        'Öğrenci ve veli hesabı oluşturuldu.',
    'Ogrenci mevcut veli hesabina baglandi.':
        'Öğrenci mevcut veli hesabına bağlandı.',
    'Ogrenci adi, soyadi, numarasi veya sinif bilgisi eksik.':
        'Öğrenci adı, soyadı, numarası veya sınıf bilgisi eksik.',
    'Bu ogrenci numarasi zaten kayitli.': 'Bu öğrenci numarası zaten kayıtlı.',
    'Ogrenci olusturulamadi. Numara benzersiz ve sifre en az 6 karakter olmali.':
        'Öğrenci oluşturulamadı. Numara benzersiz ve şifre en az 6 karakter olmalı.',
    'Password must be at least 6 characters.':
        'Şifre en az 6 karakter olmalıdır.',
    'Passwords must be at least 6 characters.':
        'Şifre en az 6 karakter olmalıdır.',
    'Incorrect password.': 'Mevcut şifre hatalı.',
    'Invalid token.': 'Şifre sıfırlama anahtarı geçersiz.',
  };

  replacements.forEach((source, target) {
    text = text.replaceAll(source, target);
  });

  return text
      .replaceAll('Ogrenci', 'Öğrenci')
      .replaceAll('ogrenci', 'öğrenci')
      .replaceAll('Ogretmen', 'Öğretmen')
      .replaceAll('ogretmen', 'öğretmen')
      .replaceAll('Odev', 'Ödev')
      .replaceAll('odev', 'ödev')
      .replaceAll('Sifre', 'Şifre')
      .replaceAll('sifre', 'şifre')
      .replaceAll('Gecici', 'Geçici')
      .replaceAll('gecici', 'geçici')
      .replaceAll('Giris', 'Giriş')
      .replaceAll('giris', 'giriş')
      .replaceAll('Cikis', 'Çıkış')
      .replaceAll('cikis', 'çıkış')
      .replaceAll('kayit', 'kayıt')
      .replaceAll('Kayit', 'Kayıt')
      .replaceAll('sinif', 'sınıf')
      .replaceAll('Sinif', 'Sınıf')
      .replaceAll('sube', 'şube')
      .replaceAll('Sube', 'Şube')
      .replaceAll('basarili', 'başarılı')
      .replaceAll('Basarili', 'Başarılı')
      .replaceAll('baglandi', 'bağlandı')
      .replaceAll('olusturuldu', 'oluşturuldu')
      .replaceAll('olusturulamadi', 'oluşturulamadı')
      .replaceAll('zorunludur', 'zorunludur');
}

Map<String, dynamic> asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, dynamic value) => MapEntry(key.toString(), value));
  }
  return <String, dynamic>{};
}

Map<String, dynamic> profilePayloadOf(Map<String, dynamic> data) {
  for (final key in const ['profile', 'user', 'account']) {
    final value = asMap(data[key]);
    if (value.isNotEmpty) return value;
  }

  final nested = asMap(data['data']);
  if (nested.isNotEmpty) {
    return profilePayloadOf(nested);
  }

  return data;
}

String firstTextOf(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = textOf(data[key]).trim();
    if (value.isNotEmpty) return value;
  }

  final nested = asMap(data['data']);
  if (nested.isNotEmpty) {
    return firstTextOf(nested, keys);
  }

  return '';
}

String cleanBearerToken(String value) {
  final token = value.trim();
  return token.toLowerCase().startsWith('bearer ')
      ? token.substring(7).trim()
      : token;
}

List<dynamic> asList(Object? value) {
  if (value is List) return value;
  return <dynamic>[];
}

String textOf(Object? value, [String fallback = '']) {
  if (value == null) return fallback;
  final text = value.toString();
  return text.isEmpty ? fallback : text;
}

String? nullableText(Object? value) {
  final text = textOf(value);
  return text.isEmpty ? null : text;
}

int? intOf(Object? value) {
  if (value is int) return value;
  return int.tryParse(textOf(value));
}

bool boolOf(Object? value) {
  if (value is bool) return value;
  final text = textOf(value).toLowerCase();
  return text == 'true' || text == '1';
}

String normalizeRole(Object? value) {
  Object? roleValue = value;
  if (value is Map) {
    final map = asMap(value);
    roleValue =
        map['name'] ?? map['role'] ?? map['roleName'] ?? map['normalizedName'];
  }

  final text = textOf(roleValue).trim();
  if (text.isEmpty) return '';

  final normalized = text
      .replaceAll('\u0130', 'I')
      .replaceAll('\u0131', 'i')
      .replaceAll('\u00d6', 'O')
      .replaceAll('\u00f6', 'o')
      .replaceAll('\u011e', 'G')
      .replaceAll('\u011f', 'g')
      .replaceAll('\u00dc', 'U')
      .replaceAll('\u00fc', 'u')
      .replaceAll('\u015e', 'S')
      .replaceAll('\u015f', 's')
      .replaceAll('\u00c7', 'C')
      .replaceAll('\u00e7', 'c')
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z]'), '');

  if (normalized == 'admin' ||
      normalized == 'administrator' ||
      normalized == 'yonetici' ||
      normalized.endsWith('admin')) {
    return 'Admin';
  }
  if (normalized == 'teacher' ||
      normalized == 'ogretmen' ||
      normalized.endsWith('teacher')) {
    return 'Teacher';
  }
  if (normalized == 'student' ||
      normalized == 'ogrenci' ||
      normalized.endsWith('student')) {
    return 'Student';
  }
  if (normalized == 'parent' ||
      normalized == 'guardian' ||
      normalized == 'veli' ||
      normalized.endsWith('parent')) {
    return 'Parent';
  }

  return text;
}

DateTime? dateOf(Object? value) {
  if (value is DateTime) return value.toLocal();
  return DateTime.tryParse(textOf(value))?.toLocal();
}

String formatDate(Object? value) {
  final date = dateOf(value);
  if (date == null) return '';
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(date.day)}.${two(date.month)}.${date.year} ${two(date.hour)}:${two(date.minute)}';
}

(String, String) splitClassName(String className) {
  final parts = className.split('-');
  if (parts.length != 2) return ('', '');
  return (parts[0], parts[1]);
}
