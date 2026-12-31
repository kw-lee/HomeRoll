#!/bin/bash
# Compare the production parser to the original formatter without an iOS runtime.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/date
{
    echo 'import Foundation'
    sed -n '/^enum DateParsing {/,/^}/p' App/API/Models.swift
    cat <<'SWIFT'
let formatter = DateFormatter()
formatter.locale = Locale(identifier: "en_US_POSIX")
formatter.timeZone = TimeZone(identifier: "UTC")
formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"

func check(_ input: String) {
    var s = input
    if let z = s.firstIndex(where: { $0 == "Z" || $0 == "+" }) { s = String(s[..<z]) }
    if let dot = s.firstIndex(of: ".") { s = String(s[..<dot]) }
    let expected = formatter.date(from: s)
    let actual = DateParsing.wallClock(input)
    precondition(actual == expected, "Mismatch for \(input): \(String(describing: actual)) vs \(String(describing: expected))")
}

// Cover every possible leap-year pattern, including invalid month ends.
for year in 1800..<2200 {
    for month in 1...12 {
        for day in [1, 28, 29, 30, 31] {
            check(String(format: "%04d-%02d-%02dT23:59:59", year, month, day))
        }
    }
}
for date in ["0001-01-01", "1582-10-04", "1599-12-31", "1600-02-29", "1969-12-31",
             "1970-01-01", "2000-02-29", "9999-12-31", "2026-00-01", "2026-13-01", "2026-01-00"] {
    for suffix in ["", "Z", ".123456Z", "+09:00", "-04:00", ".500-04:00"] {
        check(date + "T00:00:00" + suffix)
    }
}
for value in ["", "invalid", "2024-1-1T1:2:3Z", "2024-01-01T24:00:00", "2024-01-01T00:60:00",
              "2024-01-01T23:59:60", "2024-01-01T12:3/:00", "2024-01-01T12:00:00junk",
              "2024-01-01 00:00:00", "2024-01-01T🙂:00:00"] { check(value) }
print("Wall clock parity checks passed")
SWIFT
} > build/date/check.swift
swiftc -O -module-cache-path build/date/modules build/date/check.swift -o build/date/check
build/date/check
