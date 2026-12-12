import 'native_model.dart' if (dart.library.html) 'web_model.dart';
import 'package:hostcore_app/generated_bridge.dart'
    if (dart.library.html) 'package:hostcore_app/web/bridge.dart';

final platformFFI = PlatformFFI.instance;
final localeName = PlatformFFI.localeName;

HostcoreImpl get bind => platformFFI.ffiBind;

String ffiGetByName(String name, [String arg = '']) {
  return PlatformFFI.getByName(name, arg);
}

void ffiSetByName(String name, [String value = '']) {
  PlatformFFI.setByName(name, value);
}
