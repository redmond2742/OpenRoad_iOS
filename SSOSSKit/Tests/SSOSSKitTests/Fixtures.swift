//
//  Fixtures.swift
//  SSOSSKitTests
//
//  Loading the checked-in fixtures. See Fixtures/README.md for what each one
//  is and how to regenerate it.
//

import Foundation
import Testing

/// Raw bytes of a file in `Tests/SSOSSKitTests/Fixtures`.
func fixtureData(_ name: String) throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
        "missing fixture \(name)"
    )
    return try Data(contentsOf: url)
}

/// Text contents of a fixture.
func fixtureText(_ name: String) throws -> String {
    let data = try fixtureData(name)
    return try #require(String(data: data, encoding: .utf8), "\(name) is not UTF-8")
}
