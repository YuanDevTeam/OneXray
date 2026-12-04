import 'dart:async';
import 'dart:collection';

typedef GeoDataDownloadProgress = void Function(int received, int? total);

/// Update progress keyed by source ID; the default pair uses
/// [GeoDataUpdateProgress.defaultsId]. Native indexing reports no fraction.
sealed class GeoDataUpdateProgress {
  const GeoDataUpdateProgress();

  static const defaultsId = -1;

  bool get active => true;
}

final class GeoDataUpdateWaiting extends GeoDataUpdateProgress {
  const GeoDataUpdateWaiting();

  @override
  bool get active => false;
}

final class GeoDataUpdateDownloading extends GeoDataUpdateProgress {
  const GeoDataUpdateDownloading({
    required this.fileName,
    required this.receivedBytes,
    this.totalBytes,
    this.bytesPerSecond,
  });

  final String fileName;
  final int receivedBytes;
  final int? totalBytes;
  final double? bytesPerSecond;
}

final class GeoDataUpdateVerifying extends GeoDataUpdateProgress {
  const GeoDataUpdateVerifying({required this.fileName});

  final String fileName;
}

final class GeoDataUpdatePublishing extends GeoDataUpdateProgress {
  const GeoDataUpdatePublishing();
}

/// Limits download reports to [interval], except for the final sample and a
/// newly known size, and measures speed over [window]. Speed is hidden after
/// [idle] without new bytes; [onIdle] then asks for a report of that change.
final class GeoDataTransferMeter {
  GeoDataTransferMeter({
    this.interval = const Duration(milliseconds: 250),
    this.window = const Duration(seconds: 2),
    this.idle = const Duration(seconds: 3),
    this.onIdle,
  });

  final Duration interval;
  final Duration window;
  final Duration idle;
  final void Function()? onIdle;
  final _samples = Queue<({Duration at, int bytes})>();
  Duration? _reportedAt;
  int? _reportedBytes;
  int? _reportedTotal;
  Timer? _idleTimer;
  bool _idle = false;

  /// Records a sample and returns whether it should be reported now.
  bool add(Duration at, int bytes, {int? total}) {
    if (_samples.isEmpty || bytes > _samples.last.bytes) _restartIdleTimer();
    _samples.addLast((at: at, bytes: bytes));
    while (_samples.length > 2 && _samples.elementAt(1).at <= at - window) {
      _samples.removeFirst();
    }
    final due =
        _reportedAt == null ||
        at - _reportedAt! >= interval ||
        bytes == total ||
        total != _reportedTotal;
    if (due) {
      _markReported();
      _reportedTotal = total;
    }
    return due;
  }

  /// Whether the latest sample was throttled and still needs a final report.
  bool flush() {
    if (_samples.isEmpty || _samples.last.bytes == _reportedBytes) {
      return false;
    }
    _markReported();
    return true;
  }

  double? get bytesPerSecond {
    if (_idle || _samples.length < 2) return null;
    final span = _samples.last.at - _samples.first.at;
    if (span < const Duration(milliseconds: 500)) return null;
    return (_samples.last.bytes - _samples.first.bytes) *
        Duration.microsecondsPerSecond /
        span.inMicroseconds;
  }

  void close() => _idleTimer?.cancel();

  void _restartIdleTimer() {
    _idle = false;
    _idleTimer?.cancel();
    _idleTimer = Timer(idle, () {
      final shown = bytesPerSecond != null;
      _idle = true;
      if (!shown) return;
      _markReported();
      onIdle?.call();
    });
  }

  void _markReported() {
    _reportedAt = _samples.last.at;
    _reportedBytes = _samples.last.bytes;
  }
}
