require "digest"

module Zakat
  # Reads current Sure data on demand, without writing or publishing a cached
  # result. Silver prices and ownership evidence come from trusted server code.
  class SureAssessment
    def initialize(request:, assessment_id:, verified_shares:, silver_prices:,
                   precision:, eligible_owner:, total_loss_status:)
      @request = request
      @assessment_id = assessment_id
      @verified_shares = verified_shares
      @silver_prices = silver_prices
      @precision = precision
      @eligible_owner = eligible_owner
      @total_loss_status = total_loss_status
    end

    def call
      raise ArgumentError, "Assessment unavailable" unless Current.user && Current.family
      raise ArgumentError, "Unsupported zakat policy" unless @request.fetch(:policy_id) == CashAssessment::POLICY

      date = Date.iso8601(@request.fetch(:assessment_date))
      start_date = @request.dig(:attestation, :hawl_started_on)
      from = start_date ? [ Date.iso8601(start_date), date ].min : date
      selected_ids = @request[:account_ids]
      before = sync_signature(selected_ids)
      state = processing_state(before)
      return assessment({}, {}, nil).pending(state) if state

      accounts = CashSnapshot.new(from:, as_of: date, verified_shares: @verified_shares).call.to_h do |history|
        [ history.account_id, { label: history.label, currency: history.currency,
          ownership_share: history.ownership_share, balances: history.source_rows } ]
      end
      if selected_ids
        raise ArgumentError, "Account selection unavailable" unless (selected_ids - accounts.keys).empty?

        accounts = accounts.slice(*selected_ids)
      end

      rates = exchange_rates(accounts, from..date)
      revision = Digest::SHA256.hexdigest([
        Current.user.id, Current.family.id, @request, before, accounts, rates, @silver_prices, @total_loss_status
      ].map(&:inspect).join("\n"))
      snapshot = { revision:, captured_at: Time.current.utc.iso8601, source: "sure" }
      result = assessment(accounts, rates, snapshot).call
      after = sync_signature(selected_ids)

      return assessment({}, {}, nil).pending(:updating) unless before == after

      result
    end

    private

      def assessment(accounts, rates, snapshot)
        AssessmentV1.new(request: @request, assessment_id: @assessment_id, accounts:, rates:, snapshot:,
          silver_prices: @silver_prices, precision: @precision, eligible_owner: @eligible_owner,
          total_loss_status: @total_loss_status)
      end

      def sync_signature(selected_ids)
        scope = Current.user.accessible_accounts.where(family_id: Current.family.id, accountable_type: "Depository")
          .where.not(status: %w[draft pending_deletion])
        scope = scope.where(id: selected_ids) if selected_ids
        accounts = scope.order(:id).to_a.select do |account|
          account.owner_id == Current.user.id || @verified_shares.key?([ Current.user.id, account.id ])
        end
        if selected_ids && !(selected_ids - accounts.map(&:id)).empty?
          raise ArgumentError, "Account selection unavailable"
        end

        # Imports queue a family sync before it fans out to account syncs.
        Sync.latest_by_syncable([ Current.family, *accounts ]).map do |key, sync|
          [ key, sync&.id, sync&.status, sync&.updated_at ]
        end
      end

      def processing_state(signature)
        statuses = signature.map { |_, _, status, _| status }
        return :updating if (statuses & %w[pending syncing]).any?
        :failed if (statuses & %w[failed stale]).any?
      end

      def exchange_rates(accounts, dates)
        base = @request.fetch(:base_currency)
        currencies = accounts.values.map { |account| account.fetch(:currency) }.uniq - [ base ]
        direct = ExchangeRate.where(from_currency: currencies, to_currency: base)
        inverse = ExchangeRate.where(from_currency: base, to_currency: currencies)
        direct.or(inverse).where(date: dates).order(:from_currency, :to_currency, :date).each_with_object({}) do |record, rates|
          next unless ExchangeRate.valid_rate?(record.rate)

          key = [ record.from_currency, record.to_currency, record.date ]
          rates[key] = DatedExchange::Rate.new(*key, record.rate, record.id)
        end
      end
  end
end
