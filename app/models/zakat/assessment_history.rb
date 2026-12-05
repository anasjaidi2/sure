require "csv"

module Zakat
  class AssessmentHistory
    COLUMNS = %w[assessed_on amount currency policy_id policy_version scope evidence_source saved_at].freeze

    def initialize(user:, family:)
      @user = user
      @family = family
    end

    def revisions
      visible_ids = @user.accessible_accounts.where(family: @family).visible.pluck(:id).to_set
      AssessmentRevision.where(user: @user).where("assessment_context ->> 'family_id' = ?", @family.id)
        .order(id: :desc).filter_map do |revision|
          context = revision.assessment_context
          ids = context.fetch("account_ids")
          next if ids.empty? || !ids.all? { |id| visible_ids.include?(id) }

          context.slice(*COLUMNS).merge("id" => revision.id.to_s, "amount" => revision.amount.to_s("F"),
            "saved_at" => revision.created_at.iso8601)
        end
    end

    def savings_plan(revisions, revision_id:, target_on:, today: Date.current)
      revision = revisions.find { |row| row.fetch("id") == revision_id && row["evidence_source"] != "demo" }
      return { status: :missing_revision } unless revision
      return { status: :invalid_date } unless target_on.is_a?(String) && target_on.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      target = Date.iso8601(target_on)
      return { status: :invalid_date } if target < today

      months = (target.year - today.year) * 12 + target.month - today.month + 1
      currency = revision.fetch("currency")
      precision = Money::Currency.new(currency).default_precision
      monthly = (BigDecimal(revision.fetch("amount")) / months).round(precision, BigDecimal::ROUND_UP)
      { status: :estimated, monthly: monthly.to_s("F"), months:, currency:, assessed_on: revision.fetch("assessed_on") }
    rescue Date::Error
      { status: :invalid_date }
    end

    def csv(revisions)
      CSV.generate do |csv|
        csv << COLUMNS
        revisions.each { |revision| csv << revision.values_at(*COLUMNS) }
      end
    end
  end
end
