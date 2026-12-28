// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

protocol ShellValueWritable {
    func write(into writer: inout ShellValueWriter)
}

@MainActor
protocol ShellDeviceSource: AnyObject {
    associatedtype Value: Equatable
    var value: Value? { get }
    var onChange: ((Value?) -> Void)? { get set }
    func setListening(_ listening: Bool)
}

@MainActor
final class ShellDevices {
    let inputSource: InputSourceController
    let privacy = PrivacyMonitor()
    let wifi: WiFiMonitor
    let wifiNetworks: WiFiNetworksMonitor
    let connection = ConnectionMonitor()
    let bluetooth: BluetoothMonitor
    let user = UserMonitor()
    let thermal = ThermalMonitor()
    let thaw: ThawMonitor
    let appearance = AppearanceMonitor()
    let brightness: ShellDisplayBrightness
    let nightShift: ShellNightShiftMonitor
    let spectrum: AudioSpectrumMonitor

    init(
        inputSource: InputSourceController = InputSourceController(),
        wifi: WiFiMonitor = WiFiMonitor(),
        wifiNetworks: WiFiNetworksMonitor = WiFiNetworksMonitor(),
        bluetooth: BluetoothMonitor = BluetoothMonitor(),
        brightness: ShellDisplayBrightness = ShellDisplayBrightness(),
        nightShift: ShellNightShiftMonitor = ShellNightShiftMonitor(),
        spectrum: AudioSpectrumMonitor = AudioSpectrumMonitor(),
        thaw: ThawMonitor = ThawMonitor()
    ) {
        self.inputSource = inputSource
        self.wifi = wifi
        self.wifiNetworks = wifiNetworks
        self.bluetooth = bluetooth
        self.brightness = brightness
        self.nightShift = nightShift
        self.spectrum = spectrum
        self.thaw = thaw
    }

    func perform(_ command: ShellWiFiCommand) {
        switch command {
        case .authorize: wifi.authorize()
        case .scan: wifiNetworks.scan()
        case let .join(id): wifiNetworks.join(id)
        }
    }
}

extension ShellDataFeed {
    func listenToDevices(_ devices: ShellDevices) {
        let active = started && !paused
        listen(devices.inputSource, active && demands(.inputSource), into: \.inputSource)
        listen(devices.privacy, started && demands(.privacy), into: \.privacy)
        listen(devices.wifi, active && demands(.wifi), into: \.wifi)
        listen(devices.wifiNetworks, active && demands(.wifiNetworks), into: \.wifiNetworks)
        listen(devices.connection, active && demands(.connection), into: \.connection)
        listen(devices.bluetooth, active && demands(.bluetooth), into: \.bluetooth)
        listen(devices.user, active && demands(.user), into: \.user)
        listen(devices.thermal, active && demands(.thermal), into: \.thermal)
        listen(devices.thaw, active && demands(.thaw), into: \.thaw)
        listen(devices.appearance, active && demands(.appearance), into: \.appearance)
        listen(devices.brightness, active && demands(.brightness), into: \.brightness)
        listen(devices.nightShift, active && demands(.nightShift), into: \.nightShift)
        listen(devices.spectrum, active && (demands(.spectrum) || demands(.tempo)), into: \.spectrum)
    }

    func stopDevices(_ devices: ShellDevices) {
        listen(devices.inputSource, false, into: \.inputSource)
        listen(devices.privacy, false, into: \.privacy)
        listen(devices.wifi, false, into: \.wifi)
        listen(devices.wifiNetworks, false, into: \.wifiNetworks)
        listen(devices.connection, false, into: \.connection)
        listen(devices.bluetooth, false, into: \.bluetooth)
        listen(devices.user, false, into: \.user)
        listen(devices.thermal, false, into: \.thermal)
        listen(devices.thaw, false, into: \.thaw)
        listen(devices.appearance, false, into: \.appearance)
        listen(devices.brightness, false, into: \.brightness)
        listen(devices.nightShift, false, into: \.nightShift)
        listen(devices.spectrum, false, into: \.spectrum)
    }

    private func listen<Source: ShellDeviceSource>(
        _ source: Source,
        _ listening: Bool,
        into path: WritableKeyPath<ShellWidgetData, Source.Value?>
    ) {
        source.setListening(listening)
        guard listening else {
            source.onChange = nil
            data[keyPath: path] = nil
            return
        }
        source.onChange = { [weak self] value in
            guard let self, data[keyPath: path] != value else { return }
            data[keyPath: path] = value
            publish()
        }
        data[keyPath: path] = source.value
    }
}
