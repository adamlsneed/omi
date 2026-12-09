import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/connectivity_service.dart';

void main() {
  late StreamController<List<ConnectivityResult>> interfaces;
  late StreamController<void> internet;
  late ConnectivityService service;
  late List<Completer<bool>> probes;
  late Future<List<ConnectivityResult>> Function() read;
  late List<bool> changes;

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() {
    interfaces = StreamController.broadcast(sync: true);
    internet = StreamController.broadcast(sync: true);
    probes = [];
    changes = [];
    read = () async => [ConnectivityResult.wifi];
    service = ConnectivityService.forTesting(
      readInterfaces: () => read(),
      interfaceChanges: interfaces.stream,
      refreshTicks: internet.stream,
      eventDriven: false,
      probeInternet: () {
        final probe = Completer<bool>();
        probes.add(probe);
        return probe.future;
      },
    );
    service.onConnectionChange.listen(changes.add);
  });

  tearDown(() async {
    service.dispose();
    for (final probe in probes) {
      if (!probe.isCompleted) probe.complete(false);
    }
    await settle();
    await interfaces.close();
    await internet.close();
  });

  test('initialization does not wait for an internet round trip', () async {
    var initialized = false;
    final startup = service.init().then((_) => initialized = true);
    await settle();
    expect(probes, hasLength(1));
    expect(initialized, isTrue, reason: 'reachability must not hold the first frame');
    probes.single.complete(false);
    await startup;
    await settle();
    expect(service.isConnected, isFalse, reason: 'the asynchronous result still publishes');
  });
}
