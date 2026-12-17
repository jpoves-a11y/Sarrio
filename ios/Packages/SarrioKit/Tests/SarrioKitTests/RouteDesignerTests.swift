import Foundation
import Testing
@testable import SarrioKit

private let meter = 1 / 111_195.0
private let cosLat = cos(42 * Double.pi / 180)

/// Un punto a `north` m al norte y `east` m al este de (42, 0.5).
private func at(_ north: Double, _ east: Double = 0) -> GeoPoint {
    GeoPoint(lat: 42 + north * meter, lon: 0.5 + east * meter / cosLat)
}

/// Un camino con un nodo cada 100 m a lo largo de las esquinas dadas (metros norte, este).
private func way(_ id: Int64, firstNode: Int64, _ corners: [(Double, Double)], tags: [String: String]) -> TrailWay {
    var points: [GeoPoint] = []
    for (a, b) in zip(corners, corners.dropFirst()) {
        let length = ((b.0 - a.0) * (b.0 - a.0) + (b.1 - a.1) * (b.1 - a.1)).squareRoot()
        let steps = max(1, Int(length / 100))
        for k in 0 ..< steps {
            let t = Double(k) / Double(steps)
            points.append(at(a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t))
        }
    }
    points.append(at(corners.last!.0, corners.last!.1))
    return TrailWay(id: id, nodeIds: points.indices.map { firstNode + Int64($0) }, points: points, tags: tags)
}

/// Une dos caminos por sus extremos (mismo nodo de salida y de llegada).
private func share(_ a: TrailWay, _ b: inout TrailWay) {
    b.nodeIds[0] = a.nodeIds[0]
    b.nodeIds[b.nodeIds.count - 1] = a.nodeIds[a.nodeIds.count - 1]
}

private func rising(_ lat: Double, _ lon: Double) -> Double? { 1_000 + 0.2 * (lat - 42) / meter }

/// La cima a 2 km al norte, 400 m más arriba: una canal directa (T5) y una pista que da la vuelta (3,6 km).
private func summitData() -> TrailData {
    let direct = way(1, firstNode: 100, [(0, 0), (2_000, 0)], tags: ["highway": "path", "sac_scale": "demanding_alpine_hiking"])
    var track = way(2, firstNode: 200, [(0, 0), (0, 800), (2_000, 800), (2_000, 0)], tags: ["highway": "track", "tracktype": "grade2"])
    share(direct, &track)
    return TrailData(ways: [direct, track])
}

private func design(_ points: [GeoPoint], ending: RouteDesign.Ending = .sameWay, profile: RouteProfile = RouteProfile()) -> RouteDesign {
    let waypoints = points.enumerated().map { i, p in
        RouteDesign.Waypoint(point: p, kind: i == 0 ? .start : .summit, name: i == 0 ? nil : "Cima \(i)")
    }
    return RouteDesign(waypoints: waypoints, ending: ending, profile: profile)
}

@Suite struct RouteDesignerTests {
    @Test func respectsTheMaximumDifficulty() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let safe = designer.compute(design([at(0), at(2_000)]))
        #expect(abs(safe.distance - 7_200) < 20)
        let climbing = designer.compute(design([at(0), at(2_000)], profile: RouteProfile(maxDifficulty: .t6)))
        #expect(abs(climbing.distance - 4_000) < 20)
    }

    @Test func endings() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let profile = RouteProfile(maxDifficulty: .t6)
        // Sube por la canal y baja por la pista
        let loop = designer.compute(design([at(0), at(2_000)], ending: .otherWay, profile: profile))
        #expect(abs(loop.distance - 5_600) < 20)
        #expect(loop.returnStart != nil)
        let oneWay = designer.compute(design([at(0), at(2_000)], ending: .none))
        #expect(abs(oneWay.distance - 3_600) < 20)
        #expect(oneWay.returnStart == nil)
        // Ida y vuelta: exactamente el mismo camino al revés
        let back = designer.compute(design([at(0), at(2_000)], ending: .sameWay))
        #expect(back.points.first == back.points.last)
    }

    @Test func goesThroughPrivateWaysButWarnsAndOffersAnAlternative() {
        let fence = way(1, firstNode: 100, [(0, 0), (1_000, 0)], tags: ["highway": "track", "access": "private", "name": "Finca Las Eras"])
        var detour = way(2, firstNode: 200, [(0, 0), (0, 400), (1_000, 400), (1_000, 0)], tags: ["highway": "track"])
        share(fence, &detour)
        var designer = RouteDesigner(network: TrailNetwork(data: TrailData(ways: [fence, detour]), elevation: { _, _ in 1_000 }))
        let plan = design([at(0), at(1_000)], ending: .none)
        let route = designer.compute(plan)
        #expect(abs(route.distance - 1_000) < 10)

        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: [], elevation: { _, _ in 1_000 })
        #expect(abs(analysis.privateMeters - 1_000) < 10)
        #expect(analysis.privateNames == ["Finca Las Eras"])
        #expect(analysis.warnings.contains { if case .privateWay = $0 { true } else { false } })

        let alternatives = RouteSuggestions.alternatives(for: plan, route: route, designer: &designer)
        guard case let .avoidPrivate(extra)? = alternatives.first else {
            Issue.record("Sin alternativa")
            return
        }
        #expect(abs(extra - 800) < 20)

        var avoiding = plan
        avoiding.profile.avoidPrivate = true
        let around = designer.compute(avoiding)
        #expect(around.meters { $0.access == .restricted } < 1)
    }

    @Test func prefersMarkedRoutes() {
        let shortcut = way(1, firstNode: 100, [(0, 0), (1_000, 0)], tags: ["highway": "path"])
        var marked = way(2, firstNode: 200, [(0, 0), (500, 200), (1_000, 0)], tags: ["highway": "path"])
        share(shortcut, &marked)
        let gr = MarkedRoute(id: 11, name: "Senda Pirenaica", ref: "GR 11", network: "nwn", wayIds: [2])
        let data = TrailData(ways: [shortcut, marked], routes: [gr])
        var designer = RouteDesigner(network: TrailNetwork(data: data, elevation: { _, _ in 1_000 }))
        let plan = design([at(0), at(1_000)], ending: .none)
        let route = designer.compute(plan)
        #expect(route.distance > 1_050)
        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: [], elevation: { _, _ in 1_000 })
        #expect(analysis.markedRoutes.first.map { analysis.routes[$0.key].label } == "GR 11")
        // Sin preferirlas, el atajo
        let direct = designer.compute(design([at(0), at(1_000)], ending: .none, profile: RouteProfile(preferMarked: false)))
        #expect(abs(direct.distance - 1_000) < 10)
    }

    @Test func reusesLegsThatDoNotChange() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        var plan = design([at(0), at(0, 800), at(2_000, 800)], ending: .none)
        _ = designer.compute(plan)
        #expect(designer.cachedLegs == 2)
        // Mover el último punto solo recalcula su etapa
        plan.waypoints[2].point = at(1_500, 800)
        _ = designer.compute(plan)
        #expect(designer.cachedLegs == 3)
    }

    @Test func legWithoutPathGoesStraightAndWarns() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let plan = design([at(0), at(9_000, 9_000)], ending: .none)
        let route = designer.compute(plan)
        #expect(route.issues == [.init(leg: 1, failure: .toTooFar)])
        #expect(route.segments.last?.missing == true)
        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: [], elevation: rising)
        #expect(analysis.warnings.first == .missingPath(count: 1))
    }

    @Test func breakdownsAddUpToTheDistance() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let plan = design([at(-60), at(2_000, -150)], ending: .sameWay)
        let route = designer.compute(plan)
        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: [], elevation: rising)
        let kinds = analysis.kinds.reduce(0) { $0 + $1.meters }
        #expect(abs(kinds - analysis.distance) < 1)
        #expect(analysis.kinds.first?.key == .track)
        #expect(analysis.surfaces.first?.key == .gravel)
        #expect(analysis.offTrailMeters > 300)
        #expect(abs(analysis.gain - 400) < 15)
        #expect(analysis.waypointTimes.count == 2)
        #expect(analysis.waypointTimes[1] > 0)
        #expect(analysis.maxElevation.map { abs($0 - 1_400) < 5 } == true)
        // El resumen que se guarda
        let stats = analysis.stats
        #expect(stats.kinds["track"] != nil)
        #expect(try! JSONDecoder().decode(RouteStats.self, from: JSONEncoder().encode(stats)) == stats)
    }

    @Test func usesTheOfficialSummitElevation() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        var plan = design([at(0), at(2_000)], ending: .none)
        plan.waypoints[1].ele = 1_450
        let route = designer.compute(plan)
        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: [], elevation: rising)
        #expect(analysis.maxElevation == 1_450)
    }

    @Test func ranksStartsByWalkingTime() {
        let router = TrailRouter(network: TrailNetwork(data: summitData(), elevation: rising))
        let places = [
            TrailPlace(id: "far", kind: .parking, point: at(-80), name: "Pueblo", tags: [:]),
            TrailPlace(id: "near", kind: .parking, point: at(2_000, 900), name: "Collado", tags: ["fee": "yes"]),
            TrailPlace(id: "near-area", kind: .parking, point: at(2_030, 900), name: "Collado", tags: [:]),
            TrailPlace(id: "water", kind: .water, point: at(1_000, 800), name: nil, tags: [:]),
        ]
        let starts = RouteSuggestions.starts(toward: at(2_000), places: places, router: router, profile: RouteProfile())
        #expect(starts.map(\.place.id) == ["near", "far"])
        #expect(starts[0].place.isPaid)
        #expect(starts[0].distance < 1_100)
        #expect(starts[1].distance > 3_500)
    }

    /// La cima en (0, 0) con caminos desde el norte (3 km), el este (2,5 km) y el sur (3,5 km, pista), y un
    /// ramal que sale de un aparcamiento al noreste y se junta con el del norte a 1,8 km de la cima.
    private func approachData() -> (TrailData, [TrailPlace]) {
        let north = way(1, firstNode: 100, [(3_000, 0), (0, 0)], tags: ["highway": "path"])
        var east = way(2, firstNode: 200, [(0, 2_500), (0, 0)], tags: ["highway": "path"])
        var south = way(3, firstNode: 300, [(-3_500, 0), (0, 0)], tags: ["highway": "track"])
        var spur = way(4, firstNode: 400, [(1_800, 900), (1_800, 0)], tags: ["highway": "path"])
        let summitNode = north.nodeIds[north.nodeIds.count - 1]
        east.nodeIds[east.nodeIds.count - 1] = summitNode
        south.nodeIds[south.nodeIds.count - 1] = summitNode
        // El nodo del camino del norte a 1,8 km de la cima (uno cada 100 m desde 3 km)
        spur.nodeIds[spur.nodeIds.count - 1] = north.nodeIds[12]
        let places = [
            TrailPlace(id: "north", kind: .parking, point: at(3_000, 0), name: "Norte", tags: [:]),
            TrailPlace(id: "east", kind: .parking, point: at(0, 2_500), name: "Este", tags: [:]),
            TrailPlace(id: "east-bis", kind: .parking, point: at(60, 2_500), name: "Este 2", tags: [:]),
            TrailPlace(id: "south", kind: .trailhead, point: at(-3_500, 0), name: "Pista del sur", tags: [:]),
            TrailPlace(id: "spur", kind: .parking, point: at(1_800, 900), name: "Collado", tags: [:]),
            TrailPlace(id: "water", kind: .water, point: at(1_000, 0), name: nil, tags: [:]),
        ]
        return (TrailData(ways: [north, east, south, spur]), places)
    }

    @Test func suggestsVariedApproachesToADestination() {
        let (data, places) = approachData()
        var designer = RouteDesigner(network: TrailNetwork(data: data, elevation: { _, _ in 1_000 }))
        let summit = RouteDesign.Waypoint(point: at(0, 0), kind: .summit, name: "Tuca", peakId: 7, ele: 1_000)
        let found = RouteSuggestions.approaches(to: summit, places: places, designer: &designer, profile: RouteProfile())
        // El este, el más rápido; el segundo del este, demasiado cerca; el collado; el norte comparte
        // con el collado más de la mitad de su ida; la pista del sur
        #expect(found.map(\.place.id) == ["east", "spur", "south"])
        for approach in found {
            #expect(approach.design.waypoints.count == 2)
            #expect(approach.design.waypoints[1].peakId == 7)
            #expect(approach.design.ending == .sameWay)
            #expect(approach.route.issues.isEmpty)
            #expect(approach.route.points.first == approach.route.points.last)
        }
        #expect(found[0].design.waypoints[0].kind == .parking)
        #expect(found[0].design.waypoints[0].name == "Aparcamiento Este")
        #expect(found[2].design.waypoints[0].kind == .start)
        #expect(abs(found[0].route.distance - 5_000) < 30)
        // Solo una
        let one = RouteSuggestions.approaches(to: summit, places: places, designer: &designer, profile: RouteProfile(), limit: 1)
        #expect(one.map(\.place.id) == ["east"])
        // Sin salidas en la zona, ninguna
        #expect(RouteSuggestions.approaches(to: summit, places: [], designer: &designer, profile: RouteProfile()).isEmpty)
    }

    @Test func measuresSharedStretches() {
        let line = [at(0, 0), at(1_000, 0)]
        #expect(RouteSuggestions.shared(line, with: line) == 1)
        #expect(RouteSuggestions.shared(line, with: [at(0, 500), at(1_000, 500)]) == 0)
        let half = RouteSuggestions.shared(line, with: [at(500, 0), at(1_000, 0)])
        #expect(half > 0.45 && half < 0.56)
    }

    @Test func placesLabelsAwayFromTheDestinationAndEachOther() {
        let summit = at(0, 0)
        let lines = [[at(0, 2_000), summit], [at(2_000, 0), summit]]
        let labels = RouteSuggestions.labelPoints(for: lines, avoid: [summit])
        #expect(labels.count == 2)
        for (label, line) in zip(labels, lines) {
            let start = line[0]
            let fromStart = Geo.distance(start.lat, start.lon, label.lat, label.lon)
            // En el tramo central, del lado de la salida
            #expect(fromStart >= 480 && fromStart <= 1_020)
        }
        #expect(RouteSuggestions.labelPoints(for: [[]], avoid: [summit]) == [summit])
    }

    @Test func suggestsPeaksNextToTheRoute() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let plan = design([at(0), at(2_000)], ending: .sameWay)
        let route = designer.compute(plan)
        let peaks = [
            Peak(id: 1, name: "Tuca", ele: 1_300, lat: at(1_000, 1_000).lat, lon: at(1_000, 1_000).lon),
            Peak(id: 2, name: "Lejos", ele: 1_800, lat: at(1_000, 3_000).lat, lon: at(1_000, 3_000).lon),
            Peak(id: 3, name: "Encima", ele: 1_100, lat: at(500, 800).lat, lon: at(500, 800).lon),
        ]
        let nearby = RouteSuggestions.nearbyPeaks(peaks, route: route, excluding: [])
        #expect(nearby.map(\.peak.id) == [1])
        #expect(abs(nearby[0].distance - 200) < 5)
        #expect(nearby[0].insertAt == 1)
    }

    @Test func findsPlacesAlongTheRoute() {
        var designer = RouteDesigner(network: TrailNetwork(data: summitData(), elevation: rising))
        let plan = design([at(0), at(2_000)], ending: .none)
        let route = designer.compute(plan)
        let places = [
            TrailPlace(id: "spring", kind: .water, point: at(500, 820), name: "Fuente del Hayedo", tags: [:]),
            TrailPlace(id: "view", kind: .viewpoint, point: at(500, 1_200), name: nil, tags: [:]),
        ]
        let analysis = RouteAnalysis(route: route, waypoints: plan.waypoints, places: places, elevation: rising)
        #expect(analysis.places.map(\.place.id) == ["spring"])
        #expect(abs((analysis.places.first?.along ?? 0) - 1_300) < 30)
    }

    @Test func followsAMarkedRoute() {
        let a = way(1, firstNode: 100, [(0, 0), (2_000, 0)], tags: ["highway": "path"])
        // El segundo tramo viene al revés en OSM
        let b = way(2, firstNode: 300, [(4_000, 0), (2_000, 0)], tags: ["highway": "path"])
        let route = MarkedRoute(id: 1, name: nil, ref: "PR-HU 12", network: "rwn", wayIds: [1, 2])
        let line = route.chained([a, b])
        #expect(line.count == 41)
        #expect(Geo.distance(line.last!.lat, line.last!.lon, at(4_000).lat, at(4_000).lon) < 1)
        let plan = RouteDesign.following(line, name: route.label)
        #expect(plan.waypoints.first?.kind == .start)
        #expect(plan.waypoints.count == 4)
        #expect(plan.ending == .none)
    }

    @Test func readsTheTagsOfEachWay() {
        #expect(Surface(tags: [:], kind: .lane, difficulty: nil) == .paved)
        #expect(Surface(tags: ["tracktype": "grade2"], kind: .track, difficulty: nil) == .gravel)
        #expect(Surface(tags: [:], kind: .path, difficulty: nil) == .unknown)
        #expect(Surface(tags: [:], kind: .path, difficulty: .t4) == .rock)
        #expect(Surface(tags: ["surface": "scree"], kind: .path, difficulty: nil) == .rock)
        #expect(WayAccess(tags: ["access": "private"]) == .restricted)
        #expect(WayAccess(tags: ["access": "private", "foot": "yes"]) == .open)
        #expect(WayAccess(tags: ["foot": "permissive"]) == .permissive)
        #expect(WayKind(highway: "via_ferrata") == .viaFerrata)
        let ferrata = TrailWay(id: 1, nodeIds: [1, 2], points: [at(0), at(10)], tags: ["highway": "via_ferrata"])
        #expect(ferrata.difficulty == .t5)
        #expect(TrailWay(id: 2, nodeIds: [1, 2], points: [at(0), at(10)], tags: ["highway": "path", "trail_visibility": "bad"]).poorlyMarked)
    }

    @Test func readsOverpassAnswers() throws {
        let json = """
        {"elements":[
          {"type":"way","id":7,"nodes":[1,2,3],"geometry":[{"lat":42.0,"lon":0.5},{"lat":42.001,"lon":0.5},{"lat":42.002,"lon":0.5}],
           "tags":{"highway":"path","sac_scale":"mountain_hiking","access":"private"}},
          {"type":"way","id":8,"nodes":[4,5,6],"geometry":[{"lat":42.1,"lon":0.5},null,{"lat":42.2,"lon":0.5}],"tags":{"highway":"track"}},
          {"type":"node","id":9,"lat":42.05,"lon":0.51,"tags":{"amenity":"parking","fee":"yes","name":"Agramonte"}},
          {"type":"way","id":10,"center":{"lat":42.06,"lon":0.52},"nodes":[11,12,13,11],"tags":{"amenity":"parking"}},
          {"type":"node","id":14,"lat":42.07,"lon":0.53,"tags":{"natural":"spring","name":"Fuente Fría"}},
          {"type":"relation","id":15,"members":[{"type":"way","ref":7,"role":""},{"type":"node","ref":3,"role":"guidepost"}],
           "tags":{"route":"hiking","ref":"GR 90","name":"Sendero Turístico de Aragón","network":"nwn"}}
        ]}
        """
        let data = try OverpassTrails.decode(Data(json.utf8))
        #expect(data.ways.count == 1)
        #expect(data.ways[0].difficulty == .t2)
        #expect(data.ways[0].access == .restricted)
        #expect(data.places.map(\.kind) == [.parking, .parking, .water])
        #expect(data.places[0].title == "Aparcamiento Agramonte")
        #expect(data.places[0].isPaid)
        #expect(data.routes == [MarkedRoute(id: 15, name: "Sendero Turístico de Aragón", ref: "GR 90", network: "nwn", wayIds: [7])])
        // La red sabe a qué ruta pertenece cada tramo
        let network = TrailNetwork(data: data) { _, _ in nil }
        #expect(network.attributes.first?.routes == [0])
        #expect(throws: OverpassTrails.Error.server("runtime error: Query timed out")) {
            try OverpassTrails.decode(Data(#"{"elements":[],"remark":"runtime error: Query timed out"}"#.utf8))
        }
        #expect(throws: OverpassTrails.Error.invalid) { try OverpassTrails.decode(Data("<html>".utf8)) }
        let query = OverpassTrails.query(south: 41.7, west: -1.9, north: 41.8, east: -1.8)
        #expect(query.contains("41.70000,-1.90000,41.80000,-1.80000"))
        #expect(query.contains(#"rel["route"="hiking"]"#))
    }

    @Test func toblerIsFastestGoingSlightlyDown() {
        #expect(abs(TrailRouter.toblerSpeed(slope: -0.05) * 3.6 - 6) < 0.001)
        #expect(TrailRouter.toblerSpeed(slope: 0.3) < TrailRouter.toblerSpeed(slope: 0))
        #expect(TrailRouter.toblerSpeed(slope: -0.4) < TrailRouter.toblerSpeed(slope: -0.05))
    }

    @Test func densifiesLongSegments() {
        #expect(TrailRouter.densify([at(0), at(100)], spacing: 25).count == 5)
    }

    @Test func formatsDistancesAndTimes() {
        #expect(RouteFormat.distance(347) == "350 m")
        #expect(RouteFormat.distance(1_234) == "1,2 km")
        #expect(RouteFormat.duration(5 * 3_600 + 20 * 60) == "5 h 20 min")
        #expect(RouteFormat.duration(45 * 60) == "45 min")
    }
}

@Suite struct RouteDesignCodingTests {
    @Test func readsWaypointsWithoutIdOrMode() throws {
        let json = #"[{"id":null,"lat":42.1,"lon":0.5,"kind":"summit","name":"Aneto","peakId":7,"ele":3404,"mode":null}]"#
        let waypoints = try JSONDecoder().decode([RouteDesign.Waypoint].self, from: Data(json.utf8))
        #expect(waypoints[0].mode == .trails)
        #expect(waypoints[0].peakId == 7)
        let again = try JSONDecoder().decode([RouteDesign.Waypoint].self, from: JSONEncoder().encode(waypoints))
        #expect(again == waypoints)
    }
}
