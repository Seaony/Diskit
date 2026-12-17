import ADB
import AppKit
import Core
import CoreTestSupport
import Foundation
import Testing
import UserNotifications

@MainActor private final class ModelHarness {
  let location = LocalStorageLocation(
    home: FileManager.default.temporaryDirectory.appending(
      path: "DiskitModelTests-" + UUID().uuidString))
  let preferences = UserDefaults(suiteName: "DiskitModelTests." + UUID().uuidString)!
  let secrets = MemorySecretStore()
  var opened: [URL] = []
  var copied: [String] = []
  var alerts: [[String]] = []
  var status: UNAuthorizationStatus = .denied
  var requests = 0
  var notifications: [UNNotificationRequest] = []
  var removedNotifications: [String] = []
  var devices = DiscoveredDeviceSnapshot()
  let notified = TestEvent()
  let presented = TestEvent()
  let didOpen = TestEvent()
  func model(info: [String: Any] = [:], provider: (any RemoteFileProvider)? = nil) -> AppModel {
    let system = AppSystemServices(
      open: { [self] in
        opened.append($0)
        didOpen.signal()
      }, copy: { [self] in copied.append($0) },
      alert: { [self] _, _, buttons, completion in
        alerts.append(buttons)
        completion(.alertThirdButtonReturn)
        presented.signal()
      },
      requestNotifications: { [self] in
        requests += 1
        status = .authorized
      },
      notificationStatus: { [self] in status },
      notify: { [self] in
        notifications.append($0)
        notified.signal()
      }, removeNotifications: { [self] in removedNotifications += $0 })
    let factory: ((Connection) async throws -> any RemoteFileProvider)?
    if let provider { factory = { _ in provider } } else { factory = nil }
    let dependencies = AppModelDependencies(
      location: location, secrets: secrets, preferences: preferences,
      smb: DemoMountService(delay: {}),
      httpTransport: EditorLoginHTTP { _ in throw RemoteError.unsupported },
      updates: UpdateController(isDemo: true), system: system, info: info,
      providerFactory: factory, devices: { [self] in devices })
    let model = AppModel(options: RuntimeOptions(environment: [:]), dependencies: dependencies)
    model.configureConnections()
    return model
  }
}

@MainActor @Test(arguments: [ConnectionKind.lanzou, .cameraUSB, .quark])
func productionRemoteTestAlwaysDisconnectsAndOnlyKnownReadOnlyTypesAllowUnknownSpace(
  kind: ConnectionKind
) async throws {
  let provider = EditorLoginProvider(capacityFailure: true)
  let model = ModelHarness().model(provider: provider)
  let test = try #require(model.connections.testRemote)
  if kind == .quark {
    await #expect(throws: RemoteError.self) { try await test(Connection(kind: kind)) }
  } else {
    let result = try await test(Connection(kind: kind))
    #expect(result.total == nil)
    #expect(result.available == nil)
  }
  #expect(await provider.connects == 1)
  #expect(await provider.disconnects == 1)
}

@MainActor @Test func productionRemoteCapacityUsesProviderAndReleasesIt() async throws {
  let provider = EditorLoginProvider()
  let model = ModelHarness().model(provider: provider)
  let connection = Connection(kind: .quark)
  let test = try #require(model.connections.testRemote)
  #expect(try await test(connection).available == 600)
  #expect(await provider.connects == 1)
  #expect(await provider.disconnects == 1)
}

@MainActor @Test func productionProviderFactoriesBuildWithIsolatedDependencies() async throws {
  let harness = ModelHarness()
  let model = harness.model()
  for kind: ConnectionKind in [
    .quark, .ucDrive, .pikPak, .tianyiDrive, .mobileCloud, .thunderDrive, .s3, .cloudflareR2,
    .aliyunOSS, .tencentCOS, .qiniuKodo, .minIO, .backblazeB2,
  ] {
    let connection = Connection(
      kind: kind,
      params: ["endpoint": "https://fixture.invalid", "bucket": "bucket", "phone": "13800000000"])
    try harness.secrets.write(Data("local-secret".utf8), for: connection.passwordKey)
    _ = try await model.remoteProvider(for: connection)
  }
  await #expect(throws: ConnectionError.self) {
    try await model.remoteProvider(for: Connection(kind: .smb))
  }
  let share = Connection(
    kind: .lanzou, params: ["authMode": "share", "shareURL": "https://fixture.lanzou.com/folder"])
  _ = try await model.remoteProvider(for: share)
}

@MainActor @Test func productionNotificationsUseInjectedPermissionAndDesktopServices() async throws
{
  let harness = ModelHarness()
  let model = harness.model()
  await model.refreshNotificationAuthorization()
  #expect(model.notificationAuthorization == .denied)
  await model.requestNotificationAuthorization()
  #expect(harness.requests == 1)
  #expect(model.notificationAuthorization == .authorized)
  model.openNotificationSettings()
  #expect(harness.opened.first?.scheme == "x-apple.systempreferences")
  model.reportMountFailure("fixture failure")
  try await harness.notified.wait()
  #expect(harness.notifications.count == 1)
  #expect(harness.notifications[0].content.body == "fixture failure")
  harness.preferences.set(false, forKey: "notifications.mountFailure")
  model.reportMountFailure("disabled")
  #expect(harness.notifications.count == 1)
  let url = URL(fileURLWithPath: "/fixture/mount")
  model.connections.openInFinder?(url)
  #expect(harness.opened.last == url)
}

@MainActor @Test func firstNotificationAsksForPermissionOnceAndSendsAfterAllowed() async throws {
  let harness = ModelHarness()
  harness.status = .notDetermined
  let model = harness.model()
  model.reportMountFailure("first")
  try await harness.notified.wait()
  #expect(harness.requests == 1)
  #expect(model.notificationAuthorization == .authorized)
  #expect(harness.notifications.map(\.content.body) == ["first"])
  model.reportMountFailure("second")
  for _ in 0..<100 where harness.notifications.count < 2 { await Task.yield() }
  #expect(harness.requests == 1)
  #expect(harness.notifications.count == 2)
}

@MainActor @Test func deniedNotificationsAreNotRequestedAgainOrSent() async throws {
  let harness = ModelHarness()
  let model = harness.model()
  model.reportMountFailure("denied")
  for _ in 0..<100 { await Task.yield() }
  #expect(harness.requests == 0)
  #expect(harness.notifications.isEmpty)
}

@MainActor @Test func productionCacheMaintenanceOnlyTouchesInjectedDirectory() async throws {
  let harness = ModelHarness()
  let model = harness.model()
  let directory = harness.location.cacheDirectory
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data(repeating: 1, count: 128).write(to: directory.appending(path: "fixture"))
  #expect(try await model.cacheSize() >= 128)
  harness.preferences.set(-1, forKey: "cacheLimitGB")
  await model.enforceCacheLimit()
  #expect(FileManager.default.fileExists(atPath: directory.appending(path: "fixture").path))
  await model.clearCache()
  #expect(try await model.cacheSize() == 0)
  #expect(harness.alerts.isEmpty)
  try? FileManager.default.removeItem(
    at: harness.location.dataDirectory.deletingLastPathComponent())
}

@MainActor @Test func productionExpiredLoginUpdatesOnlySavedConnectionOnce() async throws {
  let harness = ModelHarness()
  harness.status = .authorized
  let connection = Connection(kind: .quark, name: "saved")
  try ConnectionRepository(location: harness.location).save([connection])
  let model = harness.model()
  model.connections.loginExpired?(Connection(kind: .quark))
  #expect(harness.notifications.isEmpty)
  model.connections.loginExpired?(connection)
  try await harness.notified.wait()
  #expect(model.connections.states[connection.id] == .needsLogin)
  #expect(harness.notifications.count == 1)
  model.connections.loginExpired?(connection)
  #expect(harness.notifications.count == 1)
}

@MainActor @Test func productionDiscardKeepsSavedSessionsAndDropsDraftSessions() throws {
  let harness = ModelHarness()
  let saved = Connection(kind: .pikPak)
  try ConnectionRepository(location: harness.location).save([saved])
  let model = harness.model()
  let original = model.pikPakSession(for: saved)
  model.discardUnsavedSessions(for: saved)
  #expect(original === model.pikPakSession(for: saved))
  let draft = Connection(kind: .pikPak)
  let transient = model.pikPakSession(for: draft)
  model.discardUnsavedSessions(for: draft)
  #expect(transient !== model.pikPakSession(for: draft))
}

private struct FailingModelProvider: RemoteFileProvider {
  let base = EditorLoginProvider()
  var capabilities: ProviderCapabilities { base.capabilities }
  func connect() async throws {
    try await base.connect()
    throw RemoteError.unauthorized
  }
  func disconnect() async { await base.disconnect() }
  func spaceInfo() async throws -> SpaceInfo { try await base.spaceInfo() }
  func list(_ path: RemotePath) async throws -> [RemoteItem] { throw RemoteError.unsupported }
  func stat(_ path: RemotePath) async throws -> RemoteItem { throw RemoteError.unsupported }
  func read(_ path: RemotePath, range: Range<Int64>?) async throws -> AsyncThrowingStream<
    Data, Error
  > { throw RemoteError.unsupported }
  func write(_ path: RemotePath, from localFile: URL) async throws { throw RemoteError.unsupported }
  func makeDirectory(_ path: RemotePath) async throws { throw RemoteError.unsupported }
  func remove(_ path: RemotePath, recursive: Bool) async throws { throw RemoteError.unsupported }
  func move(_ from: RemotePath, to: RemotePath) async throws { throw RemoteError.unsupported }
}

@MainActor @Test func productionConnectionFailureAlwaysReleasesProvider() async throws {
  let provider = FailingModelProvider()
  let model = ModelHarness().model(provider: provider)
  let test = try #require(model.connections.testRemote)
  await #expect(throws: RemoteError.self) { try await test(Connection(kind: .quark)) }
  #expect(await provider.base.disconnects == 1)
}

@MainActor @Test func productionLogPresentationUsesInjectedWorkspaceAndReportsDirectoryFailure()
  async throws
{
  let success = ModelHarness()
  let model = success.model()
  model.showLogs()
  try await success.didOpen.wait()
  #expect(success.opened.last == success.location.dataDirectory.appending(path: "Logs"))
  let failure = ModelHarness()
  try FileManager.default.createDirectory(
    at: failure.location.dataDirectory, withIntermediateDirectories: true)
  try Data("blocked".utf8).write(to: failure.location.dataDirectory.appending(path: "Logs"))
  let broken = failure.model()
  broken.showLogs()
  try await failure.presented.wait()
  #expect(failure.alerts.first?.count == 3)
  #expect(failure.copied.count == 1)
  #expect(failure.opened.isEmpty)
}

@MainActor @Test func productionCapabilitiesComeFromConnectedProviderAndExpireAfterAddressEdit()
  async throws
{
  let provider = EditorLoginProvider()
  let model = ModelHarness().model(provider: provider)
  var connection = Connection(kind: .quark)
  #expect(model.providerCapabilities(for: connection) == nil)
  let test = try #require(model.connections.testRemote)
  _ = try await test(connection)
  let capabilities = try #require(model.providerCapabilities(for: connection))
  #expect(ProviderAccess.isReadOnly(capabilities))
  connection.params["account"] = "different"
  #expect(model.providerCapabilities(for: connection) == nil)
  #expect(!ProviderAccess.isReadOnly(nil))
  #expect(
    !ProviderAccess.isReadOnly(
      ProviderCapabilities(
        canWrite: false, canRename: false, canMove: false, canDelete: true, supportsRangeRead: true)
    ))
}

@MainActor @Test func demoCapabilitiesNeverConstructRealProviders() {
  let model = AppModel(
    options: RuntimeOptions(environment: ["DISKIT_DEMO": "1", "DISKIT_DEMO_STATE": "types"]))
  #expect(ProviderAccess.isReadOnly(model.providerCapabilities(for: Connection(kind: .lanzou))))
  #expect(!ProviderAccess.isReadOnly(model.providerCapabilities(for: Connection(kind: .smb))))
}

// 设备询问：换个 USB 口仍认得出同一台；“不用了”只管这次插着，拔掉后忘掉，重新启动也不记得
@MainActor @Test func declinedDevicePromptLastsUntilUnplugged() throws {
  let harness = ModelHarness()
  let model = harness.model()
  let phone = DiscoveredItem(
    id: "usb:usb:1", kind: .androidUSB, title: "Xiaomi 17", subtitle: "",
    connection: Connection(kind: .androidUSB, name: "Xiaomi 17", params: ["serial": "564d", "deviceID": "564d"]),
    pairingSelection: nil)
  let otherPort = DiscoveredItem(
    id: "usb:usb:2", kind: .androidUSB, title: "Xiaomi 17", subtitle: "",
    connection: phone.connection, pairingSelection: nil)
  #expect(DevicePrompt.key(phone) == DevicePrompt.key(otherPort))
  let noSerial = DiscoveredItem(
    id: "camera-usb:9", kind: .cameraUSB, title: "Camera", subtitle: "",
    connection: Connection(kind: .cameraUSB, name: "Camera", params: ["deviceID": "9", "serial": ""]),
    pairingSelection: nil)
  #expect(DevicePrompt.key(noSerial) == "camera-usb:9")
  model.declineDevicePrompt(phone)
  #expect(model.declinedDevices.contains(DevicePrompt.key(phone)))
  #expect(harness.model().declinedDevices.isEmpty)
  // 测试环境里没有插着的设备，刷新时等同于拔掉
  model.refreshDevicePrompts()
  #expect(model.declinedDevices.isEmpty)
}

private let leaf5 = MTPDevice(serial: "1058481e", name: "Leaf5", registryID: 7, locationID: 20)

// 插上没添加的设备只通知一次；拔掉时收回通知，再插上重新通知
@MainActor @Test func pluggedDeviceIsAnnouncedOnceUntilUnplugged() async throws {
  let harness = ModelHarness()
  harness.status = .authorized
  let model = harness.model()
  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  let key = DevicePrompt.key(try #require(model.devicePrompt))
  #expect(key == ConnectionKind.androidMTP.rawValue + ":1058481e")
  try await harness.notified.wait()
  let request = try #require(harness.notifications.first)
  #expect(request.identifier == DevicePrompt.notificationID(key))
  #expect(request.content.categoryIdentifier == DevicePrompt.category)
  #expect(request.content.userInfo[DevicePrompt.keyInfo] as? String == key)
  model.refreshDevicePrompts()
  for _ in 0..<50 { await Task.yield() }
  #expect(harness.notifications.count == 1)

  harness.devices = DiscoveredDeviceSnapshot()
  model.refreshDevicePrompts()
  #expect(model.devicePrompt == nil)
  #expect(harness.removedNotifications == [DevicePrompt.notificationID(key)])

  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  for _ in 0..<100 where harness.notifications.count < 2 { await Task.yield() }
  #expect(harness.notifications.count == 2)
}

// 点“不用了”后这次插着不再问，也不再发通知；拔掉再插上重新问
@MainActor @Test func declinedDeviceIsAskedAgainAfterReplug() async throws {
  let harness = ModelHarness()
  harness.status = .authorized
  let model = harness.model()
  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  let item = try #require(model.devicePrompt)
  let key = DevicePrompt.key(item)
  try await harness.notified.wait()
  model.declineDevicePrompt(item)
  #expect(model.devicePrompt == nil)
  #expect(harness.removedNotifications.contains(DevicePrompt.notificationID(key)))
  model.refreshDevicePrompts()
  for _ in 0..<50 { await Task.yield() }
  #expect(model.devicePrompt == nil)
  #expect(harness.notifications.count == 1)

  harness.devices = DiscoveredDeviceSnapshot()
  model.refreshDevicePrompts()
  #expect(model.declinedDevices.isEmpty)
  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  #expect(model.devicePrompt?.id == item.id)
  for _ in 0..<100 where harness.notifications.count < 2 { await Task.yield() }
  #expect(harness.notifications.count == 2)
}

// 同意添加：保存成插上自动连接的位置并收回通知；这台还在连接时点别的设备不会同时添加
@MainActor @Test func acceptingDevicePromptSavesAutoMountLocation() async throws {
  let harness = ModelHarness()
  let model = harness.model(provider: EditorLoginProvider())
  let pixel = MTPDevice(serial: "9ab", name: "Pixel 9", registryID: 8, locationID: 30)
  harness.devices.mtp = [leaf5, pixel]
  model.refreshDevicePrompts()
  let first = try #require(model.discoveredItems.first { $0.title == "Leaf5" })
  let second = try #require(model.discoveredItems.first { $0.title == "Pixel 9" })
  let key = DevicePrompt.key(first)
  model.acceptDevicePrompt(first)
  #expect(model.mountingPromptDevice == key)
  #expect(harness.removedNotifications == [DevicePrompt.notificationID(key)])
  model.acceptDevicePrompt(second)
  for _ in 0..<200 where model.mountingPromptDevice != nil { await Task.yield() }
  #expect(model.mountingPromptDevice == nil)
  #expect(model.devicePromptErrors.isEmpty)
  #expect(model.connections.connections.count == 1)
  let saved = try #require(model.connections.connections.first)
  #expect(saved.kind == .androidMTP)
  #expect(saved.autoMount)
  #expect(saved.name == "Leaf5")
  #expect(saved.params == first.connection?.params)
  // 保存后不再出现在已发现和提醒里
  #expect(model.discoveredItems.map(\.title) == ["Pixel 9"])
  #expect(model.devicePrompt?.title == "Pixel 9")
}

// 通知上的按钮按设备 key 找设备；已拔掉或已点过“不用了”的不响应
@MainActor @Test func notificationButtonsActOnPluggedDeviceByKey() async throws {
  let harness = ModelHarness()
  let model = harness.model(provider: EditorLoginProvider())
  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  let key = DevicePrompt.key(try #require(model.devicePrompt))
  model.respondToDevicePrompt(key: ConnectionKind.androidMTP.rawValue + ":unplugged", accept: true)
  #expect(model.mountingPromptDevice == nil)
  model.respondToDevicePrompt(key: key, accept: false)
  #expect(model.declinedDevices == [key])
  model.respondToDevicePrompt(key: key, accept: true)
  #expect(model.mountingPromptDevice == nil)

  harness.devices = DiscoveredDeviceSnapshot()
  model.refreshDevicePrompts()
  harness.devices.mtp = [leaf5]
  model.refreshDevicePrompts()
  model.respondToDevicePrompt(key: key, accept: true)
  #expect(model.mountingPromptDevice == key)
  for _ in 0..<200 where model.mountingPromptDevice != nil { await Task.yield() }
  #expect(model.connections.connections.map(\.kind) == [.androidMTP])
}

// 设备不在、或设备还没报出不同于产品名的型号时，不改位置名
@MainActor @Test func adoptingModelNameNeedsPluggedDeviceWithModel() throws {
  let harness = ModelHarness()
  let model = harness.model()
  let product = "LAGOON-MTP _SN:1058481E"
  var connection = Connection(
    kind: .androidMTP, name: product, params: ["serial": "1058481e", "deviceID": "1058481e"])
  try model.adoptDeviceModelName(&connection)
  #expect(connection.name == product)
  harness.devices.mtp = [MTPDevice(serial: "1058481e", name: product, registryID: 7, locationID: 20)]
  try model.adoptDeviceModelName(&connection)
  #expect(connection.name == product)
}

@MainActor @Test func pendingUploadsNotifyOnlyWhenMoreFilesFail() async throws {
  let harness = ModelHarness()
  harness.status = .authorized
  let connection = Connection(kind: .quark, name: "夸克网盘")
  try ConnectionRepository(location: harness.location).save([connection])
  let model = harness.model()
  let file = PendingUploads.file(dataDirectory: harness.location.dataDirectory, connectionID: connection.id)
  func publish(_ paths: [String]) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(paths).write(to: file)
  }
  try publish(["/a.txt"])
  model.pendingUploadsChanged(connection.id)
  try await harness.notified.wait()
  #expect(harness.notifications.count == 1)
  #expect(harness.notifications[0].content.title.contains("夸克网盘"))
  // 数目没变或变少都不再提醒
  model.pendingUploadsChanged(connection.id)
  try publish([])
  model.pendingUploadsChanged(connection.id)
  for _ in 0..<20 { await Task.yield() }
  #expect(harness.notifications.count == 1)
  try publish(["/a.txt", "/b.txt"])
  model.pendingUploadsChanged(connection.id)
  try await harness.notified.wait()
  #expect(harness.notifications.count == 2)
  try? FileManager.default.removeItem(
    at: harness.location.dataDirectory.deletingLastPathComponent())
}
