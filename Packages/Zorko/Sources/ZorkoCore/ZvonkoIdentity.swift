import Foundation

/// Имена и идентификаторы звуковой части («зорко смотрит камера, звонко звучит микрофон»). Общие для приложения,
/// модулей звука и HAL-плагина `ZvonkoMicPlugIn` (там те же строки заданы при сборке).
public enum ZvonkoIdentity {
    /// Виртуальный микрофон, который выбирают в звонке.
    public static let microphoneName = "Zvonko Microphone"
    public static let microphoneUID = "io.github.nullisone.zvonko.microphone"
    /// Скрытое устройство плагина, в которое пишет только наше приложение.
    public static let feedName = "Zvonko Microphone Feed"
    public static let feedUID = "io.github.nullisone.zvonko.microphone.feed"
    public static let manufacturer = "Zvonko"
    public static let pluginBundleID = "io.github.nullisone.zvonko.micplugin"

}
