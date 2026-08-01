// ---------------------------------------------------------------------------
// IMPORTS
// ---------------------------------------------------------------------------
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:flutter/cupertino.dart';
import 'package:badges/badges.dart' as badges;
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------------------------------------------------------------------------
// FIREBASE INITIALIZATION (UPDATED)
// ---------------------------------------------------------------------------
Future<void> initializeFirebase() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Use the EXACT values from your google-services.json
  await Firebase.initializeApp(
    options: FirebaseOptions(
      apiKey: "AIzaSyCXmJp55K0gueiTwO0Dk72USAcyqTgEsxg",           // From your json
      appId: "1:728603712468:android:c064f80e8eec95ec325441",      // From your json
      messagingSenderId: "728603712468",                           // From project_number
      projectId: "speed-monitor-60282",                            // From project_id
      databaseURL: "https://speed-monitor-60282-default-rtdb.asia-southeast1.firebasedatabase.app",
      storageBucket: "speed-monitor-60282.firebasestorage.app",    // From storage_bucket
    ),
  );
  

  print("✅ Firebase initialized with correct credentials");
}
// ---------------------------------------------------------------------------
// GLOBAL NOTIFICATION PLUGIN
// ---------------------------------------------------------------------------
final FlutterLocalNotificationsPlugin notificationsPlugin =
FlutterLocalNotificationsPlugin();

// ---------------------------------------------------------------------------
// SERVICES
// ---------------------------------------------------------------------------
class LocationService {
  static final Map<String, String> _cityCache = {};

  static Future<String> getCityName(double latitude, double longitude) async {
    if (latitude == 0.0 && longitude == 0.0) return 'Unknown Location';

    final cacheKey = '${latitude.toStringAsFixed(4)}_${longitude.toStringAsFixed(4)}';

    if (_cityCache.containsKey(cacheKey)) {
      return _cityCache[cacheKey]!;
    }

    try {
      final response = await http.get(
        Uri.parse(
          'https://nominatim.openstreetmap.org/reverse?format=json&lat=$latitude&lon=$longitude&zoom=18&addressdetails=1',
        ),
        headers: {
          'User-Agent': 'SpeedMonitorApp/1.0',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final address = data['address'];

        String cityName =
            address['city'] ??
                address['town'] ??
                address['village'] ??
                address['suburb'] ??
                address['county'] ??
                address['state'] ??
                'Unknown Location';

        _cityCache[cacheKey] = cityName;
        return cityName;
      }
    } catch (e) {
      debugPrint('Geocoding error: $e');
    }
    return 'Unknown Location';
  }
}

// ---------------------------------------------------------------------------
// MODELS
// ---------------------------------------------------------------------------
class AlertEvent {
  final String id;
  final DateTime timestamp;
  final double speed;
  final double limit;
  final double latitude;
  final double longitude;
  final String cityName;
  bool isResolved;
  DateTime? resolvedAt;

  AlertEvent({
    required this.id,
    required this.timestamp,
    required this.speed,
    required this.limit,
    required this.latitude,
    required this.longitude,
    required this.cityName,
    required this.isResolved,
    this.resolvedAt,
  });

  factory AlertEvent.fromFirebase(Map<dynamic, dynamic> data) {
    return AlertEvent(
      id: data['id'] ?? '',
      timestamp: DateTime.fromMillisecondsSinceEpoch(data['timestamp'] ?? 0),
      speed: (data['speed'] ?? 0).toDouble(),
      limit: (data['limit'] ?? 0).toDouble(),
      latitude: (data['latitude'] ?? 0).toDouble(),
      longitude: (data['longitude'] ?? 0).toDouble(),
      cityName: data['cityName'] ?? 'Unknown Location',
      isResolved: data['isResolved'] ?? false,
      resolvedAt: data['resolvedAt'] != null
          ? DateTime.fromMillisecondsSinceEpoch(data['resolvedAt'])
          : null,
    );
  }

  Map<String, dynamic> toFirebase() {
    return {
      'id': id,
      'timestamp': timestamp.millisecondsSinceEpoch,
      'speed': speed,
      'limit': limit,
      'latitude': latitude,
      'longitude': longitude,
      'cityName': cityName,
      'isResolved': isResolved,
      'resolvedAt': resolvedAt?.millisecondsSinceEpoch,
    };
  }

  String get timeAgo {
    final now = DateTime.now();
    final difference = now.difference(timestamp);

    if (difference.inMinutes < 1) {
      return 'Just now';
    } else if (difference.inHours < 1) {
      return '${difference.inMinutes} min ago';
    } else if (difference.inHours < 24) {
      return '${difference.inHours} hour${difference.inHours > 1 ? 's' : ''} ago';
    } else {
      return '${difference.inDays} day${difference.inDays > 1 ? 's' : ''} ago';
    }
  }
}

// ---------------------------------------------------------------------------
// FIREBASE PROVIDER
// ---------------------------------------------------------------------------
class FirebaseProvider with ChangeNotifier {
  final DatabaseReference _database = FirebaseDatabase.instance.ref();
  StreamSubscription? _liveDataSubscription;
  StreamSubscription? _alertsSubscription;
  StreamSubscription? _historySubscription;

  // Live data
  double _speed = 0.0;
  double _latitude = 0.0;
  double _longitude = 0.0;
  String _cityName = '';
  bool _isConnected = false;
  String _status = 'Connecting to Firebase...';

  // Alerts & History
  List<AlertEvent> _alerts = [];
  List<AlertEvent> _history = [];

  // Settings
  double _speedLimit = 60;
  bool _useMph = false;
  bool _notifEnabled = true;
  bool _vibrationEnabled = true;
  bool _soundEnabled = true;
  bool _loggingEnabled = true;

  // Overspeed detection
  bool _wasOverLimit = false;

  // Getters
  double get speed => _speed;
  double get latitude => _latitude;
  double get longitude => _longitude;
  String get cityName => _cityName;
  bool get isConnected => _isConnected;
  String get status => _status;
  List<AlertEvent> get alerts => _alerts;
  List<AlertEvent> get history => _history;
  double get speedLimit => _speedLimit;
  bool get useMph => _useMph;
  bool get notifEnabled => _notifEnabled;
  bool get vibrationEnabled => _vibrationEnabled;
  bool get soundEnabled => _soundEnabled;
  bool get loggingEnabled => _loggingEnabled;

  FirebaseProvider() {
    _initFirebase();
    _loadAlerts();
    _loadHistory();
    _loadSettings();
  }

  void _initFirebase() {
    _liveDataSubscription = _database
        .child('live_data')
        .onValue
        .listen((DatabaseEvent event) async {
      final snapshot = event.snapshot;

      if (snapshot.value != null) {
        final Map<dynamic, dynamic> data =
        snapshot.value as Map<dynamic, dynamic>;

        double newSpeed = (data['speed'] as num?)?.toDouble() ?? 0.0;
        double newLat = (data['latitude'] as num?)?.toDouble() ?? 0.0;
        double newLng = (data['longitude'] as num?)?.toDouble() ?? 0.0;

        // Get city name
        String city = await LocationService.getCityName(newLat, newLng);

        // Check for overspeed
        bool isOver = newSpeed > _speedLimit;

        // Update state
        _speed = newSpeed;
        _latitude = newLat;
        _longitude = newLng;
        _cityName = city;
        _isConnected = true;
        _status = 'Connected to Firebase';
        notifyListeners();

        // Handle overspeed start
        if (!_wasOverLimit && isOver) {
          await _handleOverspeedStart(newSpeed, newLat, newLng, city);
        }
        // Handle overspeed end
        else if (_wasOverLimit && !isOver) {
          await _handleOverspeedEnd();
        }

        _wasOverLimit = isOver;
      }
    }, onError: (error) {
      debugPrint('Firebase live data error: $error');
      _isConnected = false;
      _status = 'Firebase error: ${error.toString()}';
      notifyListeners();
    });
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    _speedLimit = prefs.getDouble('speedLimit') ?? 60;
    _useMph = prefs.getBool('useMph') ?? false;
    _notifEnabled = prefs.getBool('notifEnabled') ?? true;
    _vibrationEnabled = prefs.getBool('vibrationEnabled') ?? true;
    _soundEnabled = prefs.getBool('soundEnabled') ?? true;
    _loggingEnabled = prefs.getBool('loggingEnabled') ?? true;
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('speedLimit', _speedLimit);
    await prefs.setBool('useMph', _useMph);
    await prefs.setBool('notifEnabled', _notifEnabled);
    await prefs.setBool('vibrationEnabled', _vibrationEnabled);
    await prefs.setBool('soundEnabled', _soundEnabled);
    await prefs.setBool('loggingEnabled', _loggingEnabled);
  }

  Future<void> _loadAlerts() async {
    _alertsSubscription = _database
        .child('alerts')
        .orderByChild('timestamp')
        .limitToLast(50)
        .onValue
        .listen((DatabaseEvent event) {
      final snapshot = event.snapshot;

      if (snapshot.value != null) {
        final Map<dynamic, dynamic> data =
        snapshot.value as Map<dynamic, dynamic>;

        List<AlertEvent> loadedAlerts = [];
        data.forEach((key, value) {
          loadedAlerts.add(AlertEvent.fromFirebase(value));
        });

        // Sort by timestamp descending
        loadedAlerts.sort((a, b) => b.timestamp.compareTo(a.timestamp));

        _alerts = loadedAlerts;
        notifyListeners();
      }
    });
  }

  Future<void> _loadHistory() async {
    _historySubscription = _database
        .child('history')
        .orderByChild('timestamp')
        .limitToLast(50)
        .onValue
        .listen((DatabaseEvent event) {
      final snapshot = event.snapshot;

      if (snapshot.value != null) {
        final Map<dynamic, dynamic> data =
        snapshot.value as Map<dynamic, dynamic>;

        List<AlertEvent> loadedHistory = [];
        data.forEach((key, value) {
          loadedHistory.add(AlertEvent.fromFirebase(value));
        });

        // Sort by timestamp descending
        loadedHistory.sort((a, b) => b.timestamp.compareTo(a.timestamp));

        _history = loadedHistory;
        notifyListeners();
      }
    });
  }

  Future<void> _handleOverspeedStart(
      double speed,
      double lat,
      double lng,
      String city
      ) async {
    final alertId = DateTime.now().millisecondsSinceEpoch.toString();
    final alert = AlertEvent(
      id: alertId,
      timestamp: DateTime.now(),
      speed: speed,
      limit: _speedLimit,
      latitude: lat,
      longitude: lng,
      cityName: city,
      isResolved: false,
    );

    // Save to Firebase alerts
    await _database.child('alerts').child(alertId).set(alert.toFirebase());

    // Save to Firebase history
    await _database.child('history').child(alertId).set(alert.toFirebase());

    // Show notification
    if (_notifEnabled) {
      await _showOverspeedNotification(speed, _speedLimit, city);
    }

    // Vibration & sound
    if (_vibrationEnabled) HapticFeedback.heavyImpact();
    if (_soundEnabled) SystemSound.play(SystemSoundType.alert);

    // Refresh data
    _loadAlerts();
    _loadHistory();
  }

  Future<void> _handleOverspeedEnd() async {
    // Mark all unresolved alerts as resolved
    for (var alert in _alerts.where((a) => !a.isResolved)) {
      alert.isResolved = true;
      alert.resolvedAt = DateTime.now();
      await _database.child('alerts').child(alert.id).update({
        'isResolved': true,
        'resolvedAt': alert.resolvedAt!.millisecondsSinceEpoch,
      });
    }

    // Refresh alerts
    _loadAlerts();
  }

  Future<void> _showOverspeedNotification(
      double speed,
      double limit,
      String city
      ) async {
    const AndroidNotificationDetails androidDetails =
    AndroidNotificationDetails(
      'overspeed_channel',
      'Overspeed Alerts',
      channelDescription: 'High priority overspeed warnings',
      importance: Importance.max,
      priority: Priority.max,
      color: Colors.red,
      colorized: true,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
    );

    const NotificationDetails details =
    NotificationDetails(android: androidDetails);

    await notificationsPlugin.show(
      1,
      "🚨 Overspeed Warning!",
      "Speed: ${speed.toStringAsFixed(1)} km/h | Limit: ${limit.toStringAsFixed(1)} km/h\nLocation: $city",
      details,
    );
  }

  // Settings setters
  void setSpeedLimit(double limit) {
    _speedLimit = limit;
    _saveSettings();
    notifyListeners();
  }

  void setUseMph(bool value) {
    _useMph = value;
    _saveSettings();
    notifyListeners();
  }

  void setNotifEnabled(bool value) {
    _notifEnabled = value;
    _saveSettings();
    notifyListeners();
  }

  void setVibrationEnabled(bool value) {
    _vibrationEnabled = value;
    _saveSettings();
    notifyListeners();
  }

  void setSoundEnabled(bool value) {
    _soundEnabled = value;
    _saveSettings();
    notifyListeners();
  }

  void setLoggingEnabled(bool value) {
    _loggingEnabled = value;
    _saveSettings();
    notifyListeners();
  }

  Future<void> clearResolvedAlerts() async {
    for (var alert in _alerts.where((a) => a.isResolved)) {
      await _database.child('alerts').child(alert.id).remove();
    }
    _loadAlerts();
  }

  @override
  void dispose() {
    _liveDataSubscription?.cancel();
    _alertsSubscription?.cancel();
    _historySubscription?.cancel();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// MAIN
// ---------------------------------------------------------------------------
void main() async {
  final WidgetsBinding widgetsBinding =
  WidgetsFlutterBinding.ensureInitialized();

  FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);

  // Initialize Firebase
  await initializeFirebase();

  // Notification initialization
  const AndroidInitializationSettings androidInit =
  AndroidInitializationSettings('@mipmap/ic_launcher');

  const InitializationSettings initSettings =
  InitializationSettings(android: androidInit);

  await notificationsPlugin.initialize(initSettings);

  // Notification Channel for Android 8+
  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'overspeed_channel',
    'Overspeed Alerts',
    description: 'High priority overspeed warnings',
    importance: Importance.max,
  );

  await notificationsPlugin
      .resolvePlatformSpecificImplementation<
      AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);

  runApp(const SpeedMonitorApp());
}

// ---------------------------------------------------------------------------
// ROOT APP
// ---------------------------------------------------------------------------
class SpeedMonitorApp extends StatelessWidget {
  const SpeedMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    FlutterNativeSplash.remove();

    return ChangeNotifierProvider(
      create: (_) => FirebaseProvider(),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: "Speed Monitor",

        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          scaffoldBackgroundColor: const Color(0xFFF4F5F7),

          appBarTheme: const AppBarTheme(
            backgroundColor: Colors.white,
            elevation: 0,
            centerTitle: false,
            titleTextStyle: TextStyle(
              fontSize: 20,
              color: Colors.black,
              fontWeight: FontWeight.w600,
            ),
            iconTheme: IconThemeData(color: Colors.black),
          ),

          bottomNavigationBarTheme: const BottomNavigationBarThemeData(
            backgroundColor: Colors.white,
            selectedItemColor: Color(0xFF246BFD),
            unselectedItemColor: Colors.grey,
            showUnselectedLabels: true,
          ),

          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: CupertinoPageTransitionsBuilder(),
              TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
            },
          ),
        ),

        home: const MainScreen(),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// MAIN SCREEN
// ---------------------------------------------------------------------------
class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final firebaseProvider = Provider.of<FirebaseProvider>(context);

    int _activeAlertCount = firebaseProvider.alerts
        .where((alert) => !alert.isResolved)
        .length;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const SizedBox(width: 12),
            Image.asset('assets/logo.png', height: 28),
            const SizedBox(width: 10),
            const Text(
              "Speed Monitor",
              style: TextStyle(color: Colors.black),
            ),
          ],
        ),
      ),

      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        child: KeyedSubtree(
          key: ValueKey(_selectedIndex),
          child: _buildBody(firebaseProvider),
        ),
      ),

      floatingActionButton: _selectedIndex == 0
          ? FloatingActionButton(
        onPressed: () {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(firebaseProvider.isConnected
                  ? "Connected to Firebase"
                  : "Connecting..."),
              backgroundColor: firebaseProvider.isConnected
                  ? Colors.green
                  : Colors.orange,
            ),
          );
        },
        backgroundColor: firebaseProvider.isConnected
            ? Colors.green
            : Colors.orange,
        child: Icon(firebaseProvider.isConnected
            ? Icons.check
            : Icons.wifi_off),
        mini: true,
      )
          : null,

      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (i) => setState(() => _selectedIndex = i),
        items: [
          const BottomNavigationBarItem(
            icon: Icon(Icons.speed_outlined),
            label: "Home",
          ),
          BottomNavigationBarItem(
            icon: badges.Badge(
              showBadge: _activeAlertCount > 0,
              badgeContent: Text(
                _activeAlertCount.toString(),
                style: const TextStyle(
                  fontSize: 10,
                  color: Colors.white,
                ),
              ),
              badgeStyle: badges.BadgeStyle(
                badgeColor: Colors.red,
                padding: const EdgeInsets.all(5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.notifications),
            ),
            label: "Alerts",
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.history),
            label: "History",
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.settings),
            label: "Settings",
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.info),
            label: "About",
          ),
        ],
      ),
    );
  }

  Widget _buildBody(FirebaseProvider provider) {
    switch (_selectedIndex) {
      case 0:
        return HomeScreen(
          speedLimit: provider.speedLimit,
          currentSpeed: provider.speed,
          useMph: provider.useMph,
          isConnected: provider.isConnected,
          connectionStatus: provider.status,
          cityName: provider.cityName,
          onLimitChanged: (v) => provider.setSpeedLimit(v),
        );
      case 1:
        return AlertsScreen(
          alerts: provider.alerts,
          useMph: provider.useMph,
          onClearResolved: () => provider.clearResolvedAlerts(),
        );
      case 2:
        return HistoryScreen(events: provider.history, useMph: provider.useMph);
      case 3:
        return SettingsScreen(
          useMph: provider.useMph,
          notifEnabled: provider.notifEnabled,
          vibrationEnabled: provider.vibrationEnabled,
          soundEnabled: provider.soundEnabled,
          loggingEnabled: provider.loggingEnabled,
          onUnitsChanged: (v) => provider.setUseMph(v),
          onNotifChanged: (v) => provider.setNotifEnabled(v),
          onVibrationChanged: (v) => provider.setVibrationEnabled(v),
          onSoundChanged: (v) => provider.setSoundEnabled(v),
          onLoggingChanged: (v) => provider.setLoggingEnabled(v),
        );
      default:
        return const AboutScreen();
    }
  }
}

// ============================================================================
//                             HOME SCREEN
// ============================================================================
class HomeScreen extends StatefulWidget {
  final double speedLimit;
  final double currentSpeed;
  final bool useMph;
  final bool isConnected;
  final String connectionStatus;
  final String cityName;
  final ValueChanged<double> onLimitChanged;

  const HomeScreen({
    super.key,
    required this.speedLimit,
    required this.currentSpeed,
    required this.useMph,
    required this.isConnected,
    required this.connectionStatus,
    required this.cityName,
    required this.onLimitChanged,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _fadeCtrl;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();

    _fadeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _fadeCtrl,
      curve: Curves.easeOut,
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _fadeCtrl,
        curve: Curves.easeOutCubic,
      ),
    );

    _fadeCtrl.forward();
  }

  @override
  void dispose() {
    _fadeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    double displaySpeed = widget.currentSpeed;
    double displayLimit = widget.speedLimit;
    String unit = "km/h";

    if (widget.useMph) {
      displaySpeed = displaySpeed * 0.621371;
      displayLimit = displayLimit * 0.621371;
      unit = "mph";
    }

    bool isOver = widget.currentSpeed > widget.speedLimit;
    double diff = (displaySpeed - displayLimit).abs();

    return FadeTransition(
      opacity: _fadeAnimation,
      child: SlideTransition(
        position: _slideAnimation,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "Dashboard",
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                "Monitor your live speed & limit.",
                style: TextStyle(color: Colors.grey[600]),
              ),

              // Connection Status Indicator
              Container(
                margin: const EdgeInsets.only(top: 8, bottom: 16),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: widget.isConnected ? Colors.green[100] : Colors.red[100],
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.isConnected ? Icons.cloud_done : Icons.cloud_off,
                      size: 16,
                      color: widget.isConnected ? Colors.green : Colors.red,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      widget.connectionStatus,
                      style: TextStyle(
                        fontSize: 12,
                        color: widget.isConnected ? Colors.green[800] : Colors.red[800],
                      ),
                    ),
                  ],
                ),
              ),

              // CURRENT SPEED CARD
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.85),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    )
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Current Speed",
                      style: TextStyle(
                        color: Colors.grey[600],
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 8),

                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        TweenAnimationBuilder<double>(
                          duration: const Duration(milliseconds: 400),
                          curve: Curves.easeOutCubic,
                          tween: Tween(
                            begin: displaySpeed,
                            end: displaySpeed,
                          ),
                          builder: (context, val, _) {
                            return Text(
                              val.toStringAsFixed(0),
                              style: const TextStyle(
                                fontSize: 54,
                                fontWeight: FontWeight.bold,
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            unit,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        )
                      ],
                    ),

                    const SizedBox(height: 12),

                    // Location
                    if (widget.cityName.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 12,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.blue[50],
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.location_on,
                                size: 16, color: Colors.blue[700]),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.cityName,
                                style: TextStyle(
                                  color: Colors.blue[800],
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 8,
                        horizontal: 12,
                      ),
                      decoration: BoxDecoration(
                        color: isOver
                            ? const Color(0xFFFFE5E5)
                            : const Color(0xFFE6F4EA),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isOver
                                ? Icons.warning_amber
                                : Icons.check_circle,
                            color: isOver
                                ? const Color(0xFFD93025)
                                : const Color(0xFF2E7D32),
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            isOver
                                ? "Over by ${diff.toStringAsFixed(1)} $unit"
                                : "Under by ${diff.toStringAsFixed(1)} $unit",
                            style: TextStyle(
                              color: isOver
                                  ? const Color(0xFFD93025)
                                  : const Color(0xFF2E7D32),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // SPEED LIMIT DIAL
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 22),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D0F14),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.25),
                      blurRadius: 26,
                      offset: const Offset(0, 12),
                    )
                  ],
                ),
                child: Column(
                  children: [
                    SpeedometerDial(
                      speedLimit: widget.speedLimit,
                      maxSpeed: 180,
                      onSpeedChanged: widget.onLimitChanged,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
//                     SPEED LIMIT DIAL
// ============================================================================
class SpeedometerDial extends StatelessWidget {
  final double speedLimit;
  final double maxSpeed;
  final ValueChanged<double> onSpeedChanged;

  const SpeedometerDial({
    super.key,
    required this.speedLimit,
    required this.maxSpeed,
    required this.onSpeedChanged,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragUpdate: (details) {
        const sensitivity = 0.5;
        double delta = details.delta.dx * sensitivity;
        double newValue = (speedLimit + delta).clamp(0, maxSpeed);
        onSpeedChanged(newValue);
      },
      child: TweenAnimationBuilder<double>(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        tween: Tween(begin: speedLimit, end: speedLimit),
        builder: (context, animatedValue, _) {
          return SizedBox(
            width: 260,
            height: 170,
            child: CustomPaint(
              painter: GradientSpeedometerPainter(
                speedLimit: animatedValue,
                maxSpeed: maxSpeed,
              ),
            ),
          );
        },
      ),
    );
  }
}

// ============================================================================
//                     SPEEDOMETER PAINTER
// ============================================================================
class GradientSpeedometerPainter extends CustomPainter {
  final double speedLimit;
  final double maxSpeed;

  GradientSpeedometerPainter({
    required this.speedLimit,
    required this.maxSpeed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height);
    final radius = size.width / 2 - 12;
    final arcRect = Rect.fromCircle(center: center, radius: radius);

    // Background semi-circle
    final bgPaint = Paint()
      ..color = const Color(0xFF1F2430)
      ..strokeWidth = 16
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      arcRect,
      pi,
      pi,
      false,
      bgPaint,
    );

    // Gradient arc
    final gradientPaint = Paint()
      ..shader = SweepGradient(
        colors: const [
          Color(0xFF00E676),
          Color(0xFFFFEB3B),
          Color(0xFFFF9800),
          Color(0xFFE53935),
        ],
        startAngle: pi,
        endAngle: 2 * pi,
        transform: GradientRotation(pi),
      ).createShader(arcRect)
      ..strokeWidth = 16
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      arcRect,
      pi,
      pi,
      false,
      gradientPaint,
    );

    // Center text
    final valueText = TextPainter(
      text: TextSpan(
        text: speedLimit.toStringAsFixed(0),
        style: const TextStyle(
          fontSize: 42,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    valueText.paint(
      canvas,
      Offset(center.dx - valueText.width / 2, center.dy - 70),
    );

    // Unit text
    final unitText = TextPainter(
      text: const TextSpan(
        text: "km/h",
        style: TextStyle(
          fontSize: 16,
          color: Colors.white70,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    unitText.paint(
      canvas,
      Offset(center.dx - unitText.width / 2, center.dy - 32),
    );

    // Label
    final label = TextPainter(
      text: const TextSpan(
        text: "Set Speed Limit",
        style: TextStyle(
          color: Colors.white54,
          fontSize: 14,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    label.paint(
      canvas,
      Offset(center.dx - label.width / 2, center.dy - 4),
    );

    // Needle angle
    final angle = pi + (speedLimit / maxSpeed) * pi;
    final needleLength = radius - 26;

    final needleEnd = Offset(
      center.dx + needleLength * cos(angle),
      center.dy + needleLength * sin(angle),
    );

    // Needle
    final needlePaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(center, needleEnd, needlePaint);

    // Center hub
    canvas.drawCircle(
      center,
      10,
      Paint()..color = Colors.white.withOpacity(0.14),
    );
    canvas.drawCircle(
      center,
      5,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

// ============================================================================
//                               ALERTS SCREEN
// ============================================================================
class AlertsScreen extends StatelessWidget {
  final List<AlertEvent> alerts;
  final bool useMph;
  final VoidCallback onClearResolved;

  const AlertsScreen({
    super.key,
    required this.alerts,
    required this.useMph,
    required this.onClearResolved,
  });

  @override
  Widget build(BuildContext context) {
    final activeAlerts = alerts.where((a) => !a.isResolved).toList();
    final resolvedAlerts = alerts.where((a) => a.isResolved).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                "Alerts",
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
              ),
              Row(
                children: [
                  if (alerts.isNotEmpty && resolvedAlerts.isNotEmpty)
                    IconButton(
                      onPressed: () {
                        showDialog(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text("Clear Resolved Alerts?"),
                            content: const Text(
                                "Remove all resolved alerts from Firebase?"),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text("Cancel"),
                              ),
                              TextButton(
                                onPressed: () {
                                  onClearResolved();
                                  Navigator.pop(context);
                                },
                                child: const Text("Clear",
                                    style: TextStyle(color: Colors.red)),
                              ),
                            ],
                          ),
                        );
                      },
                      icon: const Icon(Icons.delete_outline),
                      tooltip: "Clear resolved alerts",
                    ),
                  if (alerts.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: activeAlerts.isEmpty
                            ? Colors.green[50]
                            : Colors.blue[50],
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        activeAlerts.isEmpty
                            ? "All clear"
                            : "${activeAlerts.length} active",
                        style: TextStyle(
                          color: activeAlerts.isEmpty
                              ? Colors.green[800]
                              : Colors.blue[800],
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            "Recent overspeed warnings appear here.",
            style: TextStyle(color: Colors.grey[600]),
          ),
          const SizedBox(height: 24),

          Expanded(
            child: alerts.isEmpty
                ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.notifications_none,
                      size: 70, color: Colors.grey[400]),
                  const SizedBox(height: 12),
                  Text(
                    "No alerts yet",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey[700],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "Overspeed events will appear here",
                    style: TextStyle(color: Colors.grey[500]),
                  ),
                ],
              ),
            )
                : Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 15,
                    offset: const Offset(0, 4),
                  )
                ],
              ),
              child: Column(
                children: [
                  // Active Alerts Section
                  if (activeAlerts.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            mainAxisAlignment:
                            MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                "ACTIVE ALERTS",
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.red[700],
                                  letterSpacing: 0.8,
                                ),
                              ),
                              Text(
                                "${activeAlerts.length} alert${activeAlerts.length > 1 ? 's' : ''}",
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[600],
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...activeAlerts
                            .map((alert) => _buildAlertItem(alert, context))
                            .toList(),
                        const SizedBox(height: 20),
                      ],
                    ),

                  // Resolved Alerts Section
                  if (resolvedAlerts.isNotEmpty)
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Row(
                              mainAxisAlignment:
                              MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  "RESOLVED ALERTS",
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.grey[700],
                                    letterSpacing: 0.8,
                                  ),
                                ),
                                Text(
                                  "${resolvedAlerts.length} alert${resolvedAlerts.length > 1 ? 's' : ''}",
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[600],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: ListView.builder(
                              itemCount: resolvedAlerts.length,
                              itemBuilder: (context, index) {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: _buildAlertItem(
                                      resolvedAlerts[index], context),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAlertItem(AlertEvent alert, BuildContext context) {
    double speed = alert.speed;
    double limit = alert.limit;
    String unit = "km/h";

    if (useMph) {
      speed *= 0.621371;
      limit *= 0.621371;
      unit = "mph";
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: alert.isResolved ? Colors.grey[50] : Colors.red[50],
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: alert.isResolved ? Colors.grey[300]! : Colors.red[200]!,
          width: 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: alert.isResolved ? Colors.grey[400] : Colors.red,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              alert.isResolved ? Icons.check_circle : Icons.warning,
              color: Colors.white,
              size: 24,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      alert.isResolved ? "Resolved" : "Overspeed Warning!",
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                        color:
                        alert.isResolved ? Colors.grey[700] : Colors.red[800],
                      ),
                    ),
                    Text(
                      alert.timeAgo,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  "Speed: ${speed.toStringAsFixed(1)} $unit",
                  style: TextStyle(
                    color: Colors.grey[700],
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  "Limit: ${limit.toStringAsFixed(1)} $unit",
                  style: TextStyle(
                    color: Colors.grey[700],
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  "📍 ${alert.cityName}",
                  style: TextStyle(
                    color: Colors.blue[700],
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                if (alert.resolvedAt != null)
                  Text(
                    "Resolved: ${_formatTime(alert.resolvedAt!)}",
                    style: TextStyle(
                      color: Colors.green[700],
                      fontSize: 12,
                    ),
                  ),
                if (!alert.isResolved)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(
                      value: (speed - limit) / (limit * 0.5),
                      backgroundColor: Colors.red[100],
                      color: Colors.red,
                      minHeight: 4,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime time) {
    return "${time.hour.toString().padLeft(2, '0')}:"
        "${time.minute.toString().padLeft(2, '0')}";
  }
}

// ============================================================================
//                               HISTORY SCREEN
// ============================================================================
class HistoryScreen extends StatelessWidget {
  final List<AlertEvent> events;
  final bool useMph;

  const HistoryScreen({
    super.key,
    required this.events,
    required this.useMph,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "History",
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            "All overspeed events are listed here.",
            style: TextStyle(color: Colors.grey[600]),
          ),
          const SizedBox(height: 24),

          Expanded(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 15,
                    offset: const Offset(0, 4),
                  )
                ],
              ),
              child: events.isEmpty
                  ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.history_toggle_off,
                        size: 70, color: Colors.grey[400]),
                    const SizedBox(height: 12),
                    Text(
                      "No events recorded",
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey[700],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      "Overspeed events will be logged here",
                      style: TextStyle(color: Colors.grey[500]),
                    ),
                  ],
                ),
              )
                  : ListView.separated(
                itemCount: events.length,
                separatorBuilder: (_, __) =>
                    Divider(color: Colors.grey[300], height: 28),
                itemBuilder: (_, i) {
                  final e = events[i];

                  double speed = e.speed;
                  double limit = e.limit;
                  String unit = "km/h";

                  if (useMph) {
                    speed *= 0.621371;
                    limit *= 0.621371;
                    unit = "mph";
                  }

                  return ListTile(
                    leading: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: e.isResolved
                            ? Colors.green[100]
                            : const Color(0xFFFFE1E1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        e.isResolved ? Icons.check : Icons.error,
                        color: e.isResolved ? Colors.green : Colors.red,
                      ),
                    ),
                    title: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.isResolved ? "Resolved Event" : "Overspeed Event",
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          "📍 ${e.cityName}",
                          style: TextStyle(
                            color: Colors.blue[700],
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    subtitle: Text(
                      "Speed: ${speed.toStringAsFixed(1)} $unit\n"
                          "Limit: ${limit.toStringAsFixed(1)} $unit",
                      style: const TextStyle(height: 1.4),
                    ),
                    trailing: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          "${e.timestamp.hour.toString().padLeft(2, '0')}:"
                              "${e.timestamp.minute.toString().padLeft(2, '0')}",
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey[600],
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          "${e.timestamp.day}/${e.timestamp.month}/${e.timestamp.year.toString().substring(2)}",
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey[500],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          )
        ],
      ),
    );
  }
}

// ============================================================================
//                               SETTINGS SCREEN
// ============================================================================
class SettingsScreen extends StatelessWidget {
  final bool useMph;
  final bool notifEnabled;
  final bool vibrationEnabled;
  final bool soundEnabled;
  final bool loggingEnabled;

  final ValueChanged<bool> onUnitsChanged;
  final ValueChanged<bool> onNotifChanged;
  final ValueChanged<bool> onVibrationChanged;
  final ValueChanged<bool> onSoundChanged;
  final ValueChanged<bool> onLoggingChanged;

  const SettingsScreen({
    super.key,
    required this.useMph,
    required this.notifEnabled,
    required this.vibrationEnabled,
    required this.soundEnabled,
    required this.loggingEnabled,
    required this.onUnitsChanged,
    required this.onNotifChanged,
    required this.onVibrationChanged,
    required this.onSoundChanged,
    required this.onLoggingChanged,
  });

  Widget sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 13,
          color: Colors.grey[700],
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 30),
      children: [
        const Text(
          "Settings",
          style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          "Tune your preferences.",
          style: TextStyle(color: Colors.grey[600]),
        ),
        const SizedBox(height: 20),

        // GENERAL
        sectionTitle("General"),
        SwitchListTile(
          value: useMph,
          onChanged: onUnitsChanged,
          title: const Text(
            "Units (km/h or mph)",
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            useMph ? "Currently: mph" : "Currently: km/h",
            style: TextStyle(color: Colors.grey[600]),
          ),
          secondary: const Icon(Icons.speed, color: Colors.blueAccent),
        ),

        // ALERTS
        sectionTitle("Alerts"),
        SwitchListTile(
          value: notifEnabled,
          onChanged: onNotifChanged,
          title: const Text(
            "System Notifications",
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: const Text("Show high-priority warning"),
          secondary:
          const Icon(Icons.notifications_active, color: Colors.orange),
        ),
        SwitchListTile(
          value: vibrationEnabled,
          onChanged: onVibrationChanged,
          title: const Text(
            "Vibration",
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          secondary: const Icon(Icons.vibration, color: Colors.green),
        ),
        SwitchListTile(
          value: soundEnabled,
          onChanged: onSoundChanged,
          title: const Text(
            "Sound Alert",
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          secondary: const Icon(Icons.volume_up, color: Colors.redAccent),
        ),

        // HISTORY
        sectionTitle("History"),
        SwitchListTile(
          value: loggingEnabled,
          onChanged: onLoggingChanged,
          title: const Text(
            "Record Overspeed Events",
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: const Text("Logs events into History tab"),
          secondary: const Icon(Icons.history, color: Colors.deepPurple),
        ),
      ],
    );
  }
}

// ============================================================================
//                               ABOUT SCREEN
// ============================================================================
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "About",
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            "Learn more about Speed Monitor.",
            style: TextStyle(color: Colors.grey[600]),
          ),
          const SizedBox(height: 24),

          Expanded(
            child: Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 15,
                    offset: const Offset(0, 4),
                  )
                ],
              ),
              child: const SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Speed Monitor v2.0",
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 14),
                    Text(
                      "Speed Monitor uses ESP32 & Firebase for real-time "
                          "speed monitoring with permanent storage. "
                          "Alerts show city names for better location awareness.",
                      style: TextStyle(height: 1.5),
                    ),
                    SizedBox(height: 20),
                    Divider(),
                    SizedBox(height: 20),

                    Text(
                      "FEATURES",
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1,
                      ),
                    ),
                    SizedBox(height: 10),
                    Text("• Live ESP32 speed via Firebase"),
                    Text("• Permanent alert & history storage"),
                    Text("• City name detection from GPS"),
                    Text("• Premium overspeed notifications"),
                    Text("• Vibration & sound alerts"),
                    Text("• Clean minimalist UI"),
                    SizedBox(height: 30),

                    Text(
                      "SAFETY NOTE",
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Colors.green,
                      ),
                    ),
                    SizedBox(height: 8),
                    Text(
                      "Ride safely and obey traffic laws. This app assists you "
                          "but does not replace safe riding habits.",
                      style: TextStyle(
                        fontStyle: FontStyle.italic,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}