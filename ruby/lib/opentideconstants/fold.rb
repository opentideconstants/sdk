require "json"

class OpenTideConstants
    # Name normalisation for search. It uses the shared fold table
    # (a copy of tests/name_fold.json embedded in the gem), not Ruby's own
    # Unicode functions.
    module Fold
        TABLE_PATH = File.expand_path("name_fold.json", __dir__)
        MAP = JSON.parse(File.read(TABLE_PATH, encoding: "UTF-8"))["map"]
                  .to_h { |k, v| [k.to_i(16), v.freeze] }.freeze

        # True when the table's only ASCII rows are A-Z to a-z: an ASCII name
        # then folds with String#downcase(:ascii), not a lookup per character.
        ASCII_DOWNCASE = MAP.select { |code, _| code < 128 } == (65..90).to_h { |code| [code, (code + 32).chr] }

        module_function

        # Step 1, the table; step 2, each run of white space (U+0020 and the
        # ASCII tab, line feed, vertical tab, form feed and carriage return
        # that the table leaves) becomes one space, then only U+0020 is
        # trimmed: a NUL, for one, stays.
        def fold(name)
            if ASCII_DOWNCASE && name.ascii_only?
                out = name.downcase(:ascii).force_encoding(Encoding::UTF_8)
            else
                out = +""
                name.each_char { |ch| out << (MAP[ch.ord] || ch) }
            end
            # Most names have no run of white space to collapse and no space to trim.
            return out unless out.match?(/[\t\n\v\f\r]|  |\A | \z/)
            out.gsub(/[ \t\n\v\f\r]+/, " ").gsub(/\A +| +\z/, "")
        end
    end
end
