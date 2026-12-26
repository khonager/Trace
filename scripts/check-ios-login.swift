import Foundation
import Vision

// Only inspect the throwaway simulator. Never print or retain screen contents.
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
let image = URL(fileURLWithPath: CommandLine.arguments[1])
try VNImageRequestHandler(url: image, options: [:]).perform([request])
let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
guard lines.contains(where: { $0.localizedCaseInsensitiveContains("Sign in to Matrix") }) else {
  print("Trace did not reach the Matrix login screen.")
  exit(1)
}
print("Trace reached the Matrix login screen.")
