import CoreLocation
import Foundation
import MapKit
import Observation

struct NavigationSuggestion: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    fileprivate var completion: MKLocalSearchCompletion?

    init(title: String, subtitle: String = "") {
        self.title = title
        self.subtitle = subtitle
    }

    fileprivate init(_ completion: MKLocalSearchCompletion) {
        title = completion.title
        subtitle = completion.subtitle
        self.completion = completion
    }
}

@MainActor
protocol NavigationSearchBackend: AnyObject {
    func complete(_ query: String, region: MKCoordinateRegion?, receive: @escaping (Result<[NavigationSuggestion], Error>) -> Void)
    func search(_ query: String, region: MKCoordinateRegion?) async throws -> [NavigationPlace]
    func resolve(_ suggestion: NavigationSuggestion) async throws -> [NavigationPlace]
    func cancel()
}

/// Every edit owns a generation and a fresh completer. Late delegate and search responses cannot replace newer text.
@MainActor @Observable
final class NavigationSearch {
    private(set) var suggestions: [NavigationSuggestion] = []
    private(set) var results: [NavigationPlace] = []
    private(set) var isSearching = false
    private(set) var isResolving = false
    private(set) var error: String?
    private(set) var submitted = false
    private(set) var canSelectResults = false
    @ObservationIgnored private let backend: any NavigationSearchBackend
    @ObservationIgnored private let fixture: Bool
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var region: MKCoordinateRegion?
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var phase = Phase.idle

    private enum Phase { case idle, debouncing, completing, searching, resolving }

    init(fixture: Bool = false, backend: (any NavigationSearchBackend)? = nil, debounce: Duration = .milliseconds(240)) {
        self.fixture = fixture
        self.backend = backend ?? AppleNavigationSearchBackend()
        self.debounce = debounce
    }

    static func normalized(_ query: String) -> String {
        String(query.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    static func isNumberOnly(_ query: String) -> Bool {
        !query.isEmpty && query.allSatisfy { $0.isNumber || $0.isWhitespace }
    }

    func update(_ raw: String, near coordinate: CLLocationCoordinate2D?) {
        let query = Self.normalized(raw)
        guard query != self.query else { return }
        invalidate()
        self.query = query
        guard query.count >= 2 else { suggestions = []; results = []; return }
        region = coordinate.map { MKCoordinateRegion(center: $0, latitudinalMeters: 24_000, longitudinalMeters: 24_000) }
        if fixture {
            results = query.localizedCaseInsensitiveContains("millennium") ? [NavigationFixture.place]
                : (query.localizedCaseInsensitiveContains("coffee") ? [NavigationFixture.stop] : [])
            canSelectResults = !results.isEmpty
            return
        }
        isSearching = true
        phase = .debouncing
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: self.debounce) } catch { return }
            guard !Task.isCancelled, self.generation == token, self.phase == .debouncing else { return }
            self.phase = .completing
            self.backend.complete(query, region: self.region) { [weak self] response in
                guard let self, self.generation == token, self.phase == .completing else { return }
                switch response {
                case .success(let values) where !values.isEmpty:
                    var seen = Set<String>()
                    self.suggestions = Array(values.filter {
                        seen.insert($0.title.lowercased() + "\n" + $0.subtitle.lowercased()).inserted
                    }.prefix(30))
                    self.results = []
                    self.phase = .idle
                    self.backend.cancel()
                    self.isSearching = false
                    self.canSelectResults = true
                default:
                    self.backend.cancel()
                    if Self.isNumberOnly(query) {
                        self.phase = .idle
                        self.suggestions = []
                        self.results = []
                        self.isSearching = false
                    } else {
                        self.startFullSearch(query, token: token)
                    }
                }
            }
        }
    }

    func submit(_ raw: String, near coordinate: CLLocationCoordinate2D?) {
        let query = Self.normalized(raw)
        if fixture { update(raw, near: coordinate); return }
        invalidate()
        self.query = query
        guard query.count >= 2 else { suggestions = []; results = []; return }
        region = coordinate.map { MKCoordinateRegion(center: $0, latitudinalMeters: 24_000, longitudinalMeters: 24_000) }
        suggestions = []
        submitted = true
        startFullSearch(query, token: generation)
    }

    func resolve(_ suggestion: NavigationSuggestion) async -> NavigationPlace? {
        guard suggestions.contains(where: { $0.id == suggestion.id }), canSelectResults else { return nil }
        invalidate()
        let token = generation
        phase = .resolving
        isResolving = true
        isSearching = true
        error = nil
        defer {
            if generation == token, phase == .resolving {
                phase = .idle; isResolving = false; isSearching = false
                canSelectResults = !suggestions.isEmpty || !results.isEmpty
            }
        }
        do {
            let places = try await backend.resolve(suggestion)
            guard !Task.isCancelled, generation == token else { return nil }
            if places.count == 1 { return places[0] }
            if places.isEmpty { error = "Apple Maps could not resolve that suggestion. Try another suggestion or the full address." }
            else { results = places; suggestions = []; submitted = true }
        } catch {
            guard !Task.isCancelled, generation == token else { return nil }
            self.error = "Apple Maps could not resolve that suggestion. Try again or search the full address."
        }
        return nil
    }

    func clear() {
        invalidate()
        query = ""
        suggestions = []
        results = []
    }

    private func invalidate() {
        generation = UUID()
        task?.cancel()
        task = nil
        backend.cancel()
        phase = .idle
        canSelectResults = false
        error = nil
        isSearching = false
        isResolving = false
        submitted = false
    }

    private func startFullSearch(_ query: String, token: UUID) {
        guard generation == token else { return }
        task?.cancel()
        backend.cancel()
        phase = .searching
        isSearching = true
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == token, self.phase == .searching {
                    self.phase = .idle; self.isSearching = false; self.task = nil
                    self.canSelectResults = !self.results.isEmpty
                }
            }
            do {
                let places = try await self.backend.search(query, region: self.region)
                guard !Task.isCancelled, self.generation == token else { return }
                self.results = places
                self.suggestions = []
            } catch {
                guard !Task.isCancelled, self.generation == token else { return }
                self.suggestions = []
                self.results = []
                self.canSelectResults = false
                if (error as? MKError)?.code != .placemarkNotFound {
                    self.error = "Apple Maps search is unavailable. Check your connection and try again."
                }
            }
        }
    }
}

@MainActor
private final class AppleNavigationSearchBackend: NSObject, NavigationSearchBackend, MKLocalSearchCompleterDelegate {
    private var completer: MKLocalSearchCompleter?
    private var receive: ((Result<[NavigationSuggestion], Error>) -> Void)?
    private var activeSearch: MKLocalSearch?

    func complete(_ query: String, region: MKCoordinateRegion?, receive: @escaping (Result<[NavigationSuggestion], Error>) -> Void) {
        cancel()
        let completer = MKLocalSearchCompleter()
        completer.resultTypes = NavigationSearch.isNumberOnly(query) ? [.address] : [.address, .pointOfInterest]
        if let region { completer.region = region }
        self.completer = completer
        self.receive = receive
        completer.delegate = self
        completer.queryFragment = query
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        guard completer === self.completer else { return }
        receive?(.success(completer.results.map(NavigationSuggestion.init)))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        guard completer === self.completer else { return }
        receive?(.failure(error))
    }

    func search(_ query: String, region: MKCoordinateRegion?) async throws -> [NavigationPlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        // A house number is an address fragment, never a reason to substitute an unrelated business.
        request.resultTypes = query.allSatisfy { $0.isNumber || $0.isWhitespace } ? [.address] : [.address, .pointOfInterest]
        if let region { request.region = region }
        return try await execute(request)
    }

    func resolve(_ suggestion: NavigationSuggestion) async throws -> [NavigationPlace] {
        guard let completion = suggestion.completion else { return [] }
        let request = MKLocalSearch.Request(completion: completion)
        return try await execute(request)
    }

    private func execute(_ request: MKLocalSearch.Request) async throws -> [NavigationPlace] {
        activeSearch?.cancel()
        let search = MKLocalSearch(request: request)
        activeSearch = search
        defer { if activeSearch === search { activeSearch = nil } }
        let response = try await search.start()
        try Task.checkCancellation()
        return Array(response.mapItems.prefix(30).map(NavigationPlace.init))
    }

    func cancel() {
        completer?.delegate = nil
        completer?.cancel()
        completer = nil
        receive = nil
        activeSearch?.cancel()
        activeSearch = nil
    }
}
