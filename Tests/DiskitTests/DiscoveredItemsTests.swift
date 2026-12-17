import ADB
import CameraUSB
import Core
import Foundation
import Testing

private func mtp(_ serial: String, _ name: String, location: UInt32, registry: UInt64 = 1, adb: Bool = false)
  -> MTPDevice
{
  MTPDevice(serial: serial, name: name, registryID: registry, locationID: location, hasADB: adb)
}

// 同时开着 USB 调试和文件传输的设备只按 ADB 列一次；只开文件传输的按 MTP 列
@Test func deviceWithDebuggingIsListedOnlyAsADB() throws {
  let devices = DiscoveredDeviceSnapshot(
    usb: [ADBDevice(serial: "A1", name: "Pixel", registryID: 1, locationID: 10)],
    mtp: [mtp("A1", "Pixel", location: 10, registry: 2, adb: true), mtp("B2", "Leaf5", location: 20, registry: 3)])
  let items = DiscoveredItems.make(devices, saved: [])
  #expect(items.count == 2)
  let transfer = try #require(items.first { $0.kind == .androidMTP })
  #expect(transfer.title == "Leaf5")
  #expect(transfer.subtitle == L("USB 文件传输"))
  #expect(transfer.connection?.kind == .androidMTP)
  #expect(transfer.connection?.params == ["serial": "B2", "deviceID": "B2"])
  let debugging = try #require(items.first { $0.kind == .androidUSB })
  #expect(debugging.title == "Pixel")
  #expect(debugging.connection?.params == ["serial": "A1", "deviceID": "A1"])
}

// 只有保存过的文件传输位置才算已添加；按 USB 调试保存过、后来关了调试的设备仍要能按文件传输再加
@Test func onlySavedTransferLocationHidesTransferDevice() throws {
  let devices = DiscoveredDeviceSnapshot(mtp: [mtp("B2", "Leaf5", location: 20)])
  let viaDebugging = Connection(kind: .androidUSB, params: ["serial": "B2", "deviceID": "B2"])
  #expect(DiscoveredItems.make(devices, saved: [viaDebugging]).map(\.kind) == [.androidMTP])
  let viaTransfer = Connection(kind: .androidMTP, params: ["serial": "B2", "deviceID": "B2"])
  #expect(DiscoveredItems.make(devices, saved: [viaTransfer]).isEmpty)

  // 没有序列号的设备按物理位置认
  let anonymous = DiscoveredDeviceSnapshot(mtp: [mtp("", "Android", location: 30)])
  let params = try #require(DiscoveredItems.make(anonymous, saved: []).first?.connection?.params)
  #expect(params == ["serial": "", "deviceID": "mtp:30", "usbLocationID": "30"])
  let saved = Connection(kind: .androidMTP, params: params)
  #expect(DiscoveredItems.make(anonymous, saved: [saved]).isEmpty)
}

// 两台序列号相同的设备：各自按物理位置保存，连接时能唯一选中，保存一台不会把另一台也藏起来
@Test func duplicateSerialTransferDevicesUsePhysicalLocation() throws {
  let first = mtp("same", "Leaf5", location: 10, registry: 1)
  let second = mtp("same", "Leaf5", location: 20, registry: 2)
  let devices = DiscoveredDeviceSnapshot(mtp: [first, second])
  let items = DiscoveredItems.make(devices, saved: [])
  #expect(Set(items.map(\.id)) == ["mtp:mtp:10", "mtp:mtp:20"])
  for device in [first, second] {
    let item = try #require(items.first { $0.id == "mtp:" + device.id })
    let params = try #require(item.connection?.params)
    #expect(params["usbLocationID"] == String(device.locationID))
    #expect(try MTPUSB.select(params: params, devices: devices.mtp) == device)
  }
  let savedFirst = try #require(items.first { $0.id == "mtp:mtp:10" }?.connection)
  #expect(DiscoveredItems.make(devices, saved: [savedFirst]).map(\.id) == ["mtp:mtp:20"])
}

// 先按类型（手机、局域网、相机）再按名称自然排序
@Test func discoveredItemsSortByKindThenTitle() {
  let devices = DiscoveredDeviceSnapshot(
    cameras: [CameraUSBDevice(id: "c1", serial: "", name: "GR IV", vendorID: 0, productID: 0)],
    usb: [
      ADBDevice(serial: "p10", name: "Pixel 10", registryID: 1, locationID: 1),
      ADBDevice(serial: "p9", name: "Pixel 9", registryID: 2, locationID: 2),
    ],
    smb: [
      DiscoveredSMB(id: "s2", name: "Office", host: "10.0.0.8"),
      DiscoveredSMB(id: "s1", name: "NAS", host: "nas.local"),
    ])
  let items = DiscoveredItems.make(devices, saved: [])
  #expect(items.map(\.title) == ["Pixel 9", "Pixel 10", "NAS", "Office", "GR IV"])
  #expect(items.last?.subtitle == L("USB 相机"))
  #expect(items.last?.connection?.params == ["deviceID": "c1", "serial": ""])
}

// 手机不分 USB 调试、文件传输、Wi‑Fi 都在同一组里按名称排，不能因为连接方式不同就各排各的
@Test func phonesSortByTitleAcrossTransports() {
  let devices = DiscoveredDeviceSnapshot(
    usb: [
      ADBDevice(serial: "z", name: "Zenfone", registryID: 1, locationID: 1),
      ADBDevice(serial: "a", name: "Aquos", registryID: 2, locationID: 2),
    ],
    mtp: [mtp("l", "Leaf5", location: 3, registry: 3)],
    wireless: [WirelessDevice(name: "Moto-Pair", type: .pairing)])
  #expect(
    DiscoveredItems.make(devices, saved: []).map(\.title)
      == ["Aquos", "Leaf5", "Moto-Pair", "Zenfone"])
}

// 同一台手机的配对服务和连接服务合并成一项；只有配对服务时没有可连接的 GUID
@Test func wirelessServicesOfOnePhoneMergeIntoOneItem() throws {
  let pairing = WirelessDevice(name: "adb-R5CX12-Xy98Zw", type: .pairing)
  let connect = WirelessDevice(name: "adb-R5CX12-Ab12Cd", type: .connect)
  let pairOnly = WirelessDevice(name: "Pixel-Pair", type: .pairing)
  let items = DiscoveredItems.make(
    DiscoveredDeviceSnapshot(wireless: [pairing, connect, pairOnly]), saved: [])
  #expect(items.count == 2)
  let phone = try #require(items.first { $0.id == "wifi:R5CX12" })
  #expect(phone.title == LF("Android 手机 · %@", "R5CX12"))
  #expect(phone.subtitle == L("Wi‑Fi 无线调试") + " · " + L("可配对") + L(" · ") + L("可连接"))
  #expect(phone.connection?.params == ["guid": "adb-R5CX12-Ab12Cd"])
  #expect(phone.pairingSelection == pairing.id)
  let other = try #require(items.first { $0.id == "wifi:Pixel-Pair" })
  #expect(other.title == "Pixel-Pair")
  #expect(other.subtitle == L("Wi‑Fi 无线调试") + " · " + L("可配对"))
  #expect(other.connection?.params == [:])
}

// 保存过的无线手机换了端口、GUID 后缀或只剩配对服务，都按序列号认出来
@Test(arguments: ["adb-R5CX12-Ab12Cd", "adb-R5CX12-Zz00Zz"])
func savedWirelessPhoneIsHidden(guid: String) {
  let saved = [Connection(kind: .androidWiFi, params: ["guid": guid])]
  let connect = WirelessDevice(name: "adb-R5CX12-Ab12Cd", type: .connect)
  let pairing = WirelessDevice(name: "adb-R5CX12-Xy98Zw", type: .pairing)
  #expect(DiscoveredItems.make(DiscoveredDeviceSnapshot(wireless: [connect]), saved: saved).isEmpty)
  #expect(DiscoveredItems.make(DiscoveredDeviceSnapshot(wireless: [pairing]), saved: saved).isEmpty)
  let stranger = WirelessDevice(name: "adb-OTHER1-Ab12Cd", type: .connect)
  #expect(
    DiscoveredItems.make(DiscoveredDeviceSnapshot(wireless: [stranger]), saved: saved).map(\.id)
      == ["wifi:OTHER1"])
}

// 保存过的共享按 Bonjour 标识或主机名隐藏；没解析出主机名时副标题用服务名
@Test func savedSMBHostsAreHidden() {
  let byHost = DiscoveredSMB(id: "b1", name: "NAS", host: "nas.local")
  let byBonjour = DiscoveredSMB(id: "b2", name: "Mac mini", host: nil)
  let fresh = DiscoveredSMB(id: "b3", name: "Office", host: "10.0.0.8")
  let saved = [
    Connection(kind: .smb, params: ["host": "nas.local"]),
    Connection(kind: .smb, params: ["bonjourID": "b2"]),
    Connection(kind: .webdav, params: ["host": "10.0.0.8"]),
  ]
  let items = DiscoveredItems.make(
    DiscoveredDeviceSnapshot(smb: [byHost, byBonjour, fresh]), saved: saved)
  #expect(items.map(\.id) == ["smb:b3"])
  #expect(items[0].subtitle == L("局域网") + " · 10.0.0.8")
  #expect(items[0].connection?.params == ["bonjourID": "b3", "host": "10.0.0.8"])
  let unresolved = DiscoveredItems.make(DiscoveredDeviceSnapshot(smb: [byBonjour]), saved: [])
  #expect(unresolved[0].subtitle == L("局域网") + " · Mac mini")
  #expect(unresolved[0].connection?.params == ["bonjourID": "b2"])
}

// 位置名还是自动填的 USB 产品名时才改成设备报的型号；用户起的名字、别的类型、型号没变都不动
@Test func adoptedNameOnlyReplacesAutomaticProductName() {
  let product = "LAGOON-MTP _SN:1058481E"
  let automatic = Connection(kind: .androidMTP, name: product)
  #expect(DevicePrompt.adoptedName(automatic, productName: product, model: "Leaf5") == "Leaf5")
  #expect(
    DevicePrompt.adoptedName(
      Connection(kind: .androidMTP, name: "我的阅读器"), productName: product, model: "Leaf5") == nil)
  #expect(
    DevicePrompt.adoptedName(
      Connection(kind: .androidUSB, name: product), productName: product, model: "Leaf5") == nil)
  #expect(DevicePrompt.adoptedName(automatic, productName: product, model: product) == nil)
}
