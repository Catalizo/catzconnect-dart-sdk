// The Notification Service Extension for Catz Connect sealed push (iOS).
//
// A sealed push reaches iOS as an alert whose only visible text is the push
// project's neutral fallback title, with mutable-content: 1 and the data
// keys catz_v ("1"), catz_sealed (base64 crypto_box_seal) and catz_id. iOS
// runs this extension before showing it — app in the background, terminated
// or in the foreground — and it replaces the content with the opened
// title, body and image. On any failure (no keys, wrong key, timeout) the
// fallback title is shown: never the ciphertext.
//
// In your extension target:
//
//     import CatzNotificationService
//     class NotificationService: CatzNotificationService {}
//
// and set CatzPushKeychainAccessGroup in the extension's Info.plist to the
// keychain access group the app passes to CatzPushKeyStore(iosAccessGroup:).

import Foundation
import Security
import UserNotifications

/// Where the app's `CatzPushKeyStore` keeps this device's push keypair: a
/// generic-password keychain item (`kSecAttrService` = [service],
/// `kSecAttrAccount` = [account], `kSecAttrAccessGroup` = [accessGroup])
/// whose data is the UTF-8 JSON `{"publicKey":"<base64>","privateKey":"<base64>"}`.
public struct CatzPushKeychain {
    /// `CatzPushKeyStore.defaultIosService`.
    public static let defaultService = "catzconnect.push"
    /// `CatzPushKeyStore.defaultKey`.
    public static let defaultAccount = "catz_push_device_keys"

    /// The item's `kSecAttrService` (`CatzPushKeyStore.iosService`).
    public var service: String
    /// The item's `kSecAttrAccount` (`CatzPushKeyStore.key`).
    public var account: String
    /// The shared keychain access group (`CatzPushKeyStore.iosAccessGroup`).
    public var accessGroup: String?

    /// A keychain location; the defaults match `CatzPushKeyStore`'s.
    public init(service: String = CatzPushKeychain.defaultService,
                account: String = CatzPushKeychain.defaultAccount,
                accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    /// Reads `CatzPushKeychainAccessGroup`, `CatzPushKeychainService` and
    /// `CatzPushKeychainAccount` from the extension's Info.plist (the last
    /// two are optional).
    public static func fromInfoPlist(_ bundle: Bundle = .main) -> CatzPushKeychain {
        func value(_ key: String) -> String? {
            guard let s = bundle.object(forInfoDictionaryKey: key) as? String, !s.isEmpty else { return nil }
            return s
        }
        return CatzPushKeychain(
            service: value("CatzPushKeychainService") ?? defaultService,
            account: value("CatzPushKeychainAccount") ?? defaultAccount,
            accessGroup: value("CatzPushKeychainAccessGroup")
        )
    }

    /// The stored keypair (32 bytes each), or nil when there is none or it
    /// cannot be read (no shared access group, device not unlocked since boot).
    public func loadKeys() -> (publicKey: Data, privateKey: Data)? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let group = accessGroup, !group.isEmpty {
            query[kSecAttrAccessGroup as String] = group
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pk = json["publicKey"] as? String,
              let sk = json["privateKey"] as? String,
              let publicKey = CatzBase64.decode(pk),
              let privateKey = CatzBase64.decode(sk),
              publicKey.count == 32, privateKey.count == 32
        else { return nil }
        return (publicKey, privateKey)
    }
}

/// An opened sealed notification (the JSON inside the box).
public struct CatzPushPayload {
    /// The title, when the notification has one.
    public let title: String?
    /// The body.
    public let body: String
    /// The notification's data.
    public let data: [String: String]
    /// An https image URL, when set.
    public let image: String?
    /// The link to open on tap, when set.
    public let link: String?

    /// Parses the opened JSON; nil when it is not a JSON object.
    public init?(json: Data) {
        guard let dict = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        func text(_ key: String) -> String? {
            guard let s = dict[key] as? String, !s.isEmpty else { return nil }
            return s
        }
        title = text("title")
        body = dict["body"] as? String ?? ""
        image = text("image")
        link = text("link")
        var d = [String: String]()
        if let raw = dict["data"] as? [String: Any] {
            for (k, v) in raw {
                if let s = v as? String {
                    d[k] = s
                } else if !(v is NSNull) {
                    d[k] = "\(v)"
                }
            }
        }
        data = d
    }

    /// Opens a sealed push's userInfo (`catz_v` "1", `catz_sealed`) with
    /// [keys]; nil when it is not a sealed push or does not open.
    public static func open(userInfo: [AnyHashable: Any], keys: (publicKey: Data, privateKey: Data)) -> CatzPushPayload? {
        guard userInfo["catz_v"] as? String == "1",
              let b64 = userInfo["catz_sealed"] as? String,
              let sealed = CatzBase64.decode(b64),
              let opened = try? CatzSealedBox.open(sealed, publicKey: keys.publicKey, privateKey: keys.privateKey)
        else { return nil }
        return CatzPushPayload(json: opened)
    }
}

/// A `UNNotificationServiceExtension` that opens Catz Connect sealed
/// notifications. Subclass it (an empty subclass is enough) and point the
/// extension's `NSExtensionPrincipalClass` at the subclass; override
/// [keychain] to configure it in code instead of Info.plist.
open class CatzNotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?

    /// Where the keypair is read from. Default: the extension's Info.plist
    /// (see `CatzPushKeychain.fromInfoPlist`).
    open var keychain: CatzPushKeychain { CatzPushKeychain.fromInfoPlist() }

    /// Time allowed for downloading the image (iOS gives the extension
    /// about 30 seconds in all).
    open var imageTimeout: TimeInterval { 15 }

    /// The largest image downloaded, in bytes (iOS accepts up to 10 MB).
    open var maxImageBytes: Int { 5 * 1024 * 1024 }

    /// Called with the opened payload before the content is delivered;
    /// override to adjust [content] (for example a category or thread id).
    open func willDeliver(_ content: UNMutableNotificationContent, payload: CatzPushPayload) {}

    override open func didReceive(_ request: UNNotificationRequest,
                                  withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        lock.lock()
        self.contentHandler = contentHandler
        bestAttempt = content
        lock.unlock()

        let userInfo = request.content.userInfo
        guard userInfo["catz_v"] as? String == "1", userInfo["catz_sealed"] is String else {
            finish() // not a Catz Connect sealed push: unchanged
            return
        }
        guard let keys = keychain.loadKeys(),
              let payload = CatzPushPayload.open(userInfo: userInfo, keys: keys)
        else {
            finish() // the fallback title
            return
        }

        lock.lock()
        if let title = payload.title {
            content.title = title
        }
        content.body = payload.body
        var info = content.userInfo
        if let link = payload.link {
            info["catz_link"] = link
        }
        content.userInfo = info
        willDeliver(content, payload: payload)
        lock.unlock()

        guard let image = payload.image, let url = URL(string: image), url.scheme?.lowercased() == "https" else {
            finish()
            return
        }
        downloadAttachment(url) { [weak self] attachment in
            guard let self = self else { return }
            if let attachment = attachment {
                self.lock.lock()
                // Only while the content has not been delivered yet.
                if self.contentHandler != nil {
                    self.bestAttempt?.attachments = [attachment]
                }
                self.lock.unlock()
            }
            self.finish()
        }
    }

    override open func serviceExtensionTimeWillExpire() {
        // Deliver what we have: the opened text without the image, or the
        // fallback title.
        finish()
    }

    private func finish() {
        lock.lock()
        let handler = contentHandler
        let content = bestAttempt
        contentHandler = nil
        lock.unlock()
        if let handler = handler, let content = content {
            handler(content)
        }
    }

    private func downloadAttachment(_ url: URL, completion: @escaping (UNNotificationAttachment?) -> Void) {
        let limit = maxImageBytes
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = imageTimeout
        configuration.timeoutIntervalForResource = imageTimeout
        let session = URLSession(configuration: configuration)
        let task = session.downloadTask(with: url) { location, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil,
                  let location = location,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  http.url?.scheme?.lowercased() == "https",
                  let ext = CatzNotificationService.fileExtension(mimeType: http.mimeType, url: url)
            else {
                completion(nil)
                return
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= limit else {
                completion(nil)
                return
            }
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("catz-push-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let file = directory.appendingPathComponent("image.\(ext)")
                try FileManager.default.moveItem(at: location, to: file)
                completion(try UNNotificationAttachment(identifier: "catz-image", url: file, options: nil))
            } catch {
                completion(nil)
            }
        }
        task.resume()
    }

    /// The file extension iOS needs to recognise an image attachment (JPEG,
    /// PNG or GIF), from the MIME type or the URL; nil for anything else.
    static func fileExtension(mimeType: String?, url: URL) -> String? {
        switch mimeType?.lowercased() {
        case "image/jpeg", "image/jpg", "image/pjpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "jpg"
        case "png": return "png"
        case "gif": return "gif"
        default: return nil
        }
    }
}
