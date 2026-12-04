require "date"
require "minitest/autorun"
require_relative "../../../app/models/zakat/dated_exchange"
require_relative "../../../app/models/zakat/import_identity"
require_relative "../../../app/models/zakat/property_classification"

class ZakatSupportingRulesTest < Minitest::Test
  def test_exchange_uses_date_and_direction
    date = Date.new(2026, 12, 4)
    rate = Zakat::DatedExchange::Rate.new(from: "USD", to: "ILS", date:, value: 4, source: :synthetic)
    exchange = Zakat::DatedExchange.new(rates: { [ "USD", "ILS", date ] => rate })
    assert_equal 4000, exchange.call(amount: 1000, from: "USD", to: "ILS", date:).amount
    assert_equal 250, exchange.call(amount: 1000, from: "ILS", to: "USD", date:, allow_inverse: true).amount
    assert_nil exchange.call(amount: 1000, from: "ILS", to: "USD", date:)
    assert_nil exchange.call(amount: 1000, from: "USD", to: "ILS", date: date - 1)
    assert_equal :identity, exchange.call(amount: 1000, from: "ILS", to: "ILS", date:).direction
  end

  def test_import_idempotency_keeps_distinct_and_conflicting_identities_separate
    entry = Zakat::ImportIdentity::Entry.new("account-1", "provider", "row-1", 2000, "ILS", Date.new(2026, 12, 4))
    distinct = entry.with(external_id: "row-2")
    conflict = distinct.with(amount: 1900)
    other_account = entry.with(account_id: "account-2")
    unverified = entry.with(external_id: nil)
    result = Zakat::ImportIdentity.call([ entry, entry, distinct, conflict, other_account, unverified ])
    assert_equal [ entry, other_account ], result.entries
    assert_equal [ [ distinct, conflict ] ], result.conflicts
    assert_equal [ unverified ], result.unverified
  end

  def test_property_purpose_is_dated_and_rent_is_a_cash_reference
    start = Date.new(2025, 1, 1)
    changed = Date.new(2026, 1, 1)
    classifier = Zakat::PropertyClassification
    history = [ classifier::Purpose.new(start, :home), classifier::Purpose.new(changed, :rent) ]
    before = classifier.call(as_of: changed - 1, acquired_on: start, acquisition: :purchase, ownership_share: 1, purposes: history)
    rental = classifier.call(as_of: changed, acquired_on: start, acquisition: :purchase,
      ownership_share: 1, purposes: history, rent_account_id: "cash-1")
    assert_equal :primary_residence, before.reason
    assert_equal :rental_property_principal, rental.reason
    assert_equal "cash-1", rental.rent_account_id

    resale = [ classifier::Purpose.new(start, :resale) ]
    candidate = classifier.call(as_of: changed, acquired_on: start, acquisition: :purchase, ownership_share: 1, purposes: resale)
    inherited = classifier.call(as_of: changed, acquired_on: start, acquisition: :inheritance, ownership_share: 1, purposes: resale)
    unknown = classifier.call(as_of: changed, acquired_on: start, acquisition: :purchase, ownership_share: nil, purposes: resale)
    assert_equal :trade_candidate, candidate.reason
    assert_equal :resale_requires_review, inherited.reason
    assert_equal :unproven_property_share, unknown.reason
  end
end
