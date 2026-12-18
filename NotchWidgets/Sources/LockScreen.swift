import AppKit
import SwiftUI
import Combine

// MARK: - SkyLight (API privada)

/// Puente mínimo a SkyLight, el framework privado del servidor de ventanas de macOS.
/// Crea un "espacio" con nivel 400 (el que usa el Centro de notificaciones sobre la
/// pantalla bloqueada) para que nuestras ventanas se vean encima de la pantalla de bloqueo.
/// Técnica tomada de github.com/Lakr233/SkyLightWindow (MIT). Al ser API privada,
/// una actualización de macOS puede romperla; en ese caso simplemente no se ve nada.
@MainActor
final class SkyLightSpace {
    static let shared = SkyLightSpace()

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private var connection: Int32 = 0
    private var space: Int32 = 0
    private var addWindows: AddWindows?

    var isAvailable: Bool { addWindows != nil && space != 0 }

    private init() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let pMain = dlsym(lib, "SLSMainConnectionID"),
              let pCreate = dlsym(lib, "SLSSpaceCreate"),
              let pLevel = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let pShow = dlsym(lib, "SLSShowSpaces"),
              let pAdd = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return }

        connection = unsafeBitCast(pMain, to: MainConnectionID.self)()
        space = unsafeBitCast(pCreate, to: SpaceCreate.self)(connection, 1, 0)
        _ = unsafeBitCast(pLevel, to: SpaceSetAbsoluteLevel.self)(connection, space, 400)
        _ = unsafeBitCast(pShow, to: ShowSpaces.self)(connection, [space] as CFArray)
        addWindows = unsafeBitCast(pAdd, to: AddWindows.self)
    }

    func adopt(_ window: NSWindow) {
        _ = addWindows?(connection, space, [window.windowNumber] as CFArray, 7)
    }
}

