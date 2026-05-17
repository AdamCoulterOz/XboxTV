import CoreHaptics
import Foundation
import GameController

@MainActor
final class ControllerInputBridge {
    private let queue: InputQueue
    private let onExitRequested: @MainActor () -> Void
    private let onControllerConnectionChanged: @MainActor (Bool) -> Void
    private var handlers: [ObjectIdentifier: GamepadFrameReader] = [:]
    private var exitChords: [ObjectIdentifier: HoldChord] = [:]
    private var hapticEngines: [ObjectIdentifier: CHHapticEngine] = [:]
    private var isObserving = false

    init(
        queue: InputQueue,
        onExitRequested: @escaping @MainActor () -> Void,
        onControllerConnectionChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.queue = queue
        self.onExitRequested = onExitRequested
        self.onControllerConnectionChanged = onControllerConnectionChanged
    }

    func start() {
        for controller in GCController.controllers() {
            attach(controller)
        }
        publishControllerConnectionState()

        guard isObserving == false else { return }
        isObserving = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidConnect(_:)),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidDisconnect(_:)),
            name: .GCControllerDidDisconnect,
            object: nil
        )
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        isObserving = false
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
        }
        handlers.removeAll()
        exitChords.removeAll()
        hapticEngines.removeAll()
        publishControllerConnectionState()
    }

    func playVibration(_ report: VibrationReport) {
        for controller in GCController.controllers() {
            guard let haptics = controller.haptics else { continue }
            let id = ObjectIdentifier(controller)
            let intensity = max(
                report.leftMotorPercent,
                report.rightMotorPercent,
                report.leftTriggerMotorPercent,
                report.rightTriggerMotorPercent
            )
            guard intensity > 0.02 else { continue }

            let engine: CHHapticEngine
            if let existing = hapticEngines[id] {
                engine = existing
            } else {
                guard let created = haptics.createEngine(withLocality: .default) else { continue }
                hapticEngines[id] = created
                engine = created
            }

            let duration = max(TimeInterval(report.durationMs) / 1000.0, 0.08)
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: min(intensity, 1)),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.45)
                ],
                relativeTime: 0,
                duration: duration
            )
            guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
                  let player = try? engine.makePlayer(with: pattern) else {
                continue
            }
            try? engine.start()
            try? player.start(atTime: 0)
        }
    }

    private func attach(_ controller: GCController) {
        guard let gamepad = controller.extendedGamepad else { return }
        disableSystemGestures(for: controller)

        let id = ObjectIdentifier(controller)
        let reader = GamepadFrameReader(index: 0)
        handlers[id] = reader
        let chord = HoldChord(holdDuration: .milliseconds(900)) { [weak self] in
            self?.onExitRequested()
        }
        exitChords[id] = chord

        gamepad.valueChangedHandler = { [weak self] gamepad, _ in
            guard let self else { return }
            let l3r3Pressed = gamepad.leftThumbstickButton?.isPressed == true
                && gamepad.rightThumbstickButton?.isPressed == true
            let shouldSuppress = self.exitChords[id]?.update(isPressed: l3r3Pressed) ?? false
            if shouldSuppress {
                self.queue.enqueueGamepadFrame(reader.idleFrame())
                return
            }
            self.queue.enqueueGamepadFrame(reader.frame(from: gamepad))
        }

        publishControllerConnectionState()
    }

    private func disableSystemGestures(for controller: GCController) {
        let profile = controller.physicalInputProfile
        for element in profile.allElements where element.isBoundToSystemGesture {
            element.preferredSystemGestureState = .disabled
        }
    }

    private func publishControllerConnectionState() {
        onControllerConnectionChanged(GCController.controllers().contains { $0.extendedGamepad != nil })
    }

    @objc private func controllerDidConnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        attach(controller)
    }

    @objc private func controllerDidDisconnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        let id = ObjectIdentifier(controller)
        handlers.removeValue(forKey: id)
        exitChords.removeValue(forKey: id)?.cancel()
        hapticEngines.removeValue(forKey: id)
        publishControllerConnectionState()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

@MainActor
private final class HoldChord {
    private let holdDuration: Duration
    private let onFire: @MainActor () -> Void
    private var isPressed = false
    private var didFire = false
    private var task: Task<Void, Never>?

    init(holdDuration: Duration, onFire: @escaping @MainActor () -> Void) {
        self.holdDuration = holdDuration
        self.onFire = onFire
    }

    func update(isPressed nextPressed: Bool) -> Bool {
        if nextPressed {
            guard isPressed == false else { return true }
            isPressed = true
            didFire = false
            task?.cancel()
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: holdDuration)
                guard Task.isCancelled == false, isPressed, didFire == false else { return }
                didFire = true
                onFire()
            }
            return true
        }

        isPressed = false
        didFire = false
        task?.cancel()
        task = nil
        return false
    }

    func cancel() {
        task?.cancel()
        task = nil
        isPressed = false
        didFire = false
    }
}

private struct GamepadFrameReader {
    let index: UInt8
    let deadzone: Float = 0.15
    let triggerSensitivity: Float = 0.5

    func frame(from gamepad: GCExtendedGamepad) -> GamepadInputFrame {
        var buttons = GamepadButtons()
        if gamepad.buttonA.isPressed { buttons.insert(.a) }
        if gamepad.buttonB.isPressed { buttons.insert(.b) }
        if gamepad.buttonX.isPressed { buttons.insert(.x) }
        if gamepad.buttonY.isPressed { buttons.insert(.y) }
        if gamepad.leftShoulder.isPressed { buttons.insert(.leftShoulder) }
        if gamepad.rightShoulder.isPressed { buttons.insert(.rightShoulder) }
        if gamepad.leftThumbstickButton?.isPressed == true { buttons.insert(.leftThumb) }
        if gamepad.rightThumbstickButton?.isPressed == true { buttons.insert(.rightThumb) }
        if gamepad.dpad.up.isPressed { buttons.insert(.dpadUp) }
        if gamepad.dpad.down.isPressed { buttons.insert(.dpadDown) }
        if gamepad.dpad.left.isPressed { buttons.insert(.dpadLeft) }
        if gamepad.dpad.right.isPressed { buttons.insert(.dpadRight) }
        if gamepad.buttonMenu.isPressed { buttons.insert(.menu) }
        if gamepad.buttonOptions?.isPressed == true { buttons.insert(.view) }

        let leftX = applyDeadzone(gamepad.leftThumbstick.xAxis.value)
        let leftY = -applyDeadzone(gamepad.leftThumbstick.yAxis.value)
        let rightX = applyDeadzone(gamepad.rightThumbstick.xAxis.value)
        let rightY = -applyDeadzone(gamepad.rightThumbstick.yAxis.value)
        let leftTrigger = min(gamepad.leftTrigger.value / triggerSensitivity, 1)
        let rightTrigger = min(gamepad.rightTrigger.value / triggerSensitivity, 1)

        return GamepadInputFrame(
            gamepadIndex: index,
            buttons: buttons,
            leftThumb: SIMD2(leftX, leftY),
            rightThumb: SIMD2(rightX, rightY),
            triggers: SIMD2(leftTrigger, rightTrigger)
        )
    }

    func idleFrame() -> GamepadInputFrame {
        GamepadInputFrame(
            gamepadIndex: index,
            buttons: [],
            leftThumb: .zero,
            rightThumb: .zero,
            triggers: .zero
        )
    }

    private func applyDeadzone(_ value: Float) -> Float {
        let magnitude = abs(value)
        guard magnitude >= deadzone else { return 0 }
        let sign: Float = value >= 0 ? 1 : -1
        return sign * (magnitude - deadzone) / (1.0 - max(deadzone, 0.0001))
    }
}
