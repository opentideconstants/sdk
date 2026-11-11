import Foundation

// Source-specific corrections, evaluated at UTC noon and at the annual table midpoint.
internal struct DailyAstronomy {
    let angles: [String: Double]
    let factors: [String: Double]
    let p: Double
    let node: Double
    let p1: Double

    init(_ seconds: Double) {
        let t = (seconds + 2209032000) / 3155760000
        p = 334 + 19.0/60 + 40.87/3600 + (3960 + 392515.94/3600)*t - (37.24/3600)*t*t - (0.045/3600)*t*t*t
        p1 = 281 + 13.0/60 + 15.0/3600 + (6189.03/3600)*t + (1.63/3600)*t*t + (0.012/3600)*t*t*t
        node = 259 + 10.0/60 + 57.12/3600 - (1800 + 482912.63/3600)*t + (7.58/3600)*t*t + (0.008/3600)*t*t*t
        let w = (23 + 27.0/60 + 8.26/3600)*predictionRAD
        let j = (5 + 8.0/60 + 43.3546/3600)*predictionRAD
        let n = node*predictionRAD
        let i = acos(cos(w)*cos(j) - sin(w)*sin(j)*cos(n))
        let nu = asin(sin(j)*sin(n)/sin(i))
        let xi = node - atan2(sin(w)*sin(n)/sin(i), cos(n)*cos(nu) + sin(n)*sin(nu)*cos(w))/predictionRAD
        let prime = atan2(sin(2*i)*sin(nu), sin(2*i)*cos(nu) + 0.3347)/predictionRAD
        let doublePrime = atan2(pow(sin(i),2)*sin(2*nu), pow(sin(i),2)*cos(2*nu) + 0.0727)/predictionRAD
        let P = (p - xi)*predictionRAD
        let q = atan2(0.483*sin(P), cos(P))/predictionRAD
        let r = atan2(sin(2*P), 1/(6*pow(tan(i/2),2)) - cos(2*P))/predictionRAD
        angles = ["xi": xi, "nu": nu/predictionRAD, "nu_prime": prime, "twice_nu_double_prime": doublePrime, "q": q, "r": r, "perigee_minus_xi_minus_q": p-xi-q]
        let s = sin(i), c = cos(i/2), h = sin(i/2)
        let f75 = s*c*c/0.38, f78 = pow(c,4)/0.9154
        factors = ["73": (2.0/3-s*s)/0.5021, "74": s*s/0.1578, "75": f75, "76": sin(2*i)/0.7214, "77": s*h*h/0.0164, "78": f78, "79": s*s/0.1565, "144": (1-10*h*h+15*pow(h,4))*c*c/0.5873, "149": pow(c,6)/0.8758, "206": f75*sqrt(2.31+1.435*cos(2*P)), "215": f78*sqrt(1-12*pow(tan(i/2),2)*cos(2*P)+36*pow(tan(i/2),4)), "227": sqrt(0.8965*pow(sin(2*i),2)+0.6001*sin(2*i)*cos(nu)+0.1006), "235": sqrt(19.0444*pow(s,4)+2.7702*s*s*cos(2*nu)+0.0981)]
    }
    func correction(_ fact: JSONValue) throws -> (Double, Double) {
        if !fact["harmonic_satellites"].isNull {
            var x = 1.0, y = 0.0
            for item in fact["harmonic_satellites"].array {
                let theta = ((item["phase_degrees"].number ?? 0) + (item["perigee"].number ?? 0)*p + (item["node"].number ?? 0)*node + (item["solar_perigee"].number ?? 0)*p1)*predictionRAD
                let weight = item["weight"].number ?? 0
                x += weight*cos(theta); y += weight*sin(theta)
            }
            return (hypot(x,y), atan2(y,x)/predictionRAD)
        }
        var factor = 1.0, angle = 0.0
        for key in fact["factor_powers"].object.keys.sorted() {
            guard let f = factors[key], let power = fact["factor_powers"][key].number else { throw OpenTideConstantsError.unsupported("unknown daily factor \(key)") }
            factor *= pow(f, power)
        }
        for key in fact["angular_weights"].object.keys.sorted() {
            guard let value = angles[key], let weight = fact["angular_weights"][key].number else { throw OpenTideConstantsError.unsupported("unknown daily angle \(key)") }
            angle += weight*value
        }
        return (factor, angle)
    }
    static func facts() throws -> JSONValue {
        guard let url = Bundle.module.url(forResource: "production-facts", withExtension: "json") else { throw OpenTideConstantsError.unsupported("daily astronomy facts unavailable") }
        return try JSONValue.parse(Data(contentsOf: url))["facts"]
    }
}
