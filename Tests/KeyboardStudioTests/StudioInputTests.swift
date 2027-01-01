import AppKit
@testable import KeyboardCore
@testable import KeyboardStudio
import SwiftUI
import Testing

@MainActor
struct StudioInputTests {
    private func connectedModel(_ transport: SwappableHID = SwappableHID(isFullPad: true)) async -> AppModel {
        let model = AppModel(deviceService: SayoDeviceService(transport: transport), startsAutomatically: false)
        await model.refreshDevice()
        return model
    }

    private func show(_ page: some View) async throws -> NSWindow {
        let size = NSRect(x: 0, y: 0, width: 980, height: 900)
        let window = NSWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page.frame(width: 980, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        try await settle()
        return window
    }

    /// SwiftUI updates its controls on a later turn of the main loop.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private func controls<Control: NSView>(_ type: Control.Type, in view: NSView?) -> [Control] {
        guard let view else { return [] }
        return [view as? Control].compactMap { $0 } + view.subviews.flatMap { controls(type, in: $0) }
    }

    @Test func bytecodeCanBeTypedAndDeletedKeyByKey() async throws {
        let model = await connectedModel()
        let window = try await show(ScriptsStudioView(model: model))
        let editor = try #require(controls(NSTextView.self, in: window.contentView).first { $0.isEditable })
        try #require(window.makeFirstResponder(editor))
        #expect(editor.string == "01 02 FF FF")

        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        for _ in " FF" {
            editor.deleteBackward(nil)
            try await settle()
        }
        #expect(model.scriptImage == [1, 2, 0xFF])

        editor.selectAll(nil)
        for key in "11 04 FF" {
            editor.insertText(String(key), replacementRange: editor.selectedRange())
            try await settle()
        }
        #expect(model.scriptImage == [0x11, 0x04, 0xFF])

        // A change from elsewhere still replaces what the editor shows.
        model.applyScriptTemplate(slot: 0, template: .codexBlue)
        try await settle()
        #expect(editor.string == "E1 00 68 FF FF")
    }

    @Test func mouseMovementCanStepBelowZero() async throws {
        let model = await connectedModel()
        model.editableButtons[0].layers[0].mode = 2
        model.editableButtons[0].layers[0].keyCodes = [0, 0, 0]
        let window = try await show(KeyboardEditorView(model: model))
        let steppers = controls(NSStepper.self, in: window.contentView)
        try #require(steppers.count == 4)
        for stepper in steppers.dropFirst() {
            stepper.doubleValue -= stepper.increment
            stepper.sendAction(stepper.action, to: stepper.target)
            try await settle()
        }
        #expect(model.editableButtons[0].layers[0].keyCodes == [0xFF, 0xFF, 0xFF])
    }

    @Test func changingAModifierKeepsTheAction() async {
        let model = await connectedModel()
        // "Non-interrupting key" shows the modifiers too.
        model.editableButtons[0].layers[0] = SayoKeyLayer(id: 0, mode: 5, modifier: HIDModifier.shift.rawValue, keyCodes: [4, 0, 0])
        model.setModifier(.command, isOn: true, for: 0)
        model.setModifier(.shift, isOn: false, for: 0)
        #expect(model.editableButtons[0].layers[0]
            == SayoKeyLayer(id: 0, mode: 5, modifier: HIDModifier.command.rawValue, keyCodes: [4, 0, 0]))
    }

    @Test func pickedColorsKeepTheirExactValues() {
        let changed = (UInt8.min ... .max).filter { value in
            let color = HyperdeckRGBColor(red: value, green: value, blue: value)
            return Color(color).hyperdeckRGB != color
        }
        #expect(changed.isEmpty)
    }
}
