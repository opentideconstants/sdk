require_relative "daily"

class OpenTideConstants
    module Predict
        class Sum
            attr_accessor :mean
            attr_reader :table
            def initialize(table, constituents, amplitude: "amplitude_m", phase: "phase_deg", mean: 0.0, multiplier: 1.0, shift_hours: 0.0, daily: false)
                @table, @mean, @years = table, mean, {}
                @daily = daily ? DailyCorrection.new(constituents.map { |c| c.fetch("name") }) : nil
                @days = {}
                @terms = constituents.map do |constituent|
                    row = table.send(:row_for, constituent["name"])
                    speed = daily ? constituent.fetch("speed_deg_per_hour") : row["speed_deg_per_hour"]
                    [row, speed, multiplier * constituent.fetch(amplitude, 0.0), Predict.angle(constituent.fetch(phase, 0.0) + speed * shift_hours)]
                end
            end
            def year_data(year)
                @years.shift if @daily && !@years.key?(year) && @years.size >= 4
                @years[year] ||= begin
                    index = @table.send(:index_for, year)
                    [Predict.year_start(year), @terms.map { |row, speed, amplitude, phase| [speed, row["f"][index] * amplitude, row["v0u_deg"][index] - phase, speed * RAD] }]
                end
            end
            def daily?
                !@daily.nil?
            end
            def day_data(seconds, year)
                day = (seconds / 86400.0).floor * 86400
                key = [day, year]
                return @days[key] if @days.key?(key)
                origin, terms = year_data(year)
                p_day, values_day = @daily.at(day + 43200)
                p_year, values_year = @daily.at((origin + Predict.year_start(year + 1)) / 2.0)
                corrected = terms.each_with_index.map do |(speed, amplitude, argument, omega), index|
                    f, u, k = values_day[index]
                    fy, uy, = values_year[index]
                    raise UnsupportedError, "invalid daily annual factor" unless fy.finite? && fy > 0
                    [speed, amplitude * f / fy, argument + u - uy - k * (p_day - p_year), omega]
                end
                @days.shift if @days.size >= 16
                @days[key] = [origin, corrected]
            end
            def value(seconds, year = nil, derivative = false, day: nil)
                year ||= Predict.utc(seconds).year
                origin, terms = @daily ? day_data(day || seconds, year) : year_data(year)
                delta = (seconds - origin) / 3600.0
                value = 0.0
                terms.each do |speed, amplitude, argument, omega|
                    phase = Predict.angle(speed * delta + argument) * RAD
                    value += derivative ? -amplitude * omega * Math.sin(phase) : amplitude * Math.cos(phase)
                end
                derivative ? value : value + @mean
            end
            def bound(year, derivative, day: nil)
                (@daily ? day_data(day, year) : year_data(year))[1].sum { |_, amplitude, _, omega| amplitude.abs * omega**(derivative ? 2 : 1) }
            end
            def error(year, a, b, derivative, day: nil)
                origin, terms = @daily ? day_data(day, year) : year_data(year)
                delta_max = [(a - origin).abs, (b - origin).abs].max / 3600.0
                4.0 * 2.0**-52 * terms.sum { |_, amplitude, _, omega| amplitude.abs * (derivative ? omega : 1.0) * ((omega * delta_max).abs + 2.0 * Math::PI) }
            end
        end
        module_function
        def survivor(cluster, slack)
            return nil if cluster.size.even?
            return cluster[2 * ((cluster.size - 1) / 4)] if slack
            wanted = cluster[0][1]
            candidates = cluster.select { |c| c[1] == wanted }
            wanted == "high" ? candidates.max_by { |c| [c[2], -c[0]] } : candidates.min_by { |c| [c[2], c[0]] }
        end
        def events(total, start, stop, slack: false)
            unrounded_events(total, start, stop, slack: slack).select { |c| start <= (c[0] + 0.5).floor && (c[0] + 0.5).floor < stop }
        end
        def unrounded_events(total, start, stop, slack: false)
            return [] if start == stop
            return daily_events(total, start, stop) if total.daily? && !slack
            first = (start / 360.0).floor * 360 - 3600
            last = ((stop + 3600 - first) / 360.0).ceil * 360 + first
            first.step(last, 360) { |point| total.table.send(:index_for, utc(point).year) }
            derivative = !slack
            roots = []
            first.step(last - 1, 360) do |left|
                year = utc(left).year
                bound = total.bound(year, derivative)
                value = ->(t) { total.value(t, year, derivative) }
                subdivide = nil
                subdivide = lambda do |a, b, fa, fb, depth|
                    margin = bound * ((b - a) / 3600.0) * (1.0 + 1e-9) + 2.0 * total.error(year, a, b, derivative) + 1e-12 * [1.0, bound].max
                    next if fa.abs + fb.abs > margin
                    if depth < 9
                        middle = (a + b) / 2.0
                        fm = value.call(middle)
                        subdivide.call(a, middle, fa, fm, depth + 1)
                        subdivide.call(middle, b, fm, fb, depth + 1)
                        next
                    end
                    falling = fa > 0 && fb <= 0
                    rising = fa < 0 && fb >= 0
                    next unless falling || rising
                    while b - a > 0.01
                        middle = (a + b) / 2.0
                        fm = value.call(middle)
                        if falling && fm > 0 || rising && fm < 0
                            a = middle
                        else
                            b = middle
                        end
                    end
                    root = (a + b) / 2.0
                    kind = slack ? (falling ? "slack_before_ebb" : "slack_before_flood") : (falling ? "high" : "low")
                    roots << [root, kind, slack ? 0.0 : total.value(root, year)]
                end
                subdivide.call(left, left + 360, value.call(left), value.call(left + 360), 0)
            end
            (utc(first).year + 1).upto(utc(last).year) do |new_year|
                boundary = year_start(new_year)
                next unless first < boundary && boundary < last
                old = total.value(boundary, new_year - 1, derivative)
                new_value = total.value(boundary, new_year, derivative)
                next if old == 0 || new_value == 0 || (old > 0) == (new_value > 0)
                left = roots.select { |c| c[0] <= boundary }.last
                right = roots.find { |c| c[0] > boundary }
                if left && right && right[0] - left[0] < 3600
                    loser = if slack then right else survivor([left, right, left], false) == left ? right : left end
                    roots.delete_at(roots.index(loser))
                else
                    kind = slack ? (new_value > 0 ? "slack_before_flood" : "slack_before_ebb") : (old > 0 ? "high" : "low")
                    roots << [boundary, kind, slack ? 0.0 : total.value(boundary, new_year)]
                end
                roots.sort_by!(&:first)
            end
            kept, cluster = [], []
            roots.each do |candidate|
                if !cluster.empty? && candidate[0] - cluster[-1][0] >= 1.0
                    found = survivor(cluster, slack)
                    kept << found if found
                    cluster = []
                end
                cluster << candidate
            end
            found = survivor(cluster, slack)
            kept << found if found
            kept
        end
        def daily_events(total, start, stop)
            first = (start / 360.0).floor * 360 - 3600
            last = ((stop + 3600 - first) / 360.0).ceil * 360 + first
            boundaries = [first]
            boundary = (first / 86400.0).floor * 86400 + 86400
            while boundary < last
                boundaries << boundary
                boundary += 86400
            end
            boundaries << last
            roots = []
            boundaries.each_cons(2) do |segment_start, segment_end|
                year = utc(segment_start).year
                day = segment_start
                bound = total.bound(year, true, day: day)
                value = ->(t) { total.value(t, year, true, day: day) }
                subdivide = nil
                subdivide = lambda do |a, b, fa, fb, depth|
                    margin = bound * ((b - a) / 3600.0) * (1.0 + 1e-9) + 2.0 * total.error(year, a, b, true, day: day) + 1e-12 * [1.0, bound].max
                    next if fa.abs + fb.abs > margin
                    if depth < 9
                        middle = (a + b) / 2.0
                        fm = value.call(middle)
                        subdivide.call(a, middle, fa, fm, depth + 1)
                        subdivide.call(middle, b, fm, fb, depth + 1)
                        next
                    end
                    falling = fa > 0 && fb <= 0
                    rising = fa < 0 && fb >= 0
                    next unless falling || rising
                    next if (a == segment_start && fa == 0.0) || (b == segment_end && fb == 0.0)
                    while b - a > 0.01
                        middle = (a + b) / 2.0
                        fm = value.call(middle)
                        if falling && fm > 0 || rising && fm < 0
                            a = middle
                        else
                            b = middle
                        end
                    end
                    root = (a + b) / 2.0
                    next unless root > segment_start && root < segment_end
                    roots << [root, falling ? "high" : "low", total.value(root, year, false, day: day)]
                end
                left = segment_start
                while left < segment_end
                    right = [left + 360, segment_end].min
                    subdivide.call(left, right, value.call(left), value.call(right), 0)
                    left = right
                end
            end
            boundaries[1...-1].each do |point|
                left_year = utc(point - 1).year
                right_year = utc(point).year
                left_day = point - 1
                left_height = total.value(point, left_year, false, day: left_day)
                right_height = total.value(point, right_year, false, day: point)
                left_derivative = total.value(point, left_year, true, day: left_day)
                right_derivative = total.value(point, right_year, true, day: point)
                next unless left_height == right_height && left_derivative == 0.0 && right_derivative == 0.0
                before = total.value(point - 0.01, left_year, true, day: left_day)
                after = total.value(point + 0.01, right_year, true, day: point)
                next unless before * after < 0
                roots << [point, before > 0 ? "high" : "low", right_height]
            end
            roots.sort_by!(&:first)
            kept, cluster = [], []
            roots.each do |candidate|
                if !cluster.empty? && candidate[0] - cluster[-1][0] >= 1.0
                    found = survivor(cluster, false)
                    kept << found if found
                    cluster = []
                end
                cluster << candidate
            end
            found = survivor(cluster, false)
            kept << found if found
            kept
        end
        private_class_method :daily_events
        private_class_method :unrounded_events
    end
end
