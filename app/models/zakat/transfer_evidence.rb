module Zakat
  class TransferEvidence
    Result = Data.define(:status, :transfer_id, :leg_ids, :fee_entry_ids)
    CurrencyReconciliation = Data.define(:status, :rate, :expected_amount, :received_amount)

    def self.call(transfer, authorized_owned_account_ids:)
      return Result.new(:unverified, nil, [], []) unless transfer&.confirmed?

      outgoing = transfer.outflow_transaction&.entry
      incoming = transfer.inflow_transaction&.entry
      return Result.new(:missing_leg, nil, [], []) unless outgoing && incoming

      account_ids = [ outgoing.account_id, incoming.account_id ]
      unless account_ids.uniq.size == 2 && (account_ids - authorized_owned_account_ids).empty?
        return Result.new(:outside_ownership, nil, [], [])
      end

      unless outgoing.date == incoming.date && outgoing.currency == incoming.currency &&
          outgoing.amount.positive? && outgoing.amount == -incoming.amount
        return Result.new(:requires_reconciliation, transfer.id, [], [])
      end

      # Materialized cash already reflects both legs and any posted fees.
      # Keeping their identifiers lets downstream consumers explain the
      # movement without adding or subtracting it a second time.
      fees = transfer.fee_transactions.filter_map do |transaction|
        entry = transaction.entry
        entry.id if entry && account_ids.include?(entry.account_id)
      end
      Result.new(:neutral_principal, transfer.id, [ outgoing.id, incoming.id ], fees)
    end

    # Between the two dates only one leg is in the closing balance.
    # Keep the assessment under review until the treatment of in-transit funds is established.
    def self.in_transit_during?(authorized_owned_account_ids:, from:, through:)
      return false if authorized_owned_account_ids.size < 2

      balance_entry_ids = Entry.excluding_pending.excluding_split_parents
        .where(account_id: authorized_owned_account_ids, date: ..Date.current).select(:id)

      Transfer.confirmed
        .joins("INNER JOIN entries outgoing ON outgoing.entryable_type = 'Transaction' AND outgoing.entryable_id = transfers.outflow_transaction_id")
        .joins("INNER JOIN entries incoming ON incoming.entryable_type = 'Transaction' AND incoming.entryable_id = transfers.inflow_transaction_id")
        .where(outgoing: { id: balance_entry_ids }, incoming: { id: balance_entry_ids })
        .where("outgoing.account_id <> incoming.account_id AND outgoing.date <> incoming.date")
        .where("LEAST(outgoing.date, incoming.date) <= ? AND GREATEST(outgoing.date, incoming.date) > ?", through, from)
        .exists?
    end

    # Reconcile a documented, same-day quote for review. Balances already
    # reflect the two legs and any fees; this evidence does not change them.
    def self.reconcile_currency(transfer, authorized_owned_account_ids:, exchange:)
      evidence = call(transfer, authorized_owned_account_ids:)
      unless evidence.status == :requires_reconciliation
        return CurrencyReconciliation.new(evidence.status, nil, nil, nil)
      end

      outgoing = transfer.outflow_transaction.entry
      incoming = transfer.inflow_transaction.entry
      unless outgoing.date == incoming.date && outgoing.currency != incoming.currency &&
          outgoing.amount.positive? && incoming.amount.negative?
        return CurrencyReconciliation.new(:requires_reconciliation, nil, nil, nil)
      end

      quote = exchange.call(amount: outgoing.amount, from: outgoing.currency, to: incoming.currency, date: outgoing.date)
      return CurrencyReconciliation.new(:missing_rate, nil, nil, nil) unless quote

      received = -incoming.amount
      status = quote.amount == received ? :matched_quote : :amount_mismatch
      CurrencyReconciliation.new(status, quote.rate, quote.amount, received)
    end
  end
end
