require "digest"

module Zakat
  # Reads current Sure data on demand, without writing or publishing a cached
  # result. Silver prices and ownership evidence come from trusted server code.
  class SureAssessment
    class UnavailableAccountSelection < ArgumentError; end

    def initialize(request:, assessment_id:, verified_shares:, silver_prices:,
                   precision:, eligible_owner:, total_loss_status:, property_evidence: {}, demo_cash_evidence: false)
      @request = request
      @assessment_id = assessment_id
      @verified_shares = verified_shares
      @silver_prices = silver_prices
      @precision = precision
      @eligible_owner = eligible_owner
      @total_loss_status = total_loss_status
      @demo_cash_evidence = demo_cash_evidence
      # Server-verified evidence keyed by [user_id, account_id], like cash shares.
      @property_evidence = property_evidence
    end

    def call
      raise ArgumentError, "Assessment unavailable" unless Current.user && Current.family
      raise ArgumentError, "Unsupported zakat policy" unless @request.fetch(:policy_id) == CashAssessment::POLICY

      evaluate(Current.user, Current.family, publish: false)
    end

    def publish(expected_revision: nil)
      user = Current.user
      family = Current.family
      raise ArgumentError, "Assessment unavailable" unless user && family
      raise ArgumentError, "Unsupported zakat policy" unless @request.fetch(:policy_id) == CashAssessment::POLICY

      user.with_lock { evaluate(user, family, publish: true, expected_revision:) }
    end

    private

      def evaluate(user, family, publish:, expected_revision: nil)
        date = Date.iso8601(@request.fetch(:assessment_date))
        start_date = @request.dig(:attestation, :hawl_started_on)
        from = start_date ? [ Date.iso8601(start_date), date ].min : date
        selected_ids = @request[:account_ids]
        properties = properties_for(selected_ids)
        before = sync_signature(selected_ids, properties)
        state = processing_state(before)
        return assessment({}, {}, nil).pending(state) if state

        accounts = CashSnapshot.new(from:, as_of: date, verified_shares: @verified_shares).call.to_h do |history|
          [ history.account_id, { label: history.label, currency: history.currency,
            ownership_share: history.ownership_share, balances: history.source_rows } ]
        end
        if selected_ids
          raise UnavailableAccountSelection unless (selected_ids - accounts.keys - properties.keys).empty?

          accounts = accounts.slice(*selected_ids)
        end

        anniversary = CivilHijri.anniversary(from) if start_date
        through = anniversary ? [ date, anniversary ].min : date
        owned_ids = accounts.filter_map { |id, account| id if account[:ownership_share] == 1 }
        in_transit = TransferEvidence.in_transit_during?(authorized_owned_account_ids: owned_ids, from:, through:)
        rates = exchange_rates(accounts, from..date)
        snapshot_inputs = [
          Current.user.id, Current.family.id, @request, before, accounts, rates, @silver_prices, @total_loss_status, properties
        ]
        # Keep existing saved revision IDs stable for assessments without in-transit transfers.
        snapshot_inputs << :transfer_in_transit if in_transit
        revision = Digest::SHA256.hexdigest(snapshot_inputs.map(&:inspect).join("\n"))
        snapshot = { revision:, captured_at: Time.current.utc.iso8601, source: "sure" }
        snapshot[:evidence_source] = "demo" if @demo_cash_evidence
        result = assessment(accounts, rates, snapshot, properties:, in_transit:).call
        after = sync_signature(selected_ids, properties_for(selected_ids))

        return assessment({}, {}, nil).pending(:updating) unless before == after
        return assessment({}, {}, nil).pending(:updating) if in_transit !=
          TransferEvidence.in_transit_during?(authorized_owned_account_ids: owned_ids, from:, through:)

        publish = publish && (expected_revision.nil? || expected_revision == result.dig(:snapshot, :revision))
        result.merge(comparison: AssessmentRevision.comparison_for(user:, family:, result:, publish:))
      end

      def assessment(accounts, rates, snapshot, properties: {}, in_transit: false)
        AssessmentV1.new(request: @request, assessment_id: @assessment_id, accounts:, rates:, snapshot:,
          silver_prices: @silver_prices, precision: @precision, eligible_owner: @eligible_owner,
          total_loss_status: @total_loss_status, properties:, in_transit:)
      end

      def accessible_accounts
        Current.user.accessible_accounts.where(family_id: Current.family.id)
          .where.not(status: %w[draft pending_deletion])
      end

      def properties_for(selected_ids)
        user_id = Current.user.id
        ids = selected_ids || @property_evidence.keys.filter_map { |owner_id, id| id if owner_id == user_id }
        return {} if ids.empty?

        accessible_accounts.where(accountable_type: "Property", id: ids).order(:id).filter_map do |account|
          evidence = @property_evidence[[ user_id, account.id ]]
          next unless account.owner_id == Current.user.id || evidence&.fetch(:ownership_share, nil)

          [ account.id, { label: account.name, evidence: evidence || {} } ]
        end.to_h
      end

      def sync_signature(selected_ids, properties)
        scope = accessible_accounts.where(accountable_type: "Depository")
        scope = scope.where(id: selected_ids) if selected_ids
        accounts = scope.order(:id).to_a.select do |account|
          account.owner_id == Current.user.id || @verified_shares.key?([ Current.user.id, account.id ])
        end
        if selected_ids && !(selected_ids - accounts.map(&:id) - properties.keys).empty?
          raise UnavailableAccountSelection
        end

        # Imports queue a family sync before it fans out to account syncs.
        syncables = [ Current.family, *accounts ]
        latest = Sync.latest_by_syncable(syncables).map do |key, sync|
          [ key, sync&.id, sync&.status, sync&.updated_at ]
        end
        # Older jobs may still materialize balances after a newer job finishes.
        active = Sync.for_syncables(syncables).incomplete.order(:id)
          .pluck(:syncable_type, :syncable_id, :id, :status, :updated_at)
          .map { |type, entity_id, id, status, updated_at| [ [ type, entity_id ], id, status, updated_at ] }
        (latest + active).uniq + properties.keys.map { |id| [ [ "Property", id ], nil, nil, nil ] }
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
