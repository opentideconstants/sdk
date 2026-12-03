# Station lookups follow tombstone merged_into links (tests/fixtures/redirect).
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "opentideconstants"

class RedirectTest < Minitest::Test
    REDIRECT = File.expand_path("../../tests/fixtures/redirect", __dir__)
    OPENS = {
        eager: { file: File.join(REDIRECT, "OTC_20991231.2.json"), mode: :eager },
        stream: { file: File.join(REDIRECT, "OTC_20991231.2.jsonl"), mode: :stream },
    }.freeze
    AT = [Time.utc(2099, 6, 1)].freeze

    def each_client
        OPENS.each_value do |options|
            c = OpenTideConstants.new(**options)
            begin
                yield c
            ensure
                c.close
            end
        end
    end

    def assert_redirected(c, asked, survivor)
        [c.station(asked), c.require_station(asked)].each do |st|
            assert_equal [survivor, asked], [st.station_id, st.redirected_from]
        end
    end

    def test_direct_lookup_is_not_redirected
        each_client do |c|
            assert_nil c.station("OTC-T-0001").redirected_from
            assert_nil c.require_station("OTC-T-0001").redirected_from
        end
    end

    def test_one_hop
        each_client do |c|
            assert_redirected(c, "OTC-T-0005", "OTC-T-0001")
            assert_equal c.station("OTC-T-0001").raw, c.station("OTC-T-0005").raw
            assert_equal "OTC-T-0001", c.tombstone("OTC-T-0005").merged_into
            assert_nil c.station("OTC-T-0001").redirected_from # the cached survivor is unchanged
        end
    end

    def test_multi_hop
        each_client do |c|
            assert_redirected(c, "OTC-T-0901", "OTC-T-0001") # 0901 -> 0902 -> 0005 -> 0001
            assert_redirected(c, "OTC-T-0931", "OTC-T-0001") # 8 links, the most a lookup follows
        end
    end

    def test_loop_and_too_many_links_are_invalid_release
        each_client do |c|
            %i[station require_station].each do |lookup|
                err = assert_raises(OpenTideConstants::InvalidReleaseError) { c.public_send(lookup, "OTC-T-0911") }
                assert_includes err.message, "OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911"
                err = assert_raises(OpenTideConstants::InvalidReleaseError) { c.public_send(lookup, "OTC-T-0930") } # 9 links
                assert_includes err.message, "more than 8 merged_into links"
            end
        end
    end

    def test_removal_without_merged_into
        each_client do |c|
            # OTC-T-0921 has no merged_into; 0922 links to it; 0923 links to an id the release does not have
            %w[OTC-T-0921 OTC-T-0922 OTC-T-0923].each do |sid|
                assert_nil c.station(sid)
                err = assert_raises(OpenTideConstants::StationRemovedError) { c.require_station(sid) }
                assert_equal sid, err.tombstone.station_id
            end
            assert_nil c.tombstone("OTC-T-0921").merged_into
            assert_raises(OpenTideConstants::StationNotFoundError) { c.require_station("OTC-T-9999") }
        end
    end

    def test_predictions_by_a_removed_id_use_the_survivor
        each_client do |c|
            via = c.heights_at("OTC-T-0901", AT)
            direct = c.heights_at("OTC-T-0001", AT)
            assert_equal "OTC-T-0001", via.station_id
            assert_equal direct.items.map(&:height_m), via.items.map(&:height_m)
            assert_raises(OpenTideConstants::StationRemovedError) { c.heights_at("OTC-T-0921", AT) }
        end
    end

    def test_a_redirected_station_is_a_station_of_its_release
        each_client do |c|
            st = c.station("OTC-T-0005")
            assert_equal c.attribution([c.station("OTC-T-0001")]), c.attribution([st])
            assert_equal c.heights_at("OTC-T-0001", AT).items.map(&:height_m), c.heights_at(st, AT).items.map(&:height_m)
        end
    end
end
