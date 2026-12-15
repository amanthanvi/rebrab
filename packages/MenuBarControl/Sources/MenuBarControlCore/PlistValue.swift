import CoreFoundation
import Foundation

/// A property-list value that keeps the exact type it was read with (integer vs real vs bool), so an entry
/// Rebrab does not change is written back exactly as it was read.
public indirect enum PlistValue: Sendable, Hashable {
    case string(String)
    case integer(Int64)
    case real(Double)
    case bool(Bool)
    case data(Data)
    case date(Date)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    public enum ConversionError: Error, Equatable, CustomStringConvertible {
        case unsupportedType(String)
        case nonStringKey

        public var description: String {
            switch self {
            case .unsupportedType(let type): "unsupported property-list type \(type)"
            case .nonStringKey: "dictionary key that is not a string"
            }
        }
    }

    /// Converts a Foundation property-list object (as returned by CFPreferences or PropertyListSerialization).
    public init(foundation object: Any) throws {
        switch object {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .real(number.doubleValue)
            } else {
                self = .integer(number.int64Value)
            }
        case let string as String:
            self = .string(string)
        case let data as Data:
            self = .data(data)
        case let date as Date:
            self = .date(date)
        case let array as [Any]:
            self = .array(try array.map(PlistValue.init(foundation:)))
        case let dictionary as [AnyHashable: Any]:
            var out: [String: PlistValue] = [:]
            for (key, value) in dictionary {
                guard let key = key as? String else { throw ConversionError.nonStringKey }
                out[key] = try PlistValue(foundation: value)
            }
            self = .dictionary(out)
        default:
            throw ConversionError.unsupportedType(String(describing: type(of: object)))
        }
    }

    /// The Foundation object for this value, suitable for CFPreferences or PropertyListSerialization.
    public var foundation: Any {
        switch self {
        case .string(let value): value as NSString
        case .integer(let value): NSNumber(value: value)
        case .real(let value): NSNumber(value: value)
        case .bool(let value): NSNumber(value: value)
        case .data(let value): value as NSData
        case .date(let value): value as NSDate
        case .array(let value): value.map(\.foundation) as NSArray
        case .dictionary(let value): value.mapValues(\.foundation) as NSDictionary
        }
    }

    public static func decode(propertyList data: Data) throws -> PlistValue {
        try PlistValue(foundation: PropertyListSerialization.propertyList(from: data, format: nil))
    }

    public func encoded(format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: foundation, format: format, options: 0)
    }

    /// The numeric value of an integer or real, nil otherwise.
    public var number: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .real(let value): value
        default: nil
        }
    }

    public var dictionaryValue: [String: PlistValue]? {
        if case .dictionary(let value) = self { value } else { nil }
    }

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }
}

extension PlistValue: Codable {
    private enum CodingKeys: String, CodingKey {
        case string, integer, real, bool, data, date, array, dictionary
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = container.allKeys.first, container.allKeys.count == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "expected one type key"))
        }
        switch key {
        case .string: self = .string(try container.decode(String.self, forKey: key))
        case .integer: self = .integer(try container.decode(Int64.self, forKey: key))
        case .real: self = .real(try container.decode(Double.self, forKey: key))
        case .bool: self = .bool(try container.decode(Bool.self, forKey: key))
        case .data: self = .data(try container.decode(Data.self, forKey: key))
        case .date: self = .date(try container.decode(Date.self, forKey: key))
        case .array: self = .array(try container.decode([PlistValue].self, forKey: key))
        case .dictionary: self = .dictionary(try container.decode([String: PlistValue].self, forKey: key))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .string(let value): try container.encode(value, forKey: .string)
        case .integer(let value): try container.encode(value, forKey: .integer)
        case .real(let value): try container.encode(value, forKey: .real)
        case .bool(let value): try container.encode(value, forKey: .bool)
        case .data(let value): try container.encode(value, forKey: .data)
        case .date(let value): try container.encode(value, forKey: .date)
        case .array(let value): try container.encode(value, forKey: .array)
        case .dictionary(let value): try container.encode(value, forKey: .dictionary)
        }
    }
}
