require "test_helper"

class ZakatActualSyncTest < ActiveSupport::TestCase
  test "an older entry and its removal change zakat after actual balance materialization" do
    owner = users(:family_admin)
    session = owner.sessions.create!
    account = owner.family.accounts.create!(name: "Zakat cash demo", currency: "ILS", balance: 0,
      owner:, accountable: Depository.new)
    from = Date.new(2025, 12, 14)
    as_of = Date.new(2026, 12, 4)
    prices = [ from, as_of ].to_h do |date|
      [ date, Zakat::CashAssessment::SilverPrice.new(date, "ILS", 5, "silver-fixture", true) ]
    end
    request = { assessment_date: as_of.iso8601, time_zone: "Asia/Gaza", base_currency: "ILS",
      policy_id: Zakat::CashAssessment::POLICY, account_ids: [ account.id ],
      attestation: { hawl_started_on: from.iso8601, no_material_debt: true } }
    assess = -> do
      Zakat::SureAssessment.new(request:, assessment_id: "sync-demo", verified_shares: { [ owner.id, account.id ] => 1 },
        silver_prices: prices, precision: 2, eligible_owner: true, total_loss_status: :unknown).call
    end
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    travel_to(as_of.noon) do
      account.entries.create!(date: from, name: "Opening", amount: 28_000, currency: "ILS",
        entryable: Valuation.new(kind: "opening_anchor"))
      account.entries.create!(date: as_of, name: "Dated ledger marker", amount: 0, currency: "ILS", entryable: Transaction.new)
      income = account.entries.create!(date: from + 30, name: "Duplicate receipt", amount: -4000, currency: "ILS",
        entryable: Transaction.new)
      income.sync_account_later
      Current.set(session:) do
        sync = account.syncs.ordered.first
        assert_equal :updating, assess.call[:processing_state]
        SyncJob.perform_now(sync)
        assert sync.reload.completed?
        result = assess.call
        assert_equal "800.00", result[:display_amount]

        income.destroy!
        income.sync_account_later
        assert_nil assess.call[:display_amount]
        sync = account.syncs.ordered.first
        SyncJob.perform_now(sync)
        assert sync.reload.completed?
        assert_equal "700.00", assess.call[:display_amount]
      end
    end
  end
end
