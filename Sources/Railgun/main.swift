import AppKit

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--request-input" {
    exit(InputRequest.send(CommandLine.arguments[2], to: InputRequest.portName) ? 0 : 1)
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
