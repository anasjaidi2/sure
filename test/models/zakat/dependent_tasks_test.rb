require "date"
require "minitest/autorun"

%w[cash_assessment reassessment policy_comparison historical_evidence additional_asset_review].each do |name|
  require_relative "../../../app/models/zakat/#{name}"
end

class ZakatDependentTasksTest < Minitest::Test
  def test_reassessment_retains_both_accounts_and_rejects_out_of_order_results
    model = Zakat::Reassessment
    date = Date.new(2026, 12, 4)
    initial = model::State.new(0, {}, :ready, { account_ids: [], amount: 700 })
    added = model.invalidate(initial, after: [ model::Change.new("a", date) ])
    moved = model.invalidate(added, before: [ model::Change.new("a", date) ],
      after: [ model::Change.new("b", date - 10) ])
    assert_equal({ "a" => date, "b" => date - 10 }, moved.windows)
    result = { account_ids: %w[a b], amount: 800 }
    assert_same moved, model.complete(moved, revision: added.revision, rebuilt: moved.windows,
      authorized_account_ids: %w[a b], result:)
    assert_same moved, model.complete(moved, revision: moved.revision, rebuilt: { "a" => date },
      authorized_account_ids: %w[a b], result:)
    revoked = model.complete(moved, revision: moved.revision, rebuilt: moved.windows,
      authorized_account_ids: %w[a], result:)
    assert_equal :access_changed, revoked.status
    published = model.complete(moved, revision: moved.revision, rebuilt: moved.windows,
      authorized_account_ids: %w[a b], result:)
    assert_equal result, model.visible_result(published, authorized_account_ids: %w[a b])
    assert_nil model.visible_result(published, authorized_account_ids: %w[a])
  end

  def test_comparison_sample_and_independent_history_evidence
    start = Date.new(2025, 1, 1)
    days = start..(start + 3)
    totals = days.zip([ 40_000, 30_000, 42_000, 45_000 ]).to_h
    comparison = Zakat::PolicyComparison.evaluate_sample(days:, daily_totals: totals, nisab: 34_000)
    assert_equal 1125, comparison.hanafi.amount
    assert_equal :not_due, comparison.shafii.status
    totals.delete(start + 2)
    comparison = Zakat::PolicyComparison.evaluate_sample(days:, daily_totals: totals, nisab: 34_000)
    assert_equal :missing_data, comparison.hanafi.status
    assert_equal :not_due, comparison.shafii.status
  end

  def test_historical_evidence_checks_date_and_does_not_override_conflicts
    model = Zakat::HistoricalEvidence
    date = Date.new(2026, 12, 4)
    manual = model::Observation.new("a", date, "ILS", 1000, :manual, "manual-1")
    statement = manual.with(source: :statement, reference: "statement-1")
    assert_equal statement, model.select([ manual, statement ], account_id: "a", date:, currency: "ILS").observation
    assert_equal :conflicting_evidence, model.select([ manual, statement.with(amount: 999) ],
      account_id: "a", date:, currency: "ILS").status
    assert_equal :missing_data, model.select([ manual ], account_id: "a", date: date - 1, currency: "ILS").status
    assert_equal :missing_leg, model.transfer_status(outflow_date: date, inflow_date: nil, confirmed: true)
    assert_equal :requires_reconciliation, model.transfer_status(outflow_date: date, inflow_date: date + 1, confirmed: true)
  end

  def test_additional_assets_remain_subject_to_review
    model = Zakat::AdditionalAssetReview
    result = model.call(kind: :gold, evidence: { ownership: :verified })
    assert_equal :needs_review, result.status
    assert_includes result.required_evidence, :purity
    assert_equal :represented_in_cash, model.call(kind: :collected_rent, evidence: {},
      credited_cash_account_id: "cash-1").status
    assert_equal :needs_review, model.call(kind: :mortgage, evidence: {}).status
  end
end
