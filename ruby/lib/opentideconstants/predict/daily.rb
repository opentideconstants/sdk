require "json"

class OpenTideConstants
    module Predict
        class DailyCorrection
            FACTS = JSON.parse(File.binread(File.join(__dir__, "daily-facts.json"))).fetch("facts").freeze
            RAD = Math::PI / 180.0

            def initialize(names)
                @facts = names.map do |name|
                    FACTS.fetch(name) { raise UnsupportedError, "daily correction unavailable for #{name}" }
                end
            end

            def at(seconds)
                t = (seconds + 2209032000.0) / 3155760000.0
                p = 334 + 19.0 / 60 + 40.87 / 3600 + (3960 + 392515.94 / 3600) * t - 37.24 / 3600 * t**2 - 0.045 / 3600 * t**3
                p1 = 281 + 13.0 / 60 + 15.0 / 3600 + 6189.03 / 3600 * t + 1.63 / 3600 * t**2 + 0.012 / 3600 * t**3
                n = 259 + 10.0 / 60 + 57.12 / 3600 - (1800 + 482912.63 / 3600) * t + 7.58 / 3600 * t**2 + 0.008 / 3600 * t**3
                w = (23 + 27.0 / 60 + 8.26 / 3600) * RAD
                j = (5 + 8.0 / 60 + 43.3546 / 3600) * RAD
                nr = n * RAD
                i = Math.acos(Math.cos(w) * Math.cos(j) - Math.sin(w) * Math.sin(j) * Math.cos(nr))
                nu = Math.asin(Math.sin(j) * Math.sin(nr) / Math.sin(i))
                xi = n - Math.atan2(Math.sin(w) * Math.sin(nr) / Math.sin(i), Math.cos(nr) * Math.cos(nu) + Math.sin(nr) * Math.sin(nu) * Math.cos(w)) / RAD
                pp = (p - xi) * RAD
                q = Math.atan2(0.483 * Math.sin(pp), Math.cos(pp)) / RAD
                r = Math.atan2(Math.sin(2 * pp), 1 / (6 * Math.tan(i / 2)**2) - Math.cos(2 * pp)) / RAD
                angles = {"nu" => nu / RAD, "xi" => xi, "q" => q, "r" => r,
                          "nu_prime" => Math.atan2(Math.sin(2 * i) * Math.sin(nu), Math.sin(2 * i) * Math.cos(nu) + 0.3347) / RAD,
                          "twice_nu_double_prime" => Math.atan2(Math.sin(i)**2 * Math.sin(2 * nu), Math.sin(i)**2 * Math.cos(2 * nu) + 0.0727) / RAD,
                          "perigee_minus_xi_minus_q" => p - xi - q}
                s, c, h = Math.sin(i), Math.cos(i / 2), Math.sin(i / 2)
                factors = {"73" => (2.0 / 3 - s**2) / 0.5021, "74" => s**2 / 0.1578,
                           "75" => s * c**2 / 0.38, "76" => Math.sin(2 * i) / 0.7214,
                           "77" => s * h**2 / 0.0164, "78" => c**4 / 0.9154,
                           "79" => s**2 / 0.1565, "144" => (1 - 10 * h**2 + 15 * h**4) * c**2 / 0.5873,
                           "149" => c**6 / 0.8758,
                           "227" => Math.sqrt(0.8965 * Math.sin(2 * i)**2 + 0.6001 * Math.sin(2 * i) * Math.cos(nu) + 0.1006),
                           "235" => Math.sqrt(19.0444 * s**4 + 2.7702 * s**2 * Math.cos(2 * nu) + 0.0981)}
                factors["206"] = factors["75"] * Math.sqrt(2.31 + 1.435 * Math.cos(2 * pp))
                factors["215"] = factors["78"] * Math.sqrt(1 - 12 * Math.tan(i / 2)**2 * Math.cos(2 * pp) + 36 * Math.tan(i / 2)**4)
                values = @facts.map do |fact|
                    if fact.key?("harmonic_satellites")
                        x, y = 1.0, 0.0
                        fact["harmonic_satellites"].each do |sat|
                            theta = (sat["phase_degrees"] + sat["perigee"] * p + sat["node"] * n + sat["solar_perigee"] * p1) * RAD
                            x += sat["weight"] * Math.cos(theta)
                            y += sat["weight"] * Math.sin(theta)
                        end
                        [Math.hypot(x, y), Math.atan2(y, x) / RAD, 0.0]
                    else
                        weights = fact.fetch("angular_weights")
                        [fact.fetch("factor_powers").reduce(1.0) { |v, (k, power)| v * factors.fetch(k)**power },
                         weights.sum { |k, value| angles.fetch(k) * value }, weights.fetch("q", 0.0)]
                    end
                end
                [p, values]
            end
        end
    end
end
