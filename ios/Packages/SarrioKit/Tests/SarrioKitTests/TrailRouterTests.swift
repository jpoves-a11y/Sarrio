import Foundation
import Testing
@testable import SarrioKit

private let meter = 1 / 111_195.0
private let cosLat = cos(42 * Double.pi / 180)

/// Un punto a `north` m al norte y `east` m al este de (42, 0.5).
private func at(_ north: Double, _ east: Double = 0) -> GeoPoint {
    GeoPoint(lat: 42 + north * meter, lon: 0.5 + east * meter / cosLat)
}

/// Un camino con un nodo cada 100 m a lo largo de los puntos dados (en metros norte, este).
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
    let ids = points.indices.map { firstNode + Int64($0) }
    return TrailWay(id: id, nodeIds: ids, points: points, tags: tags)
}

/// La cima a 2 km al norte, 400 m más arriba. Una subida directa (T5) y una pista que da la vuelta
/// (3,6 km), con la salida y la cima como nodos compartidos.
private func network(isolated: Bool = false) -> TrailNetwork {
    var direct = way(1, firstNode: 100, [(0, 0), (2_000, 0)], tags: ["highway": "path", "sac_scale": "demanding_alpine_hiking"])
    var track = way(2, firstNode: 200, [(0, 0), (0, 800), (2_000, 800), (2_000, 0)], tags: ["highway": "track"])
    // Salida y cima compartidas
    track.nodeIds[0] = direct.nodeIds.first!
    track.nodeIds[track.nodeIds.count - 1] = direct.nodeIds.last!
    direct.tags["name"] = "Canal"
    var ways = [direct, track]
    if isolated { ways.append(way(3, firstNode: 900, [(5_000, 5_000), (5_200, 5_000)], tags: ["highway": "path"])) }
    return TrailNetwork(ways: ways) { lat, _ in 1_000 + 0.2 * (lat - 42) / meter }
}

@Suite struct TrailRouterTests {
    @Test func avoidsTrailsHarderThanAllowed() throws {
        let router = TrailRouter(network: network())
        let plan = try router.plan(from: at(0), through: [at(2_000)])
        // La canal es T5: por la pista, ida y vuelta
        #expect(abs(plan.distance - 7_200) < 20)
        #expect(plan.hardest == nil)
        #expect(plan.offTrail < 1)
        #expect(plan.points.first.map { Geo.distance($0.latitude, $0.longitude, 42, 0.5) } ?? 99 < 1)
        #expect(plan.points.contains { $0.elevation != nil })
    }

    @Test func takesTheShortClimbWhenAllowed() throws {
        let router = TrailRouter(network: network())
        let plan = try router.plan(from: at(0), through: [at(2_000)], options: .init(maxDifficulty: .t6))
        #expect(abs(plan.distance - 4_000) < 20)
        #expect(plan.hardest == .t5)
    }

    @Test func comesBackAnotherWayIfAsked() throws {
        let router = TrailRouter(network: network())
        let plan = try router.plan(from: at(0), through: [at(2_000)], options: .init(maxDifficulty: .t6, differentReturn: true))
        // Sube por la canal y baja por la pista
        #expect(abs(plan.distance - 5_600) < 20)
    }

    @Test func oneWayWhenNotReturning() throws {
        let router = TrailRouter(network: network())
        let plan = try router.plan(from: at(0), through: [at(2_000)], options: .init(returnToStart: false))
        #expect(abs(plan.distance - 3_600) < 20)
    }

    @Test func walksOffTrailToASummitNextToThePath() throws {
        let router = TrailRouter(network: network())
        // Cima a 150 m de la pista: sube y baja campo a través
        let plan = try router.plan(from: at(0), through: [at(2_000, -150)])
        #expect(abs(plan.offTrail - 300) < 5)
        #expect(plan.points.contains { Geo.distance($0.latitude, $0.longitude, at(2_000, -150).lat, at(2_000, -150).lon) < 1 })
    }

    @Test func goesThroughSeveralSummitsInOrder() throws {
        let router = TrailRouter(network: network())
        // Primero la esquina de la pista y luego la cima
        let corner = at(2_000, 800)
        let plan = try router.plan(from: at(0), through: [corner, at(2_000)], options: .init(returnToStart: false))
        #expect(abs(plan.distance - 3_600) < 20)
        let cornerIndex = plan.points.firstIndex { Geo.distance($0.latitude, $0.longitude, corner.lat, corner.lon) < 1 }
        #expect(cornerIndex != nil)
    }

    @Test func explainsWhyItCannotPlan() {
        let router = TrailRouter(network: network(isolated: true))
        #expect(throws: TrailRouter.Failure.startTooFar) { try router.plan(from: at(-3_000, -3_000), through: [at(2_000)]) }
        #expect(throws: TrailRouter.Failure.summitTooFar(0)) { try router.plan(from: at(0), through: [at(9_000, 9_000)]) }
        // Hay un sendero junto a esa cima, pero no se une con los demás
        #expect(throws: TrailRouter.Failure.unreachable(0)) { try router.plan(from: at(0), through: [at(5_100, 5_000)]) }
        #expect(throws: TrailRouter.Failure.noTrails) {
            try TrailRouter(network: TrailNetwork(ways: []) { _, _ in nil }).plan(from: at(0), through: [at(1)])
        }
    }

    @Test func skipsPrivateWays() throws {
        var blocked = way(1, firstNode: 100, [(0, 0), (1_000, 0)], tags: ["highway": "track", "access": "private"])
        let open = way(2, firstNode: 300, [(0, 0), (1_000, 0)], tags: ["highway": "track", "access": "private", "foot": "yes"])
        blocked.id = 1
        #expect(!blocked.walkable)
        #expect(open.walkable)
        #expect(TrailNetwork(ways: [blocked]) { _, _ in nil }.isEmpty)
    }

    @Test func toblerIsFastestGoingSlightlyDown() {
        #expect(abs(TrailRouter.toblerSpeed(slope: -0.05) * 3.6 - 6) < 0.001)
        #expect(TrailRouter.toblerSpeed(slope: 0.3) < TrailRouter.toblerSpeed(slope: 0))
        #expect(TrailRouter.toblerSpeed(slope: -0.4) < TrailRouter.toblerSpeed(slope: -0.05))
    }

    @Test func densifiesLongSegments() {
        let points = TrailRouter.densify([at(0), at(100)], spacing: 25)
        #expect(points.count == 5)
    }

    @Test func readsOverpassAnswers() throws {
        let json = """
        {"elements":[
          {"type":"way","id":7,"nodes":[1,2,3],"geometry":[{"lat":42.0,"lon":0.5},{"lat":42.001,"lon":0.5},{"lat":42.002,"lon":0.5}],
           "tags":{"highway":"path","sac_scale":"mountain_hiking"}},
          {"type":"way","id":8,"nodes":[4,5,6],"geometry":[{"lat":42.1,"lon":0.5},null,{"lat":42.2,"lon":0.5}],"tags":{"highway":"track"}},
          {"type":"node","id":9,"lat":42.05,"lon":0.51,"tags":{"amenity":"parking"}}
        ]}
        """
        let response = try OverpassTrails.decode(Data(json.utf8))
        #expect(response.ways.count == 1)
        #expect(response.ways[0].difficulty == .t2)
        #expect(response.parkings == [GeoPoint(lat: 42.05, lon: 0.51)])
        #expect(throws: OverpassTrails.Error.server("runtime error: Query timed out")) {
            try OverpassTrails.decode(Data(#"{"elements":[],"remark":"runtime error: Query timed out"}"#.utf8))
        }
        #expect(throws: OverpassTrails.Error.invalid) { try OverpassTrails.decode(Data("<html>".utf8)) }
        #expect(OverpassTrails.query(south: 41.7, west: -1.9, north: 41.8, east: -1.8).contains("41.70000,-1.90000,41.80000,-1.80000"))
    }
}
