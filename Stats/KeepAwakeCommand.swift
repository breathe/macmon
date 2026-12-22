import Foundation
import Kit

// `macmon keep-awake`: holds a keep-awake mode (Kit/plugins/KeepAwake.swift) from the command line,
// for a time, until interrupted, or for as long as a command runs, like `caffeinate`. macOS drops
// the request when this process exits, however it exits.
enum KeepAwakeCommand {
    private static var finishing = false
    static let usage = """
    usage: macmon keep-awake [--system | --screen | --dark] [--for <time>] [-- command [args...]]
      --system   keep the Mac running; the display still sleeps and locks
      --screen   keep the screen on and unlocked (the default)
      --dark     keep it unlocked with the built-in display dark (brightness keys light it)
      --for      stop after a time: 45s, 90m, 2h
      -- command run the command and stop when it exits, with its exit status
    Closing the lid, choosing Sleep, and low-battery and thermal sleep still happen.
    """

    static func run(_ arguments: [String]) -> Int32 {
        var mode = KeepAwake.Mode.screen
        var duration: TimeInterval?
        var command: [String] = []
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--system": mode = .system
            case "--screen": mode = .screen
            case "--dark": mode = .dark
            case "--for":
                guard let value = rest.popFirst(), let seconds = Self.seconds(value) else { return Self.fail("--for needs a time like 45s, 90m or 2h") }
                duration = seconds
            case "--":
                command = Array(rest)
                rest = []
            case "-h", "--help":
                print(Self.usage)
                return 0
            default:
                return Self.fail("unknown argument \(argument)")
            }
        }

        let keepAwake = KeepAwake.shared
        keepAwake.set(mode, for: duration)
        guard keepAwake.mode != .off else { return Self.fail("macOS refused the request") }
        if mode == .dark && keepAwake.mode != .dark {
            FileHandle.standardError.write("no built-in display brightness to dim; keeping the screen on instead\n".data(using: .utf8)!)
        }

        var child: Process?
        let finish: @MainActor (Int32) -> Never = { status in
            Self.finishing = true // stop() below turns the mode off; that isn't the time running out
            KeepAwake.shared.stop()
            exit(status)
        }
        // The time running out (or the battery floor) turns the mode off.
        NotificationCenter.default.addObserver(forName: KeepAwake.changed, object: nil, queue: nil) { _ in // posted on the main queue; .main would deadlock under dispatchMain
            MainActor.assumeIsolated {
                if KeepAwake.shared.mode == .off && !Self.finishing { child?.terminate(); finish(0) }
            }
        }
        var sources: [DispatchSourceSignal] = []
        for (signal, status) in [(SIGINT, Int32(130)), (SIGTERM, Int32(143)), (SIGHUP, Int32(129))] {
            Foundation.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    if let child, child.isRunning { child.terminate() } // its exit then finishes us
                    else { finish(status) }
                }
            }
            source.resume()
            sources.append(source)
        }
        if !command.isEmpty {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = command
            process.terminationHandler = { process in
                let status = process.terminationStatus
                DispatchQueue.main.async { MainActor.assumeIsolated { finish(status) } }
            }
            do { try process.run() } catch { return Self.fail("can't run \(command[0]): \(error.localizedDescription)") }
            child = process
        }
        print("macmon keep-awake: \(KeepAwakeMenu.status.lowercased())")
        withExtendedLifetime(sources) { dispatchMain() }
    }

    private static func seconds(_ text: String) -> TimeInterval? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3_600]
        guard let unit = text.last.flatMap({ units[$0] }), let value = Double(text.dropLast()), value > 0 else { return nil }
        return value * unit
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write("macmon keep-awake: \(message)\n\(Self.usage)\n".data(using: .utf8)!)
        return 64
    }
}
