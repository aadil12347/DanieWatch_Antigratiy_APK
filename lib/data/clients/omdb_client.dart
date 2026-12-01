import 'dart:developer' as dev;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../core/config/env.dart';
import '../local/database.dart';

/// OMDb API client — used for retrieving movie/show posters by IMDb ID.
class OmdbClient {
  OmdbClient._();
  static final OmdbClient instance = OmdbClient._();

  static final RegExp _apiKeyRedactRegex =
      RegExp(r'apikey=[^&\s]+', caseSensitive: false);

  late final Dio _dio = _buildDio();

  Dio _buildDio() {
    final dio = Dio(BaseOptions(
      baseUrl: 'https://www.omdbapi.com',
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    ));
    if (kDebugMode) {
      dio.interceptors.add(LogInterceptor(
        requestBody: false,
        responseBody: false,
        requestHeader: false,
        responseHeader: false,
        logPrint: (msg) => dev.log(
          msg.toString().replaceAll(_apiKeyRedactRegex, 'apikey=***'),
          name: 'OMDb',
        ),
      ));
    }
    return dio;
  }

  /// Fetches the poster URL for a given IMDb ID, backed by 7-day SQLite cache.
  /// Returns null if the request fails, or if no poster is found.
  Future<String?> getPoster(String imdbId) async {
    final cleanId = imdbId.trim();
    if (cleanId.isEmpty) return null;

    final cacheKey = 'omdb_poster_$cleanId';
    try {
      final cached = await AppDatabase.instance.getCachedTmdbResponse(
        cacheKey,
        maxAge: const Duration(days: 7),
      );
      if (cached != null) {
        return cached.isEmpty ? null : cached;
      }
    } catch (_) {}

    try {
      if (Env.omdbApiKey.isEmpty) {
        dev.log('[OMDb] Error: OMDB_API_KEY is not configured in Env.');
        return null;
      }

      final res = await _dio.get('/', queryParameters: {
        'apikey': Env.omdbApiKey,
        'i': cleanId,
      });

      if (res.data != null && res.data is Map) {
        final data = Map<String, dynamic>.from(res.data as Map);
        if (data['Response'] == 'True') {
          final posterUrl = data['Poster'] as String?;
          if (posterUrl != null && posterUrl.isNotEmpty && posterUrl != 'N/A') {
            try {
              await AppDatabase.instance.cacheTmdbResponse(cacheKey, posterUrl);
            } catch (_) {}
            return posterUrl;
          }
          // Known valid response with no poster — cache empty marker so we don't spam OMDb
          try {
            await AppDatabase.instance.cacheTmdbResponse(cacheKey, '');
          } catch (_) {}
        } else {
          dev.log('[OMDb] API Error for $cleanId: ${data['Error']}');
        }
      }
    } on DioException catch (e) {
      dev.log('[OMDb] Network Error for $cleanId: ${e.message}');
    } catch (e) {
      dev.log('[OMDb] Unexpected Error for $cleanId: $e');
    }
    return null;
  }
}
