# QuickPay Mobile Wallet (Flutter — iOS & Android)

Standalone Flutter mobile wallet for **QuickPay Chain** (`Ed25519-QP`, `QP-Hash256` Double-SHA3-256, and `QPQR1:` mutual counter-signature barcodes), located separately from `quickpay-chain/`.

## Features
- **Exact QuickPay Cryptography** (`lib/crypto/quickpay_crypto.dart`): Pure-Dart `SHA3-256`, `SHA3-512`, `Ed25519-QP` (`0x02` 33-byte compressed public keys), and `Qh...` Base58 address derivation.
- **Passphrase Encryption & Strength Meter** (`lib/services/wallet_store.dart`): iOS Keychain / Android Keystore storage via `flutter_secure_storage`, optional passphrase encryption (`QP-SHA3-512-20K`), red/yellow/green passphrase strength meter, and mandatory passphrase check on **Dump Key**.
- **Quick Pay Barcode (`QPQR1:`)**: Generate `QPQR1:` QR codes (`qr_flutter`) and scan with the iPhone camera (`mobile_scanner`) to counter-sign (`515201`) and broadcast.
- **Standard Transactions & Explorer/RPC Sync**: View balance, immature mining balance, nonce, recent transactions, and broadcast signed transactions via `sendrawtransaction`.

## Installing on iPhone 12 Pro Max (from Windows)
Because iOS `.ipa` builds require macOS + Xcode:
1. Push `quickpay-mobile/` to its own GitHub repository.
2. GitHub Actions (`.github/workflows/ios-ipa.yml`) will automatically run `flutter test` and build `QuickPayWallet-unsigned.ipa` on `macos-latest`.
3. Download `QuickPayWallet-iOS-IPA` from the GitHub Actions run artifacts and install it onto your iPhone 12 Pro Max using **AltStore** or **Sideloadly**.
