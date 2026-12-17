// 用 App 里写的更新公钥验证更新包的 EdDSA 签名，和 Sparkle 客户端装更新前做的检查一致。
// 不读钥匙串：发版 Runner 的会话里读不了需要授权的钥匙串条目
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4, let key = Data(base64Encoded: arguments[1]),
  let signature = Data(base64Encoded: arguments[2])
else {
  FileHandle.standardError.write(Data("用法：verify-sparkle-signature.swift 公钥 签名 文件\n".utf8))
  exit(2)
}
let file = try Data(contentsOf: URL(filePath: arguments[3]), options: .alwaysMapped)
guard try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(signature, for: file)
else {
  FileHandle.standardError.write(Data("更新包的签名和 App 里的公钥对不上，用户会装不上这个更新\n".utf8))
  exit(1)
}
print("更新包签名与 App 公钥一致")
