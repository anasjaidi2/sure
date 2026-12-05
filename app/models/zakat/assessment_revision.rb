require "digest"
require "json"

class Zakat::AssessmentRevision < ApplicationRecord
  self.table_name = "zakat_assessment_revisions"

  belongs_to :user

  # Publication holds the user's row lock across the read and write.
  # Store totals only, with a key that binds comparisons to the current scope.
  def self.comparison_for(user:, family:, result:, publish:)
    return unless result[:processing_state] == :ready
    return unless %i[calculated not_due].include?(result[:assessment_status])

    policy = result.fetch(:policy)
    identity = [
      family.id, result.fetch(:assessment_id), result.fetch(:assessment_date), result.fetch(:time_zone),
      result.fetch(:base_currency), result.fetch(:scope), policy.fetch(:id), policy.fetch(:version),
      result.dig(:hawl, :started_on), result.fetch(:items).map { |item| [ item.fetch(:id), item[:ownership_share] ] }.sort_by(&:first)
    ]
    key = Digest::SHA256.hexdigest(JSON.generate(identity))
    history = where(user: user, assessment_key: key)
    snapshot = result.fetch(:snapshot).fetch(:revision)
    revision = if publish
      history.find_or_create_by!(snapshot_revision: snapshot) do |record|
        record.amount = BigDecimal(result.fetch(:amount))
        record.assessment_context = {
          family_id: family.id, assessed_on: result.fetch(:assessment_date), currency: result.fetch(:base_currency),
          policy_id: policy.fetch(:id), policy_version: policy.fetch(:version), scope: result.fetch(:scope),
          evidence_source: result.dig(:snapshot, :evidence_source),
          account_ids: result.fetch(:items).map { |item| item.fetch(:id) }.sort
        }
      end
    else
      history.find_by(snapshot_revision: snapshot)
    end
    return unless revision

    previous = history.where(id: ...revision.id).order(id: :desc).first
    return unless previous && previous.amount != revision.amount

    {
      previous_revision: previous.snapshot_revision, previous_amount: previous.amount.to_s("F"),
      delta_amount: (revision.amount - previous.amount).to_s("F"),
      reason_code: nil, reference_ids: []
    }
  end
end
