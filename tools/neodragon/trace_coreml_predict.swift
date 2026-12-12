// Diagnostic-only JSON-lines bridge. Runs existing packages with native Core ML
// when the Python Core ML bridge is unavailable; performs no model conversion.
import CoreML
import Foundation

struct TensorInput: Decodable {
    let file: String
    let shape: [Int]
}

struct Request: Decodable {
    let package: String
    let inputs: [String: TensorInput]
    let outputDirectory: String
    let retain: Bool
}

enum BridgeError: Error {
    case invalid(String)
}

var retained: [String: MLModel] = [:]
var compiled: [String: URL] = [:]
let fileManager = FileManager.default
defer {
    retained.removeAll()
    for url in compiled.values { try? fileManager.removeItem(at: url) }
}

func inputArray(_ input: TensorInput) throws -> MLMultiArray {
    guard !input.shape.isEmpty, input.shape.allSatisfy({ $0 > 0 }) else {
        throw BridgeError.invalid("Invalid tensor shape")
    }
    let count = input.shape.reduce(1, *)
    guard count <= 32_000_000 else { throw BridgeError.invalid("Tensor too large") }
    let data = try Data(contentsOf: URL(fileURLWithPath: input.file))
    guard data.count == count * MemoryLayout<Float>.size else {
        throw BridgeError.invalid("Tensor byte count mismatch")
    }
    let array = try MLMultiArray(shape: input.shape.map(NSNumber.init), dataType: .float32)
    var stride = 1
    for axis in input.shape.indices.reversed() {
        guard array.strides[axis].intValue == stride else {
            throw BridgeError.invalid("Unexpected input strides")
        }
        stride *= input.shape[axis]
    }
    data.withUnsafeBytes { bytes in array.dataPointer.copyMemory(from: bytes.baseAddress!, byteCount: data.count) }
    return array
}

func writeArray(_ array: MLMultiArray, to url: URL) throws -> [Int] {
    guard array.dataType == .float32 else { throw BridgeError.invalid("Expected Float32 output") }
    let shape = array.shape.map(\.intValue)
    let strides = array.strides.map(\.intValue)
    var stride = 1
    var contiguous = true
    for axis in shape.indices.reversed() {
        contiguous = contiguous && (strides[axis] == stride || shape[axis] == 1)
        stride *= shape[axis]
    }
    let data: Data
    if contiguous {
        data = Data(bytes: array.dataPointer, count: array.count * MemoryLayout<Float>.size)
    } else {
        let source = array.dataPointer.assumingMemoryBound(to: Float.self)
        var values = [Float](repeating: 0, count: array.count)
        for flat in values.indices {
            var remainder = flat
            var offset = 0
            for axis in shape.indices.reversed() {
                offset += (remainder % shape[axis]) * strides[axis]
                remainder /= shape[axis]
            }
            values[flat] = source[offset]
        }
        data = values.withUnsafeBytes { Data($0) }
    }
    try data.write(to: url, options: .atomic)
    return shape
}

while let line = readLine() {
    let response: [String: Any]
    do {
        response = try autoreleasepool {
            let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
            let started = ProcessInfo.processInfo.systemUptime
            let model: MLModel
            if let existing = retained[request.package] {
                model = existing
            } else {
                let compiledURL: URL
                if let existing = compiled[request.package] {
                    compiledURL = existing
                } else {
                    compiledURL = try MLModel.compileModel(at: URL(fileURLWithPath: request.package))
                    compiled[request.package] = compiledURL
                }
                let configuration = MLModelConfiguration()
                configuration.computeUnits = .cpuOnly
                model = try MLModel(contentsOf: compiledURL, configuration: configuration)
                if request.retain { retained[request.package] = model }
            }
            let loaded = ProcessInfo.processInfo.systemUptime
            let values = try request.inputs.mapValues { MLFeatureValue(multiArray: try inputArray($0)) }
            let prediction = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: values))
            let predicted = ProcessInfo.processInfo.systemUptime
            var outputs: [String: Any] = [:]
            for name in prediction.featureNames.sorted() {
                guard let array = prediction.featureValue(for: name)?.multiArrayValue,
                      name.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil else {
                    throw BridgeError.invalid("Unexpected output feature")
                }
                let file = URL(fileURLWithPath: request.outputDirectory).appendingPathComponent(name + ".f32")
                let shape = try writeArray(array, to: file)
                outputs[name] = ["file": file.path, "shape": shape]
            }
            return ["status": "ok", "outputs": outputs,
                    "loadSeconds": loaded - started, "predictionSeconds": predicted - loaded]
        }
    } catch {
        response = ["status": "error", "error": String(describing: error)]
    }
    let encoded = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
    FileHandle.standardOutput.write(encoded)
    FileHandle.standardOutput.write(Data([10]))
}
