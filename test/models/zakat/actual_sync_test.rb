require "test_helper"

class ZakatActualSyncTest < ActiveSupport::TestCase
  test "an older entry and its removal change zakat after actual balance materialization" do
    with_cash_history do |account, from, assess|
      income = add_receipt(account, from + 30)
      sync = account.syncs.incomplete.sole
      assert_equal :updating, assess.call[:processing_state]
      SyncJob.perform_now(sync)
      assert sync.reload.completed?
      initial_revision = assess.call.dig(:snapshot, :revision)
      initial = assess.call(publish: true, expected_revision: initial_revision)
      assert_equal "800.00", initial[:display_amount]
      assert_nil initial[:comparison]

      travel 1.second
      income.destroy!
      income.sync_account_later
      assert_no_difference "Zakat::AssessmentRevision.count" do
        assert_nil assess.call(publish: true, expected_revision: initial_revision)[:display_amount]
      end
      deletion = account.syncs.incomplete.sole
      SyncJob.perform_now(deletion)
      assert deletion.reload.completed?
      assert_no_difference "Zakat::AssessmentRevision.count" do
        current = assess.call(publish: true, expected_revision: initial_revision)
        assert_equal "700.00", current[:display_amount]
        assert_nil current[:comparison]
      end
      current_revision = assess.call.dig(:snapshot, :revision)
      assert_difference "Zakat::AssessmentRevision.count", 1 do
        corrected = assess.call(publish: true, expected_revision: current_revision)
        assert_equal "700.00", corrected[:display_amount]
        assert_equal initial.dig(:snapshot, :revision), corrected.dig(:comparison, :previous_revision)
        assert_equal BigDecimal("-100"), BigDecimal(corrected.dig(:comparison, :delta_amount))
        assert_no_difference "Zakat::AssessmentRevision.count" do
          assert_equal corrected[:comparison], assess.call(publish: true, expected_revision: current_revision)[:comparison]
          assert_equal corrected[:comparison], assess.call[:comparison]
        end
      end
    end
  end

  test "a retroactive edit stays hidden until the oldest affected date is rebuilt" do
    with_cash_history do |account, from, assess|
      income = add_receipt(account, from + 20)
      SyncJob.perform_now(account.syncs.ordered.first)
      assert_equal "800.00", assess.call[:display_amount]

      travel 1.second
      income.update!(date: from + 40, amount: -2_000)
      income.sync_account_later
      sync = account.syncs.incomplete.sole
      assert_equal from + 20, sync.window_start_date
      assert_nil assess.call[:display_amount]

      SyncJob.perform_now(sync)
      assert sync.reload.completed?
      assert_equal "750.00", assess.call[:display_amount]
    end
  end

  test "a failed historical rebuild withholds the amount until a successful retry" do
    with_cash_history do |account, from, assess|
      income = add_receipt(account, from + 20)
      SyncJob.perform_now(account.syncs.ordered.first)
      initial = assess.call
      assert_equal "800.00", initial[:display_amount]

      travel 1.second
      income.update!(amount: -2_000)
      income.sync_account_later
      failed = account.syncs.incomplete.sole
      Balance::Materializer.any_instance.expects(:materialize_balances).once.raises(StandardError, "Rebuild failed")
      SyncJob.perform_now(failed)
      Balance::Materializer.any_instance.unstub(:materialize_balances)

      assert failed.reload.failed?
      assert_equal :failed, assess.call[:processing_state]
      assert_nil assess.call[:display_amount]

      travel 1.second
      retry_sync = account.sync_later(window_start_date: failed.window_start_date)
      SyncJob.perform_now(retry_sync)
      assert retry_sync.reload.completed?
      result = assess.call
      assert_equal "750.00", result[:display_amount]
      refute_equal initial.dig(:snapshot, :revision), result.dig(:snapshot, :revision)
    end
  end

  test "a newer completed rebuild cannot expose balances while an older job is outstanding" do
    with_cash_history do |account, from, assess|
      add_receipt(account, from + 20)
      older = account.syncs.ordered.first
      travel 1.second
      newer = account.syncs.create!(window_start_date: from)
      SyncJob.perform_now(newer)

      assert newer.reload.completed?
      assert older.reload.pending?
      pending = assess.call
      assert_equal :updating, pending[:processing_state]
      assert_nil pending[:display_amount]

      SyncJob.perform_now(older)
      assert older.reload.completed?
      assert_equal "800.00", assess.call[:display_amount]
    end
  end

  test "moving a receipt rebuilds each account from the date affected there" do
    with_cash_history do |source, from, assess|
      receipt = add_receipt(source, from + 20)
      SyncJob.perform_now(source.syncs.incomplete.sole)
      assert_equal "800.00", assess.call[:display_amount]

      destination = source.family.accounts.create!(name: "Destination", currency: "ILS", balance: 0,
        owner: source.owner, accountable: Depository.new)
      destination.entries.create!(date: from, name: "Opening", amount: 2_000, currency: "ILS",
        entryable: Valuation.new(kind: "opening_anchor"))
      destination.entries.create!(date: Date.current, name: "Dated ledger marker", amount: 0, currency: "ILS",
        entryable: Transaction.new)

      travel 1.second
      receipt.update!(account: destination, date: from + 40)
      receipt.update!(name: "Moved receipt")
      receipt.sync_account_later
      source_sync = source.syncs.incomplete.sole
      destination_sync = destination.syncs.incomplete.sole
      assert_equal from + 20, source_sync.window_start_date
      assert_equal from + 40, destination_sync.window_start_date
      assert_nil assess.call[:display_amount]

      [ source_sync, destination_sync ].each { |sync| SyncJob.perform_now(sync) }
      assert destination_sync.reload.completed?
      assert_equal "700.00", assess.call[:display_amount]
      assert_equal 6_000, destination.balances.find_by!(date: Date.current, currency: "ILS").end_cash_balance
    end
  end

  test "redelivering or re-uploading a statement preserves one receipt and one zakat effect" do
    with_cash_history do |account, from, assess|
      import = account.family.imports.create!(type: "TransactionImport", account:,
        raw_file_str: "date,amount,name,statement_source,statement_row_id\n#{from + 20},-4000,Imported receipt,bank,A\n",
        date_col_label: "date", amount_col_label: "amount", name_col_label: "name",
        date_format: "%Y-%m-%d", amount_type_strategy: "signed_amount", signage_convention: "inflows_negative")
      import.generate_rows_from_csv

      assert_difference -> { account.entries.count }, 1 do
        2.times { ImportJob.perform_now(import.reload) }
      end
      assert import.reload.complete?
      assert_equal :updating, assess.call[:processing_state]
      family_sync = account.family.syncs.incomplete.sole
      Family::Syncer.any_instance.stubs(:child_syncables).returns([ account ])
      SyncJob.perform_now(family_sync)
      family_sync.children.each { |sync| SyncJob.perform_now(sync) }

      assert family_sync.reload.completed?
      assert_equal "800.00", assess.call[:display_amount]

      travel 1.second
      reupload = import.dup
      reupload.update!(status: :pending)
      reupload.generate_rows_from_csv
      assert_no_difference -> { account.entries.count } do
        ImportJob.perform_now(reupload)
      end
      assert reupload.reload.complete?
      assert_equal :updating, assess.call[:processing_state]
      retry_sync = account.family.syncs.incomplete.sole
      SyncJob.perform_now(retry_sync)
      retry_sync.children.each { |sync| SyncJob.perform_now(sync) }
      assert retry_sync.reload.completed?
      assert_equal "800.00", assess.call[:display_amount]
    end
  end

  private

    def with_cash_history
      owner = users(:family_admin)
      account = owner.family.accounts.create!(name: "Zakat cash", currency: "ILS", balance: 0,
        owner:, accountable: Depository.new)
      from = Date.new(2025, 12, 14)
      as_of = Date.new(2026, 12, 4)
      prices = [ from, as_of ].to_h do |date|
        [ date, Zakat::CashAssessment::SilverPrice.new(date, "ILS", 5, "silver-fixture", true) ]
      end
      request = { assessment_date: as_of.iso8601, time_zone: "Asia/Gaza", base_currency: "ILS",
        policy_id: Zakat::CashAssessment::POLICY, account_ids: [ account.id ],
        attestation: { hawl_started_on: from.iso8601, no_material_debt: true } }
      assess = ->(publish: false, expected_revision: nil) do
        service = Zakat::SureAssessment.new(request:, assessment_id: "sync-test",
          verified_shares: { [ owner.id, account.id ] => 1 }, silver_prices: prices, precision: 2,
          eligible_owner: true, total_loss_status: :unknown)
        publish ? service.publish(expected_revision:) : service.call
      end

      Account::MarketDataImporter.any_instance.stubs(:import_all)
      travel_to(as_of.noon)
      account.entries.create!(date: from, name: "Opening", amount: 28_000, currency: "ILS",
        entryable: Valuation.new(kind: "opening_anchor"))
      account.entries.create!(date: as_of, name: "Dated ledger marker", amount: 0, currency: "ILS",
        entryable: Transaction.new)
      Current.set(session: owner.sessions.create!) { yield account, from, assess }
    end

    def add_receipt(account, date)
      receipt = account.entries.create!(date:, name: "Receipt", amount: -4_000, currency: "ILS",
        entryable: Transaction.new)
      receipt.sync_account_later
      receipt
    end
end
