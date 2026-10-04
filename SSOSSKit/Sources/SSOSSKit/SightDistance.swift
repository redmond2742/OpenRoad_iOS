//
//  SightDistance.swift
//  SSOSSKit
//
//  Ported from ssoss/core/sight_distance.py.
//
//  Speed to intersection sight distance, per the CA-MUTCD. It is data, it is
//  the same for every intersection, and it is the one table the whole tool is
//  built around.
//

import Foundation

public enum SightDistance {

    /// Posted approach speed (mph) → required sight distance (ft).
    public static let table: [Int: Int] = [
        20: 175,
        25: 215,
        30: 270,
        35: 325,
        40: 390,
        45: 460,
        50: 540,
        55: 625,
        60: 715,
    ]

    /// Sentinel speed for an approach that should never register a sighting: a
    /// leg that does not exist, or one whose posted speed is unknown. It maps
    /// to a sight distance of zero, so the approach test can never fire.
    public static let noApproachSpeed = -999

    /// Sight distance assumed when a speed is present but not in the table
    /// (an unusual posted speed such as 33 mph).
    public static let defaultFeet = 175

    /// The candidate filter needs a distance that cannot miss a real approach.
    /// 1.5x the fastest entry allows for the two-sample lookahead the approach
    /// test performs at 60 mph.
    public static let maxSearchMultiplier = 1.5

    /// Half the slowest entry: the closest an object can be and still be
    /// considered "not yet reached".
    public static let minSearchMultiplier = 0.5

    /// Sight distance for a posted speed.
    ///
    /// `nil` and the `noApproachSpeed` sentinel give 0 — no sighting is ever
    /// triggered. A speed that is not in the table gives `defaultFeet`.
    public static func feet(forSpeedMph speed: Int?) -> Int {
        guard let speed else { return 0 }
        if speed == noApproachSpeed { return 0 }
        return table[speed] ?? defaultFeet
    }

    /// Upper bound for the nearby-object search, in feet.
    public static var maxSearchDistanceFeet: Double {
        Double(table[60]!) * maxSearchMultiplier
    }

    /// Lower bound for the nearby-object search, in feet.
    public static var minSearchDistanceFeet: Double {
        Double(table[20]!) * minSearchMultiplier
    }
}
