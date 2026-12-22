import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const _nativeOrigin = String.fromEnvironment('API_ORIGIN', defaultValue: 'https://k24-meet.rikkeiedu.com');

/// Web gọi API cùng domain; ứng dụng native dùng domain cố định.
final String appOrigin = kIsWeb ? Uri.base.origin : _nativeOrigin;

class ApiException implements Exception {
  ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

class User {
  User.fromJson(Map<String, dynamic> j) : id = j['id'], name = j['name'], email = j['email'];
  final int id;
  final String name, email;
}

class Meeting {
  Meeting.fromJson(Map<String, dynamic> j)
      : code = j['code'],
        title = j['title'],
        hostId = j['hostId'],
        hostName = j['hostName'],
        waitingRoom = j['waitingRoom'],
        createdAt = DateTime.parse(j['createdAt']).toLocal();
  final String code, title, hostName;
  final int hostId;
  final bool waitingRoom;
  final DateTime createdAt;
  String get link => '$appOrigin/$code';
}

class Admission {
  Admission.fromJson(Map<String, dynamic> j)
      : url = j['url'],
        token = j['token'],
        isHost = j['isHost'],
        meeting = Meeting.fromJson(j['meeting']);
  final String url, token;
  final bool isHost;
  final Meeting meeting;
}

class Knock {
  Knock.fromJson(Map<String, dynamic> j) : id = j['id'], name = j['name'], signedIn = j['signedIn'];
  final String id, name;
  final bool signedIn;
}

final api = Api();

class Api extends ChangeNotifier {
  User? user;
  String guestName = '';
  String? _token;
  late SharedPreferences _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    guestName = _prefs.getString('guestName') ?? '';
    _token = _prefs.getString('token');
    if (_token == null) return;
    try {
      user = User.fromJson(await call('GET', '/me'));
    } on ApiException catch (_) {
      // Token hết hạn đã được xóa trong call(); lỗi mạng thì giữ lại cho lần mở sau.
    }
  }

  Future<dynamic> call(String method, String path, [Map<String, dynamic>? body]) async {
    final req = http.Request(method, Uri.parse('$appOrigin/api$path'));
    if (_token != null) req.headers['Authorization'] = 'Bearer $_token';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final http.Response res;
    final dynamic data;
    try {
      res = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 20)));
      data = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw ApiException(0, 'Không kết nối được máy chủ. Hãy kiểm tra mạng và thử lại');
    }
    if (res.statusCode == 200) return data;
    if (res.statusCode == 401 && _token != null) await _setSession(null, null);
    throw ApiException(res.statusCode, data['error'] ?? 'Có lỗi xảy ra');
  }

  Future<void> _setSession(String? token, User? u) async {
    _token = token;
    user = u;
    token == null ? await _prefs.remove('token') : await _prefs.setString('token', token);
    notifyListeners();
  }

  Future<void> login(String email, String password) => _auth('login', {'email': email, 'password': password});
  Future<void> register(String email, String name, String password) =>
      _auth('register', {'email': email, 'name': name, 'password': password});

  Future<void> _auth(String action, Map<String, dynamic> body) async {
    final r = await call('POST', '/auth/$action', body);
    await _setSession(r['token'], User.fromJson(r['user']));
  }

  Future<void> logout() async {
    try {
      await call('POST', '/auth/logout');
    } on ApiException catch (_) {}
    await _setSession(null, null);
  }

  Future<void> saveGuestName(String name) async {
    guestName = name;
    await _prefs.setString('guestName', name);
  }

  Future<List<Meeting>> meetings() async =>
      [for (final m in await call('GET', '/meetings')) Meeting.fromJson(m)];
  Future<Meeting> createMeeting(String title, bool waitingRoom) async =>
      Meeting.fromJson(await call('POST', '/meetings', {'title': title, 'waitingRoom': waitingRoom}));
  Future<Meeting> meeting(String code) async => Meeting.fromJson(await call('GET', '/meetings/$code'));
  Future<List<Knock>> knocks(String code) async =>
      [for (final k in await call('GET', '/meetings/$code/knocks')) Knock.fromJson(k)];
}
