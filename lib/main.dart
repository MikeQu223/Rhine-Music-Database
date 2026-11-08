import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app/app.dart';
import 'legal/rhine_licenses.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 全局许可登记必须先于 runApp，但许可页自身也会防御性补登记。
  registerRhineLicenses();
  try {
    final AppComposition composition = await createProductionComposition(
      log: (String message) => debugPrint('app.production ' + message),
    );
    runApp(RhineApp(composition: composition, ownsComposition: true));
  } catch (error, stack) {
    debugPrint('app.assemble-failed: ' + error.toString() + '\n' + stack.toString());
    runApp(RhineApp(assemblyError: error));
  }
}
