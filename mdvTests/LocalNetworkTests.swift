import XCTest
@testable import mdv

final class LocalNetworkTests: XCTestCase {
    private func ip(_ string: String) -> UInt32 {
        LocalNetwork.parseIPv4(string)!
    }

    private func iface(_ name: String, _ address: String, _ mask: String = "255.255.255.0") -> IPv4Interface {
        IPv4Interface(name: name, address: ip(address), netmask: ip(mask))
    }

    // 同じサブネットとループバックだけ受け付ける
    func testAllowedSources() {
        let en0 = iface("en0", "192.168.1.23")
        XCTAssertTrue(LocalNetwork.isAllowedSource(ip("192.168.1.99"), interfaces: [en0]))
        XCTAssertTrue(LocalNetwork.isAllowedSource(ip("127.0.0.1"), interfaces: []))
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("192.168.2.99"), interfaces: [en0]))
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("8.8.8.8"), interfaces: [en0]))
    }

    // 名前がenで始まらないインタフェースのサブネットは受け付けない
    func testNonEthernetInterfaceIsIgnored() {
        let utun = iface("utun3", "10.0.0.5", "255.0.0.0")
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("10.0.0.9"), interfaces: [utun]))
    }

    // プライベートでないアドレスのインタフェースは受け付けず、共有ホストも作れない
    func testPublicInterfaceIsIgnored() {
        let en0 = iface("en0", "203.0.113.5")
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("203.0.113.9"), interfaces: [en0]))
        XCTAssertNil(LocalNetwork.shareHost(localHostName: nil, primaryInterfaceName: "en0", interfaces: [en0]))
    }

    // ネットマスクが0のインタフェースは使わず、ループバック以外を受け付けず共有ホストも作れない
    func testZeroNetmaskInterfaceIsIgnored() {
        let en0 = iface("en0", "192.168.1.23", "0.0.0.0")
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("192.168.1.99"), interfaces: [en0]))
        XCTAssertFalse(LocalNetwork.isAllowedSource(ip("8.8.8.8"), interfaces: [en0]))
        XCTAssertTrue(LocalNetwork.isAllowedSource(ip("127.0.0.1"), interfaces: [en0]))
        XCTAssertEqual(LocalNetwork.usableInterfaces([en0]), [])
        XCTAssertNil(LocalNetwork.shareHost(localHostName: "my-mac", primaryInterfaceName: "en0", interfaces: [en0]))
    }

    // ローカルホスト名があれば.localを付けて返す
    func testShareHostUsesLocalHostName() {
        let en0 = iface("en0", "192.168.1.23")
        XCTAssertEqual(
            LocalNetwork.shareHost(localHostName: "my-mac", primaryInterfaceName: "en0", interfaces: [en0]),
            "my-mac.local")
    }

    // ローカルホスト名がなければ主インタフェース、なければ最初の使えるインタフェースのアドレスを返す
    func testShareHostFallsBackToAddress() {
        let en0 = iface("en0", "192.168.1.23")
        let en1 = iface("en1", "10.1.2.3", "255.0.0.0")
        XCTAssertEqual(
            LocalNetwork.shareHost(localHostName: nil, primaryInterfaceName: "en1", interfaces: [en0, en1]),
            "10.1.2.3")
        XCTAssertEqual(
            LocalNetwork.shareHost(localHostName: nil, primaryInterfaceName: "utun3", interfaces: [en0, en1]),
            "192.168.1.23")
        XCTAssertEqual(
            LocalNetwork.shareHost(localHostName: "", primaryInterfaceName: nil, interfaces: [en0]),
            "192.168.1.23")
    }

    // 使えるインタフェースがなければ共有ホストはnil
    func testShareHostIsNilWithoutInterfaces() {
        XCTAssertNil(LocalNetwork.shareHost(localHostName: "my-mac", primaryInterfaceName: nil, interfaces: []))
    }

    // プライベートアドレスの境界を判定する
    func testIsPrivateBoundaries() {
        XCTAssertFalse(LocalNetwork.isPrivate(ip("172.15.255.255")))
        XCTAssertTrue(LocalNetwork.isPrivate(ip("172.16.0.0")))
        XCTAssertTrue(LocalNetwork.isPrivate(ip("172.31.255.255")))
        XCTAssertFalse(LocalNetwork.isPrivate(ip("172.32.0.0")))
        XCTAssertTrue(LocalNetwork.isPrivate(ip("10.255.255.255")))
        XCTAssertTrue(LocalNetwork.isPrivate(ip("192.168.0.1")))
        XCTAssertFalse(LocalNetwork.isPrivate(ip("192.169.0.1")))
        XCTAssertFalse(LocalNetwork.isPrivate(ip("11.0.0.1")))
    }

    // 4つの10進オクテットだけを受け付け、省略形や不正な部分は拒否する
    func testParseAndFormat() {
        XCTAssertNil(LocalNetwork.parseIPv4("1.2.3"))
        XCTAssertNil(LocalNetwork.parseIPv4("256.1.1.1"))
        XCTAssertNil(LocalNetwork.parseIPv4("1.2.3.4.5"))
        XCTAssertNil(LocalNetwork.parseIPv4("1..3.4"))
        XCTAssertNil(LocalNetwork.parseIPv4("+1.2.3.4"))
        XCTAssertNil(LocalNetwork.parseIPv4(" 1.2.3.4"))
        XCTAssertNil(LocalNetwork.parseIPv4(""))
        XCTAssertEqual(LocalNetwork.parseIPv4("1.2.3.4"), 0x0102_0304)
        XCTAssertEqual(LocalNetwork.format(ip("10.1.2.3")), "10.1.2.3")
    }

    // 実機の状態に依らず落ちずに呼べる
    func testSystemQueriesDoNotCrash() {
        _ = LocalNetwork.interfaces()
        _ = LocalNetwork.currentShareHost()
    }
}
