# frozen_string_literal: true

require "json"

# TestFlight "What to Test" text, in the same three sections as the in-app notes.
module ReleaseNotesChangelog
  ORDER = %w[highlights features fixes].freeze
  TITLES = {
    "pl" => {
      "highlights" => "Główne zmiany",
      "features" => "Nowe funkcje",
      "fixes" => "Poprawki błędów"
    },
    "en" => {
      "highlights" => "Highlights",
      "features" => "New features",
      "fixes" => "Bug fixes"
    }
  }.freeze

  module_function

  # The first entry is What's New. Date stamps are labels, not a sort key:
  # from 3 December 2026 each edit was dated one day after the previous entry.
  def newest(document)
    document.fetch("entries").first
  end

  def text(entry, language)
    lang = language.to_s.downcase.start_with?("pl") ? "pl" : "en"
    raw = entry.dig("changes", lang) || entry.dig("changes", "en") || {}
    blocks = []
    ORDER.each do |key|
      lines = lines_for(raw, key)
      next if lines.empty?

      blocks << TITLES.fetch(lang).fetch(key)
      lines.each { |line| blocks << "- #{line}" }
      blocks << ""
    end
    blocks.join("\n").strip
  end

  def for_file(path, language)
    text(newest(JSON.parse(File.read(path))), language)
  end

  def lines_for(raw, key)
    if raw.is_a?(Array)
      return key == "highlights" ? raw : []
    end

    Array(raw[key]).map(&:to_s).reject { |line| line.strip.empty? }
  end
end
