import 'package:dio/dio.dart';

class ApiException implements Exception {
  final int? statusCode;
  final String code;
  final String message;
  final dynamic details;

  ApiException({
    this.statusCode,
    required this.code,
    required this.message,
    this.details,
  });

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({String baseUrl = 'http://127.0.0.1:3001'})
      : _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl,
            connectTimeout: const Duration(seconds: 6),
            receiveTimeout: const Duration(seconds: 15),
          ),
        ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (_token != null && _token!.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $_token';
          }
          handler.next(options);
        },
      ),
    );
  }

  final Dio _dio;
  String? _token;

  String get baseUrl => _dio.options.baseUrl;
  String? get token => _token;

  void setBaseUrl(String url) {
    _dio.options.baseUrl = url.replaceAll(RegExp(r'/+$'), '');
  }

  void setToken(String? token) {
    _token = token;
  }

  ApiException _mapError(DioException e) {
    final data = e.response?.data;
    if (data is Map) {
      final rawError = data['error'];
      final rawMessage = data['message'];
      String code = 'API_ERROR';
      String? nestedMsg;
      if (rawError is String && rawError.isNotEmpty) {
        code = rawError;
      } else if (rawError is Map) {
        final c = rawError['code'];
        if (c is String && c.isNotEmpty) code = c;
        final m = rawError['message'];
        if (m is String && m.isNotEmpty) nestedMsg = m;
      }
      final message = (rawMessage is String && rawMessage.isNotEmpty)
          ? rawMessage
          : (nestedMsg ?? e.message ?? 'Request failed');
      return ApiException(
        statusCode: e.response?.statusCode,
        code: code,
        message: message,
        details: data['details'] ?? data['issues'],
      );
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.connectionError) {
      return ApiException(
        statusCode: null,
        code: 'CONNECTION_ERROR',
        message: 'Unable to reach CampBee backend at $baseUrl. Check if the local service is running.',
      );
    }
    return ApiException(
      statusCode: e.response?.statusCode,
      code: 'NETWORK_ERROR',
      message: e.message ?? 'Unexpected network error',
    );
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    try {
      final res = await _dio.get<dynamic>(path, queryParameters: query);
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<String> getRawText(String path) async {
    try {
      final res = await _dio.get<String>(
        path,
        options: Options(responseType: ResponseType.plain),
      );
      return res.data ?? '';
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? data,
  }) async {
    try {
      final res = await _dio.post<dynamic>(
        path,
        data: data ?? const {},
        options: Options(contentType: Headers.jsonContentType),
      );
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> patch(
    String path, {
    Map<String, dynamic>? data,
  }) async {
    try {
      final res = await _dio.patch<dynamic>(
        path,
        data: data ?? const {},
        options: Options(contentType: Headers.jsonContentType),
      );
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> put(
    String path, {
    Map<String, dynamic>? data,
  }) async {
    try {
      final res = await _dio.put<dynamic>(
        path,
        data: data ?? const {},
        options: Options(contentType: Headers.jsonContentType),
      );
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Future<Map<String, dynamic>> delete(String path) async {
    try {
      final res = await _dio.delete<dynamic>(path);
      return _normalize(res.data);
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  Map<String, dynamic> _normalize(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return {'data': data};
  }
}
