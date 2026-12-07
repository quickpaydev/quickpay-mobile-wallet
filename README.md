# QuickPay Mobile Wallet (Flutter — iOS, Android & Desktop)

Flutter wallet client for **QuickPay Chain** (`Protocol v6 / QKH-TLV-3S`), built with exact pure-Dart protocol parity for **`QP-PQ-SHA3`**, **`QP-Hash256`**, and two-party mutual **`QPQR-R:` / `QPQR-R:B`** QR payments.

---

## Core Capabilities

- **Post-Quantum Cryptography (`lib/crypto/quickpay_crypto.dart`):**
  - Pure-Dart zero-BigInt 32-bit split-lane `Keccak-f[1600]` (`SHA3-256`, `SHA3-512`, `QP-Hash256`), `BLAKE2s-256`, and `RIPEMD-160`.
  - Defaults exclusively to **`QP-PQ-SHA3`** (`0x03`-prefixed 33-byte Merkle root public keys, stateful 128-leaf WOTS+ `w=16` signatures) while retaining verification for legacy `QP-Ed25519-SHA3` (`0x02`) transactions.
  - Strict `RangeError` guard against out-of-range WOTS+ leaf indexes (`>= 128`).
- **Non-Blocking Background Execution (`Isolate.run`):**
  - Key derivation (`derivePqPublicKey`), TX signing, QR payload generation, and QR counter-signing/verification run in background Dart isolates (`main.dart`, `wallet_store.dart`) with explicit loading states so the UI stays responsive.
- **Safe WOTS+ One-Time Leaf Management (`lib/services/wallet_store.dart`):**
  - Decouples leaf allocation from account nonces (`nextUnusedLeaf`) and merges confirmed + mempool `used_pq_leaves` returned by explorer/RPC before selecting an unused leaf, preventing key reuse or lockout after canceled/pending transactions.
- **Two-Party Mutual QR-Pay (`lib/models/quickpay_tx.dart`, `lib/screens/wallet_views.dart`):**
  - Signs `QPQR-R:` payloads (`script = "515201"`), encodes compact binary **`QPQR-R:B...`** Base45 strings in **QR Alphanumeric mode** (`QrCode(version, QrErrorCorrectLevel.L)..addAlphaNumeric(...)` + `QrImageView.withQr`) so full post-quantum signatures fit inside Version 40-L without overflowing byte-mode limits, and scans via `mobile_scanner` to counter-sign & broadcast.
- **At-Rest Passphrase Encryption (`lib/services/wallet_store.dart`):**
  - Supports **Qt-compatible v2 wallet encryption** (`QP-SHA3-512-100K`, 100,000 KDF rounds + stream cipher + MAC), strength meter, lock/unlock gates, and passphrase verification before key export.

---

## Development & Tests

```powershell
flutter pub get
flutter analyze --no-fatal-infos
flutter test
```

## iOS `.ipa` Build Workflow

Push to the `quickpay-mobile-wallet` GitHub repository to trigger `.github/workflows/ios-ipa.yml`, which runs `flutter analyze` / `flutter test` and builds an unsigned `.ipa` artifact on `macos-latest`.
