require "date"

module Zakat
  # All evidence comes from the server-side reader. This object does not
  # authorize an HTTP request or accept balances and prices from form params.
  class AssessmentV1
    REFERENCES = %w[cash_policy_v1 hanafi_hawl_al_kasani silver_weight_zatca].freeze
    REASONS = {
      material_debt_not_ruled_out: :debt_scope_review,
      hawl_incomplete: :hawl_not_complete,
      balance_history_gap: :hawl_evidence_missing
    }.freeze

    def initialize(request:, assessment_id:, snapshot:, accounts:, rates:, silver_prices:,
                   precision:, eligible_owner:, total_loss_status:, properties: {}, in_transit: false)
      @request = request
      @assessment_id = assessment_id
      @snapshot = snapshot
      @accounts = accounts
      @exchange = DatedExchange.new(rates:)
      @silver_prices = silver_prices
      @precision = precision
      @eligible_owner = eligible_owner
      @total_loss_status = total_loss_status
      @properties = properties
      @in_transit = in_transit
    end

    def call
      raise ArgumentError, "Unsupported zakat policy" unless @request.fetch(:policy_id) == CashAssessment::POLICY

      selected_ids = @request[:account_ids]
      if selected_ids && !(selected_ids - @accounts.keys - @properties.keys).empty?
        raise ArgumentError, "Account selection unavailable"
      end

      accounts = selected_ids ? @accounts.slice(*selected_ids) : @accounts
      attestation = @request.fetch(:attestation, {})
      date = Date.iso8601(@request.fetch(:assessment_date))
      start = Date.iso8601(attestation[:hawl_started_on]) if attestation[:hawl_started_on]
      anniversary = CivilHijri.anniversary(start) if start
      close = anniversary ? [ date, anniversary ].min : date
      evidence = accounts.transform_values { |account| convert_history(account, start, close) }
      items = accounts.map { |id, account| item(id, account, evidence.fetch(id), close) }
      properties = selected_ids ? @properties.slice(*selected_ids) : @properties
      items.concat(properties.map { |id, property| property_item(id, property, date, items) })
      totals = {}
      if start && !accounts.empty?
        (start..close).each do |day|
          values = evidence.values.map { |history| history.dig(day, :amount) }
          totals[day] = values.sum if values.all?
        end
      end

      result = CashAssessment.new(start_on: start, as_of: date, currency:, precision: @precision,
        daily_totals: totals, silver_prices: @silver_prices, eligible_owner: @eligible_owner,
        no_material_debt: attestation[:no_material_debt],
        continuity_attested: @total_loss_status == :ruled_out ||
          (@total_loss_status == :unknown && attestation[:no_total_loss_during_hawl] == true)).call

      status = result.status == :missing_data ? :incomplete : result.status
      reason = REASONS.fetch(result.reason, result.reason)
      if @total_loss_status == :confirmed && result.status != :needs_review
        status = :needs_review
        reason = :wealth_depleted
      end
      if status == :incomplete && result.reason == :missing_endpoint_balance &&
          items.any? { |entry| entry[:reason_codes].include?(:fx_rate_missing) }
        reason = :fx_rate_missing
      end
      if items.any? { |entry| entry[:kind] == :property && entry[:status] == :needs_review }
        status = :needs_review
        reason = :property_purpose_ambiguous
      end
      if @in_transit && %i[calculated not_due].include?(status)
        status = :needs_review
        reason = :transfer_reconciliation_required
      end
      reasons = status == :calculated ? [] : [ reason ]
      reasons |= [ :transfer_reconciliation_required ] if @in_transit
      definitive = %i[calculated not_due].include?(status)
      missing = items.filter_map do |entry|
        code = entry[:reason_codes].first
        next if %i[included excluded].include?(entry[:status])

        action = :review_exchange_rate if code == :fx_rate_missing
        action = :review_property_purpose if entry[:kind] == :property
        { field: code == :fx_rate_missing ? :exchange_rate : code, item_id: entry[:id], code:, action: }
      end
      if !definitive && missing.none? { |field| field[:code] == reason }
        action = :review_debt if reason == :debt_scope_review
        field = reason == :debt_scope_review ? "attestation.no_material_debt" : reason
        missing << { field:, item_id: nil, code: reason, action: }
      end

      envelope.merge(
        snapshot: @snapshot, processing_state: :ready, assessment_status: status,
        amount: definitive ? decimal(result.raw_amount) : nil,
        display_amount: definitive ? display(result.amount) : nil,
        eligible_amount: definitive ? decimal(result.basis) : nil,
        nisab: { start: nisab(start), end: nisab(close) },
        hawl: { status: definitive ? (reason == :hawl_not_complete ? :not_satisfied : :satisfied) : :unknown,
          calendar_id: "islamic-civil", calendar_version: 1,
          started_on: start&.iso8601, anniversary_on: anniversary&.iso8601,
          timeline: hawl_timeline(start, close, totals) },
        formula: { id: :eligible_cash_times_rate, rate: decimal(CashAssessment::RATE), reference_ids: [ REFERENCES.first ] },
        items:, exchange_rates: evidence.values.flat_map(&:values).filter_map { |row| row[:exchange_rate] }.uniq,
        reason_codes: reasons, missing_fields: missing,
        reference_ids: REFERENCES, comparison: nil
      )
    end

    def pending(state)
      raise ArgumentError, "Invalid processing state" unless %i[updating failed].include?(state)

      reason = state == :updating ? :refresh_pending : :sync_failed
      envelope.merge(snapshot: nil, processing_state: state, assessment_status: nil, amount: nil,
        display_amount: nil, eligible_amount: nil, nisab: nil, hawl: nil, formula: nil,
        items: [], exchange_rates: [], reason_codes: [ reason ], missing_fields: [],
        reference_ids: [], comparison: nil)
    end

    private

      def envelope
        {
          contract_version: 1, assessment_id: @assessment_id, assessment_date: @request.fetch(:assessment_date),
          time_zone: @request.fetch(:time_zone), base_currency: currency,
          scope: @request[:account_ids] ? :selected_accounts : :eligible_portfolio,
          policy: { id: CashAssessment::POLICY, version: 1, madhhab: :hanafi, reference_ids: REFERENCES }
        }
      end

      def currency
        @request.fetch(:base_currency)
      end

      def decimal(amount)
        amount.is_a?(BigDecimal) ? amount.to_s("F") : amount&.to_s
      end

      def display(amount)
        whole, fraction = decimal(amount).split(".", 2)
        return whole if @precision.zero?

        "#{whole}.#{fraction.to_s.ljust(@precision, "0")}"
      end

      def hawl_timeline(start, close, totals)
        return [] unless start && start <= close && totals.any?

        days = start..close
        gap = days.find { |day| !totals.key?(day) }
        depletion = days.find { |day| totals[day]&.zero? }
        dip = days.find { |day| hawl_balance_status(day, totals) == :below_nisab }
        recovery = if depletion
          ((depletion + 1)..close).find { |day| totals[day]&.positive? }
        elsif dip
          ((dip + 1)..close).find { |day| hawl_balance_status(day, totals) == :at_or_above_nisab }
        end

        { start: start, missing_day: gap, below_nisab: dip, depleted: depletion, balance_returned: recovery }
          .filter_map { |kind, date| { kind:, date: date.iso8601 } if date }
          .sort_by { |event| event.fetch(:date) }
      end

      def hawl_balance_status(day, totals)
        total = totals[day]
        threshold = nisab(day)
        return unless total&.positive? && threshold

        total < BigDecimal(threshold.fetch(:amount)) ? :below_nisab : :at_or_above_nisab
      end

      def nisab(date)
        price = @silver_prices[date]
        return unless price && price.currency == currency && price.date == date && price.pure == true &&
          price.per_gram&.positive? && !price.source.to_s.strip.empty?

        { date: date.iso8601, amount: decimal(price.per_gram * CashAssessment::SILVER_GRAMS),
          silver_grams: CashAssessment::SILVER_GRAMS.to_s, price_per_gram: decimal(price.per_gram),
          source: { id: price.source, kind: @snapshot.values_at(:source, :evidence_source).include?("demo") ? :demo : :recorded,
            as_of: date.iso8601 } }
      end

      def convert_history(account, start, close)
        share = account[:ownership_share]
        return {} unless (share.is_a?(Integer) || share.is_a?(BigDecimal)) && share.positive? && share <= 1

        account.fetch(:balances).filter_map do |date, row|
          next if date < (start || close) || date > close
          next if row[:source_id].to_s.strip.empty?

          conversion = @exchange.call(amount: row.fetch(:amount) * share, from: account.fetch(:currency),
            to: currency, date:, allow_inverse: true)
          rate = conversion&.rate
          exchange_rate = if rate && conversion.direction != :identity
            value = conversion.direction == :inverse ? BigDecimal("1") / rate.value : rate.value
            { from_currency: account.fetch(:currency), to_currency: currency, rate: decimal(value),
              requested_on: date.iso8601, as_of: rate.date.iso8601, source_id: rate.source }
          end
          [ date, { amount: conversion&.amount, exchange_rate: } ]
        end.to_h
      end

      def item(id, account, history, date)
        row = account.fetch(:balances)[date]
        converted = history.dig(date, :amount)
        reason = if converted
          :cash_eligible
        elsif !account[:ownership_share]
          :ownership_share_missing
        elsif history.key?(date)
          :fx_rate_missing
        else
          :cash_balance_missing
        end

        { id:, kind: :cash, label: account.fetch(:label), status: converted ? :included : :incomplete,
          balance_date: row && date.iso8601, original_amount: decimal(row&.fetch(:amount)),
          original_currency: row && account.fetch(:currency),
          ownership_share: decimal(account[:ownership_share]), eligible_amount: decimal(converted),
          balance_exchange_rate: history.dig(date, :exchange_rate),
          balance_source_id: row && row[:source_id], reason_codes: [ reason ], reference_ids: [ REFERENCES.first ] }
      end

      def property_item(id, property, date, cash_items)
        evidence = property.fetch(:evidence)
        share = evidence[:ownership_share]
        classification = PropertyClassification.call(as_of: date, acquired_on: evidence[:acquired_on],
          acquisition: evidence[:acquisition], ownership_share: share, purposes: evidence.fetch(:purposes, []),
          rent_account_id: evidence[:rent_account_id])
        reasons = [ classification.reason == :primary_residence ? :personal_residence_exempt : classification.reason ]
        if cash_items.any? { |item| item[:id] == classification.rent_account_id && item[:status] == :included }
          reasons << :rent_represented_in_cash
        end
        references = classification.reason == :primary_residence ? [ "hanafi_personal_residence" ] : [ REFERENCES.first ]
        { id:, kind: :property, label: property.fetch(:label), status: classification.status,
          balance_date: nil, original_amount: nil, original_currency: nil,
          ownership_share: classification.reason == :unproven_property_share ? nil : decimal(share),
          eligible_amount: nil, balance_source_id: nil, reason_codes: reasons, reference_ids: references }
      end
  end
end
