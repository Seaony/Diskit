import ADB
import CameraUSB
import Core
import Foundation

struct DiscoveredItem: Identifiable {
  let id: String
  let kind: ConnectionKind
  let title: String
  let subtitle: String
  let connection: Connection?
  let pairingSelection: String?
}

struct MergedWirelessDevice {
  let key: String
  let pairing: WirelessDevice?
  let connect: WirelessDevice?
  var serviceName: String { connect?.name ?? pairing?.name ?? key }
}

// 各发现来源此刻看到的设备
struct DiscoveredDeviceSnapshot {
  var cameras: [CameraUSBDevice] = []
  var usb: [ADBDevice] = []
  var mtp: [MTPDevice] = []
  var wireless: [WirelessDevice] = []
  var smb: [DiscoveredSMB] = []
}

enum DiscoveredItems {
  private static func merged(_ wireless: [WirelessDevice]) -> [MergedWirelessDevice] {
    let grouped = Dictionary(grouping: wireless) { device in
      WirelessSelection.serial(fromGUID: device.name) ?? device.name
    }
    return grouped.map { key, devices in
      MergedWirelessDevice(
        key: key,
        pairing: devices.first { $0.type == .pairing },
        connect: devices.first { $0.type == .connect })
    }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
  }

  // 已发现但还没保存的设备，按类型和名称排序
  static func make(_ devices: DiscoveredDeviceSnapshot, saved: [Connection]) -> [DiscoveredItem] {
    var items: [DiscoveredItem] = []

    for camera in devices.cameras
    where !PanelDiscoveryIdentity.isSavedDevice(saved, kinds: [.cameraUSB], id: camera.id, serial: camera.serial, serialIsUnique: devices.cameras.filter { $0.serial == camera.serial }.count == 1) {
      items.append(
        DiscoveredItem(
          id: "camera-usb:" + camera.id, kind: .cameraUSB, title: camera.name,
          subtitle: L("USB 相机"),
          connection: Connection(
            kind: .cameraUSB, name: camera.name, params: ["deviceID": camera.id, "serial": camera.serial]),
          pairingSelection: nil))
    }

    for device in devices.usb
    where !PanelDiscoveryIdentity.isSavedDevice(saved, kinds: [.androidUSB], id: device.id, serial: device.serial, serialIsUnique: devices.usb.filter { $0.serial == device.serial }.count == 1) {
      items.append(
        DiscoveredItem(
          id: "usb:" + device.id, kind: .androidUSB, title: device.name,
          subtitle: L("USB 数据线"),
          connection: Connection(
            kind: .androidUSB, name: device.name, params: device.connectionParameters(in: devices.usb)),
          pairingSelection: nil))
    }

    // 开着文件传输、没开 USB 调试的安卓设备：直接走 MTP。开了 USB 调试的已在上面按 ADB 列出
    // 只和已保存的文件传输位置比：按 USB 调试保存过、后来关了调试的设备也要能用文件传输再加一次
    for device in devices.mtp.filter({ !$0.hasADB })
    where !PanelDiscoveryIdentity.isSavedDevice(saved, kinds: [.androidMTP], id: device.id, serial: device.serial, serialIsUnique: devices.mtp.filter { $0.serial == device.serial }.count == 1) {
      items.append(
        DiscoveredItem(
          id: "mtp:" + device.id, kind: .androidMTP, title: device.name,
          subtitle: L("USB 文件传输"),
          connection: Connection(
            kind: .androidMTP, name: device.name,
            params: device.connectionParameters(in: devices.mtp)),
          pairingSelection: nil))
    }

    for device in merged(devices.wireless) where !isSaved(device, in: saved) {
      let connect = device.connect
      let pairing = device.pairing
      let title =
        WirelessSelection.serial(fromGUID: device.serviceName).map {
          LF("Android 手机 · %@", $0)
        }
        ?? device.serviceName
      let modes =
        [pairing == nil ? nil : L("可配对"), connect == nil ? nil : L("可连接")]
        .compactMap { $0 }.joined(separator: L(" · "))
      let connection = Connection(
        kind: .androidWiFi, name: title,
        params: connect.map { ["guid": $0.name] } ?? [:])
      items.append(
        DiscoveredItem(
          id: "wifi:" + device.key, kind: .androidWiFi, title: title, subtitle: L("Wi‑Fi 无线调试") + " · " + modes,
          connection: connection, pairingSelection: pairing?.id))
    }

    for device in devices.smb
    where !PanelDiscoveryIdentity.isSavedSMB(saved, id: device.id, host: device.host) {
      items.append(
        DiscoveredItem(
          id: "smb:" + device.id, kind: .smb, title: device.name,
          subtitle: L("局域网") + " · " + (device.host ?? device.name),
          connection: Connection(kind: .smb, name: device.name, params: ["bonjourID": device.id].merging(device.host.map { ["host": $0] } ?? [:]) { _, new in new }), pairingSelection: nil))
    }

    return items.sorted { lhs, rhs in
      // 按排序分组比，不按具体类型：USB 调试、文件传输、Wi‑Fi 的手机同组，只比 kind 会让组内顺序随插入先后乱跳
      if lhs.kind.sortOrder == rhs.kind.sortOrder {
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
      }
      return lhs.kind.sortOrder < rhs.kind.sortOrder
    }
  }

  private static func isSaved(_ device: MergedWirelessDevice, in saved: [Connection]) -> Bool {
    saved.contains { connection in
      guard connection.kind == .androidWiFi, let guid = connection.params["guid"] else {
        return false
      }
      if guid == device.serviceName { return true }
      let services = [device.pairing, device.connect].compactMap { $0 }
      return services.contains { WirelessSelection.matches(guid: guid, service: $0) }
        || WirelessSelection.serial(fromGUID: guid) == device.key
    }
  }
}

extension AppModel {
  var discoveredItems: [DiscoveredItem] {
    DiscoveredItems.make(discoveredDevices, saved: connections.connections)
  }
}

extension ConnectionKind {
  // 已发现设备按类型排序：手机、局域网、相机、网盘、对象存储
  var sortOrder: Int {
    switch self {
    case .androidUSB, .androidWiFi, .androidMTP: 0
    case .smb, .webdav, .webdavHTTPS, .nfs: 1
    case .cameraUSB: 2
    case .quark, .ucDrive, .tianyiDrive, .mobileCloud, .thunderDrive, .pikPak, .lanzou:
      3
    case .s3, .cloudflareR2, .aliyunOSS, .tencentCOS, .qiniuKodo, .minIO, .backblazeB2: 4
    }
  }
}
