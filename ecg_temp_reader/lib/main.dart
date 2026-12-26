import 'dart:convert';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:provider/provider.dart';
import 'package:web_socket_channel/io.dart';

import 'data/repositories/auth_repository.dart';
import 'data/repositories/scan_repository.dart';
import 'data/models/scan_session.dart';
import 'features/auth/auth_provider.dart';
import 'features/auth/login_screen.dart';
import 'features/scans/scan_provider.dart';
import 'ui/widgets/app_drawer.dart';

Future main() async {
  await dotenv.load(fileName: ".env");
  runApp(AppRoot());
}

class AppRoot extends StatelessWidget {
  const AppRoot({super.key});
  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider(AuthRepository())),
        ChangeNotifierProvider(create: (_) => ScanProvider(ScanRepository())),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        home: const SessionGate(),
      ),
    );
  }
}

class SessionGate extends StatefulWidget {
  const SessionGate({super.key});

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      final auth = context.read<AuthProvider>();
      auth.loadSession().then((_) {
        if (!mounted) return;
        setState(() {
          _ready = true;
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final auth = context.watch<AuthProvider>();
    if (!auth.isLoggedIn) {
      return const LoginScreen();
    }
    return HealthScreen();
  }
}

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key});

  static const String routeName = '/health';

  @override
  HealthScreenState createState() => HealthScreenState();
}

class HealthScreenState extends State<HealthScreen> {
  late IOWebSocketChannel channel;
  List<FlSpot> ecg = [];
  int index = 0;
  double? temp;
  bool leadsOff = false;

  // 3 seconds at the 250 samples/s sent by the ESP32.
  static const int _maxSamples = 750;

  @override
  void initState() {
    super.initState();
    channel = IOWebSocketChannel.connect(dotenv.env['WEBSOCKET_URL']!);
    channel.stream.listen((msg) {
      try {
        final decoded = jsonDecode(msg);
        if (decoded is! Map<String, dynamic>) return;
        final samples = (decoded["ecg"] as List).cast<num>();
        final tempVal = (decoded["temp"] as num?)?.toDouble();
        final leadsOffVal = decoded["leadsOff"] == true;
        setState(() {
          temp = tempVal;
          leadsOff = leadsOffVal;
          if (leadsOff) {
            // Do not show or save an old trace as if it were current.
            ecg.clear();
            return;
          }
          for (final sample in samples) {
            ecg.add(FlSpot(index.toDouble(), sample / 4095 * 100));
            index++;
          }
          if (ecg.length > _maxSamples) {
            ecg.removeRange(0, ecg.length - _maxSamples);
          }
        });
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    channel.sink.close();
    super.dispose();
  }

  Future<void> _saveScan() async {
    final auth = context.read<AuthProvider>();
    if (auth.currentUser == null) return;
    final temperature = temp;
    if (temperature == null || ecg.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No valid sensor data to save')),
      );
      return;
    }
    final samples = ecg.map((e) => e.y).toList();
    final session = ScanSession(
      id: 0,
      userId: auth.currentUser!.id,
      createdAt: DateTime.now(),
      temperature: temperature,
      ecgSamples: samples,
    );
    final scanProvider = context.read<ScanProvider>();
    await scanProvider.save(session);
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Saved')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Telemedicine Health Monitor")),
      drawer: const AppMenuDrawer(),
      floatingActionButton: FloatingActionButton(
        onPressed: _saveScan,
        child: const Icon(Icons.save),
      ),
      body: Column(
        children: [
          const SizedBox(height: 20),
          Text(
            "Temperature: ${temp?.toStringAsFixed(2) ?? '--'} °C",
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: temp == null
                  ? Colors.grey
                  : temp! > 37
                  ? Colors.red
                  : Colors.green,
            ),
          ),
          if (leadsOff)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                "Electrodes not connected",
                style: TextStyle(fontSize: 18, color: Colors.red),
              ),
            ),
          const SizedBox(height: 20),
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.4,
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: LineChart(
                duration: Duration.zero,
                LineChartData(
                  minX: ecg.isEmpty ? 0 : ecg.first.x,
                  maxX: ecg.isEmpty ? 200 : ecg.last.x,
                  minY: 0,
                  maxY: 100,
                  gridData: FlGridData(show: true),
                  titlesData: FlTitlesData(show: false),
                  borderData: FlBorderData(show: true),
                  lineBarsData: [
                    LineChartBarData(
                      spots: ecg,
                      isCurved: false,
                      barWidth: 2,
                      dotData: FlDotData(show: false),
                      belowBarData: BarAreaData(show: false),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Badge(
            backgroundColor: Colors.green,
            padding: EdgeInsets.symmetric(horizontal: 12),
            textStyle: TextStyle(fontSize: 20),
            label: Text("Temperature is normal"),
          ),
          const SizedBox(height: 20),
          Badge(
            backgroundColor: Colors.red,
            padding: EdgeInsets.symmetric(horizontal: 12),
            textStyle: TextStyle(fontSize: 20),
            label: Text("Temperature is high"),
          ),
        ],
      ),
    );
  }
}
