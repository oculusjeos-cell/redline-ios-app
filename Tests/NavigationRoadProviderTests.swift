import CoreLocation
import Foundation
import XCTest
@testable import Redline

final class NavigationRoadProviderTests: XCTestCase {
    private let coordinate = CLLocationCoordinate2D(latitude: 41.88417, longitude: -87.62722)
    private let response = Data(#"{"elements":[{"type":"way","id":10,"tags":{"highway":"residential","maxspeed":"25 mph"},"nodes":[1,2,3,4],"geometry":[{"lat":41.883,"lon":-87.627},{"lat":41.884,"lon":-87.627},{"lat":41.885,"lon":-87.627},{"lat":41.886,"lon":-87.627}]},{"type":"node","id":2,"lat":41.884,"lon":-87.627,"tags":{"highway":"stop","stop:direction":"forward"}},{"type":"node","id":3,"lat":41.885,"lon":-87.627,"tags":{"highway":"traffic_signals","traffic_signals:direction":"forward"}}]}"#.utf8)

    @MainActor
    func testAlternatePreferenceDefaultsOffAndPersistsOnlyExplicitChoice() throws {
        let name = "RedlineRoadProviderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(NavigationRoadProvider.isAlternateEnabled(in: defaults))
        let live = NavigationLiveData(defaults: defaults, fixture: false)
        XCTAssertFalse(live.isAlternateRoadServerEnabled)
        live.setAlternateRoadServerEnabled(true)
        XCTAssertTrue(NavigationRoadProvider.isAlternateEnabled(in: defaults))
        live.setAlternateRoadServerEnabled(false)
        XCTAssertFalse(NavigationRoadProvider.isAlternateEnabled(in: defaults))
        XCTAssertFalse(NavigationLiveData(defaults: defaults, fixture: false).isAlternateRoadServerEnabled)
    }

    func testOptOutNeverContactsAlternateAndKeepsOriginalFallbackOrder() async throws {
        RoadProviderProtocol.state.reset([.init(host: "overpass-api.de", status: 503),
                                          .init(host: "overpass.private.coffee", body: response)])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let data = try await PostedRoadData.lookupOSM(near: coordinate, session: session)
        XCTAssertEqual(data.transportHost, "overpass.private.coffee")
        XCTAssertEqual(RoadProviderProtocol.state.requests.map { $0.url?.host }, ["overpass-api.de", "overpass.private.coffee"])
        XCTAssertEqual(RoadProviderProtocol.state.requests.map(\.timeoutInterval), [12, 12])
        for request in RoadProviderProtocol.state.requests {
            XCTAssertTrue(try query(of: request).contains("[timeout:9]"))
        }
    }

    func testOptInPrioritizesAlternateAndKeepsRoundedQueryAndParsedModels() async throws {
        RoadProviderProtocol.state.reset([.init(host: "maps.mail.ru", body: response)])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let data = try await PostedRoadData.lookupOSM(near: coordinate, session: session, allowAlternateServer: true)
        let request = try XCTUnwrap(RoadProviderProtocol.state.requests.first)
        XCTAssertEqual(request.url?.host, "maps.mail.ru")
        XCTAssertEqual(request.timeoutInterval, 30)
        XCTAssertEqual(RoadProviderProtocol.state.requests.count, 1)
        let queryText = try query(of: request)
        XCTAssertTrue(queryText.contains("[timeout:12]"))
        XCTAssertTrue(queryText.contains("41.872,-87.643,41.896,-87.611"))
        XCTAssertFalse(queryText.contains("41.88417"))
        XCTAssertFalse(queryText.contains("-87.62722"))
        XCTAssertEqual(data.transportHost, "maps.mail.ru")
        XCTAssertEqual(data.roads.first?.limit(forward: true)?.mph, 25)
        XCTAssertEqual(data.controls.filter { $0.kind == .stop }.count, 1)
        XCTAssertEqual(data.controls.filter { $0.kind == .trafficSignal }.count, 1)
    }

    func testOptInFallsBackAfterMalformedAlternateAndUsualServerFailure() async throws {
        RoadProviderProtocol.state.reset([.init(host: "maps.mail.ru", body: Data("not JSON".utf8)),
                                          .init(host: "overpass-api.de", status: 503),
                                          .init(host: "overpass.private.coffee", body: response)])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let data = try await PostedRoadData.lookupOSM(near: coordinate, session: session, allowAlternateServer: true)
        XCTAssertEqual(data.transportHost, "overpass.private.coffee")
        XCTAssertEqual(RoadProviderProtocol.state.requests.map { $0.url?.host }, ["maps.mail.ru", "overpass-api.de", "overpass.private.coffee"])
        for (request, deadline) in zip(RoadProviderProtocol.state.requests, [12, 9, 9]) {
            XCTAssertTrue(try query(of: request).contains("[timeout:\(deadline)]"))
        }
    }

    func testOptInTotalBudgetCancelsTransferAndDoesNotStartAnotherRecipient() async throws {
        let held = expectation(description: "The opted-in request reached its held transport")
        let stopped = expectation(description: "Budget cancellation stopped that held transport")
        RoadProviderProtocol.state.reset([.init(host: "maps.mail.ru", hold: true, started: held, stopped: stopped)])
        let budget: Duration = .milliseconds(500)
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await PostedRoadData.lookupOSM(near: coordinate, session: session, allowAlternateServer: true,
                                                  alternateBudget: budget)
            XCTFail("A held transfer exceeded the total lookup budget without failing.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        let elapsed = start.duration(to: clock.now)
        let stopsAtReturn = RoadProviderProtocol.state.stops
        XCTAssertGreaterThanOrEqual(elapsed, budget)
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertEqual(RoadProviderProtocol.state.requests.map { $0.url?.host }, ["maps.mail.ru"])
        await fulfillment(of: [held, stopped], timeout: 1, enforceOrder: true)
        XCTAssertGreaterThan(RoadProviderProtocol.state.stops, 0)
        XCTAssertEqual(RoadProviderProtocol.state.requests.map { $0.url?.host }, ["maps.mail.ru"])
        print("ROAD_PROVIDER_BUDGET_PROBE requests=\(RoadProviderProtocol.state.requests.count) stopsAtReturn=\(stopsAtReturn) stopsAfterWait=\(RoadProviderProtocol.state.stops)")
    }

    func testCancelledRequestDoesNotFanOutToAnotherRecipient() async throws {
        RoadProviderProtocol.state.reset([.init(host: "maps.mail.ru", error: URLError(.cancelled))])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await PostedRoadData.lookupOSM(near: coordinate, session: session, allowAlternateServer: true)
            XCTFail("Cancellation was ignored.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertEqual(RoadProviderProtocol.state.requests.count, 1)
    }

    private func query(of request: URLRequest) throws -> String {
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return try XCTUnwrap(components.queryItems?.first(where: { $0.name == "data" })?.value)
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = NavigationRoadProvider.alternateResourceTimeout
        config.protocolClasses = [RoadProviderProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class RoadProviderProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        let host: String
        var status = 200
        var body = Data()
        var error: URLError?
        var hold = false
        var started: XCTestExpectation?
        var stopped: XCTestExpectation?
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Reply] = []
        private var seen: [URLRequest] = []
        private var stopped = 0
        var requests: [URLRequest] { lock.withLock { seen } }
        var stops: Int { lock.withLock { stopped } }
        func reset(_ replies: [Reply]) { lock.withLock { self.replies = replies; seen = []; stopped = 0 } }
        func next(_ request: URLRequest) -> Reply? {
            lock.withLock {
                seen.append(request)
                return replies.isEmpty ? nil : replies.removeFirst()
            }
        }
        func stop() { lock.withLock { stopped += 1 } }
    }

    static let state = State()
    private let callbackLock = NSLock()
    private var heldStop: XCTestExpectation?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let reply = Self.state.next(request), reply.host == request.url?.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if reply.hold {
            callbackLock.withLock {
                heldStop = reply.stopped
                reply.started?.fulfill()
            }
            return
        }
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: error); return }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        Self.state.stop()
        let stopped = callbackLock.withLock {
            let expectation = heldStop
            heldStop = nil
            return expectation
        }
        stopped?.fulfill()
    }
}
