// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

extension SigMFMetadata {
    /// The SigMF extension namespace for this project's own fields:
    /// receiver and antenna profiles, receiver settings and synthetic ground
    /// truth. Field names are `oss:<name>`, defined in `Docs/oss.sigmf-ext.md`.
    public static let projectNamespace = "oss"
    /// Version of the `oss` namespace's field layout.
    public static let projectNamespaceVersion = "0.1.0"

    /// Declares an extension namespace in `core:extensions`, as the SigMF
    /// specification requires for any non-core field. Does nothing if the
    /// namespace is already declared.
    public mutating func declareExtension(name: String, version: String, optional: Bool = true) {
        Self.declareExtension(in: &global, name: name, version: version, optional: optional)
    }

    /// The same, on a bare global dictionary (for example a writer's
    /// `extraGlobal`).
    public static func declareExtension(in global: inout [String: JSONValue], name: String, version: String, optional: Bool = true) {
        var list: [JSONValue] = []
        if case .array(let existing)? = global["core:extensions"] { list = existing }
        let declared = list.contains { entry in
            if case .object(let fields) = entry { return fields["name"]?.stringValue == name }
            return false
        }
        guard !declared else { return }
        list.append(.object(["name": .string(name), "version": .string(version), "optional": .bool(optional)]))
        global["core:extensions"] = .array(list)
    }
}

extension JSONValue {
    /// Converts any Encodable value to a JSONValue, through JSON.
    public init<T: Encodable>(encoding value: T) throws {
        let data = try JSONEncoder().encode(value)
        self = try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Decodes a Decodable value from this JSON value.
    public func decode<T: Decodable>(as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }

    /// Field of a JSON object, or nil.
    public subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }
}
