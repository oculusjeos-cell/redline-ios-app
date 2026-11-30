import MapKit
import Observation
import XCTest
@testable import Redline

@MainActor
final class NavigationSearchTests: XCTestCase {
    func testNumericThenProgressiveStreetKeepsRealMultipleCompletions() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("1234", model: model, backend: backend)
        XCTAssertEqual(backend.queries, ["1234"])
        let oldCallback = backend.callbacks[0]
        await update("1234 Main", model: model, backend: backend)
        let hits = [NavigationSuggestion(title: "1234 Main Street", subtitle: "Example City"),
                    NavigationSuggestion(title: "1234 Main Avenue", subtitle: "Another City")]
        backend.callbacks[1](.success(hits))
        XCTAssertEqual(model.suggestions.map(\.title), hits.map(\.title))
        oldCallback(.success([NavigationSuggestion(title: "Outdated number result")]))
        XCTAssertEqual(model.suggestions.count, 2)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertFalse(model.isSearching)
    }

    func testClearRejectsQueuedCompletionAndEmptyInputDoesNotSearch() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("1234", model: model, backend: backend)
        model.clear()
        backend.callbacks[0](.success([NavigationSuggestion(title: "Late result")]))
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertFalse(model.isSearching)
        model.update("  ", near: nil)
        XCTAssertEqual(backend.queries.count, 1)
    }

    func testEmptyAutocompleteFallsBackToFullQueryWithoutInventingSuggestions() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("1234 Main Street Example City", model: model, backend: backend)
        let searched = expectation(description: "full query searched")
        backend.onSearch = { searched.fulfill() }
        backend.callbacks[0](.success([]))
        await fulfillment(of: [searched], timeout: 1)
        XCTAssertEqual(backend.fullQueries, ["1234 Main Street Example City"])
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
    }

    func testSubmitUsesWholeQueryAndNearbyRegion() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        let searched = expectation(description: "full query submitted")
        backend.onSearch = { searched.fulfill() }
        let origin = CLLocationCoordinate2D(latitude: 41.88, longitude: -87.63)
        model.submit("  1234  Main Street, Example City  ", near: origin)
        await fulfillment(of: [searched], timeout: 1)
        XCTAssertEqual(backend.fullQueries, ["1234 Main Street, Example City"])
        XCTAssertEqual(backend.searchRegion?.center.latitude, origin.latitude)
        XCTAssertTrue(model.submitted)
    }

    func testExactSuggestionIsResolvedAndMultipleActualPlacesRemainSelectable() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main", model: model, backend: backend)
        let suggestion = NavigationSuggestion(title: "Main Street", subtitle: "Example City")
        backend.callbacks[0](.success([suggestion]))
        backend.resolved = [place("North entrance"), place("South entrance")]
        let chosen = await model.resolve(suggestion)
        XCTAssertNil(chosen)
        XCTAssertEqual(backend.resolvedSuggestionID, suggestion.id)
        XCTAssertEqual(model.results.map(\.title), ["North entrance", "South entrance"])
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertFalse(model.isResolving)
    }

    func testEditingDuringResolutionDiscardsOldDestination() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main", model: model, backend: backend)
        let suggestion = NavigationSuggestion(title: "Main Street")
        backend.callbacks[0](.success([suggestion]))
        let resolving = expectation(description: "resolution started")
        backend.holdResolution = true
        backend.onResolve = { resolving.fulfill() }
        let selection = Task { await model.resolve(suggestion) }
        await fulfillment(of: [resolving], timeout: 1)
        model.update("New street", near: nil)
        backend.resolution?.resume(returning: [place("Old destination")])
        let chosen = await selection.value
        XCTAssertNil(chosen)
        XCTAssertTrue(model.results.isEmpty)
    }

    func testDuplicateTitlesKeepDistinctAddressSubtitles() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main", model: model, backend: backend)
        backend.callbacks[0](.success([
            NavigationSuggestion(title: "Main Street", subtitle: "City A"),
            NavigationSuggestion(title: "Main Street", subtitle: "City B"),
            NavigationSuggestion(title: "Main Street", subtitle: "City A")
        ]))
        XCTAssertEqual(model.suggestions.map(\.subtitle), ["City A", "City B"])
    }

    func testMultiShotEmptyErrorAndLateSuggestionsStartOnlyOneFallback() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main Street", model: model, backend: backend)
        let searched = expectation(description: "fallback starts once")
        backend.holdSearch = true
        backend.onSearch = { searched.fulfill() }
        let callback = backend.callbacks[0]
        callback(.success([]))
        callback(.failure(URLError(.timedOut)))
        callback(.success([NavigationSuggestion(title: "Late suggestion")]))
        await fulfillment(of: [searched], timeout: 1)
        XCTAssertEqual(backend.fullQueries, ["Main Street"])
        XCTAssertTrue(model.isSearching)
        XCTAssertTrue(model.suggestions.isEmpty)
        backend.pendingSearch?.resume(returning: [place("Real full-query hit")])
        let settled = await waitUntil { !model.isSearching }
        XCTAssertTrue(settled)
        XCTAssertEqual(model.results.map(\.title), ["Real full-query hit"])
        XCTAssertTrue(model.suggestions.isEmpty)
    }

    func testNumberOnlyEmptyCompletionWaitsForStreetButExplicitSubmitStillWorks() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("1234", model: model, backend: backend)
        backend.callbacks[0](.success([]))
        XCTAssertFalse(model.isSearching)
        XCTAssertTrue(backend.fullQueries.isEmpty)
        model.update("1234  ", near: nil)
        XCTAssertEqual(backend.queries.count, 1)
        let submitted = expectation(description: "numeric explicit submit")
        backend.onSearch = { submitted.fulfill() }
        model.submit("1234", near: nil)
        await fulfillment(of: [submitted], timeout: 1)
        XCTAssertEqual(backend.fullQueries, ["1234"])
    }

    func testEmptyResolutionPreservesOtherSuggestionsAndNewTextRejectsOldSelection() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main", model: model, backend: backend)
        let options = [NavigationSuggestion(title: "Main Street"), NavigationSuggestion(title: "Main Avenue")]
        backend.callbacks[0](.success(options))
        let unresolved = await model.resolve(options[0])
        XCTAssertNil(unresolved)
        XCTAssertEqual(model.suggestions.map(\.id), options.map(\.id))
        XCTAssertNotNil(model.error)
        XCTAssertTrue(model.canSelectResults)
        model.update("Other street", near: nil)
        XCTAssertEqual(model.suggestions.count, 2, "Keep existing rows visible while replacements load")
        XCTAssertTrue(model.isSearching)
        XCTAssertFalse(model.canSelectResults)
        let stale = await model.resolve(options[1])
        XCTAssertNil(stale)
        XCTAssertEqual(backend.resolvedSuggestionID, options[0].id)
        model.clear()
    }

    func testSettledFullSearchErrorsClearStaleRowsIncludingPlacemarkNotFound() async {
        let failures: [Error] = [NSError(domain: MKErrorDomain, code: Int(MKError.Code.placemarkNotFound.rawValue)), URLError(.timedOut)]
        for failure in failures {
            let backend = SearchBackendStub()
            let model = NavigationSearch(backend: backend, debounce: .zero)
            backend.searchPlaces = [place("Prior real hit")]
            model.submit("Prior place", near: nil)
            let seeded = await waitUntil { !model.isSearching }
            XCTAssertTrue(seeded)
            XCTAssertEqual(model.results.count, 1)
            XCTAssertTrue(model.canSelectResults)
            backend.searchError = failure
            model.submit("Unknown street", near: nil)
            let settled = await waitUntil { !model.isSearching }
            XCTAssertTrue(settled)
            XCTAssertTrue(model.results.isEmpty)
            XCTAssertTrue(model.suggestions.isEmpty)
            XCTAssertFalse(model.canSelectResults)
        }
    }

    func testSelectabilityIsObservedWhenCurrentCompletionResultsArrive() async {
        let backend = SearchBackendStub()
        let model = NavigationSearch(backend: backend, debounce: .zero)
        await update("Main", model: model, backend: backend)
        let changed = expectation(description: "selection availability is observable")
        withObservationTracking { _ = model.canSelectResults } onChange: { changed.fulfill() }
        backend.callbacks[0](.success([NavigationSuggestion(title: "Main Street")]))
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertTrue(model.canSelectResults)
    }

    private func waitUntil(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    private func update(_ query: String, model: NavigationSearch, backend: SearchBackendStub) async {
        let started = expectation(description: "autocomplete started: \(query)")
        backend.onComplete = { started.fulfill() }
        model.update(query, near: nil)
        await fulfillment(of: [started], timeout: 1)
        backend.onComplete = nil
    }

    private func place(_ name: String) -> NavigationPlace {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.88, longitude: -87.63)))
        item.name = name
        return NavigationPlace(item)
    }
}

@MainActor
private final class SearchBackendStub: NavigationSearchBackend {
    var queries: [String] = []
    var fullQueries: [String] = []
    var callbacks: [(Result<[NavigationSuggestion], Error>) -> Void] = []
    var onComplete: (() -> Void)?
    var onSearch: (() -> Void)?
    var onResolve: (() -> Void)?
    var searchRegion: MKCoordinateRegion?
    var resolved: [NavigationPlace] = []
    var resolvedSuggestionID: UUID?
    var holdResolution = false
    var resolution: CheckedContinuation<[NavigationPlace], Never>?
    var holdSearch = false
    var pendingSearch: CheckedContinuation<[NavigationPlace], Never>?
    var searchPlaces: [NavigationPlace] = []
    var searchError: Error?

    func complete(_ query: String, region: MKCoordinateRegion?, receive: @escaping (Result<[NavigationSuggestion], Error>) -> Void) {
        queries.append(query)
        callbacks.append(receive)
        onComplete?()
    }

    func search(_ query: String, region: MKCoordinateRegion?) async throws -> [NavigationPlace] {
        fullQueries.append(query)
        searchRegion = region
        if holdSearch {
            return await withCheckedContinuation { continuation in
                pendingSearch = continuation
                onSearch?()
            }
        }
        onSearch?()
        if let searchError { throw searchError }
        return searchPlaces
    }

    func resolve(_ suggestion: NavigationSuggestion) async throws -> [NavigationPlace] {
        resolvedSuggestionID = suggestion.id
        if holdResolution {
            return await withCheckedContinuation { continuation in
                resolution = continuation
                onResolve?()
            }
        }
        onResolve?()
        return resolved
    }

    func cancel() {}
}
