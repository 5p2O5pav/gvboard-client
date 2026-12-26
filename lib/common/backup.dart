import 'package:gvboard/common/constant.dart';
import 'package:path/path.dart';

/// Archive entry paths for legacy configuration migration.
abstract final class BackupEntries {
  static String profile(Object id) => '$profilesDirectoryName/$id.yaml';

  static String script(Object id) => 'scripts/$id.js';

  static String resolve(String root, String entry) {
    return joinAll([root, ...posix.split(entry)]);
  }
}
