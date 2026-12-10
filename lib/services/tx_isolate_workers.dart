import 'dart:isolate';
import 'dart:typed_data';

import '../crypto/quickpay_crypto.dart';
import '../models/quickpay_tx.dart';
import '../screens/wallet_views.dart';

/// Top-level isolate workers taking only plain sendable primitives/Uint8List so
/// Dart never captures widget state (`this` / `_Timer` / `Future`) across
/// `SendPort.send()`.

(String, Uint8List?) _syncSignStandardTx(
  String from,
  String to,
  String amount,
  String fee,
  int nonce,
  String script,
  String pubkey,
  Uint8List privBytes,
  bool isPq,
  int? pqLeaf,
  Uint8List? cachedTree,
) {
  final tree = isPq ? (cachedTree ?? QuickPayCrypto.buildPqMerkleTreeFlat(privBytes)) : null;
  final workerTx = P2PTxQKH(
    from: from,
    to: to,
    amount: amount,
    fee: fee,
    nonce: nonce,
    script: script,
    pubkey: pubkey,
  );
  workerTx.sign(privBytes, senderLeafIdx: pqLeaf, cachedTreeFlat: tree);
  return (workerTx.sig, cachedTree == null ? tree : null);
}

Future<(String sig, Uint8List? builtTree)> signStandardTxInIsolate({
  required String from,
  required String to,
  required String amount,
  required String fee,
  required int nonce,
  required String script,
  required String pubkey,
  required Uint8List privBytes,
  required bool isPq,
  int? pqLeaf,
  Uint8List? cachedTree,
}) {
  return Isolate.run(
    () => _syncSignStandardTx(
      from,
      to,
      amount,
      fee,
      nonce,
      script,
      pubkey,
      privBytes,
      isPq,
      pqLeaf,
      cachedTree,
    ),
  );
}

(String, String, PrecomputedQrMatrix, Uint8List?) _syncGenerateQrTx(
  String from,
  String to,
  String amount,
  String fee,
  int nonce,
  String script,
  String pubkey,
  Uint8List privBytes,
  bool isPq,
  int? pqLeaf,
  Uint8List? cachedTree,
) {
  final tree = isPq ? (cachedTree ?? QuickPayCrypto.buildPqMerkleTreeFlat(privBytes)) : null;
  final workerTx = P2PTxQKH(
    from: from,
    to: to,
    amount: amount,
    fee: fee,
    nonce: nonce,
    script: script,
    pubkey: pubkey,
  );
  workerTx.sign(privBytes, senderLeafIdx: pqLeaf, cachedTreeFlat: tree);
  final payload = workerTx.toQrPayload();
  final matrix = buildPaymentQrMatrix(workerTx.toQrBarcodeString());
  return (workerTx.sig, payload, matrix, cachedTree == null ? tree : null);
}

Future<(String sig, String payload, PrecomputedQrMatrix matrix, Uint8List? builtTree)>
    generateQrTxInIsolate({
  required String from,
  required String to,
  required String amount,
  required String fee,
  required int nonce,
  required String script,
  required String pubkey,
  required Uint8List privBytes,
  required bool isPq,
  int? pqLeaf,
  Uint8List? cachedTree,
}) {
  return Isolate.run(
    () => _syncGenerateQrTx(
      from,
      to,
      amount,
      fee,
      nonce,
      script,
      pubkey,
      privBytes,
      isPq,
      pqLeaf,
      cachedTree,
    ),
  );
}

P2PTxQKH _syncVerifyIncomingQr(String rawIn, String recAddr) {
  final parsed = P2PTxQKH.fromQrPayload(rawIn);
  if (!parsed.isQrMutual) {
    throw StateError('Transaction is not a 2-party QR mutual payment');
  }
  if (parsed.to != recAddr) {
    throw StateError('Recipient address does not match selected account ($recAddr)');
  }
  final payerOk = QuickPayCrypto.isPqPubkeyHex(parsed.pubkey)
      ? QuickPayCrypto.verifyPqSha3(parsed.pubkey, parsed.signingPayloadBytes(), parsed.sig)
      : QuickPayCrypto.verifyEd25519Qp(parsed.pubkey, parsed.signingPayloadBytes(), parsed.sig);
  if (!payerOk) {
    throw StateError('Payer signature in QR is invalid');
  }
  return parsed;
}

Future<P2PTxQKH> verifyIncomingQrInIsolate({
  required String rawIn,
  required String recAddr,
}) {
  return Isolate.run(() => _syncVerifyIncomingQr(rawIn, recAddr));
}

(String, Uint8List?) _syncCounterSignQr(
  String from,
  String to,
  String amount,
  String fee,
  int nonce,
  String script,
  String pubkey,
  String sig,
  Uint8List recPrivBytes,
  String recPubHex,
  bool recPq,
  int? recLeaf,
  Uint8List? cachedRecTree,
  bool allowUpgradedRecipient,
) {
  final tree = recPq
      ? (cachedRecTree ?? QuickPayCrypto.buildPqMerkleTreeFlat(recPrivBytes))
      : null;
  final workerTx = P2PTxQKH(
    from: from,
    to: to,
    amount: amount,
    fee: fee,
    nonce: nonce,
    script: script,
    pubkey: pubkey,
    sig: sig,
  );
  workerTx.counterSignRecipient(
    recPrivBytes,
    recPubHex,
    recipientLeafIdx: recLeaf,
    cachedTreeFlat: tree,
    allowUpgradedRecipient: allowUpgradedRecipient,
  );
  return (workerTx.sig, cachedRecTree == null ? tree : null);
}

Future<(String sig, Uint8List? builtTree)> counterSignQrInIsolate({
  required String from,
  required String to,
  required String amount,
  required String fee,
  required int nonce,
  required String script,
  required String pubkey,
  required String sig,
  required Uint8List recPrivBytes,
  required String recPubHex,
  required bool recPq,
  int? recLeaf,
  Uint8List? cachedRecTree,
  bool allowUpgradedRecipient = false,
}) {
  return Isolate.run(
    () => _syncCounterSignQr(
      from,
      to,
      amount,
      fee,
      nonce,
      script,
      pubkey,
      sig,
      recPrivBytes,
      recPubHex,
      recPq,
      recLeaf,
      cachedRecTree,
      allowUpgradedRecipient,
    ),
  );
}
