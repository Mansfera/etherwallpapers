import AerialKit
import Foundation

// Command-line version of the converter the app uses.
let args = CommandLine.arguments
guard args.count >= 3 else {
    print("""
    usage: aerial-encode <input> <output.mov> [seconds] [bitrate]

    Converts a video into an HEVC file macOS accepts in place of an Apple aerial.
    seconds  output length, default 221.76 (the source is looped)
    bitrate  bits per second, default 12000000
    """)
    exit(1)
}

var options = AerialEncoder.Options()
if args.count > 3, let seconds = Double(args[3]) { options.duration = seconds }
if args.count > 4, let bitrate = Int(args[4]) { options.bitrate = bitrate }

let output = URL(fileURLWithPath: args[2])
do {
    try AerialEncoder.encode(
        input: URL(fileURLWithPath: args[1]), output: output, options: options,
        progress: { fraction in
            print(String(format: "\r%3.0f%%", fraction * 100), terminator: "")
            fflush(stdout)
        })
    print("\ndone: \(output.path)")
} catch {
    print("\nerror: \(error.localizedDescription)")
    exit(1)
}
