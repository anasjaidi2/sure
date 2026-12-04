require "bigdecimal"

module Zakat
  class PropertyClassification
    Purpose = Data.define(:effective_on, :kind)
    Result = Data.define(:status, :reason, :rent_account_id)

    def self.call(as_of:, acquired_on:, acquisition:, ownership_share:, purposes:, rent_account_id: nil)
      unless (ownership_share.is_a?(Integer) || ownership_share.is_a?(BigDecimal)) &&
          ownership_share.finite? && ownership_share.positive? && ownership_share <= 1
        return Result.new(:needs_review, :unproven_property_share, nil)
      end

      return Result.new(:needs_review, :unproven_acquisition, nil) unless acquired_on && acquired_on <= as_of && acquisition
      history = purposes.select { |record| (acquired_on..as_of).cover?(record.effective_on) }
      purpose = history.max_by(&:effective_on)
      return Result.new(:needs_review, :unproven_purpose, nil) unless purpose
      if history.select { |record| record.effective_on == purpose.effective_on }.map(&:kind).uniq.size > 1
        return Result.new(:needs_review, :conflicting_purpose, nil)
      end

      case purpose.kind
      when :home
        Result.new(:excluded, :primary_residence, nil)
      when :rent
        # Rent already represented in verified cash is assessed there once.
        Result.new(:excluded, :rental_property_principal, rent_account_id)
      when :resale
        reason = acquisition == :purchase && purpose.effective_on == acquired_on ? :trade_candidate : :resale_requires_review
        Result.new(:needs_review, reason, nil)
      else
        Result.new(:needs_review, :unsupported_property_purpose, nil)
      end
    end
  end
end
