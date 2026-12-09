import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickpay_mobile/crypto/quickpay_crypto.dart';
import 'package:quickpay_mobile/models/quickpay_tx.dart';
import 'package:quickpay_mobile/screens/wallet_views.dart';
import 'package:quickpay_mobile/services/tx_isolate_workers.dart';
import 'package:quickpay_mobile/services/wallet_store.dart';

class _TimerHolderState {
  Timer? pollTimer;

  void start() {
    pollTimer = Timer.periodic(const Duration(seconds: 5), (_) {});
  }

  Future<(String sig, Uint8List? builtTree)> sendTx(
    String from,
    String to,
    Uint8List priv,
    String pubHex,
  ) {
    return signStandardTxInIsolate(
      from: from,
      to: to,
      amount: '1.00000000',
      fee: '0.00500000',
      nonce: 0,
      script: P2PTxQKH.pqStandardScript,
      pubkey: pubHex,
      privBytes: priv,
      isPq: true,
      pqLeaf: 0,
      cachedTree: null,
    );
  }

  Future<(String sig, String payload, PrecomputedQrMatrix matrix, Uint8List? builtTree)> generateQr(
    String from,
    String to,
    Uint8List priv,
    String pubHex,
    Uint8List cachedTree,
  ) {
    return generateQrTxInIsolate(
      from: from,
      to: to,
      amount: '2.00000000',
      fee: '0.00980000',
      nonce: 1,
      script: P2PTxQKH.qrMutualScript,
      pubkey: pubHex,
      privBytes: priv,
      isPq: true,
      pqLeaf: 1,
      cachedTree: cachedTree,
    );
  }

  Future<void> verifyAndCounterSign(
    String rawQr,
    String recAddr,
    Uint8List recPriv,
    String recPubHex,
  ) async {
    final parsed = await verifyIncomingQrInIsolate(rawIn: rawQr, recAddr: recAddr);
    final res = await counterSignQrInIsolate(
      from: parsed.from,
      to: parsed.to,
      amount: parsed.amount,
      fee: parsed.fee,
      nonce: parsed.nonce,
      script: parsed.script,
      pubkey: parsed.pubkey,
      sig: parsed.sig,
      recPrivBytes: recPriv,
      recPubHex: recPubHex,
      recPq: true,
      recLeaf: 0,
      cachedRecTree: null,
    );
    expect(res.$1.isNotEmpty, isTrue);
    expect(res.$2, isNotNull);
  }

  void dispose() {
    pollTimer?.cancel();
  }
}

void main() {
  test('QuickPay Ed25519-QP keypair, QKH address, and QPQR1 roundtrip', () {
    final privA = QuickPayCrypto.generatePrivateKey();
    final pubA = QuickPayCrypto.derivePublicKey(privA);
    expect(pubA.length, 33);
    expect(pubA[0], 0x02);
    final addrA = QuickPayCrypto.deriveQkhAddress(pubA);
    expect(QuickPayCrypto.isValidQkhAddress(addrA), isTrue);
    final tampered = '${addrA.substring(0, addrA.length - 1)}${addrA.endsWith('1') ? '2' : '1'}';
    expect(QuickPayCrypto.pubkeyMatchesQkhAddress(pubA, tampered), isFalse);

    final vecSrc = QuickPayCrypto.hexToBytes('0abd73d439ac57c49a438f609342df72f35934e912');
    expect(
      QuickPayCrypto.deriveQkhAddress(vecSrc, prefixByte: QuickPayCrypto.mainnetAddressPrefixByte),
      'QNEUpZJr67rcjjae2KCCGi9NDZYuTFFbDF',
    );
    expect(
      QuickPayCrypto.deriveQkhAddress(vecSrc, prefixByte: 0x02),
      'qJhgUciL1uYwTmnepYM7guJyK85e8awVw',
    );
    expect(
      QuickPayCrypto.deriveQkhAddress(vecSrc, prefixByte: QuickPayCrypto.testnetAddressPrefixByte).startsWith('q'),
      isTrue,
    );
    expect(QuickPayCrypto.isValidQkhAddress('QNEUpZJr67rcjjae2KCCGi9NDZYuTFFbDF', network: 'mainnet'), isTrue);
    expect(QuickPayCrypto.isValidQkhAddress('qJhgUciL1uYwTmnepYM7guJyK85e8awVw', network: 'mainnet'), isFalse);
    expect(QuickPayCrypto.isValidQkhAddress('QhGgkKF5wuyYwVqXge77MRv9r6xYE75Zizp', network: 'mainnet'), isFalse);
    expect(QuickPayCrypto.isValidQkhAddress('QhGgkKF5wuyYwVqXge77MRv9r6xYE75Zizp', network: 'testnet'), isTrue);

    final privB = QuickPayCrypto.generatePrivateKey();
    final pubB = QuickPayCrypto.derivePublicKey(privB);
    final addrB = QuickPayCrypto.deriveQkhAddress(pubB);

    final tx = P2PTxQKH(
      from: addrA,
      to: addrB,
      amount: '10.00000000',
      fee: '0.00076000',
      nonce: 0,
      script: P2PTxQKH.qrMutualScript,
      pubkey: QuickPayCrypto.bytesToHex(pubA),
    );
    tx.sign(privA);
    expect(tx.verifySignature(), isFalse);

    final qrPayload = tx.toQrPayload();
    expect(qrPayload.startsWith('QPQR-R:'), isTrue);

    final scanned = P2PTxQKH.fromQrPayload(qrPayload);
    scanned.counterSignRecipient(privB, QuickPayCrypto.bytesToHex(pubB));
    expect(scanned.verifySignature(), isTrue);
  });

  test('SHA3-256 empty vector matches NIST', () {
    final digest = QuickPayCrypto.bytesToHex(QuickPayCrypto.sha3_256(utf8.encode('')));
    expect(
      digest,
      'a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a',
    );
  });

  test('QuickPay QP-PQ-SHA3 quantum-resistant keypair, tx, and QR-Pay roundtrip', () {
    final privPq = QuickPayCrypto.generatePrivateKey();
    final pubPq = QuickPayCrypto.derivePqPublicKey(privPq);
    expect(pubPq.length, 33);
    expect(pubPq[0], 0x03);
    final pubPqHex = QuickPayCrypto.bytesToHex(pubPq);
    expect(QuickPayCrypto.isPqPubkeyHex(pubPqHex), isTrue);
    final pqAddr = QuickPayCrypto.deriveQkhAddress(pubPq);
    expect(QuickPayCrypto.isValidQkhAddress(pqAddr), isTrue);

    final privBob = QuickPayCrypto.generatePrivateKey();
    final pubBob = QuickPayCrypto.derivePublicKey(privBob);
    final bobAddr = QuickPayCrypto.deriveQkhAddress(pubBob);

    final tx = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '5.00000000',
      fee: '0.00500000',
      nonce: 0,
      script: P2PTxQKH.pqStandardScript,
      pubkey: pubPqHex,
    );
    tx.sign(privPq);
    expect(tx.sig.length, QuickPayCrypto.pqSigHexLen);
    expect(tx.verifySignature(), isTrue);

    final qrTx = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '2.00000000',
      fee: '0.00500000',
      nonce: 1,
      script: P2PTxQKH.qrMutualScript,
      pubkey: pubPqHex,
    );
    qrTx.sign(privPq);
    qrTx.counterSignRecipient(privBob, QuickPayCrypto.bytesToHex(pubBob));
    expect(qrTx.verifySignature(), isTrue);

    final pqQrPayload = qrTx.toQrPayload();
    expect(pqQrPayload.startsWith('QPQR-R:'), isTrue);
    final pqQrParsed = P2PTxQKH.fromQrPayload(pqQrPayload);
    expect(pqQrParsed.verifySignature(), isTrue);

    final pqBarcode = qrTx.toQrBarcodeString();
    expect(pqBarcode.startsWith('QPQR-R:B'), isTrue);
    final pqBarcodeParsed = P2PTxQKH.fromQrPayload(pqBarcode);
    expect(pqBarcodeParsed.verifySignature(), isTrue);

    // Non-nonce leaf index allocation (e.g. when leaf #0 was already consumed)
    final retryTx = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '1.00000000',
      fee: '0.00500000',
      nonce: 0,
      script: P2PTxQKH.pqStandardScript,
      pubkey: pubPqHex,
    );
    retryTx.sign(privPq, senderLeafIdx: 7);
    expect(retryTx.sig.startsWith('07000000'), isTrue);
    expect(retryTx.verifySignature(), isTrue);

    final retryQr = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '1.50000000',
      fee: '0.00500000',
      nonce: 0,
      script: P2PTxQKH.qrMutualScript,
      pubkey: pubPqHex,
    );
    retryQr.sign(privPq, senderLeafIdx: 9);
    expect(retryQr.sig.startsWith('09000000'), isTrue);
    retryQr.counterSignRecipient(privBob, QuickPayCrypto.bytesToHex(pubBob));
    expect(retryQr.verifySignature(), isTrue);

    // Out-of-bounds WOTS+ leaf throws RangeError rather than wrapping
    expect(
      () => retryTx.sign(privPq, senderLeafIdx: QuickPayCrypto.pqLeafCount),
      throwsRangeError,
    );

    // Full QP-PQ-SHA3 QPQR-R barcode fits cleanly via QR Alphanumeric mode
    final payerOnlyQr = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '10000.00000000',
      fee: '0.00980000',
      nonce: 42,
      script: P2PTxQKH.qrMutualScript,
      pubkey: pubPqHex,
    );
    payerOnlyQr.sign(privPq, senderLeafIdx: 3);
    final barcode = payerOnlyQr.toQrBarcodeString();
    expect(barcode.startsWith('QPQR-R:B'), isTrue);
    final qrCode = buildPaymentQrCode(barcode);
    expect(qrCode.typeNumber, inInclusiveRange(1, 40));
    final qrMatrix = buildPaymentQrMatrix(barcode);
    expect(qrMatrix.version, qrCode.typeNumber);
    expect(qrMatrix.modules.length, qrMatrix.moduleCount * qrMatrix.moduleCount);

    // Cached Merkle tree produces identical WOTS+ signature with zero full-tree rebuild
    final treeFlat = QuickPayCrypto.buildPqMerkleTreeFlat(privPq);
    final cachedTx = P2PTxQKH(
      from: pqAddr,
      to: bobAddr,
      amount: '1.00000000',
      fee: '0.00500000',
      nonce: 0,
      script: P2PTxQKH.pqStandardScript,
      pubkey: pubPqHex,
    );
    cachedTx.sign(privPq, senderLeafIdx: 7, cachedTreeFlat: treeFlat);
    expect(cachedTx.sig, retryTx.sig);
    expect(cachedTx.verifySignature(), isTrue);
  });

  test('Isolate workers do not capture _Timer or stateful closures on send/QR', () async {
    final alicePriv = QuickPayCrypto.generatePrivateKey();
    final bobPriv = QuickPayCrypto.generatePrivateKey();
    final alicePair = await deriveAccountKeyInIsolate(alicePriv, true);
    final bobPair = await deriveAccountKeyInIsolate(bobPriv, true);

    final aliceAddr = QuickPayCrypto.deriveQkhAddress(alicePair.$1);
    final bobAddr = QuickPayCrypto.deriveQkhAddress(bobPair.$1);
    final alicePubHex = QuickPayCrypto.bytesToHex(alicePair.$1);
    final bobPubHex = QuickPayCrypto.bytesToHex(bobPair.$1);

    final holder = _TimerHolderState()..start();
    try {
      final sendRes = await holder.sendTx(aliceAddr, bobAddr, alicePriv, alicePubHex);
      expect(sendRes.$1.length, QuickPayCrypto.pqSigHexLen);
      expect(sendRes.$2, isNotNull);

      final tree = await buildPqTreeInIsolate(alicePriv);
      final qrRes = await holder.generateQr(aliceAddr, bobAddr, alicePriv, alicePubHex, tree);
      expect(qrRes.$2.startsWith('QPQR-R:'), isTrue);
      expect(qrRes.$3.version, inInclusiveRange(1, 40));
      expect(qrRes.$4, isNull);

      await holder.verifyAndCounterSign(qrRes.$2, bobAddr, bobPriv, bobPubHex);
    } finally {
      holder.dispose();
    }
  });
}
