# frozen_string_literal: true

require "minitest/autorun"
require_relative "release_notes_changelog"

class ReleaseNotesChangelogTest < Minitest::Test
  def test_polish_is_primary_and_empty_sections_are_omitted
    entry = {
      "date" => "2026-12-01",
      "build" => 64,
      "changes" => {
        "pl" => {
          "highlights" => ["Co nowego ma trzy części."],
          "features" => [],
          "fixes" => ["Widać, kto ustawił alarm."]
        },
        "en" => {
          "highlights" => ["What's New has three parts."],
          "features" => ["Send again is a tile."],
          "fixes" => ["The notice names the sender."]
        }
      }
    }
    polish = ReleaseNotesChangelog.text(entry, "pl")
    assert_includes polish, "Główne zmiany"
    assert_includes polish, "Poprawki błędów"
    refute_includes polish, "Nowe funkcje"
    english = ReleaseNotesChangelog.text(entry, "en-US")
    assert_includes english, "Highlights"
    assert_includes english, "New features"
    assert_includes english, "Bug fixes"
  end

  def test_newest_entry_wins_and_the_bundled_file_has_three_sections
    path = File.expand_path("../WakeMeUp/Resources/release-notes.json", __dir__)
    document = JSON.parse(File.read(path))
    newest = ReleaseNotesChangelog.newest(document)
    assert_equal document["entries"].first, newest
    assert_equal "2026-12-17", newest["date"]
    assert_equal "2026-12-17", document["entries"][1]["date"]
    assert_equal "2026-12-17", document["entries"][2]["date"]
    assert_equal "2026-12-15", document["entries"][3]["date"]
    assert_equal "2026-12-15", document["entries"][4]["date"]
    assert_equal "2026-12-12", document["entries"][5]["date"]
    assert_equal "2026-12-11", document["entries"][6]["date"]
    assert_equal "2026-12-10", document["entries"][7]["date"]
    assert_equal "2026-12-09", document["entries"][8]["date"]
    # Written on 9 December and stamped 13 December. It stays in the file, below the real days.
    assert_equal "2026-12-13", document["entries"][9]["date"]
    polish = ReleaseNotesChangelog.for_file(path, "pl")
    assert_includes polish, "Nowe funkcje"
    assert_includes polish, "stała cena 3 € rocznie na zawsze"
    refute_includes polish, "zablokowane"
    refute_includes polish, "Główne zmiany"
    refute_includes polish, "Poprawki błędów"
    recommended = document["entries"][1]
    recommended_polish = recommended.dig("changes", "pl", "features").join(" ")
    assert_includes recommended_polish, "polecany"
    assert_includes recommended_polish, "100 000"
    assert_includes recommended_polish, "12 EUR"
    assert_includes recommended_polish, "3 EUR"
    introduced = document["entries"][2]
    assert_includes introduced.dig("changes", "pl", "features").join(" "), "Subskrypcja"
    quiet = document["entries"][3]
    assert_includes quiet.dig("changes", "pl", "fixes").join(" "), "po cichu"
    assert_includes quiet.dig("changes", "pl", "fixes").join(" "), "bez powiadomienia"
    titles = document["entries"][4]
    assert_includes titles.dig("changes", "pl", "fixes").join(" "), "Tytuły kart"
    assert_includes titles.dig("changes", "pl", "fixes").join(" "), "wyszukiwania"
    defaults = document["entries"][5]
    assert_includes defaults.dig("changes", "pl", "fixes").join(" "), "domyślny"
    assert_includes defaults.dig("changes", "pl", "fixes").join(" "), "własny"
    search = document["entries"][6]
    assert_includes search.dig("changes", "pl", "highlights").join(" "), "wyszukiwanie"
    ringtone = document["entries"][9]
    assert_includes ringtone.dig("changes", "pl", "highlights").join(" "), "Twoje dzwonki zostają w telefonie"
  end
end
