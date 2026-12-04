require "date"
require "minitest/autorun"
require_relative "../../../app/models/zakat/dated_exchange"
require_relative "../../../app/models/zakat/historical_evidence"
require_relative "../../../app/models/zakat/transfer_evidence"

class ZakatHistoricalProofTest < Minitest::Test
  Entry = Data.define(:id, :account_id, :date, :currency, :amount)
  Transaction = Data.define(:entry)
  Transfer = Data.define(:id, :outflow_transaction, :inflow_transaction, :fee_transactions) do
    def confirmed? = true
  end

  def setup
    @day = Date.new(2026, 12, 4)
    outgoing = Transaction.new(Entry.new("out", "first", @day, "USD", 1_000))
    incoming = Transaction.new(Entry.new("in", "second", @day, "ILS", -4_000))
    @transfer = Transfer.new("confirmed", outgoing, incoming, [])
  end

  def test_exact_dated_quote_reconciles_the_documented_amount
    rate = Zakat::DatedExchange::Rate.new("USD", "ILS", @day, 4, "bank-quote")
    result = reconcile({ [ "USD", "ILS", @day ] => rate })

    assert_equal :matched_quote, result.status
    assert_equal "bank-quote", result.rate.source
    assert_equal 4_000, result.received_amount
  end

  def test_unavailable_or_differently_dated_quote_leaves_the_transfer_unresolved
    yesterday = @day - 1
    rate = Zakat::DatedExchange::Rate.new("USD", "ILS", yesterday, 4, "old-quote")
    result = reconcile({ [ "USD", "ILS", yesterday ] => rate })

    assert_equal :missing_rate, result.status
    assert_nil result.rate
  end

  def test_a_later_leg_is_not_reconciled_even_with_a_matching_quote
    incoming = @transfer.inflow_transaction.entry.with(date: @day + 1)
    @transfer = @transfer.with(inflow_transaction: Transaction.new(incoming))
    rate = Zakat::DatedExchange::Rate.new("USD", "ILS", @day, 4, "bank-quote")

    assert_equal :requires_reconciliation, reconcile({ [ "USD", "ILS", @day ] => rate }).status
  end

  def test_missing_permission_hides_the_quote_and_amount
    result = reconcile({}, accounts: [ "first" ])

    assert_equal :outside_ownership, result.status
    assert_nil result.received_amount
  end

  def test_missing_or_non_decimal_balances_cannot_be_verified
    proof = Zakat::HistoricalEvidence
    observation = proof::Observation.new("first", @day, "ILS", 1.5, :manual, "manual-1")
    result = proof.select([ observation ], account_id: "first", date: @day, currency: "ILS")

    assert_equal :invalid_evidence, result.status
    assert_nil result.observation
  end

  def test_equal_manual_and_statement_amounts_prefer_the_statement
    proof = Zakat::HistoricalEvidence
    manual = proof::Observation.new("first", @day, "ILS", 500, :manual, "manual-1")
    statement = manual.with(amount: BigDecimal("500.00"), source: :statement, reference: "bank-1")
    result = proof.select([ manual, statement ], account_id: "first", date: @day, currency: "ILS")

    assert_equal :verified, result.status
    assert_equal statement, result.observation
  end

  private

    def reconcile(rates, accounts: %w[first second])
      exchange = Zakat::DatedExchange.new(rates:)
      Zakat::TransferEvidence.reconcile_currency(@transfer, authorized_owned_account_ids: accounts, exchange:)
    end
end
