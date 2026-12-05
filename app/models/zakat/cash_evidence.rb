require "bigdecimal"
require "json"

module Zakat
  class CashEvidence
    Inputs = Data.define(:attestation, :verified_shares, :silver_prices)

    def self.for_demo(user:, family:, request:, path: ENV["ZAKAT_DEMO_EVIDENCE_FILE"])
      return if path.blank? || user.guest? || request[:account_ids].blank?

      record = JSON.parse(File.read(path))
      return unless record.is_a?(Hash) && record.values_at("user_id", "family_id", "assessment_date", "currency") ==
        [ user.id, family.id, request.fetch(:assessment_date), request.fetch(:base_currency) ]

      shares = record.fetch("ownership_shares")
      return unless shares.is_a?(Hash) && shares.keys.sort == request.fetch(:account_ids).sort

      accounts = user.accessible_accounts.where(family_id: family.id, owner_id: user.id, accountable_type: "Depository", id: shares.keys)
      return unless accounts.visible.count == shares.size

      start = Date.iso8601(record.fetch("hawl_started_on"))
      date = Date.iso8601(request.fetch(:assessment_date))
      return if start > date

      verified_shares = shares.to_h do |account_id, value|
        share = BigDecimal(value)
        return unless share.finite? && share.positive? && share <= 1

        [ [ user.id, account_id ], share ]
      end

      silver = record.fetch("silver_prices_per_gram")
      return unless silver.is_a?(Hash)

      close = [ date, CivilHijri.anniversary(start) || date ].min
      prices = [ start, close ].uniq.filter_map do |day|
        value = BigDecimal(silver[day.iso8601], exception: false)
        next unless value&.finite? && value.positive?

        [ day, CashAssessment::SilverPrice.new(day, record.fetch("currency"), value, "zakat-demo-silver", true) ]
      end.to_h

      attestation = { hawl_started_on: start.iso8601, no_material_debt: record["no_material_debt"] == true,
        no_total_loss_during_hawl: record["no_total_loss_during_hawl"] == true }
      Inputs.new(attestation:, verified_shares:, silver_prices: prices)
    rescue SystemCallError, JSON::ParserError, ArgumentError, KeyError, TypeError
      nil
    end
  end
end
