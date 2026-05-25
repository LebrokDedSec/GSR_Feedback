import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart';
import 'package:google_fonts/google_fonts.dart';

void main() {
  runApp(const GsrApp());
}

class GsrApp extends StatelessWidget {
  const GsrApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GSR Monitor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF1B1F3A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF27D9D2),
          secondary: Color(0xFF2EA7FF),
          surface: Color(0xFF121633),
        ),
        textTheme: GoogleFonts.outfitTextTheme(ThemeData.dark().textTheme),
      ),
      home: const GsrDashboardPage(),
    );
  }
}

class GsrDashboardPage extends StatefulWidget {
  const GsrDashboardPage({super.key});

  @override
  State<GsrDashboardPage> createState() => _GsrDashboardPageState();
}

enum _MarkerType { regular, start, stop }

class _SampleMarker {
  const _SampleMarker({
    required this.id,
    required this.type,
    required this.sampleIndex,
    required this.x,
    required this.y,
    required this.createdAt,
  });

  final int id;
  final _MarkerType type;
  final int sampleIndex;
  final double x;
  final double y;
  final DateTime createdAt;
}

class _MarkerDotPainter extends FlDotPainter {
  const _MarkerDotPainter({
    required this.dotColor,
    required this.stroke,
    required this.label,
    required this.showLabel,
    required this.textColor,
    this.placeLabelLeft = false,
    this.radius = 4.0,
  });

  final Color dotColor;
  final Color stroke;
  final String label;
  final bool showLabel;
  final Color textColor;
  final bool placeLabelLeft;
  final double radius;

  @override
  void draw(Canvas canvas, FlSpot spot, Offset offsetInCanvas) {
    canvas.drawCircle(
      offsetInCanvas,
      radius + 1,
      Paint()
        ..color = stroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawCircle(
      offsetInCanvas,
      radius,
      Paint()
        ..color = dotColor
        ..style = PaintingStyle.fill,
    );

    if (!showLabel || label.isEmpty) {
      return;
    }

    final TextPainter textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: textColor,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.2,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 2,
    )..layout(maxWidth: 140);

    const double hPad = 6;
    const double vPad = 4;
    final double boxWidth = textPainter.width + (hPad * 2);
    final double boxHeight = textPainter.height + (vPad * 2);
    final double top = offsetInCanvas.dy - boxHeight - 2;
    final double left = placeLabelLeft
        ? (offsetInCanvas.dx - 4 - boxWidth)
        : (offsetInCanvas.dx + 8);
    final Rect bgRect = Rect.fromLTWH(left, top, boxWidth, boxHeight);

    final RRect rr = RRect.fromRectAndRadius(bgRect, const Radius.circular(7));
    canvas.drawRRect(rr, Paint()..color = const Color(0xCC5C7488));
    textPainter.paint(canvas, Offset(bgRect.left + hPad, bgRect.top + vPad));
  }

  @override
  Size getSize(FlSpot spot) => Size(radius * 2, radius * 2);

  @override
  Color get mainColor => dotColor;

  @override
  FlDotPainter lerp(FlDotPainter a, FlDotPainter b, double t) {
    if (a is! _MarkerDotPainter || b is! _MarkerDotPainter) {
      return b;
    }
    return _MarkerDotPainter(
      dotColor: Color.lerp(a.dotColor, b.dotColor, t) ?? b.dotColor,
      stroke: Color.lerp(a.stroke, b.stroke, t) ?? b.stroke,
      label: b.label,
      showLabel: b.showLabel,
      textColor: Color.lerp(a.textColor, b.textColor, t) ?? b.textColor,
      placeLabelLeft: b.placeLabelLeft,
      radius: a.radius + (b.radius - a.radius) * t,
    );
  }

  @override
  List<Object?> get props => <Object?>[
        dotColor,
        stroke,
        label,
        showLabel,
        textColor,
        placeLabelLeft,
        radius,
      ];
}

class _GsrDashboardPageState extends State<GsrDashboardPage> {
  static const int _maxBufferPoints = 2000;
  static const int _minWindowSamples = 10;
  static const int _maxWindowSamples = 1000;
  static const double _minYAxisMax = 0;
  static const double _maxYAxisMax = 1000000;
  static const double _defaultYMax = 250000;
  static const int _calibrationSampleCount = 20;
  static const Color _cBg = Color(0xFF1B1F3A);
  static const Color _cPanel = Color(0xFF121633);
  static const Color _cPanelAlt = Color(0xFF1C2145);
  static const Color _cAccent = Color(0xFF27D9D2);
  static const Color _cText = Color(0xFFE9EEFF);
  static const Color _cMuted = Color(0xFF8D94B8);

  final List<FlSpot> _points = <FlSpot>[];
  final List<_SampleMarker> _markers = <_SampleMarker>[];
  final TextEditingController _windowSamplesController = TextEditingController();
  final TextEditingController _yAxisMaxController = TextEditingController();

  SerialPort? _port;
  StreamSubscription<Uint8List>? _serialSubscription;

  List<String> _ports = <String>[];
  String? _selectedPort;
  bool _connected = false;
  int _errorCount = 0;

  String _lineBuffer = '';
  DateTime? _firstSampleTs;
  double _lastFilteredOhm = 0;
  double _windowSampleCount = 120;
  double _yAxisMax = _defaultYMax;
  bool _autoScaleY = true;
  double? _baselineOhm;
  DateTime? _baselineSetAt;
  bool _useStartStopRange = false;
  bool _showMarkerPreview = true;
  _SampleMarker? _startMarker;
  _SampleMarker? _stopMarker;
  FlSpot? _selectedRawSpot;
  int _nextMarkerId = 1;

  @override
  void initState() {
    super.initState();
    _windowSamplesController.text = _windowSampleCount.round().toString();
    _yAxisMaxController.text = _yAxisMax.round().toString();
    _refreshPorts();
  }

  @override
  void dispose() {
    _disconnect(updateUi: false);
    _windowSamplesController.dispose();
    _yAxisMaxController.dispose();
    super.dispose();
  }

  void _refreshPorts() {
    try {
      final List<String> discovered = SerialPort.availablePorts;
      setState(() {
        _ports = discovered;
        if (_ports.isEmpty) {
          _selectedPort = null;
          return;
        }
        if (_selectedPort == null || !_ports.contains(_selectedPort)) {
          _selectedPort = _ports.first;
        }
      });
    } catch (e) {
      setState(() {
        _ports = <String>[];
        _selectedPort = null;
      });
    }
  }

  Future<void> _connect() async {
    final String? portName = _selectedPort;
    if (portName == null) {
      return;
    }

    _disconnect();

    try {
      final SerialPort nextPort = SerialPort(portName);
      final bool openOk = nextPort.openReadWrite();
      if (!openOk) {
        setState(() {
          _connected = false;
        });
        return;
      }

      final SerialPortConfig cfg = nextPort.config;
      cfg.baudRate = 115200;
      cfg.bits = 8;
      cfg.stopBits = 1;
      cfg.parity = SerialPortParity.none;
      nextPort.config = cfg;

      final SerialPortReader nextReader = SerialPortReader(nextPort);
      _serialSubscription = nextReader.stream.listen(
        _onSerialChunk,
        onError: (Object e) {
          setState(() {
            _connected = false;
          });
        },
        onDone: () {
          setState(() {
            _connected = false;
          });
        },
        cancelOnError: true,
      );

      setState(() {
        _port = nextPort;
        _connected = true;
      });
    } catch (e) {
      _serialSubscription?.cancel();
      _serialSubscription = null;
      _port = null;

      setState(() {
        _connected = false;
      });
    }
  }

  void _disconnect({bool updateUi = true}) {
    _serialSubscription?.cancel();
    _serialSubscription = null;

    final SerialPort? activePort = _port;
    if (activePort != null) {
      try {
        if (activePort.isOpen) {
          activePort.close();
        }
      } catch (_) {
        // Ignorujemy bledy zamykania portu.
      }
    }
    _port = null;

    if (updateUi && mounted) {
      setState(() {
        _connected = false;
      });
    }
  }

  void _onSerialChunk(Uint8List chunk) {
    _lineBuffer += utf8.decode(chunk, allowMalformed: true);
    final List<String> lines = _lineBuffer.split('\n');
    _lineBuffer = lines.removeLast();

    for (final String rawLine in lines) {
      _handleSerialLine(rawLine.trim());
    }
  }

  void _handleSerialLine(String line) {
    if (line.isEmpty) {
      return;
    }

    try {
      final Object decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) {
        return;
      }

      if (decoded['type'] == 'meta') {
        return;
      }

      if (decoded['type'] != 'gsr') {
        return;
      }

      final int ok = (decoded['ok'] as num?)?.toInt() ?? 0;
      if (ok == 0) {
        setState(() {
          _errorCount++;
        });
        return;
      }

      final num? rawFiltered = decoded['r_filtered_ohm'] as num?;
      final num? rawPlain = decoded['r_ohm'] as num?;
      final double value = (rawFiltered ?? rawPlain ?? 0).toDouble();
      if (value <= 0) {
        return;
      }

      final DateTime now = DateTime.now();
      _firstSampleTs ??= now;
      final double x = now.difference(_firstSampleTs!).inMilliseconds / 1000.0;

      setState(() {
        _lastFilteredOhm = value;
        _points.add(FlSpot(x, value));

        if (_points.length > _maxBufferPoints) {
          _points.removeAt(0);
        }

        if (_points.isNotEmpty) {
          final double minVisibleX = _points.first.x;
          _markers.removeWhere((m) => m.x < minVisibleX);
          if (_startMarker != null && _startMarker!.x < minVisibleX) {
            _startMarker = null;
          }
          if (_stopMarker != null && _stopMarker!.x < minVisibleX) {
            _stopMarker = null;
          }
        }

      });
    } catch (_) {
      // Pomijamy linie nie-JSON, np. pojedyncze logi debug.
    }
  }

  List<FlSpot> get _visiblePoints {
    if (_points.isEmpty) {
      return <FlSpot>[];
    }
    final int count = _windowSampleCount
        .round()
        .clamp(_minWindowSamples, _maxWindowSamples);
    if (_points.length <= count) {
      return List<FlSpot>.from(_points);
    }
    return _points.sublist(_points.length - count);
  }

  void _calibrateBaseline() {
    if (_points.isEmpty) {
      return;
    }
    final int count = _points.length < _calibrationSampleCount
        ? _points.length
        : _calibrationSampleCount;
    final List<FlSpot> latest = _points.sublist(_points.length - count);
    final double sum = latest.fold(0.0, (double acc, FlSpot p) => acc + p.y);
    final double baseline = sum / latest.length;

    setState(() {
      _baselineOhm = baseline;
      _baselineSetAt = DateTime.now();
    });
  }

  void _applyWindowSamplesFromInput(String input) {
    final int? parsed = int.tryParse(input.trim());
    if (parsed == null) {
      _windowSamplesController.text = _windowSampleCount.round().toString();
      return;
    }
    final int clamped = parsed.clamp(_minWindowSamples, _maxWindowSamples);
    setState(() {
      _windowSampleCount = clamped.toDouble();
      _windowSamplesController.text = clamped.toString();
    });
  }

  void _applyYAxisMaxFromInput(String input) {
    final String normalized = input.trim().replaceAll(',', '.');
    final double? parsed = double.tryParse(normalized);
    if (parsed == null) {
      _yAxisMaxController.text = _yAxisMax.round().toString();
      return;
    }
    final double clamped = parsed.clamp(_minYAxisMax, _maxYAxisMax);
    setState(() {
      _yAxisMax = clamped;
      _yAxisMaxController.text = clamped.round().toString();
    });
  }

  double get _autoMinY {
    final List<FlSpot> visible = _visiblePoints;
    if (visible.isEmpty) {
      return 0;
    }
    final double minValue = visible
        .map((FlSpot p) => p.y)
        .reduce((double a, double b) => a < b ? a : b);
    final double maxValue = visible
        .map((FlSpot p) => p.y)
        .reduce((double a, double b) => a > b ? a : b);
    final double span = (maxValue - minValue).abs();
    final double padding = span <= 1 ? 1 : span * 0.15;
    final double minAxis = minValue - padding;
    return minAxis < 0 ? 0 : minAxis;
  }

  double get _autoMaxY {
    final List<FlSpot> visible = _visiblePoints;
    if (visible.isEmpty) {
      return _defaultYMax;
    }
    final double minValue = visible
        .map((FlSpot p) => p.y)
        .reduce((double a, double b) => a < b ? a : b);
    final double maxValue = visible
        .map((FlSpot p) => p.y)
        .reduce((double a, double b) => a > b ? a : b);
    final double span = (maxValue - minValue).abs();
    final double padding = span <= 1 ? 1 : span * 0.15;
    return maxValue + padding;
  }

  double get _minY {
    return _autoScaleY ? _autoMinY : 0;
  }

  double get _maxY {
    return _autoScaleY ? _autoMaxY : _yAxisMax;
  }

  void _clearSeries() {
    setState(() {
      _points.clear();
      _markers.clear();
      _startMarker = null;
      _stopMarker = null;
      _useStartStopRange = false;
      _selectedRawSpot = null;
      _nextMarkerId = 1;
      _firstSampleTs = null;
      _lastFilteredOhm = 0;
      _errorCount = 0;
    });
  }

  void _addMarker() {
    if (_points.isEmpty) {
      return;
    }

    final FlSpot base = _selectedRawSpot ?? _points.last;
    final int sampleIndex = _resolveSampleIndex(base);
    final _SampleMarker marker = _SampleMarker(
      id: _nextMarkerId,
      type: _MarkerType.regular,
      sampleIndex: sampleIndex,
      x: base.x,
      y: base.y,
      createdAt: DateTime.now(),
    );

    setState(() {
      _nextMarkerId++;
      _markers.add(marker);
      if (_markers.length > 40) {
        _markers.removeAt(0);
      }
    });
  }

  void _setStartMarker() {
    if (_points.isEmpty) {
      return;
    }

    final FlSpot base = _selectedRawSpot ?? _points.last;
    final int sampleIndex = _resolveSampleIndex(base);
    setState(() {
      _startMarker = _SampleMarker(
        id: -1,
        type: _MarkerType.start,
        sampleIndex: sampleIndex,
        x: base.x,
        y: base.y,
        createdAt: DateTime.now(),
      );
    });
  }

  void _setStopMarker() {
    if (_points.isEmpty) {
      return;
    }

    final FlSpot base = _selectedRawSpot ?? _points.last;
    final int sampleIndex = _resolveSampleIndex(base);
    setState(() {
      _stopMarker = _SampleMarker(
        id: -2,
        type: _MarkerType.stop,
        sampleIndex: sampleIndex,
        x: base.x,
        y: base.y,
        createdAt: DateTime.now(),
      );
    });
  }

  int _resolveSampleIndex(FlSpot spot) {
    if (_points.isEmpty) {
      return 0;
    }

    int bestIndex = 0;
    double bestDistance = (spot.x - _points.first.x).abs();

    for (int i = 1; i < _points.length; i++) {
      final double distance = (spot.x - _points[i].x).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = i;
      }
    }

    return bestIndex + 1;
  }

  void _clearMarkers() {
    setState(() {
      _markers.clear();
      _startMarker = null;
      _stopMarker = null;
      _useStartStopRange = false;
      _selectedRawSpot = null;
      _nextMarkerId = 1;
    });
  }

  Color _markerColor(_MarkerType type) {
    switch (type) {
      case _MarkerType.start:
        return const Color(0xFF32D57B);
      case _MarkerType.stop:
        return const Color(0xFFFF5A6B);
      case _MarkerType.regular:
        return const Color(0xFFFFB347);
    }
  }

  Color _markerLineColor(_MarkerType type) {
    switch (type) {
      case _MarkerType.start:
        return const Color(0xAA32D57B);
      case _MarkerType.stop:
        return const Color(0xAAFF5A6B);
      case _MarkerType.regular:
        return const Color(0x88FFB347);
    }
  }

  String _markerLabel(_SampleMarker marker) {
    switch (marker.type) {
      case _MarkerType.start:
        return 'S${marker.sampleIndex}';
      case _MarkerType.stop:
        return 'E${marker.sampleIndex}';
      case _MarkerType.regular:
        return '${marker.sampleIndex}';
    }
  }

  @override
  Widget build(BuildContext context) {
    List<FlSpot> visible = _visiblePoints;
    double minX = visible.isNotEmpty ? visible.first.x : 0;
    double maxX = visible.isNotEmpty ? visible.last.x : 30;

    final _SampleMarker? start = _startMarker;
    final _SampleMarker? stop = _stopMarker;
    final bool hasStartStopRange = _useStartStopRange && start != null && stop != null;

    if (hasStartStopRange) {
      final double rangeStartX = start.x <= stop.x ? start.x : stop.x;
      final double rangeStopX = start.x <= stop.x ? stop.x : start.x;
      final List<FlSpot> ranged = _points
          .where((FlSpot p) => p.x >= rangeStartX && p.x <= rangeStopX)
          .toList();

      visible = ranged;
      minX = rangeStartX;
      maxX = rangeStopX;
    }

    return Scaffold(
      backgroundColor: _cBg,
      body: SafeArea(
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[Color(0xFF1B1F3A), Color(0xFF222751)],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              children: <Widget>[
                _buildSmallTitle(),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: SingleChildScrollView(
                    child: _buildTopPanel(visibleCount: visible.length),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _buildChartTabs(
                    rawPoints: visible,
                    rawMinX: minX,
                    rawMaxX: maxX,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChartTabs({
    required List<FlSpot> rawPoints,
    required double rawMinX,
    required double rawMaxX,
  }) {
    final double? baselineForDeviation = _baselineOhm;
    final List<FlSpot> deviationPoints = baselineForDeviation == null
        ? <FlSpot>[]
        : rawPoints
            .map((FlSpot p) => FlSpot(p.x, p.y - baselineForDeviation))
            .toList();
    final bool hasDeviation = deviationPoints.isNotEmpty;
    final double devMinX = hasDeviation ? deviationPoints.first.x : rawMinX;
    final double devMaxX = hasDeviation ? deviationPoints.last.x : rawMaxX;

    final double devMinY;
    final double devMaxY;
    if (_autoScaleY) {
      if (!hasDeviation) {
        devMinY = -10;
        devMaxY = 10;
      } else {
        final double maxAbs = deviationPoints
            .map((FlSpot p) => p.y.abs())
            .reduce((double a, double b) => a > b ? a : b);
        final double span = maxAbs <= 1 ? 1 : maxAbs * 1.2;
        devMinY = -span;
        devMaxY = span;
      }
    } else {
      final double span = _yAxisMax <= 1 ? 1 : _yAxisMax;
      devMinY = -span;
      devMaxY = span;
    }

    final List<_SampleMarker> rawMarkers = <_SampleMarker>[
      ..._markers,
      if (_startMarker != null) _startMarker!,
      if (_stopMarker != null) _stopMarker!,
    ];

    final List<_SampleMarker> deviationMarkers = baselineForDeviation == null
        ? <_SampleMarker>[]
        : rawMarkers
            .map(
              (_SampleMarker marker) => _SampleMarker(
                id: marker.id,
                type: marker.type,
                sampleIndex: marker.sampleIndex,
                x: marker.x,
                y: marker.y - baselineForDeviation,
                createdAt: marker.createdAt,
              ),
            )
            .toList();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Prevent overflow when the chart area becomes extremely short.
        if (constraints.maxHeight < 120) {
          return Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: _cPanel,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFF2B3368)),
            ),
            child: const Text(
              'Za malo miejsca na wykres. Zwieksz wysokosc okna aplikacji.',
              style: TextStyle(color: _cMuted, fontSize: 11),
            ),
          );
        }

        return DefaultTabController(
          length: 2,
          child: Column(
            children: <Widget>[
              Container(
                decoration: BoxDecoration(
                  color: _cPanel,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF2B3368)),
                ),
                child: const TabBar(
                  labelColor: _cText,
                  unselectedLabelColor: _cMuted,
                  indicatorColor: _cAccent,
                  tabs: <Tab>[
                    Tab(text: 'Surowy GSR'),
                    Tab(text: 'Odchylka po kalibracji'),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: TabBarView(
                  children: <Widget>[
                    _buildChart(
                      points: rawPoints,
                      markers: rawMarkers,
                      minX: rawMinX,
                      maxX: rawMaxX,
                      minY: _minY,
                      maxY: _maxY,
                      axisLabel: 'R [ohm]',
                      emptyHint: 'Brak probek. Polacz urzadzenie i rozpocznij pomiar.',
                      onTouchedSpot: (FlSpot? spot) {
                        if (!mounted) {
                          return;
                        }
                        setState(() {
                          _selectedRawSpot = spot;
                        });
                      },
                    ),
                    _buildChart(
                      points: deviationPoints,
                      markers: deviationMarkers,
                      minX: devMinX,
                      maxX: devMaxX,
                      minY: devMinY,
                      maxY: devMaxY,
                      axisLabel: 'Delta R [ohm]',
                      emptyHint: _baselineOhm == null
                          ? 'Kliknij Kalibruj, aby ustawic punkt odniesienia.'
                          : 'Brak probek po kalibracji.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSmallTitle() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: _cPanel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF2A3264)),
      ),
      child: const Row(
        children: <Widget>[
          Icon(Icons.monitor_heart, color: _cAccent, size: 18),
          SizedBox(width: 8),
          Text(
            'GSR Monitor',
            style: TextStyle(
              color: _cText,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopPanel({required int visibleCount}) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool twoColumns = constraints.maxWidth >= 1020;

        final Widget leftColumn = Column(
          children: <Widget>[
            _buildConnectionAndStatsRow(visibleCount: visibleCount),
            const SizedBox(height: 6),
            _buildCalibrationAndMarkersGroup(),
          ],
        );

        final Widget rightColumn = Column(
          children: <Widget>[
            _buildControlGroup(
              title: 'Okno czasowe wykresu',
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final Widget sampleWindow = _buildSliderWithInput(
                    label: 'Wyswietlane probki (ostatnie N)',
                    unit: 'probek',
                    value: _windowSampleCount,
                    min: _minWindowSamples.toDouble(),
                    max: _maxWindowSamples.toDouble(),
                    divisions: _maxWindowSamples - _minWindowSamples,
                    controller: _windowSamplesController,
                    onSliderChanged: (double next) {
                      setState(() {
                        _windowSampleCount = next;
                        _windowSamplesController.text = next.round().toString();
                      });
                    },
                    onSubmitted: _applyWindowSamplesFromInput,
                    valueTextBuilder: (double value) => '${value.round()} probek',
                  );

                  final Widget rangeToggle = Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0x221B2558),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF3A457C)),
                    ),
                    child: Row(
                      children: <Widget>[
                        const Expanded(
                          child: Text(
                            'Zakres osi X\nwg Start/Stop',
                            style: TextStyle(color: _cText, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                        Switch.adaptive(
                          value: _useStartStopRange,
                          activeThumbColor: _cAccent,
                          onChanged: (bool enabled) {
                            setState(() {
                              _useStartStopRange = enabled;
                            });
                          },
                        ),
                      ],
                    ),
                  );

                  if (constraints.maxWidth >= 560) {
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(flex: 11, child: sampleWindow),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 4,
                            child: SizedBox(height: double.infinity, child: rangeToggle),
                          ),
                        ],
                      ),
                    );
                  }

                  return Column(
                    children: <Widget>[
                      sampleWindow,
                      const SizedBox(height: 6),
                      rangeToggle,
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            _buildControlGroup(
              title: 'Skalowanie osi',
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final Widget yRangeControl = _buildSliderWithInput(
                    label: 'Zakres osi Y (max)',
                    unit: 'ohm',
                    value: _yAxisMax,
                    min: _minYAxisMax,
                    max: _maxYAxisMax,
                    divisions: 99,
                    controller: _yAxisMaxController,
                    onSliderChanged: (double next) {
                      setState(() {
                        _yAxisMax = next;
                        _yAxisMaxController.text = next.round().toString();
                      });
                    },
                    onSubmitted: _applyYAxisMaxFromInput,
                    valueTextBuilder: (double value) => '${value.round()} ohm',
                    enabled: !_autoScaleY,
                  );

                  final Widget autoScaleToggle = Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: _cPanelAlt,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF313A71)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Expanded(
                              child: Text(
                                'Automatyczna\nskala osi Y',
                                style: TextStyle(
                                  color: _cText,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Switch.adaptive(
                              value: _autoScaleY,
                              activeThumbColor: _cAccent,
                              onChanged: (bool v) {
                                setState(() {
                                  _autoScaleY = v;
                                });
                              },
                            ),
                          ],
                        ),
                        Text(
                          _autoScaleY
                              ? 'Zakres: ${_compactNumber(_autoMinY)} - ${_compactNumber(_autoMaxY)} ohm'
                              : 'Tryb reczny: ustawiasz max osi Y',
                          style: const TextStyle(color: _cMuted, fontSize: 10),
                        ),
                      ],
                    ),
                  );

                  if (constraints.maxWidth >= 560) {
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(flex: 11, child: yRangeControl),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 4,
                            child: SizedBox(height: double.infinity, child: autoScaleToggle),
                          ),
                        ],
                      ),
                    );
                  }

                  return Column(
                    children: <Widget>[
                      yRangeControl,
                      const SizedBox(height: 6),
                      autoScaleToggle,
                    ],
                  );
                },
              ),
            ),
          ],
        );

        if (twoColumns) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(flex: 6, child: leftColumn),
              const SizedBox(width: 10),
              Expanded(flex: 5, child: rightColumn),
            ],
          );
        }

        return Column(
          children: <Widget>[
            leftColumn,
            const SizedBox(height: 6),
            rightColumn,
          ],
        );
      },
    );
  }

  Widget _buildConnectionAndStatsRow({required int visibleCount}) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth >= 700) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(flex: 8, child: _buildConnectionGroup()),
              const SizedBox(width: 6),
              Expanded(flex: 3, child: _buildStatsSection(visibleCount: visibleCount)),
            ],
          );
        }

        return Column(
          children: <Widget>[
            _buildConnectionGroup(),
            const SizedBox(height: 6),
            _buildStatsSection(visibleCount: visibleCount),
          ],
        );
      },
    );
  }

  Widget _buildConnectionGroup() {
    return SizedBox(
      width: double.infinity,
      child: _buildControlGroup(
        title: 'Polaczenie i sesja',
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 190,
              child: DropdownButtonFormField<String>(
                initialValue: _selectedPort,
                dropdownColor: _cPanelAlt,
                style: const TextStyle(color: _cText),
                decoration: InputDecoration(
                  labelText: 'Port COM',
                  labelStyle: const TextStyle(color: _cMuted),
                  enabledBorder: OutlineInputBorder(
                    borderSide: const BorderSide(color: Color(0xFF384173)),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderSide: const BorderSide(color: _cAccent),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  isDense: true,
                ),
                items: _ports
                    .map(
                      (String p) => DropdownMenuItem<String>(
                        value: p,
                        child: Text(p, style: const TextStyle(color: _cText)),
                      ),
                    )
                    .toList(),
                onChanged: (String? value) {
                  setState(() {
                    _selectedPort = value;
                  });
                },
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _refreshPorts,
              icon: const Icon(Icons.refresh),
              label: const Text('Odswiez porty'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF20275A),
                foregroundColor: _cText,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
            FilledButton.icon(
              onPressed: _connected ? null : _connect,
              icon: const Icon(Icons.usb),
              label: const Text('Polacz'),
              style: FilledButton.styleFrom(
                backgroundColor: _cAccent,
                foregroundColor: const Color(0xFF081726),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _connected ? _disconnect : null,
              icon: const Icon(Icons.link_off),
              label: const Text('Rozlacz'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _cText,
                side: const BorderSide(color: Color(0xFF3A457C)),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatsSection({required int visibleCount}) {
    return Row(
      children: <Widget>[
        Expanded(child: _statCard('Ostatnia', _formatOhm(_lastFilteredOhm))),
        const SizedBox(width: 6),
        Expanded(child: _statCard('Probki', '$visibleCount/${_points.length}')),
        const SizedBox(width: 6),
        Expanded(child: _statCard('Bledy', '$_errorCount')),
      ],
    );
  }

  Widget _buildCalibrationAndMarkersGroup() {
    return _buildControlGroup(
      title: '',
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          Widget themedSection({
            required String title,
            required Widget child,
          }) {
            return Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: const Color(0x161D4771),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF34407A)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: const TextStyle(
                      color: _cMuted,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 5),
                  child,
                ],
              ),
            );
          }

          final Widget actionsSection = themedSection(
            title: 'Akcje',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _clearSeries,
                        icon: const Icon(Icons.cleaning_services_outlined),
                        label: const Text('Wyczysc wykres'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _cText,
                          side: const BorderSide(color: Color(0xFF3A457C)),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: (_markers.isNotEmpty || _startMarker != null || _stopMarker != null)
                            ? _clearMarkers
                            : null,
                        icon: const Icon(Icons.bookmarks_outlined),
                        label: const Text('Wyczysc znaczniki'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _cText,
                          side: const BorderSide(color: Color(0xFF3A457C)),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: _calibrateBaseline,
                        icon: const Icon(Icons.track_changes),
                        label: const Text('Kalibruj'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF27306A),
                          foregroundColor: _cText,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          setState(() {
                            _showMarkerPreview = !_showMarkerPreview;
                          });
                        },
                        icon: Icon(_showMarkerPreview ? Icons.visibility_off : Icons.visibility),
                        label: Text(_showMarkerPreview ? 'Ukryj podglad' : 'Pokaz podglad'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _cText,
                          side: const BorderSide(color: Color(0xFF3A457C)),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0x221B2558),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF3A457C)),
                  ),
                  child: Text(
                    _baselineOhm == null
                        ? 'Kalibracja: brak punktu odniesienia'
                        : 'Baseline: ${_formatOhm(_baselineOhm!)}'
                            '${_baselineSetAt == null ? '' : ' @ ${_baselineSetAt!.hour.toString().padLeft(2, '0')}:${_baselineSetAt!.minute.toString().padLeft(2, '0')}:${_baselineSetAt!.second.toString().padLeft(2, '0')}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _cMuted, fontSize: 11),
                  ),
                ),
              ],
            ),
          );

          final Widget markersSection = themedSection(
            title: 'Znaczniki',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    SizedBox(
                      width: 158,
                      child: FilledButton.icon(
                        onPressed: _setStartMarker,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Start'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF1F8E56),
                          foregroundColor: _cText,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _buildMarkerStatusRow(
                        markerLabel: 'Start',
                        markerColor: const Color(0xFF2A9E64),
                        markerBg: const Color(0x1D1F8E56),
                        info: _startMarker == null
                            ? 'brak'
                            : 'probka ${_startMarker!.sampleIndex}, t=${_startMarker!.x.toStringAsFixed(1)} s',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: <Widget>[
                    SizedBox(
                      width: 158,
                      child: FilledButton.tonalIcon(
                        onPressed: _addMarker,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        label: const Text('Dodaj znacznik'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF2F2A73),
                          foregroundColor: _cText,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _buildMarkerStatusRow(
                        markerLabel: 'Zwykly',
                        markerColor: const Color(0xFFFFB347),
                        markerBg: const Color(0x221B2558),
                        info: _markers.isEmpty
                            ? 'brak'
                            : '${_markers.length} szt., ostatnia probka ${_markers.last.sampleIndex}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: <Widget>[
                    SizedBox(
                      width: 158,
                      child: FilledButton.icon(
                        onPressed: _setStopMarker,
                        icon: const Icon(Icons.stop_rounded),
                        label: const Text('Stop'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFB33D4A),
                          foregroundColor: _cText,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _buildMarkerStatusRow(
                        markerLabel: 'Stop',
                        markerColor: const Color(0xFFE26471),
                        markerBg: const Color(0x1DB33D4A),
                        info: _stopMarker == null
                            ? 'brak'
                            : 'probka ${_stopMarker!.sampleIndex}, t=${_stopMarker!.x.toStringAsFixed(1)} s',
                      ),
                    ),
                  ],
                ),
                if (_useStartStopRange && (_startMarker == null || _stopMarker == null))
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Text(
                      'Aby uzyc zakresu, ustaw oba znaczniki: Start i Stop.',
                      style: TextStyle(color: Color(0xFFE2A58B), fontSize: 10),
                    ),
                  ),
              ],
            ),
          );

          if (constraints.maxWidth < 720) {
            return Column(
              children: <Widget>[
                actionsSection,
                const SizedBox(height: 4),
                markersSection,
              ],
            );
          }

          const double gap = 6;
          final double leftWidth = constraints.maxWidth * 0.35;
          final double rightWidth = constraints.maxWidth - leftWidth - gap;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(width: leftWidth, child: actionsSection),
              const SizedBox(width: gap),
              SizedBox(width: rightWidth, child: markersSection),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMarkerStatusRow({
    required String markerLabel,
    required Color markerColor,
    required Color markerBg,
    required String info,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: markerBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF3A457C)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: markerColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 56,
            child: Text(
              markerLabel,
              style: const TextStyle(color: _cText, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
          Expanded(
            child: Text(
              info,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _cMuted, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlGroup({required String title, required Widget child}) {
    final bool hasTitle = title.trim().isNotEmpty;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(7),
      decoration: BoxDecoration(
        color: const Color(0x161D4771),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF2F376C)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (hasTitle)
            Text(
              title,
              style: const TextStyle(
                color: _cMuted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          if (hasTitle) const SizedBox(height: 5),
          child,
        ],
      ),
    );
  }

  Widget _buildSliderWithInput({
    required String label,
    required String unit,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required TextEditingController controller,
    required ValueChanged<double> onSliderChanged,
    required ValueChanged<String> onSubmitted,
    required String Function(double value) valueTextBuilder,
    bool enabled = true,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: _cPanelAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF313A71)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$label: ${valueTextBuilder(value)}',
            style: const TextStyle(
              color: _cText,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Expanded(
                child: Slider(
                  value: value.clamp(min, max),
                  min: min,
                  max: max,
                  divisions: divisions,
                  onChanged: enabled ? onSliderChanged : null,
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 95,
                child: TextField(
                  enabled: enabled,
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: unit,
                    labelStyle: const TextStyle(color: _cMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: Color(0xFF424C86)),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: const BorderSide(color: _cAccent),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  style: const TextStyle(color: _cText),
                  onSubmitted: onSubmitted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statCard(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: _cPanel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF2B3368)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: const TextStyle(
              color: _cMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _cText,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChart({
    required List<FlSpot> points,
    List<_SampleMarker> markers = const <_SampleMarker>[],
    required double minX,
    required double maxX,
    required double minY,
    required double maxY,
    required String axisLabel,
    String? emptyHint,
    ValueChanged<FlSpot?>? onTouchedSpot,
  }) {
    final double effectiveMaxY = maxY <= minY ? minY + 1 : maxY;
    final List<LineChartBarData> series = points.isEmpty
        ? <LineChartBarData>[]
        : <LineChartBarData>[
            LineChartBarData(
              spots: points,
              isCurved: false,
              color: const Color(0xFF2E8B6B),
              barWidth: 2.4,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[Color(0x442E8B6B), Color(0x072E8B6B)],
                ),
              ),
            ),
            ...markers.map(
              (_SampleMarker marker) {
                final Color markerColor = _markerColor(marker.type);
                final String markerValueLabel =
                    'Czas: ${marker.x.toStringAsFixed(1)} s\n$axisLabel: ${marker.y.round()}';
                return LineChartBarData(
                  spots: <FlSpot>[FlSpot(marker.x, marker.y)],
                  isCurved: false,
                  color: markerColor,
                  barWidth: 0,
                  dotData: FlDotData(
                    show: true,
                    getDotPainter: (_, __, ___, ____) => _MarkerDotPainter(
                      radius: marker.type == _MarkerType.regular ? 4 : 4.7,
                      dotColor: markerColor,
                      stroke: const Color(0xFF1A1D36),
                      label: markerValueLabel,
                      showLabel: _showMarkerPreview,
                      textColor: _cText,
                      placeLabelLeft: marker.type == _MarkerType.stop,
                    ),
                  ),
                  belowBarData: BarAreaData(show: false),
                );
              },
            ),
          ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _cPanel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF2C3468)),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x300A0E27),
            blurRadius: 26,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        children: <Widget>[
          LineChart(
            LineChartData(
              minX: minX,
              maxX: maxX <= minX ? minX + 1 : maxX,
              minY: minY,
              maxY: effectiveMaxY,
              clipData: FlClipData.all(),
              lineTouchData: LineTouchData(
                enabled: true,
                touchTooltipData: LineTouchTooltipData(
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  tooltipRoundedRadius: 8,
                  tooltipPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  getTooltipItems: (List<LineBarSpot> touchedSpots) {
                    if (touchedSpots.isEmpty) {
                      return <LineTooltipItem?>[];
                    }

                    // fl_chart requires the tooltip items list to match touchedSpots size.
                    // Show only one tooltip (prefer main series), return null for others.
                    final int mainSeriesIndex = touchedSpots.indexWhere((LineBarSpot s) => s.barIndex == 0);
                    final int shownIndex = mainSeriesIndex >= 0 ? mainSeriesIndex : 0;

                    return List<LineTooltipItem?>.generate(touchedSpots.length, (int i) {
                      if (i != shownIndex) {
                        return null;
                      }
                      final LineBarSpot spot = touchedSpots[i];
                      return LineTooltipItem(
                        'Czas: ${spot.x.toStringAsFixed(1)} s\n$axisLabel: ${spot.y.round()}',
                        const TextStyle(
                          color: _cText,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      );
                    });
                  },
                ),
                touchCallback: (FlTouchEvent event, LineTouchResponse? touchResponse) {
                  if (onTouchedSpot == null) {
                    return;
                  }
                  final LineBarSpot? spot = touchResponse?.lineBarSpots?.isNotEmpty == true
                      ? touchResponse!.lineBarSpots!.first
                      : null;
                  onTouchedSpot(spot);
                },
              ),
              extraLinesData: ExtraLinesData(
                verticalLines: markers
                    .map(
                      (_SampleMarker marker) => VerticalLine(
                        x: marker.x,
                        color: _markerLineColor(marker.type),
                        strokeWidth: marker.type == _MarkerType.regular ? 1 : 1.6,
                        dashArray: marker.type == _MarkerType.regular ? <int>[6, 4] : <int>[4, 3],
                        label: VerticalLineLabel(
                          show: true,
                          alignment: Alignment.bottomRight,
                          padding: const EdgeInsets.only(top: 6, left: 8),
                          style: TextStyle(
                            color: _markerColor(marker.type),
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                          labelResolver: (VerticalLine line) => _markerLabel(marker),
                        ),
                      ),
                    )
                    .toList(),
              ),
              gridData: FlGridData(
                show: true,
                horizontalInterval: (effectiveMaxY - minY) <= 0 ? 1 : (effectiveMaxY - minY) / 5,
                getDrawingHorizontalLine: (_) {
                  return const FlLine(color: Color(0xFF2B335F), strokeWidth: 1);
                },
                getDrawingVerticalLine: (_) {
                  return const FlLine(color: Color(0xFF232A55), strokeWidth: 1);
                },
              ),
              titlesData: FlTitlesData(
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: AxisTitles(
                  axisNameSize: 26,
                  axisNameWidget: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      axisLabel,
                      style: const TextStyle(
                        color: _cText,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 86,
                    interval: (effectiveMaxY - minY) <= 0 ? 1 : (effectiveMaxY - minY) / 5,
                    getTitlesWidget: (double value, TitleMeta meta) {
                      return SideTitleWidget(
                        axisSide: meta.axisSide,
                        space: 4,
                        child: SizedBox(
                          width: 58,
                          child: Text(
                            _compactNumber(value),
                            softWrap: false,
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            textAlign: TextAlign.right,
                            style: const TextStyle(fontSize: 11, color: _cMuted),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                bottomTitles: AxisTitles(
                  axisNameSize: 20,
                  axisNameWidget: const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Text(
                      'Czas [s]',
                      style: TextStyle(
                        color: _cMuted,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 16,
                    interval: (maxX - minX) <= 0 ? 1 : (maxX - minX) / 6,
                    getTitlesWidget: (double value, TitleMeta meta) {
                      return SideTitleWidget(
                        axisSide: meta.axisSide,
                        space: 0,
                        child: Text(
                          value.toStringAsFixed(1),
                          softWrap: false,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 10, color: _cMuted),
                        ),
                      );
                    },
                  ),
                ),
              ),
              borderData: FlBorderData(
                show: true,
                border: Border.all(color: const Color(0xFF2F376C)),
              ),
              lineBarsData: series,
            ),
          ),
          if (points.isEmpty && emptyHint != null)
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xA0121633),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF2F376C)),
                ),
                child: Text(
                  emptyHint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _cMuted, fontSize: 12),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _formatOhm(double value) {
    if (value <= 0) {
      return '-';
    }
    return '${value.round()} ohm';
  }

  String _compactNumber(double value) {
    return value.round().toString();
  }
}
