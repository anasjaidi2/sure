require "date"
require "minitest/autorun"
require_relative "../../../app/models/zakat/transfer_evidence"

class ZakatTransferEvidenceTest < Minitest::Test
  Entry = Data.define(:id, :account_id, :date, :currency, :amount)
  Transaction = Data.define(:entry)
  Transfer = Data.define(:id, :confirmed, :outflow_transaction, :inflow_transaction, :fee_transactions) do
    def confirmed?
      confirmed
    end
  end

  def setup
    date = Date.new(2026, 12, 4)
    @out = Entry.new("out", "first", date, "ILS", 2000)
    @in = Entry.new("in", "second", date, "ILS", -2000)
    @fee = Entry.new("fee", "first", date, "ILS", 5)
    @transfer = Transfer.new("confirmed", true, Transaction.new(@out), Transaction.new(@in), [ Transaction.new(@fee) ])
  end

  def test_confirms_neutral_principal_and_preserves_the_fee_reference
    result = evidence(@transfer)
    assert_equal :neutral_principal, result.status
    assert_equal %w[out in], result.leg_ids
    assert_equal %w[fee], result.fee_entry_ids
  end

  def test_unauthorized_account_hides_leg_identifiers
    result = evidence(@transfer, account_ids: [ "first" ])
    assert_equal :outside_ownership, result.status
    assert_nil result.transfer_id
    assert_empty result.leg_ids
  end

  def test_late_or_unconfirmed_movements_are_not_treated_as_neutral
    late = @transfer.with(inflow_transaction: Transaction.new(@in.with(date: @in.date + 1)))
    unconfirmed = @transfer.with(confirmed: false)
    assert_equal :requires_reconciliation, evidence(late).status
    assert_equal :unverified, evidence(unconfirmed).status
  end

  private

    def evidence(transfer, account_ids: %w[first second])
      Zakat::TransferEvidence.call(transfer, authorized_owned_account_ids: account_ids)
    end
end
