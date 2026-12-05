require "test_helper"

class Zakat::ResultExplanationTest < ActiveSupport::TestCase
  setup do
    cases = JSON.parse(Rails.root.join("docs/zakat/examples/assessment-v1.json").read, symbolize_names: true).fetch(:cases)
    @previous = cases.fetch(:calculated)
    @current = cases.fetch(:calculated_after_correction)
  end

  test "explains the documented decrease from 800 to 700" do
    explanation = explain

    assert_equal :duplicate_entry_removed, explanation.status
    assert_equal [ 800, 700, -100, "ILS" ], [ explanation.previous_amount, explanation.current_amount, explanation.delta, explanation.currency ]
    assert_equal [ "cash_policy_v1" ], explanation.reference_ids
  end

  test "shows the difference without attributing an unverified cause" do
    assert_equal :cause_unknown, explain(current: @current.merge(comparison: nil)).status
    mismatched = @current.fetch(:comparison).merge(previous_revision: "different")
    explanation = explain(current: @current.merge(comparison: mismatched))

    assert_equal :cause_unknown, explanation.status
    assert_equal(-100, explanation.delta)
    assert_empty explanation.reference_ids
  end

  test "withholds numbers when access, context or evidence does not match" do
    [
      explain(authorized: false),
      explain(current_scope: "other"),
      explain(current: @current.merge(base_currency: "USD")),
      explain(current: @current.merge(assessment_date: "2026-12-05")),
      explain(current: @current.merge(policy: @current.fetch(:policy).merge(version: 2))),
      explain(current: @current.merge(amount: nil))
    ].each do |explanation|
      assert_equal :unavailable, explanation.status
      assert_nil explanation.delta
      assert_nil explanation.previous_amount
    end
  end

  test "withholds numeric comparison during synchronization" do
    explanation = explain(current: @current.merge(processing_state: "updating", amount: nil))

    assert_equal :updating, explanation.status
    assert_nil explanation.current_amount
    assert_nil explanation.previous_amount
  end

  private
    def explain(**overrides)
      defaults = { previous: @previous, current: @current, authorized: true,
                   previous_scope: "owner-and-accounts", current_scope: "owner-and-accounts" }
      Zakat::ResultExplanation.new(**defaults.merge(overrides)).call
    end
end
