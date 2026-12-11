import 'package:onexray/core/ffi/windows/core_process.dart';

class FakeWindowsCoreProcess extends WindowsCoreProcess {
  String created = 'first';
  Set<int> pids = {};
  Object? error;

  @override
  Future<String?> sessionId(int pid) async => '$pid:$created';

  @override
  Future<Set<int>> findPids() async {
    if (error != null) throw error!;
    return {...pids};
  }
}
