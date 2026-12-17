import Foundation
import Testing

@testable import Core

@Test func configurationLifecycle() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = LocalStorageLocation(home: home)
  #expect(
    location.dataDirectory.path == home.appending(path: "Library/Application Support/Diskit").path)
  #expect(location.cacheDirectory.path == home.appending(path: "Library/Caches/Diskit").path)
  let store = ConfigurationStore(location: location)
  #expect(try store.read() == nil)
  try store.write(Data("first".utf8))
  #expect(try store.read() == Data("first".utf8))
  try store.write(Data("second".utf8))
  #expect(try store.read() == Data("second".utf8))
}

@Test func memorySecretLifecycle() throws {
  let store = MemorySecretStore()
  let key = "test.secret"
  defer { try? store.delete(key) }
  #expect(try store.read(key) == nil)
  try store.write(Data("first".utf8), for: key)
  #expect(try store.read(key) == Data("first".utf8))
  try store.write(Data("second".utf8), for: key)
  #expect(try store.read(key) == Data("second".utf8))
  try store.delete(key)
  #expect(try store.read(key) == nil)
  try store.delete(key)
}

// 真的读写登录钥匙串（PLAN M0 验收第 4 条）。service 带随机后缀，只碰自己建的条目，结束时清掉
@Test func loginKeychainLifecycle() throws {
  let store = LoginKeychainStore(service: "com.seaony.Diskit.tests." + UUID().uuidString)
  let other = LoginKeychainStore(service: "com.seaony.Diskit.tests." + UUID().uuidString)
  let keys = ["b.password", "a.cookie"]
  defer {
    for key in keys {
      try? store.delete(key)
      try? other.delete(key)
    }
  }
  #expect(try store.read(keys[0]) == nil)
  #expect(try store.keys().isEmpty)
  try store.write(Data("first".utf8), for: keys[0])
  #expect(try store.read(keys[0]) == Data("first".utf8))
  try store.write(Data("second".utf8), for: keys[0])
  #expect(try store.read(keys[0]) == Data("second".utf8))
  try store.write(Data("cookie".utf8), for: keys[1])
  try other.write(Data("other".utf8), for: keys[0])
  // 迁移靠 keys() 找出要搬的旧条目：只列本 service 的，按名字排好
  #expect(try store.keys() == ["a.cookie", "b.password"])
  #expect(try other.read(keys[0]) == Data("other".utf8))
  try store.delete(keys[0])
  #expect(try store.read(keys[0]) == nil)
  try store.delete(keys[0])
  #expect(try store.keys() == ["a.cookie"])
  #expect(try other.read(keys[0]) == Data("other".utf8))
}

@Test func clearingCacheCannotReachConnectionTestContents() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = LocalStorageLocation(home: home)
  let mountPoint = location.connectionTestDirectory.appending(path: "connection")
  try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: location.cacheDirectory, withIntermediateDirectories: true)
  let marker = mountPoint.appending(path: "remote-content")
  try Data("keep".utf8).write(to: marker)
  try FileManager.default.removeItem(at: location.cacheDirectory)
  #expect(FileManager.default.fileExists(atPath: marker.path))
}

@Test func memorySecretsAreIsolatedBetweenRuns() throws {
  let first = MemorySecretStore()
  let second = MemorySecretStore()
  try first.write(Data("demo".utf8), for: "token")
  #expect(try second.read("token") == nil)
}
