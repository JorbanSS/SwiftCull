import CoreFoundation
import Foundation
import Testing
@testable import SwiftCullKit

private func utcDate(_ year: Int, _ month: Int, _ day: Int,
                     _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                              hour: hour, minute: minute, second: second))!
}

private func localDate(_ year: Int, _ month: Int, _ day: Int,
                       _ hour: Int, _ minute: Int, _ second: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                              hour: hour, minute: minute, second: second))!
}

@Test func footprintCSVParsesChineseHeadersQuotesAndElevation() throws {
    let csv = """
    时间,纬度,经度,海拔,地点
    2026-01-01T10:00:00Z,25.0,119.0,12.5,"福州, 中国"
    2026-01-01T10:05:00Z,25.1,119.1,,""
    """
    let tracks = try FootprintCSVParser.parse(data: Data(csv.utf8), sourceName: "一生足迹.csv")
    #expect(tracks.count == 1)
    let track = try #require(tracks.first)
    #expect(track.name == "一生足迹")
    #expect(track.points.count == 2)
    #expect(track.points[0] == GPXPoint(latitude: 25.0, longitude: 119.0,
                                       elevation: 12.5, time: utcDate(2026, 1, 1, 10, 0, 0)))
    #expect(track.points[1].latitude == 25.1)
    #expect(track.points[1].longitude == 119.1)
    #expect(track.points[1].elevation == nil)
    #expect(track.points[1].time == utcDate(2026, 1, 1, 10, 5, 0))
}

@Test func footprintCSVParsesGB18030SemicolonSeparateDateAndTime() throws {
    let csv = """
    序号;日期;时间;经度;纬度;位置
    1;2026年1月1日;10:30:00;116.397;39.908;北京市
    2;2026年1月2日;8:15;121.4737;31.2304;上海市
    """
    let gbRaw = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    let data = try #require(csv.data(using: String.Encoding(rawValue: gbRaw)))
    let tracks = try FootprintCSVParser.parse(data: data, sourceName: "人生点点.csv")
    let track = try #require(tracks.first)
    #expect(track.points.count == 2)
    #expect(track.points[0].latitude == 39.908)
    #expect(track.points[0].longitude == 116.397)
    #expect(track.points[0].time == localDate(2026, 1, 1, 10, 30, 0))
    #expect(track.points[1].latitude == 31.2304)
    #expect(track.points[1].longitude == 121.4737)
    #expect(track.points[1].time == localDate(2026, 1, 2, 8, 15, 0))
}

@Test func footprintCSVParsesCombinedCoordinateColumnAndEnglishHeaders() throws {
    let csv = """
    Date,Coordinates,Altitude
    2026-01-01 12:00:00 +0800,"116.397,39.908",52.5m
    """
    let tracks = try FootprintCSVParser.parse(data: Data(csv.utf8), sourceName: "trip.csv")
    let track = try #require(tracks.first)
    let point = try #require(track.points.first)
    #expect(point.latitude == 39.908)
    #expect(point.longitude == 116.397)
    #expect(point.elevation == 52.5)
    #expect(point.time == utcDate(2026, 1, 1, 4, 0, 0))
}

@Test func footprintCSVParsesHeaderlessLatLonTimeRows() throws {
    let csv = """
    2026-01-01T10:00:00Z,25.0,119.0
    2026-01-01T10:10:00Z,25.1,119.1
    """
    let tracks = try FootprintCSVParser.parse(data: Data(csv.utf8), sourceName: "log.csv")
    let track = try #require(tracks.first)
    #expect(track.points.count == 2)
    #expect(track.points[0].latitude == 25.0)
    #expect(track.points[0].longitude == 119.0)
    #expect(track.points[1].time == utcDate(2026, 1, 1, 10, 10, 0))
}

@Test func footprintCSVParsesEpochAndSkipsInvalidRows() throws {
    let csv = """
    timestamp,lat,lon
    1767261600,25.0,119.0
    bad,999,999
    """
    let tracks = try FootprintCSVParser.parse(data: Data(csv.utf8), sourceName: "epoch.csv")
    let track = try #require(tracks.first)
    #expect(track.points.count == 1)
    #expect(track.points[0].time == Date(timeIntervalSince1970: 1_767_261_600))
}

@Test func gpxParserRoutesCSVFiles() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCull-CSV-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "footprint.csv")
    let csv = "lat,lon,time\n25,119,2026-01-01T10:00:00Z\n"
    try Data(csv.utf8).write(to: file)
    let tracks = try GPXParser.parse(url: file)
    #expect(tracks.count == 1)
    #expect(tracks[0].points.count == 1)
    #expect(tracks[0].points[0].time == utcDate(2026, 1, 1, 10, 0, 0))
}

@Test func footprintCSVParsesDoLAppExportWithReversedLonLatAndExtraColumns() throws {
    let csv = """
    timestamp,longitude,latitude,heading,accuracy,verticalAccuracy,speed,distance,altitude,course,param1,param2,param3
    1775899205,118.536246,31.696524,0.000,0,0,39.835,0.000,0.000,0.000,1,0,
    1775899210,118.536234,31.698319,0.000,0,0,39.807,199.598,17.293,0.000,1,0,
    """
    let tracks = try FootprintCSVParser.parse(data: Data(csv.utf8), sourceName: "DoL_261218_2pt.csv")
    let track = try #require(tracks.first)
    #expect(track.points.count == 2)
    #expect(track.points[0].latitude == 31.696524)
    #expect(track.points[0].longitude == 118.536246)
    #expect(track.points[0].time == Date(timeIntervalSince1970: 1_775_899_205))
    #expect(track.points[0].elevation == 0)
    #expect(track.points[1].elevation == 17.293)
}
