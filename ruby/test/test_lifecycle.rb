# Client lifecycle and the automatic update.
require_relative "support"

class LifecycleTest < Minitest::Test
    include TestSupport
    OTC = OpenTideConstants

    def older_pointer
        JSON.generate(JSON.parse(File.read(fixture("good", "OTC_index.json")))["releases"].find { |e| e["datestamp"] == "20991231" })
    end

    def test_release_getter_checks_the_interval_and_preserves_the_held_release
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, mode: :stream, auto_update: true, update_interval: 3600)
        held = c.release
        before = held.station("OTC-T-0021").raw
        over.delete("OTC_latest-f1.json")
        asked = srv.requests.size
        assert_same held, c.release
        assert_equal asked, srv.requests.size, "release checked before the interval"
        c.instance_variable_set(:@last_check, c.send(:monotonic) - 7200)
        current = c.release
        assert_equal "20991231.2", current.datestamp
        refute_same held, current
        assert_same current, c.release
        assert_equal "20991231", held.datestamp
        assert_equal before, held.station("OTC-T-0021").raw
        # OTC-T-0021 is a tombstone in the current release: a lookup follows its merged_into
        assert_equal %w[OTC-T-0022 OTC-T-0021], current.station("OTC-T-0021").then { |s| [s.station_id, s.redirected_from] }
    ensure
        c&.close
    end

    def test_release_getter_preserves_auto_off_pinned_file_and_offline_guards
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        offline_cache = tmpdir
        OTC.new(base_url: srv.url("/"), cache_dir: offline_cache).close
        clients = [
            OTC.new(base_url: srv.url("/"), cache_dir: tmpdir),
            OTC.new(release: "20991231", base_url: srv.url("/"), cache_dir: tmpdir, auto_update: true),
            OTC.new(file: fixture("good", "OTC_20991231.jsonl"), base_url: srv.url("/"), auto_update: true),
            OTC.new(base_url: srv.url("/"), cache_dir: offline_cache, offline: true, auto_update: true)
        ]
        held = clients.map(&:release)
        over.delete("OTC_latest-f1.json")
        asked = srv.requests.size
        clients.zip(held).each do |c, rel|
            c.instance_variable_set(:@last_check, c.send(:monotonic) - 7200)
            assert_same rel, c.release
            assert_equal "20991231", c.release.datestamp
        end
        assert_equal asked, srv.requests.size, "a guarded release getter reached the server"
    ensure
        clients&.each(&:close)
    end

    def test_closed_release_getter_keeps_metadata_without_checking_for_update
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, auto_update: true)
        held = c.release
        c.close
        over.delete("OTC_latest-f1.json")
        c.instance_variable_set(:@last_check, c.send(:monotonic) - 7200)
        asked = srv.requests.size
        assert_same held, c.release
        assert_equal "20991231", c.release.datestamp
        assert_equal asked, srv.requests.size
    ensure
        c&.close
    end

    def test_release_getter_contains_update_failure_and_retains_identity
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, auto_update: true, update_interval: 3600)
        held = c.release
        before = held.station("OTC-T-0021").raw
        over["OTC_latest-f1.json"] = [404, {}, ""]
        over["OTC_latest.json"] = [404, {}, ""]
        c.instance_variable_set(:@last_check, c.send(:monotonic) - 7200)
        assert_same held, c.release
        assert_equal "release_not_found", c.last_error&.code
        assert_equal before, c.release.station("OTC-T-0021").raw
        asked = srv.requests.size
        assert_same held, c.release
        assert_equal asked, srv.requests.size, "failed getter retried before the interval"
    ensure
        c&.close
    end

    # an automatic update that fails sets last_error, and the query
    # still answers; a non-SDK error in it never escapes the query.
    def test_auto_update_failure_is_recorded_and_contained
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, auto_update: true, update_interval: 0.01)
        over["OTC_latest-f1.json"] = [404, {}, ""]
        over["OTC_latest.json"] = [404, {}, ""]
        sleep 0.05
        refute_nil c.station("OTC-T-0001")
        assert_equal "release_not_found", c.last_error&.code
        prev = c.last_error
        c.define_singleton_method(:update!) { raise NoMethodError, "boom" }
        sleep 0.05
        refute_nil c.station("OTC-T-0001")
        # A new error, for the non-SDK failure (not the release_not_found one kept from before).
        refute_same prev, c.last_error
        assert_kind_of OTC::Error, c.last_error
        assert_includes c.last_error.message, "NoMethodError: boom"
    ensure
        c&.close
    end

    # close also closes a stream Release that an update swapped out.
    def test_close_closes_swapped_out_releases
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, mode: :stream)
        old = c.release
        over.delete("OTC_latest-f1.json")
        assert c.update!.updated
        refute_nil old.station("OTC-T-0001") # still valid while the client is open
        c.close
        assert old.instance_variable_get(:@io).closed?, "the swapped-out release still holds its file"
    ensure
        c&.close
    end

    # after close every query and call is io "the release is
    # closed", in eager and stream mode; close again does nothing. A file
    # client and a latest client (whose update calls would otherwise reach
    # the server) both.
    def test_calls_after_close
        srv = serve
        to = tmpdir
        clients = %i[eager stream].flat_map do |mode|
            [[mode, OTC.new(file: fixture("good", "OTC_20991231.2.jsonl"), mode: mode)],
             [mode, OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, mode: mode)]]
        end
        clients.each do |mode, c|
            c.close
            c.close
            asked = srv.requests.size
            calls = {
                station: -> { c.station("OTC-T-0001") }, require_station: -> { c.require_station("OTC-T-0001") },
                tombstone: -> { c.tombstone("OTC-T-0005") }, station_by_alias: -> { c.station_by_alias(:noaa, "9900001") },
                stations: -> { c.stations }, iter_stations: -> { c.iter_stations }, each_station: -> { c.each_station { nil } },
                search: -> { c.search(name: "pier") }, near: -> { c.near(lat: 0, lon: 0, radius_km: 10) },
                nearest: -> { c.nearest(lat: 0, lon: 0) }, attribution: -> { c.attribution },
                verify: -> { c.verify }, cached_releases: -> { c.cached_releases }, prune: -> { c.prune },
                releases: -> { c.releases }, latest: -> { c.latest }, check_for_update: -> { c.check_for_update },
                update!: -> { c.update! }, download: -> { c.download("20991231.2", to: to) }
            }
            calls.each do |name, call|
                err = assert_raises(OTC::FileError, "#{mode} #{name}") { call.call }
                assert_includes err.message, "the release is closed", "#{mode} #{name}"
            end
            assert_equal asked, srv.requests.size, "#{mode}: a call after close reached the server"
            assert_empty Dir.children(to), "#{mode}: download after close wrote files"
        end
    ensure
        (clients || []).each { |_, c| c.close }
    end

    # a failure in an automatic update is logged with its backtrace
    # and kept in last_error as an SDK error with the original as its cause:
    # network for a transport failure, else io.
    def auto_update_failing_with(exc)
        log = Log.new
        srv = serve
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, logger: log, auto_update: true, update_interval: 0.001)
        c.define_singleton_method(:update!) { raise exc }
        sleep 0.01
        refute_nil c.station("OTC-T-0001")
        [c, log]
    rescue Exception # rubocop:disable Lint/RescueException
        c&.close # the caller never gets the client to close
        raise
    end

    def test_auto_update_non_sdk_failure_is_io_with_cause_and_backtrace
        exc = NoMethodError.new("boom")
        c, log = auto_update_failing_with(exc)
        assert_kind_of OTC::FileError, c.last_error
        assert_same exc, c.last_error.cause
        line = log.lines.find { |lvl, _| lvl == :warn }&.last.to_s
        assert_includes line, "NoMethodError"
        assert_includes line, __FILE__, "the backtrace is not logged"
    ensure
        c&.close
    end

    def test_auto_update_transport_failure_is_network_with_cause
        exc = Errno::ECONNRESET.new("reset by peer")
        c, = auto_update_failing_with(exc)
        assert_kind_of OTC::NetworkError, c.last_error
        assert_same exc, c.last_error.cause
    ensure
        c&.close
    end

    # after close the metadata stays readable, and every query and
    # iterator step (also of an iterator made before close) is io.
    def test_after_close_metadata_readable_and_queries_io
        %i[eager stream].each do |mode|
            c = OTC.new(file: fixture("good", "OTC_20991231.2.jsonl"), mode: mode)
            sub = c.station("OTC-T-0003")
            ref = c.reference_station(sub)
            rel = c.release
            it = rel.iter_stations
            it.next
            c.close
            assert_same rel, c.release, "the release attribute stays readable after close"
            assert_equal ["20991231.2", "1.0"], [rel.datestamp, rel.format_version]
            refute_nil rel.created
            assert_includes rel.citation, "20991231.2"
            assert_kind_of Array, rel.files
            calls = {
                station: -> { rel.station("OTC-T-0001") }, tombstone: -> { rel.tombstone("OTC-T-0005") },
                reference_station: -> { rel.reference_station(sub) }, subordinates_of: -> { rel.subordinates_of(ref) },
                stats: -> { rel.stats }, station_count: -> { rel.station_count }, conventions: -> { rel.conventions },
                licences: -> { rel.licences }, constituent_names: -> { rel.constituent_names },
                attribution: -> { rel.attribution }, iter_before_close: -> { it.next },
                iter_after_close: -> { rel.iter_stations.next }
            }
            calls.each do |name, call|
                err = assert_raises(OTC::FileError, "#{mode} #{name}") { call.call }
                assert_includes err.message, "the release is closed"
            end
        end
    end

    # a close that runs while update! waits for the lock wins; the
    # update installs no release that nothing would close.
    def test_update_racing_close_installs_no_release
        over = { "OTC_latest-f1.json" => [200, {}, older_pointer] }
        srv = serve(File.join(FIXTURES, "good"), over)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, mode: :stream)
        old = c.release
        over.delete("OTC_latest-f1.json")
        lock = c.instance_variable_get(:@lock)
        t = nil
        lock.synchronize do
            t = Thread.new do
                c.update!
            rescue OTC::Error => e
                e
            end
            # past check_open!, waiting for the lock; bounded, so a change in how update! waits fails the test
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
            until t.status == "sleep" || !t.alive?
                flunk "update! never waited for the lock (status #{t.status.inspect})" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
                Thread.pass
            end
            c.close
        end
        assert t.join(5), "update! did not finish within 5 s after close"
        assert_kind_of OTC::FileError, t.value
        assert_same old, c.release, "update! swapped in a release after close"
    ensure
        t&.kill
        c&.close
    end

    # (at most one check per update_interval): queries that
    # start together after the interval run one automatic update, so one
    # pointer request, not one per query.
    def test_concurrent_queries_run_one_automatic_update
        pointer = File.binread(fixture("good", "OTC_latest-f1.json"))
        slow = lambda do |_path|
            sleep 0.3 # every query thread passes the interval check while the first update runs
            [200, {}, pointer]
        end
        srv = serve(File.join(FIXTURES, "good"), "OTC_latest-f1.json" => slow)
        c = OTC.new(base_url: srv.url("/"), cache_dir: tmpdir, auto_update: true, update_interval: 3600)
        c.instance_variable_set(:@last_check, c.send(:monotonic) - 7200) # the interval has passed
        asked = srv.requests.count { |r| r.end_with?("/OTC_latest-f1.json") }
        go = Queue.new
        threads = Array.new(6) { Thread.new { go.pop; c.station("OTC-T-0001") } }
        threads.size.times { go << true }
        threads.each { |t| assert t.join(30), "a query did not finish within 30 s" }
        threads.each { |t| assert_equal "OTC-T-0001", t.value.station_id }
        assert_equal 1, srv.requests.count { |r| r.end_with?("/OTC_latest-f1.json") } - asked,
                     "pointer requests for one interval"
    ensure
        threads&.each(&:kill)
        c&.close
    end
end
