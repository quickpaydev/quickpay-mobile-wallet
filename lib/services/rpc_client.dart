import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../models/quickpay_tx.dart';

class QuickPayRpcClient {
  String rpcUrl;
  String rpcToken;
  String explorerUrl;

  QuickPayRpcClient({
    this.rpcUrl = 'http://s4.natbox.io:11152/',
    this.rpcToken = '',
    this.explorerUrl = 'http://s4.natbox.io:11154',
  });

  Future<dynamic> callRpc(String method, [Map<String, dynamic>? params]) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (rpcToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${rpcToken.trim()}';
    }
    final body = jsonEncode({
      'jsonrpc': '2.0',
      'id': 1,
      'method': method,
      'params': params ?? <String, dynamic>{},
    });
    final resp = await http
        .post(Uri.parse(rpcUrl), headers: headers, body: body)
        .timeout(const Duration(seconds: 12));
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    if (decoded['error'] != null) {
      final err = decoded['error'] as Map<String, dynamic>;
      throw Exception(err['message'] ?? 'RPC error');
    }
    return decoded['result'];
  }

  Future<Map<String, dynamic>> getAddressInfo(String addressOrPubkey, {int page = 1, int limit = 25}) async {
    if (rpcToken.trim().isNotEmpty) {
      try {
        final res = await callRpc('getaddresstxs', {'address': addressOrPubkey, 'limit': limit});
        return Map<String, dynamic>.from(res as Map);
      } catch (_) {}
    }
    final base = explorerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw Exception('Explorer URL not configured');
    }
    final uri = Uri.parse(
      '$base/api/address?addr=${Uri.encodeComponent(addressOrPubkey)}&page=$page&limit=$limit',
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) {
      throw Exception('Explorer HTTP ${resp.statusCode}');
    }
    return Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
  }

  Future<String?> resolvePubkeyOwner(String pubkeyHex) async {
    try {
      if (rpcToken.trim().isNotEmpty) {
        final res = await callRpc('getaddressbypubkey', {'pubkey': pubkeyHex, 'limit': 1});
        final addr = (res as Map)['address']?.toString() ?? '';
        if (addr.isNotEmpty) return addr;
      }
    } catch (_) {}
    final base = explorerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return null;
    try {
      final uri = Uri.parse('$base/api/resolve_pubkey?pubkey=${Uri.encodeComponent(pubkeyHex)}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final addr = data['address']?.toString() ?? '';
        if (addr.isNotEmpty) return addr;
      }
    } catch (_) {}
    return null;
  }

  Future<Map<String, dynamic>> getNetworkOverview() async {
    if (rpcToken.trim().isNotEmpty) {
      try {
        final info = Map<String, dynamic>.from(await callRpc('getblockchaininfo') as Map);
        Map<String, dynamic> mempool = {};
        try {
          mempool = Map<String, dynamic>.from(await callRpc('getmempoolinfo') as Map);
        } catch (_) {}
        return {'info': info, 'mempool': mempool, 'source': 'rpc'};
      } catch (_) {}
    }
    final base = explorerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw Exception('Explorer URL not configured');
    }
    final uri = Uri.parse('$base/api/overview');
    final resp = await http.get(uri).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('Explorer HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    data['source'] = 'explorer';
    return data;
  }

  Future<Map<String, dynamic>> getBlockchainInfo() async {
    final overview = await getNetworkOverview();
    return Map<String, dynamic>.from(overview['info'] as Map? ?? {});
  }

  Future<String> estimateFee({int blocks = 1, int weight = 360}) async {
    if (rpcToken.trim().isNotEmpty) {
      try {
        final res = await callRpc('estimatefee', {'blocks': blocks, 'weight': weight});
        return (res as Map)['estimated_fee']?.toString() ?? '0.00076000';
      } catch (_) {}
    }
    try {
      final overview = await getNetworkOverview();
      final fees = overview['fees'];
      if (fees is Map && fees[blocks.toString()] != null && fees[blocks.toString()] != '-') {
        final rawFee = fees[blocks.toString()].toString();
        if (weight <= 360) return rawFee;
        final baseUnits = P2PTxQKH.parseUnits(rawFee);
        final scaledUnits = (baseUnits * BigInt.from(weight) + BigInt.from(359)) ~/ BigInt.from(360);
        final minUnits = BigInt.from(100) * BigInt.from(weight);
        return P2PTxQKH.formatUnits(scaledUnits > minUnits ? scaledUnits : minUnits);
      }
    } catch (_) {}
    if (weight > 360) {
      final minUnits = BigInt.from(100) * BigInt.from(weight);
      return P2PTxQKH.formatUnits(minUnits);
    }
    return '0.00076000';
  }

  Future<String> sendRawTransaction(P2PTxQKH tx, {String versionTag = '01', int p2pPort = 11151}) async {
    final isLocalRpc = rpcUrl.contains('127.0.0.1') || rpcUrl.contains('localhost');
    if (rpcToken.trim().isNotEmpty || isLocalRpc) {
      try {
        final res = await callRpc('sendrawtransaction', {'tx': tx.toJson()}).timeout(const Duration(seconds: 5));
        return (res as Map)['tx_id']?.toString() ?? tx.txId();
      } catch (e) {
        if (isLocalRpc) rethrow;
      }
    }

    // Try Explorer /api/broadcast endpoint if available
    final baseExplorer = explorerUrl.replaceAll(RegExp(r'/+$'), '');
    if (baseExplorer.isNotEmpty) {
      try {
        final uri = Uri.parse('$baseExplorer/api/broadcast');
        final resp = await http
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({'tx': tx.toJson()}),
            )
            .timeout(const Duration(seconds: 8));
        if (resp.statusCode == 200) {
          final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
          return decoded['tx_id']?.toString() ?? tx.txId();
        }
        if (resp.statusCode == 400 || resp.statusCode == 502) {
          final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
          final errMsg = decoded['error']?.toString() ?? 'Broadcast rejected';
          throw FormatException(errMsg);
        }
      } on FormatException {
        rethrow;
      } catch (e) {
        if (e.toString().contains('Broadcast rejected') || e.toString().contains('Insufficient') || e.toString().contains('nonce')) {
          rethrow;
        }
      }
    }

    return broadcastViaP2p(tx, versionTag: versionTag, p2pPort: p2pPort);
  }

  static Uint8List encodeP2PMessage(String command, String payload) {
    final cmd8 = command.padRight(8, ' ').substring(0, 8);
    final payloadBytes = utf8.encode(payload);
    final len8 = payloadBytes.length.toString().padLeft(8, '0');
    final header = ascii.encode('QKP2$cmd8$len8');
    final out = Uint8List(header.length + payloadBytes.length);
    out.setRange(0, header.length, header);
    out.setRange(header.length, out.length, payloadBytes);
    return out;
  }

  Future<String> broadcastViaP2p(
    P2PTxQKH tx, {
    String versionTag = '01',
    int p2pPort = 11151,
  }) async {
    var host = Uri.tryParse(explorerUrl)?.host ?? '';
    if (host.isEmpty) {
      host = Uri.tryParse(rpcUrl)?.host ?? '';
    }
    if (host.isEmpty) {
      host = 's4.natbox.io';
    }

    final socket = await Socket.connect(host, p2pPort, timeout: const Duration(seconds: 6));
    final verackCompleter = Completer<void>();
    final buffer = <int>[];
    late StreamSubscription<Uint8List> sub;

    sub = socket.listen(
      (chunk) {
        buffer.addAll(chunk);
        while (buffer.length >= 20) {
          final magic = String.fromCharCodes(buffer.sublist(0, 4));
          if (magic != 'QKP2') {
            buffer.clear();
            break;
          }
          final cmd = String.fromCharCodes(buffer.sublist(4, 12)).trimRight();
          final lenStr = String.fromCharCodes(buffer.sublist(12, 20));
          final len = int.tryParse(lenStr) ?? -1;
          if (len < 0) {
            buffer.clear();
            break;
          }
          if (buffer.length < 20 + len) break;
          buffer.removeRange(0, 20 + len);
          if (cmd == 'VERACK' && !verackCompleter.isCompleted) {
            verackCompleter.complete();
          }
        }
      },
      onError: (Object e) {
        if (!verackCompleter.isCompleted) verackCompleter.completeError(e);
      },
      onDone: () {
        if (!verackCompleter.isCompleted) {
          verackCompleter.completeError(StateError('P2P peer closed before VERACK'));
        }
      },
    );

    try {
      final nonce = DateTime.now().microsecondsSinceEpoch & 0x7FFFFFFF;
      final verPayload = jsonEncode({
        'height': 0,
        'listen_port': 0,
        'node_nonce': nonce,
        'tip_hash': '0' * 64,
        'version': versionTag,
      });
      socket.add(encodeP2PMessage('VERSION', verPayload));
      await socket.flush();

      await verackCompleter.future.timeout(const Duration(seconds: 6));

      socket.add(encodeP2PMessage('TX', tx.canonicalJson()));
      await socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return tx.txId();
    } finally {
      await sub.cancel();
      await socket.close();
    }
  }
}
