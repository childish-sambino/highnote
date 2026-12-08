import Foundation

enum Fixture {
    struct Missing: Error, CustomStringConvertible {
        let name: String
        var description: String { "missing fixture \(name)" }
    }

    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2,
            let url = Bundle.module.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Fixtures")
        else { throw Missing(name: name) }
        return try Data(contentsOf: url)
    }

    static func text(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }

    static func floats(_ name: String) throws -> [Float] {
        let data = try data(name)
        return (0..<data.count / 4).map { i in
            Float(bitPattern: data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)) })
        }
    }

    static func doubles(_ name: String) throws -> [Double] {
        let data = try data(name)
        return (0..<data.count / 8).map { i in
            Double(bitPattern: data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) })
        }
    }
}
