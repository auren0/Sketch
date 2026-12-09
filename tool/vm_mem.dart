// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'Usage: dart run tool/vm_mem.dart ws://127.0.0.1:PORT/TOKEN=/ws',
    );
    exit(2);
  }

  final socket = await WebSocket.connect(args.first);
  final pending = <int, Completer<Map<String, dynamic>>>{};
  var nextId = 1;

  socket.listen((data) {
    final message = jsonDecode(data as String) as Map<String, dynamic>;
    final id = message['id'];
    if (id is int) {
      pending.remove(id)?.complete(message);
    }
  });

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? params,
  ]) {
    final id = nextId++;
    final completer = Completer<Map<String, dynamic>>();
    pending[id] = completer;
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': ?params,
      }),
    );
    return completer.future;
  }

  final vm = await call('getVM');
  final vmResult = vm['result'] as Map<String, dynamic>;
  final isolates = (vmResult['isolates'] as List).cast<Map<String, dynamic>>();
  for (final isolate in isolates) {
    final isolateId = isolate['id'] as String;
    final memory = await call('getMemoryUsage', {'isolateId': isolateId});
    final result = memory['result'] as Map<String, dynamic>;
    print(
      'VM_MEMORY isolate=$isolateId name=${isolate['name']} '
      'heapUsage=${_mb(result['heapUsage'])}MB '
      'heapCapacity=${_mb(result['heapCapacity'])}MB '
      'externalUsage=${_mb(result['externalUsage'])}MB',
    );
  }

  await socket.close();
}

String _mb(Object? value) {
  final bytes = value is num ? value.toDouble() : 0;
  return (bytes / (1024 * 1024)).toStringAsFixed(1);
}
