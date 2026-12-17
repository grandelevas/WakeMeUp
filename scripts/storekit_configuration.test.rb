# frozen_string_literal: true

require "json"
require "minitest/autorun"

# The local StoreKit file and SubscriptionCatalog must list the same three plans.
class StoreKitConfigurationTest < Minitest::Test
  EARLY = "com.grandelevas.wakemeup.subscription.annual.early"
  YEARLY = "com.grandelevas.wakemeup.subscription.annual"
  MONTHLY = "com.grandelevas.wakemeup.subscription.monthly"

  def test_storekit_file_matches_the_catalog
    root = File.expand_path("..", __dir__)
    document = JSON.parse(File.read(File.join(root, "Config/WakeMeUp.storekit")))
    swift = File.read(File.join(root, "WakeMeUp/Domain/Subscription.swift"))
    groups = document.fetch("subscriptionGroups")
    assert_equal 1, groups.length
    assert_equal "Wakito", groups.first.fetch("name")
    subscriptions = groups.first.fetch("subscriptions")
    assert_equal [EARLY, YEARLY, MONTHLY], subscriptions.map { |item| item.fetch("productID") }

    expected = {
      EARLY => { "price" => "3.00", "period" => "P1Y" },
      YEARLY => { "price" => "12.00", "period" => "P1Y" },
      MONTHLY => { "price" => "3.00", "period" => "P1M" }
    }
    group_id = groups.first.fetch("id")
    subscriptions.each do |item|
      id = item.fetch("productID")
      assert_includes swift, id
      assert_equal expected[id]["price"], item.fetch("displayPrice")
      assert_equal expected[id]["period"], item.fetch("recurringSubscriptionPeriod")
      assert_equal "RecurringSubscription", item.fetch("type")
      assert_equal group_id, item.fetch("subscriptionGroupID")
      intro = item.fetch("introductoryOffer")
      assert_equal "free", intro.fetch("paymentMode")
      assert_equal "P7D", intro.fetch("subscriptionPeriod")
      assert_equal 1, intro.fetch("numberOfPeriods")
      locales = item.fetch("localizations").map { |row| row.fetch("locale") }
      assert_includes locales, "en_US"
      assert_includes locales, "pl_PL"
      item.fetch("localizations").each do |row|
        assert_operator row.fetch("displayName").length, :<=, 30, row.fetch("locale")
      end
    end
    early = subscriptions.find { |item| item.fetch("productID") == EARLY }
    descriptions = early.fetch("localizations").to_h { |row| [row.fetch("locale"), row.fetch("description")] }
    assert_includes descriptions.fetch("en_US"), "100,000"
    assert_includes descriptions.fetch("en_US"), "3 €"
    assert_includes descriptions.fetch("pl_PL"), "100 000"
    assert_includes descriptions.fetch("pl_PL"), "3 €"
    descriptions.each_value do |text|
      assert_operator text.length, :<=, 45, text
    end
    assert_includes swift, EARLY
    assert_includes swift, YEARLY
    assert_includes swift, MONTHLY
  end
end
