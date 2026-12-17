import Core
import Foundation
import Testing

@testable import ADB

// MARK: 设备标识与选择

@Test func mtpDeviceIdentityPrefersPhysicalLocation() {
  #expect(MTPDevice(serial: "s", name: "A", registryID: 9, locationID: 0x1400).id == "mtp:5120")
  #expect(MTPDevice(serial: "s", name: "A", registryID: 9).id == "mtp-registry:9")
}

@Test func mtpConnectionParametersUseSerialOnlyWhenUnique() {
  let only = MTPDevice(serial: "1058481e", name: "Leaf5", registryID: 1, locationID: 10)
  #expect(only.connectionParameters(in: [only]) == ["serial": "1058481e", "deviceID": "1058481e"])
  let twin = MTPDevice(serial: "1058481e", name: "Leaf5", registryID: 2, locationID: 20)
  #expect(
    twin.connectionParameters(in: [only, twin])
      == ["serial": "1058481e", "deviceID": "mtp:20", "usbLocationID": "20"])
  let anonymous = MTPDevice(serial: "", name: "Android", registryID: 3)
  #expect(anonymous.connectionParameters(in: [anonymous]) == ["serial": "", "deviceID": "mtp-registry:3"])
}

@Test func duplicateMTPSerialRequiresPhysicalSelection() throws {
  let devices = [
    MTPDevice(serial: "same", name: "A", registryID: 1, locationID: 10),
    MTPDevice(serial: "same", name: "B", registryID: 2, locationID: 20),
  ]
  #expect(throws: RemoteError.posix(EEXIST)) {
    try MTPUSB.select(params: ["serial": "same"], devices: devices)
  }
  for device in devices {
    #expect(try MTPUSB.select(params: device.connectionParameters(in: devices), devices: devices) == device)
  }
  // 两台序列号一样时不能拿序列号当“插着”的依据，只认物理位置
  #expect(MTPUSB.availableIdentifiers(in: devices) == ["mtp:10", "mtp:20"])
}

@Test func uniqueMTPSerialSurvivesUSBPortChange() throws {
  let old = MTPDevice(serial: "one", name: "A", registryID: 1, locationID: 10)
  let new = MTPDevice(serial: "one", name: "A", registryID: 2, locationID: 20)
  #expect(try MTPUSB.select(params: old.connectionParameters(in: [old]), devices: [new]) == new)
  #expect(MTPUSB.availableIdentifiers(in: [new]) == ["mtp:20", "one"])
}

@Test func mtpSelectionWithoutSerialUsesSavedPhysicalIdentity() throws {
  let located = MTPDevice(serial: "", name: "A", registryID: 1, locationID: 10)
  let unlocated = MTPDevice(serial: "", name: "B", registryID: 2)
  let devices = [located, unlocated]
  #expect(try MTPUSB.select(params: located.connectionParameters(in: devices), devices: devices) == located)
  #expect(try MTPUSB.select(params: unlocated.connectionParameters(in: devices), devices: devices) == unlocated)
  // 拔掉换了位置：按位置找不到就是没插着
  #expect(throws: RemoteError.notConnected) {
    try MTPUSB.select(params: ["serial": "", "deviceID": "mtp:20", "usbLocationID": "20"], devices: devices)
  }
}

@Test func mtpSelectionRejectsBrokenParameters() {
  let device = MTPDevice(serial: "one", name: "A", registryID: 1, locationID: 10)
  for location in ["0", "abc", "-1"] {
    #expect(throws: RemoteError.invalidPath) {
      try MTPUSB.select(params: ["serial": "one", "usbLocationID": location], devices: [device])
    }
  }
  #expect(throws: RemoteError.invalidPath) { try MTPUSB.select(params: [:], devices: [device]) }
  #expect(throws: RemoteError.notConnected) {
    try MTPUSB.select(params: ["serial": "two"], devices: [device])
  }
}

// 按位置保存时序列号也要对得上：同一个口换插了别的设备，不能连到它
@Test func mtpLocationMatchAlsoChecksSerial() {
  let saved = MTPDevice(serial: "one", name: "A", registryID: 1, locationID: 10)
  let other = MTPDevice(serial: "two", name: "B", registryID: 2, locationID: 10)
  #expect(throws: RemoteError.notConnected) {
    try MTPUSB.select(params: ["serial": "one", "deviceID": "mtp:10", "usbLocationID": "10"], devices: [other])
  }
  #expect(throws: RemoteError.notConnected) {
    try MTPUSB.select(params: ["serial": "one", "deviceID": saved.id], devices: [other])
  }
}

@Test func namedMTPDeviceKeepsUSBProductName() {
  let device = MTPDevice(
    serial: "1058481e", name: "LAGOON-MTP _SN:1058481E", registryID: 4, locationID: 8, hasADB: true)
  let named = device.named("Leaf5")
  #expect(named.name == "Leaf5")
  #expect(named.productName == "LAGOON-MTP _SN:1058481E")
  #expect(named.id == device.id && named.serial == device.serial && named.hasADB)
  // 改两次名，productName 仍是 USB 里的原名
  #expect(named.named("Leaf 5").productName == "LAGOON-MTP _SN:1058481E")
}

// MARK: 按 USB 位置把接口归成设备

private func record(
  _ location: UInt32, _ interface: MTPUSB.Interface, vendor: Int = 0x18d1, registry: UInt64 = 1,
  serial: String = "s", name: String = "Phone"
) -> MTPUSB.InterfaceRecord {
  MTPUSB.InterfaceRecord(
    location: location, interface: interface, vendorID: vendor, registryID: registry, serial: serial,
    productName: name)
}

private let mtpInterface = MTPUSB.Interface(interfaceClass: 0xff, subclass: 0xff, protocolCode: 0, name: "MTP")
private let adbInterface = MTPUSB.Interface(interfaceClass: 0xff, subclass: 0x42, protocolCode: 1, name: "ADB Interface")
private let ptpInterface = MTPUSB.Interface(interfaceClass: 6, subclass: 1, protocolCode: 1, name: "")
private let keyboard = MTPUSB.Interface(interfaceClass: 3, subclass: 1, protocolCode: 1, name: "Keyboard")

@Test func mtpScanGroupsInterfacesByDevice() {
  let devices = MTPUSB.devices(from: [
    record(30, keyboard, registry: 99),
    // 文件传输和 USB 调试都开着：只算一台，记下有 ADB
    record(10, adbInterface, registry: 11, serial: "both"),
    record(10, mtpInterface, registry: 12, serial: "both", name: "Pixel 8"),
    // 只开 USB 调试：不归 MTP 管
    record(20, adbInterface, registry: 21),
    // 同一台设备报了两个文件传输接口：用第一个
    record(40, ptpInterface, vendor: 0x2717, registry: 41, serial: "mi", name: "Xiaomi"),
    record(40, mtpInterface, vendor: 0x2717, registry: 42, serial: "mi", name: "Xiaomi"),
    // 设备没给产品名
    record(50, mtpInterface, registry: 51, serial: "", name: ""),
    // 相机走标准相机类，不是安卓厂商，不算
    record(60, ptpInterface, vendor: 0x04b0, registry: 61),
  ])
  #expect(
    devices == [
      MTPDevice(serial: "both", name: "Pixel 8", registryID: 12, locationID: 10, hasADB: true),
      MTPDevice(serial: "mi", name: "Xiaomi", registryID: 41, locationID: 40),
      MTPDevice(serial: "", name: "Android", registryID: 51, locationID: 50),
    ])
}

// 接口出现的顺序不固定：先报 MTP 后报 ADB 也要认成同一台、带上 hasADB
@Test func mtpScanNoticesADBListedAfterTransfer() {
  let devices = MTPUSB.devices(from: [
    record(10, mtpInterface, registry: 12), record(20, mtpInterface, registry: 22),
    record(10, adbInterface, registry: 11),
  ])
  #expect(devices.map(\.locationID) == [10, 20])
  #expect(devices.map(\.hasADB) == [true, false])
  #expect(devices[0].registryID == 12)
}

// MARK: 发现流程

@MainActor private final class FakeMTPSource: MTPDiscoverySource {
  var listed: [MTPDevice] = []
  var models: [UInt64: String] = [:]
  var startError: (any Error)?
  var scanError: (any Error)?
  private(set) var asked: [UInt64] = []
  private(set) var stops = 0
  private var changed: (@MainActor () -> Void)?
  func start(changed: @escaping @MainActor () -> Void) throws {
    if let startError { throw startError }
    self.changed = changed
  }
  func stop() { stops += 1 }
  func devices() throws -> [MTPDevice] {
    if let scanError { throw scanError }
    return listed
  }
  func model(of device: MTPDevice) async -> String? {
    asked.append(device.registryID)
    await Task.yield()
    return models[device.registryID]
  }
  // 模拟系统发来插拔通知
  func plug() { changed?() }
}

// 每次公布的设备列表按顺序取出来，最多等 2 秒
@MainActor private final class Updates {
  private var received: [[MTPDevice]] = []
  private var taken = 0
  init(_ discovery: MTPDiscovery) { discovery.changed = { [weak self] in self?.received.append($0) } }
  var count: Int { received.count }
  func next() async throws -> [MTPDevice] {
    let deadline = ContinuousClock.now + .seconds(2)
    while received.count <= taken {
      guard ContinuousClock.now < deadline else { throw RemoteError.posix(ETIMEDOUT) }
      try await Task.sleep(for: .milliseconds(1))
    }
    taken += 1
    return received[taken - 1]
  }
}

private let leaf = MTPDevice(
  serial: "1058481e", name: "LAGOON-MTP _SN:1058481E", registryID: 7, locationID: 0x100)
private let pixel = MTPDevice(
  serial: "pixel", name: "Pixel 8", registryID: 8, locationID: 0x200, hasADB: true)

// 问型号和连接靠进程级的静态状态互斥，这组测试要一个个跑
@Suite(.serialized) @MainActor struct MTPDiscoveryFlowTests {
  // 第一次扫描就算没有设备也要通知：上层靠它知道“已经扫过、确实没插”
  @Test func reportsFirstEmptyScanAndStopsCleanly() async throws {
    let source = FakeMTPSource()
    let discovery = MTPDiscovery(source: source)
    let updates = Updates(discovery)
    discovery.start()
    discovery.start()
    #expect(try await updates.next() == [])
    // 没变化的插拔通知不重复公布
    source.plug()
    #expect(updates.count == 1)
    discovery.stop()
    discovery.stop()
    #expect(try await updates.next() == [])
    #expect(source.stops == 1)
    // 停下后迟到的通知不再扫描
    source.listed = [leaf]
    source.plug()
    #expect(updates.count == 2 && discovery.devices.isEmpty)
  }

  // 新插上的文件传输设备先问型号再公布；开着 USB 调试的不问（它在 ADB 里列着）
  @Test func namesNewDevicesBeforePublishing() async throws {
    let source = FakeMTPSource()
    source.listed = [leaf, pixel]
    source.models = [7: "Leaf5", 8: "Pixel 8 Pro"]
    let discovery = MTPDiscovery(source: source)
    let updates = Updates(discovery)
    discovery.start()
    #expect(updates.count == 0)
    let devices = try await updates.next()
    #expect(devices.map(\.name) == ["Leaf5", "Pixel 8"])
    #expect(devices[0].productName == "LAGOON-MTP _SN:1058481E")
    #expect(source.asked == [7])
    // 问过的设备再插拔不重复问
    source.plug()
    #expect(source.asked == [7])
    discovery.stop()
  }

  // 设备睡着问不到：先用 USB 名公布，过一会儿再问，问到了改名
  @Test func retriesModelWhenDeviceDoesNotAnswer() async throws {
    let source = FakeMTPSource()
    source.listed = [leaf]
    let discovery = MTPDiscovery(source: source, retryDelay: .milliseconds(50))
    let updates = Updates(discovery)
    discovery.start()
    #expect(try await updates.next().map(\.name) == ["LAGOON-MTP _SN:1058481E"])
    source.models[7] = "Leaf5"
    #expect(try await updates.next().map(\.name) == ["Leaf5"])
    // 机器忙时重试可能多来一轮，至少问了两次且只问这台
    #expect(source.asked.count >= 2 && source.asked.allSatisfy { $0 == 7 })
    discovery.stop()
  }

  // 正在连接时不去问型号（会和连接抢接口），连接结束后再补问
  @Test func waitsForConnectionBeforeProbing() async throws {
    let source = FakeMTPSource()
    source.listed = [leaf]
    source.models[7] = "Leaf5"
    let discovery = MTPDiscovery(source: source, retryDelay: .milliseconds(20))
    let updates = Updates(discovery)
    let (entered, enter) = AsyncStream<Void>.makeStream()
    let (gate, release) = AsyncStream<Void>.makeStream()
    let connection = Task { @MainActor in
      try await MTPDiscovery.connecting {
        enter.yield()
        for await _ in gate {}
      }
    }
    for await _ in entered { break }
    discovery.start()
    #expect(try await updates.next().map(\.name) == ["LAGOON-MTP _SN:1058481E"])
    #expect(source.asked.isEmpty)
    release.finish()
    try await connection.value
    #expect(try await updates.next().map(\.name) == ["Leaf5"])
    #expect(source.asked == [7])
    discovery.stop()
  }

  // 正在问型号时开始连接：先等这一轮问完再连
  @Test func connectionWaitsForRunningProbe() async throws {
    let source = FakeMTPSource()
    source.listed = [leaf]
    source.models[7] = "Leaf5"
    let discovery = MTPDiscovery(source: source)
    let updates = Updates(discovery)
    discovery.start()
    let seen = try await MTPDiscovery.connecting { source.asked }
    #expect(seen == [7])
    #expect(try await updates.next().map(\.name) == ["Leaf5"])
    discovery.stop()
  }

  // 连上后设备报了型号：补上名字；空白型号和没变的型号不触发更新
  @Test func learnsModelReportedAfterConnecting() async throws {
    let source = FakeMTPSource()
    source.listed = [leaf]
    let discovery = MTPDiscovery(source: source, retryDelay: .seconds(60))
    let updates = Updates(discovery)
    discovery.start()
    #expect(try await updates.next().map(\.name) == ["LAGOON-MTP _SN:1058481E"])
    let params = leaf.connectionParameters(in: [leaf])
    discovery.learn(model: "  \n", for: params)
    discovery.learn(model: "Leaf5", for: ["serial": "other"])
    #expect(updates.count == 1)
    discovery.learn(model: " Leaf5 ", for: params)
    #expect(try await updates.next().map(\.name) == ["Leaf5"])
    discovery.learn(model: "Leaf5", for: params)
    #expect(updates.count == 2)
    discovery.stop()
    #expect(try await updates.next() == [])
  }

  @Test func classifiesStartAndScanFailures() async throws {
    let source = FakeMTPSource()
    source.startError = RemoteError.posix(EACCES)
    let discovery = MTPDiscovery(source: source)
    let updates = Updates(discovery)
    discovery.start()
    #expect(discovery.issue == .permissionDenied)
    #expect(source.stops == 1)
    source.startError = nil
    source.scanError = RemoteError.posix(EIO)
    discovery.start()
    #expect(discovery.issue == .failed)
    #expect(updates.count == 0)
    source.scanError = nil
    source.plug()
    #expect(discovery.issue == nil)
    #expect(try await updates.next() == [])
    discovery.stop()
  }
}
