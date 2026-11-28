import 'dart:isolate';

import 'package:dartssh2/dartssh2.dart';

import '../../domain/models/host.dart';

typedef KeyPassphraseHandler = Future<({String passphrase, bool save})?>
    Function(SshKeyProfile key);

/// Builds the client identities for [host] from the vault [keys] synchronously.
///
/// Returns null when the host does not reference a usable private key, so the
/// caller can fall back to password authentication.
List<SSHKeyPair>? buildHostIdentities(
    HostProfile host, List<SshKeyProfile> keys) {
  final identity = keys.cast<SshKeyProfile?>().firstWhere(
        (value) => value?.id == host.identityFileId,
        orElse: () => null,
      );
  if (identity == null || identity.privateKey.isEmpty) return null;
  return SSHKeyPair.fromPem(
      identity.privateKey, normalizedPassphrase(identity));
}

/// Builds client identities in a background isolate (#41) and prompts for a
/// passphrase if the key is encrypted without a saved passphrase.
Future<List<SSHKeyPair>?> buildHostIdentitiesAsync(
  HostProfile host,
  List<SshKeyProfile> keys, {
  KeyPassphraseHandler? onPassphraseRequest,
  Future<void> Function(String keyId, String passphrase)? onSavePassphrase,
}) async {
  final identity = keys.cast<SshKeyProfile?>().firstWhere(
        (value) => value?.id == host.identityFileId,
        orElse: () => null,
      );
  if (identity == null || identity.privateKey.isEmpty) return null;

  var passphrase = normalizedPassphrase(identity);
  if (passphrase == null &&
      SSHKeyPair.isEncryptedPem(identity.privateKey) &&
      onPassphraseRequest != null) {
    final promptResult = await onPassphraseRequest(identity);
    if (promptResult == null) {
      throw StateError('已取消输入私钥口令');
    }
    passphrase = promptResult.passphrase;
    if (promptResult.save && passphrase.isNotEmpty) {
      await onSavePassphrase?.call(identity.id, passphrase);
    }
  }

  final pem = identity.privateKey;
  final usedPassphrase = passphrase;
  return Isolate.run(() => SSHKeyPair.fromPem(pem, usedPassphrase));
}

/// Returns the key passphrase, or null when the key is not protected.
///
/// dartssh2 rejects any passphrase argument for an unencrypted key, so an empty
/// or whitespace-only stored value has to become null instead of `''`. The key
/// picker stores `''` when the user leaves the optional passphrase field empty,
/// and that value is also already persisted in existing vaults.
///
/// Whitespace-only values are treated as empty. A passphrase made only of
/// spaces cannot be entered reliably on a mobile keyboard, while a passphrase
/// that merely starts or ends with whitespace is preserved untouched.
String? normalizedPassphrase(SshKeyProfile key) {
  final passphrase = key.passphrase;
  if (passphrase == null) return null;
  return passphrase.trim().isEmpty ? null : passphrase;
}

/// Guesses the key type label from a PEM/OpenSSH private key body.
///
/// Returns null when the format is not recognised, so the caller can fall back
/// to a generic label. This is only used for display.
String? detectPrivateKeyType(String privateKey) {
  if (privateKey.contains('BEGIN OPENSSH PRIVATE KEY')) return 'OpenSSH';
  if (privateKey.contains('BEGIN RSA PRIVATE KEY')) return 'RSA';
  if (privateKey.contains('BEGIN EC PRIVATE KEY')) return 'ECDSA';
  if (privateKey.contains('BEGIN DSA PRIVATE KEY')) return 'DSA';
  if (privateKey.contains('BEGIN PRIVATE KEY')) return 'PKCS#8';
  return null;
}
