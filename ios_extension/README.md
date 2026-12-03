# CatzNotificationService (iOS Notification Service Extension)

Opens Catz Connect **sealed** (end-to-end encrypted) push before iOS shows
it, in every app state. The Flutter side is `CatzPush` in the `catzconnect`
package; the full setup is in the package README, section *Push in every app
state* → *iOS setup*.

## Files

| File | |
| --- | --- |
| `Sources/CatzNotificationService/CatzNotificationService.swift` | `CatzNotificationService` (a `UNNotificationServiceExtension` to subclass), `CatzPushKeychain`, `CatzPushPayload` |
| `Sources/CatzNotificationService/CatzSealedBox.swift` | `CatzSealedBox.open` — libsodium `crypto_box_seal_open` in Swift; `CatzBase64` |
| `Tests/CatzNotificationServiceTests/` | vectors: the server's sealed fixture, RFC 7693 (BLAKE2b), RFC 8439 (Poly1305), NaCl (`crypto_box_beforenm`) |
| `Package.swift` | use the folder as a local Swift package (iOS 13+) |

Either copy the two source files into your extension target, or add this
folder as a local package and link `CatzNotificationService` to the
extension target. Then:

```swift
import UserNotifications
// import CatzNotificationService   // only with the Swift package

class NotificationService: CatzNotificationService {}
```

Extension `Info.plist`:

| Key | Value |
| --- | --- |
| `CatzPushKeychainAccessGroup` | the access group shared with the Runner (App Group `group.com.example.app`, or a Keychain Sharing group with its team prefix) — the same as `CatzPushKeyStore(iosAccessGroup:)` |
| `CatzPushKeychainService` | optional, default `catzconnect.push` (`CatzPushKeyStore.iosService`) |
| `CatzPushKeychainAccount` | optional, default `catz_push_device_keys` (`CatzPushKeyStore.key`) |

Or override `keychain` in the subclass. `imageTimeout` (15 s),
`maxImageBytes` (5 MB) and `willDeliver(_:payload:)` can be overridden too.

## What it does

1. Not a sealed push (`catz_v` = `"1"` and `catz_sealed`)? Delivered unchanged.
2. Reads the keypair the app stored (generic-password item, service /
   account / access group above, value `{"publicKey":"<b64>","privateKey":"<b64>"}`).
3. Opens the box:
   `nonce = BLAKE2b-192(epk ‖ pk)`, `k = HSalsa20(X25519(sk, epk), 0¹⁶)`,
   XSalsa20-Poly1305 with the tag in front (`epk(32) ‖ mac(16) ‖ ciphertext`).
4. Sets the title (kept as the fallback title when the push has none), body
   and `userInfo["catz_link"]`; downloads an https `image` (JPEG / PNG / GIF)
   as an attachment.
5. On any failure, or when iOS's time runs out, delivers what it has — at
   worst the push project's fallback title. Never the ciphertext.

Run the tests on a Mac: `swift test` in this folder.
