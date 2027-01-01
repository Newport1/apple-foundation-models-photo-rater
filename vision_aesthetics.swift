#!/usr/bin/env swift
// Score one image with Vision's CalculateImageAestheticsScoresRequest.
// Prints: SCORE=<float> UTILITY=<true|false>
// overallScore is in [-1, 1]; higher is more aesthetically desirable.
// Requires macOS 15+ / the Vision framework. Not used by Linux mock tests.

import Foundation
import Vision

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func printUsage() {
    print(
        """
        Usage: vision_aesthetics [--check] <image-path>

        Score a single image with CalculateImageAestheticsScoresRequest.
          --check   Exit 0 if this helper can run on the current OS.
        """
    )
}

let args = Array(CommandLine.arguments.dropFirst())

if args.contains("-h") || args.contains("--help") {
    printUsage()
    exit(0)
}

if args.contains("--check") {
    if #available(macOS 15.0, *) {
        print("available")
        exit(0)
    } else {
        fail("CalculateImageAestheticsScoresRequest requires macOS 15 or later.")
    }
}

guard let path = args.first(where: { !$0.hasPrefix("-") }) else {
    printUsage()
    exit(2)
}

guard FileManager.default.fileExists(atPath: path) else {
    fail("Image not found: \(path)")
}

guard #available(macOS 15.0, *) else {
    fail("CalculateImageAestheticsScoresRequest requires macOS 15 or later.")
}

let semaphore = DispatchSemaphore(value: 0)
var exitCode: Int32 = 0

Task {
    defer { semaphore.signal() }
    do {
        let request = CalculateImageAestheticsScoresRequest()
        let observation = try await request.perform(on: URL(fileURLWithPath: path))
        let score = observation.overallScore
        let utility = observation.isUtility ? "true" : "false"
        print(String(format: "SCORE=%.6f UTILITY=%@", score, utility))
    } catch {
        FileHandle.standardError.write(
            Data("Vision scoring failed for \(path): \(error)\n".utf8)
        )
        exitCode = 1
    }
}

semaphore.wait()
exit(exitCode)
