//
//  FeedDetectorTests.swift
//  SSOSSKitTests
//

import Testing
import Foundation
@testable import SSOSSKit

@Suite("Feed detection")
struct FeedDetectorTests {

    /// The four real formats, told apart from their bytes alone.
    @Test("each real feed is identified")
    func realFeeds() throws {
        #expect(FeedDetector.detect(try fixtureData("walnut-creek.zip")) == .gtss)
        #expect(FeedDetector.detect(try fixtureData("county-connection-gtfs.zip")) == .gtfs)
        #expect(FeedDetector.detect(try fixtureData("baywheels-stations.json")) == .gbfsStations)
        #expect(FeedDetector.detect(try fixtureData("baywheels-gbfs.json")) == .gbfsDiscovery)
    }

    /// Two zips that are both valid archives; only their contents separate them.
    @Test("a GTSS zip is not mistaken for a GTFS one")
    func zipsAreDistinguished() throws {
        let gtss = try fixtureData("walnut-creek.zip")
        let gtfs = try fixtureData("county-connection-gtfs.zip")

        #expect(FeedDetector.isZip(gtss))
        #expect(FeedDetector.isZip(gtfs))
        #expect(FeedDetector.detect(gtss) != FeedDetector.detect(gtfs))
    }

    @Test("a deflated and a nested GTSS zip both still read as GTSS")
    func zipVariants() throws {
        #expect(FeedDetector.detect(try fixtureData("walnut-creek-deflated.zip")) == .gtss)
        #expect(FeedDetector.detect(try fixtureData("walnut-creek-nested.zip")) == .gtss)
    }

    @Test("a usable asset CSV is recognised by its columns")
    func csvTargets() {
        let csv = "name,latitude,longitude,bearing\nStop sign,37.9,-122.06,0\n"
        #expect(FeedDetector.detect(Data(csv.utf8)) == .csvTargets)

        // The reader's aliases work here too.
        let aliased = "id,lat,lng,heading\nA,37.9,-122.06,90\n"
        #expect(FeedDetector.detect(Data(aliased.utf8)) == .csvTargets)
    }

    /// The trap this check exists for: a server that answers a bad link with an
    /// HTML page. Treating "not a zip, not JSON" as CSV would import that as an
    /// asset list with zero targets and no explanation.
    @Test("an HTML error page is not an asset list")
    func htmlIsRejected() {
        let html = "<!DOCTYPE html>\n<html><body>404 Not Found</body></html>"
        #expect(FeedDetector.detect(Data(html.utf8)) == nil)
    }

    @Test("a CSV without coordinates is rejected")
    func csvWithoutCoordinates() {
        let csv = "name,notes\nSomething,else\n"
        #expect(FeedDetector.detect(Data(csv.utf8)) == nil)
    }

    @Test("junk and empty payloads are rejected rather than guessed at")
    func junk() {
        #expect(FeedDetector.detect(Data()) == nil)
        #expect(FeedDetector.detect(Data("not anything".utf8)) == nil)
        #expect(FeedDetector.detect(Data([0xFF, 0xD8, 0xFF, 0xE0])) == nil)  // a JPEG
    }

    /// Servers prepend byte-order marks, and a BOM must not hide the format.
    @Test("a byte-order mark does not disguise JSON or CSV")
    func byteOrderMarks() {
        let bom = Data([0xEF, 0xBB, 0xBF])

        var json = bom
        json.append(Data(#"{"data":{"stations":[{"station_id":"1","lat":1,"lon":2}]}}"#.utf8))
        #expect(FeedDetector.detect(json) == .gbfsStations)

        var csv = bom
        csv.append(Data("name,latitude,longitude\nA,1,2\n".utf8))
        #expect(FeedDetector.detect(csv) == .csvTargets)
    }

    @Test("only a discovery document needs following")
    func following() throws {
        #expect(FeedFormat.gbfsDiscovery.needsFollowing)
        for format in [FeedFormat.gtss, .gtfs, .gbfsStations, .csvTargets] {
            #expect(!format.needsFollowing)
        }
    }
}
