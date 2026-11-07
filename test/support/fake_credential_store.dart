import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/provider.dart';

class FakeCredentialStore implements CredentialStore {
  CredentialRecord? record;
  int writes = 0;
  int deletes = 0;

  @override
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'}) async {
    final value = record;
    if (value == null || value.provider != provider || value.edition != edition) {
      return null;
    }
    return value;
  }

  @override
  Future<void> write(CredentialRecord value) async {
    record = value;
    writes++;
  }

  @override
  Future<void> delete(MusicProvider provider, {String edition = 'standard'}) async {
    record = null;
    deletes++;
  }

  @override
  Future<void> clear() async {
    record = null;
  }
}
