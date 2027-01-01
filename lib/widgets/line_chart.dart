import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class Point {
  final double x;
  final double y;

  const Point(this.x, this.y);
}

/// 实时滚动曲线图。
///
/// 行为约定：
/// - 横向：固定时间窗口，曲线每秒匀速左移一格，新采样从右缘进入，旧点滑出左缘后被丢弃。
///   滚动相位基于单调时钟计算，不做逐帧累加，长时间运行不会漂移。
/// - 纵向：采样点使用原始值；最新点进入时在上一采样值与新值之间做无过冲的平滑过渡；
///   Y 轴上限带迟滞并做缓动缩放，避免整条曲线突然上下跳动或震荡。
/// - 曲线路径使用 Fritsch–Carlson 单调三次 Hermite 插值，不会产生超出采样值范围的过冲峰值。
/// - 刷新由内部 Ticker 驱动，只触发 CustomPainter 重绘，不重建外层 Widget。
class LineChart extends StatefulWidget {
  final List<Point> points;
  final Color color;
  final bool gradient;

  /// 保留参数以兼容旧调用；内部改由 [sampleInterval] 驱动连续滚动。
  final Duration duration;

  /// 相邻采样点的时间间隔（默认 1 秒一个采样）。
  final Duration sampleInterval;

  /// 固定窗口内显示的最大采样点数。
  final int windowSize;

  const LineChart({
    super.key,
    this.gradient = false,
    required this.points,
    required this.color,
    this.duration = Duration.zero,
    this.sampleInterval = const Duration(milliseconds: 1000),
    this.windowSize = 32,
  });

  @override
  State<LineChart> createState() => _LineChartState();
}

class _LineChartState extends State<LineChart>
    with SingleTickerProviderStateMixin {
  late final int _capacity;
  late final double _periodMs;
  late final _ChartData _data;
  late final _LineChartPainter _painter;
  late final Ticker _ticker;
  final _RepaintNotifier _repaint = _RepaintNotifier();
  final Stopwatch _clock = Stopwatch()..start();

  int _lastSampleClockMs = 0;
  int _lastTickUs = 0;
  int _lastListLength = -1;
  double _targetMax = 1;

  @override
  void initState() {
    super.initState();
    _capacity = math.max(widget.windowSize, 2);
    _periodMs = math.max(
      widget.sampleInterval.inMilliseconds.toDouble(),
      100,
    );
    _data = _ChartData(_capacity)
      ..color = widget.color
      ..gradient = widget.gradient;
    _painter = _LineChartPainter(_data, _repaint);
    _ingest(widget.points, initial: true);
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didUpdateWidget(LineChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    var colorChanged = false;
    if (_data.color != widget.color) {
      _data.color = widget.color;
      colorChanged = true;
    }
    if (_data.gradient != widget.gradient) {
      _data.gradient = widget.gradient;
      colorChanged = true;
    }
    if (!identical(widget.points, oldWidget.points)) {
      _ingest(widget.points);
    } else if (colorChanged) {
      _repaint.ping();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    _clock.stop();
    super.dispose();
  }

  double get _nowMs => _clock.elapsedMilliseconds.toDouble();

  double get _currentPhase =>
      ((_nowMs - _lastSampleClockMs) / _periodMs).clamp(0.0, 1.0);

  double _ease(double p) => p * p * (3 - 2 * p);

  void _ingest(List<Point> points, {bool initial = false}) {
    final n = points.length;
    final clean = Float64List(n);
    for (var i = 0; i < n; i++) {
      final v = points[i].y;
      clean[i] = (v.isFinite && v > 0) ? v : 0.0;
    }

    if (initial || _lastListLength < 0 || n < _lastListLength) {
      _resetFrom(clean);
    } else if (n > _lastListLength) {
      final add = n - _lastListLength;
      final base = n - add;
      for (var k = 0; k < add; k++) {
        _pushSample(clean[base + k]);
      }
    } else if (n == _lastListLength && n > 0) {
      // 列表长度不变（窗口已满）：按时间间隔判断是否到达新采样，
      // 即使连续多个采样值完全相同也正常推进滚动。
      final elapsed = _nowMs - _lastSampleClockMs;
      if (elapsed > _periodMs * 0.8) {
        _pushSample(clean[n - 1]);
      }
    }

    _lastListLength = n;
  }

  void _resetFrom(Float64List values) {
    _data.clear();
    final n = values.length;
    final start = math.max(0, n - _capacity);
    for (var i = start; i < n; i++) {
      _data.push(values[i]);
    }
    final last = n > 0 ? values[n - 1] : 0.0;
    _data
      ..phase = 0
      ..newestFrom = last
      ..newestTarget = last;
    _lastSampleClockMs = _nowMs.round();
    _recomputeMax();
    _data.scaleMax = _targetMax;
    _lastTickUs = 0;
    _repaint.ping();
  }

  void _pushSample(double value) {
    // 让仍在过渡中的旧最新点停在当前显示值上，避免新采样到达时跳变。
    final currentPhase = _currentPhase;
    if (_data.count > 0) {
      final displayed =
          _data.newestFrom +
          (_data.newestTarget - _data.newestFrom) * _ease(currentPhase);
      _data.values[_data.count - 1] = displayed;
    }
    _data.newestFrom = _data.count > 0
        ? _data.values[_data.count - 1]
        : value;
    _data.newestTarget = value;
    _data.push(value);
    _data.phase = 0;
    _lastSampleClockMs = _nowMs.round();
    _recomputeMax();
    _lastTickUs = 0;
    _repaint.ping();
  }

  void _recomputeMax() {
    var m = 0.0;
    for (var i = 0; i < _data.count; i++) {
      final v = _data.values[i];
      if (v > m) m = v;
    }
    if (m <= 0) {
      // 全零：收缩回基线，曲线贴底保持水平。
      _targetMax = 1;
    } else if (m > _targetMax) {
      // 新峰值：立即抬高上限并留出余量，避免被裁切。
      _targetMax = m * 1.15;
    } else if (m < _targetMax * 0.55) {
      // 明显回落才缩小上限（迟滞），避免小幅波动导致反复缩放。
      _targetMax = math.max(m * 1.25, 1);
    }
  }

  void _onTick(Duration _) {
    final phase = _currentPhase;
    _data.phase = phase;

    final nowUs = _clock.elapsedMicroseconds;
    if (_lastTickUs == 0) {
      _lastTickUs = nowUs;
    }
    var dt = (nowUs - _lastTickUs) / 1e6;
    _lastTickUs = nowUs;
    if (!dt.isFinite || dt <= 0) dt = 0;
    if (dt > 0.1) dt = 0.1;

    final diff = _targetMax - _data.scaleMax;
    if (diff != 0) {
      final k = 1 - math.exp(-dt * 8.0);
      var next = _data.scaleMax + diff * k;
      if ((_targetMax - next).abs() < _targetMax * 0.002) {
        next = _targetMax;
      }
      _data.scaleMax = next;
    }

    _repaint.ping();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _painter,
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _RepaintNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _ChartData {
  _ChartData(this.capacity) : values = Float64List(capacity);

  final int capacity;
  final Float64List values;
  int count = 0;

  double phase = 0;
  double scaleMax = 1;
  double newestFrom = 0;
  double newestTarget = 0;
  Color color = Colors.black;
  bool gradient = false;

  void push(double v) {
    if (count < capacity) {
      values[count++] = v;
    } else {
      for (var i = 1; i < capacity; i++) {
        values[i - 1] = values[i];
      }
      values[capacity - 1] = v;
    }
  }

  void clear() {
    count = 0;
  }
}

class _LineChartPainter extends CustomPainter {
  _LineChartPainter(this.data, Listenable repaint) : super(repaint: repaint);

  final _ChartData data;

  late final Float64List _xs = Float64List(data.capacity);
  late final Float64List _ys = Float64List(data.capacity);
  late final Float64List _secants = Float64List(data.capacity);
  late final Float64List _tangents = Float64List(data.capacity);

  final Path _linePath = Path();
  final Path _fillPath = Path();

  final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.0
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  final Paint _fillPaint = Paint()..style = PaintingStyle.fill;

  Shader? _shader;
  Size? _shaderSize;
  Color? _shaderColor;
  Rect? _clipRect;
  Size? _clipSize;

  @override
  void paint(Canvas canvas, Size size) {
    final n = data.count;
    if (n <= 0 || size.width <= 0 || size.height <= 0) return;

    final w = size.width;
    final h = size.height;
    final dx = w / (data.capacity - 1);
    final phase = data.phase.clamp(0.0, 1.0);
    final scale = data.scaleMax > 1e-6 ? data.scaleMax : 1.0;
    const topPad = 2.0;
    final usableH = h - topPad;

    final ease = phase * phase * (3 - 2 * phase);
    for (var i = 0; i < n; i++) {
      var v = data.values[i];
      if (i == n - 1) {
        v = data.newestFrom + (data.newestTarget - data.newestFrom) * ease;
      }
      var t = v / scale;
      if (!t.isFinite || t < 0) t = 0;
      if (t > 1) t = 1;
      _xs[i] = w - (n - 1 - i) * dx - phase * dx;
      _ys[i] = h - t * usableH;
    }

    _linePath.reset();
    _fillPath.reset();

    if (n == 1) {
      final x = _xs[0].clamp(0.0, w);
      _linePath.moveTo(math.max(0.0, x - dx * 0.5), _ys[0]);
      _linePath.lineTo(x, _ys[0]);
    } else {
      final segs = n - 1;
      for (var i = 0; i < segs; i++) {
        final d = (_ys[i + 1] - _ys[i]) / dx;
        _secants[i] = d.isFinite ? d : 0;
      }
      _tangents[0] = _secants[0];
      _tangents[n - 1] = _secants[segs - 1];
      for (var i = 1; i < segs; i++) {
        _tangents[i] = (_secants[i - 1] + _secants[i]) * 0.5;
      }
      // Fritsch–Carlson 单调限制，避免三次曲线过冲。
      for (var i = 0; i < segs; i++) {
        final d = _secants[i];
        final m0 = _tangents[i];
        final m1 = _tangents[i + 1];
        if (d.abs() < 1e-12) {
          _tangents[i] = 0;
          _tangents[i + 1] = 0;
        } else {
          final a = m0 / d;
          final b = m1 / d;
          final s = a * a + b * b;
          if (s > 9) {
            final tau = 3 / math.sqrt(s);
            _tangents[i] = tau * a * d;
            _tangents[i + 1] = tau * b * d;
          }
        }
      }

      final third = dx / 3;
      _linePath.moveTo(_xs[0], _ys[0]);
      final wantFill = data.gradient;
      if (wantFill) {
        _fillPath.moveTo(_xs[0], h);
        _fillPath.lineTo(_xs[0], _ys[0]);
      }
      for (var i = 0; i < segs; i++) {
        final c1x = _xs[i] + third;
        final c1y = _ys[i] + _tangents[i] * third;
        final c2x = _xs[i + 1] - third;
        final c2y = _ys[i + 1] - _tangents[i + 1] * third;
        _linePath.cubicTo(c1x, c1y, c2x, c2y, _xs[i + 1], _ys[i + 1]);
        if (wantFill) {
          _fillPath.cubicTo(c1x, c1y, c2x, c2y, _xs[i + 1], _ys[i + 1]);
        }
      }
      if (wantFill) {
        _fillPath.lineTo(_xs[n - 1], h);
        _fillPath.close();
      }
    }

    _strokePaint.color = data.color;
    final rect = _rectFor(size);

    canvas.save();
    canvas.clipRect(rect);
    if (data.gradient && n > 1) {
      _fillPaint.shader = _shaderFor(size);
      canvas.drawPath(_fillPath, _fillPaint);
    }
    canvas.drawPath(_linePath, _strokePaint);
    canvas.restore();
  }

  Rect _rectFor(Size size) {
    if (_clipRect == null || _clipSize != size) {
      _clipRect = Rect.fromLTWH(0, 0, size.width, size.height);
      _clipSize = size;
    }
    return _clipRect!;
  }

  Shader _shaderFor(Size size) {
    if (_shader == null || _shaderSize != size || _shaderColor != data.color) {
      final gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          data.color.withValues(alpha: 0.28),
          data.color.withValues(alpha: 0.0),
        ],
      );
      _shader = gradient.createShader(
        Rect.fromLTWH(0, 0, size.width, size.height),
      );
      _shaderSize = size;
      _shaderColor = data.color;
    }
    return _shader!;
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) {
    return oldDelegate.data != data;
  }
}
