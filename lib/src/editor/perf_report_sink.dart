/// Saves the stress-test report and describes the platform it ran on.
library;

export 'perf_report_sink_io.dart'
    if (dart.library.js_interop) 'perf_report_sink_web.dart';
