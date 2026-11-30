// Host-side driver for `flutter drive`, needed to run integration tests in
// profile mode on a real device (true frame timings). See
// integration_test/glass_perf_test.dart for the command.
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
