import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/remote_models.dart';
import 'screens/connect_screen.dart';
import 'screens/dashboard_screen.dart';

void main() {
  runApp(const CyberPantheonRemoteApp());
}

class CyberPantheonRemoteApp extends StatelessWidget {
  const CyberPantheonRemoteApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cyber Pantheon Remote',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0F0A1A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF8B5CF6),
          secondary: Color(0xFFFB7299),
          tertiary: Color(0xFF4FACFE),
          surface: Color(0xFF1C1429),
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFF1C1429),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF34254D)),
          ),
        ),
        useMaterial3: true,
      ),
      home: const _BootstrapGate(),
    );
  }
}

class _BootstrapGate extends StatefulWidget {
  const _BootstrapGate();

  @override
  State<_BootstrapGate> createState() => _BootstrapGateState();
}

class _BootstrapGateState extends State<_BootstrapGate> {
  ServerConfig? _savedConfig;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('cp_remote_url') ?? '';
    final port = prefs.getInt('cp_remote_port') ?? 48731;
    final token = prefs.getString('cp_remote_token') ?? '';
    final username = prefs.getString('cp_remote_username') ?? '';
    setState(() {
      if (url.isNotEmpty && token.isNotEmpty && username.trim().isNotEmpty) {
        _savedConfig = ServerConfig(
          baseUrl: url,
          port: port,
          token: token,
          username: username.trim(),
        );
      }
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_savedConfig != null) {
      return DashboardScreen(config: _savedConfig!);
    }
    return const ConnectScreen();
  }
}
