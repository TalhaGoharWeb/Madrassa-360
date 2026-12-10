/// نیٹ ورک کی افادیت
/// Network and Connectivity Utilities

import 'dart:async';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../observability/app_logger.dart';
import '../utils/error_handler.dart';

class NetworkService {
  static final Connectivity _connectivity = Connectivity();
  static StreamController<bool>? _connectionStatusController;

  /// Initialize network monitoring
  static void init() {
    _connectionStatusController = StreamController<bool>.broadcast();
    _connectivity.onConnectivityChanged.listen((results) {
      _connectionStatusController
          ?.add(results.any((r) => r != ConnectivityResult.none));
    });
  }

  /// Get connection status stream
  static Stream<bool>? get connectionStatus =>
      _connectionStatusController?.stream;

  /// Check if device is connected to internet
  static Future<bool> isConnected() async {
    try {
      final results = await _connectivity.checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (e) {
      AppLogger().warning('NetworkService.isConnected failed', error: e);
      return false;
    }
  }

  /// Check internet connection with ping test
  static Future<bool> hasInternetConnection() async {
    try {
      final result = await InternetAddress.lookup('google.com');
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } on SocketException catch (e) {
      AppLogger()
          .warning('NetworkService.hasInternetConnection failed', error: e);
      return false;
    } catch (e) {
      AppLogger()
          .warning('NetworkService.hasInternetConnection failed', error: e);
      return false;
    }
  }

  /// Get connection type
  static Future<String> getConnectionType() async {
    final results = await _connectivity.checkConnectivity();
    final result = results.firstWhere(
      (r) => r != ConnectivityResult.none,
      orElse: () => ConnectivityResult.none,
    );
    switch (result) {
      case ConnectivityResult.wifi:
        return 'WiFi';
      case ConnectivityResult.mobile:
        return 'موبائل ڈیٹا';
      case ConnectivityResult.ethernet:
        return 'Ethernet';
      case ConnectivityResult.none:
        return 'منقطع';
      default:
        return 'نامعلوم';
    }
  }

  /// Throw exception if not connected
  static Future<void> requireConnection() async {
    final connected = await isConnected();
    if (!connected) {
      throw NetworkException(userMessageUr: 'انٹرنیٹ کنیکشن دستیاب نہیں ہے');
    }
  }

  /// Dispose network monitoring
  static void dispose() {
    _connectionStatusController?.close();
    _connectionStatusController = null;
  }
}
