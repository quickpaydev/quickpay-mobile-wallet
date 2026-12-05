import 'dart:convert';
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
    final uri = Uri.parse(
      '${explorerUrl.replaceAll(RegExp(r'/+$'), '')}/api/address?addr=${Uri.encodeComponent(addressOrPubkey)}&page=$page&limit=$limit',
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) {
      throw Exception('Explorer HTTP ${resp.statusCode}');
    }
    return Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
  }

  Future<Map<String, dynamic>> getBlockchainInfo() async {
    try {
      final res = await callRpc('getblockchaininfo');
      return Map<String, dynamic>.from(res as Map);
    } catch (_) {
      final uri = Uri.parse('${explorerUrl.replaceAll(RegExp(r'/+$'), '')}/api/overview');
      final resp = await http.get(uri).timeout(const Duration(seconds: 12));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return Map<String, dynamic>.from(data['info'] as Map);
    }
  }

  Future<String> estimateFee({int blocks = 1, int weight = 360}) async {
    try {
      final res = await callRpc('estimatefee', {'blocks': blocks, 'weight': weight});
      return (res as Map)['estimated_fee']?.toString() ?? '0.00076000';
    } catch (_) {
      return '0.00076000';
    }
  }

  Future<String> sendRawTransaction(P2PTxQKH tx) async {
    final res = await callRpc('sendrawtransaction', {'tx': tx.toJson()});
    return (res as Map)['tx_id']?.toString() ?? tx.txId();
  }
}
