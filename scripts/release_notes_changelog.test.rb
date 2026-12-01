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
    assert_equal document["entries"].map { |entry| entry["date"] }.max, newest["date"]
    polish = ReleaseNotesChangelog.for_file(path, "pl")
    %w[Główne\ zmiany Nowe\ funkcje Poprawki\ błędów].each do |title|
      assert_includes polish, title
    end
  end
end
