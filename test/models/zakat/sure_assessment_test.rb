require "test_helper"

class ZakatSureAssessmentTest < ActiveSupport::TestCase
  setup do
    @owner = users(:family_admin)
    @session = @owner.sessions.create!
    @account = accounts(:depository)
    @start = Date.new(2025, 12, 14)
    @finish = Date.new(2026, 12, 4)
    @request = { assessment_date: @finish.iso8601, time_zone: "Asia/Gaza", base_currency: "ILS",
      policy_id: Zakat::CashAssessment::POLICY, account_ids: [ @account.id ],
      attestation: { hawl_started_on: @start.iso8601, no_material_debt: true } }
    @account.balances.where(date: @start..@finish).delete_all
    @prices = [ @start, @finish ].to_h do |date|
      [ date, Zakat::CashAssessment::SilverPrice.new(date, "ILS", 5, "silver-fixture", true) ]
    end
    [ @start, @finish ].each do |date|
      @account.balances.create!(date:, currency: "USD", balance: 99_999, start_cash_balance: 8000)
      ExchangeRate.find_or_initialize_by(from_currency: "USD", to_currency: "ILS", date:).update!(rate: 4)
    end
  end

  test "reads Sure cash and changes the revision when closing cash changes" do
    initial = assess
    assert_equal "800.00", initial[:display_amount]
    assert_equal "sure", initial.dig(:snapshot, :source)
    @account.balances.find_by!(date: @finish, currency: "USD").update!(start_cash_balance: 7000)
    corrected = assess
    assert_equal "700.00", corrected[:display_amount]
    refute_equal initial.dig(:snapshot, :revision), corrected.dig(:snapshot, :revision)
  end

  test "withholds money during sync and exposes failure without stale results" do
    sync = @account.syncs.create!(window_start_date: @start)
    pending = assess
    assert_equal :updating, pending[:processing_state]
    assert_nil pending[:amount]
    assert_empty pending[:items]

    sync.update_columns(status: "failed")
    failed = assess
    assert_equal :failed, failed[:processing_state]
    assert_nil failed[:amount]

    sync.update_columns(status: "completed")
    assert_equal "800.00", assess[:display_amount]
  end

  test "hides amounts after an import queues the family sync before account fan-out" do
    import = imports(:transaction)
    import.stubs(:import!)
    ImportJob.perform_now(import)

    assert import.reload.complete?
    assert @account.family.syncs.ordered.first.pending?
    result = assess
    assert_equal :updating, result[:processing_state]
    assert_nil result[:display_amount]
  end

  test "rejects a requested account from another family" do
    @request[:account_ids] = [ accounts(:other_asset).id ]
    other_session = users(:josh).sessions.create!
    assert_raises(ArgumentError) { assess(session: other_session) }
  end

  private

    def assess(session: @session)
      Current.set(session:) do
        Zakat::SureAssessment.new(request: @request, assessment_id: "authorized-test",
          verified_shares: { [ @owner.id, @account.id ] => 1 }, silver_prices: @prices,
          precision: 2, eligible_owner: true, total_loss_status: :ruled_out).call
      end
    end
end
