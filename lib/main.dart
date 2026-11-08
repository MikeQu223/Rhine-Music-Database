import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
