class ZakatController < ApplicationController
  before_action :require_preview_features!
  before_action :prepare_review

  def show
  end

  def review
    @review.items
  end

  def confirm_review
    @review.apply_details(review_details)
    @confirmed = true
    render :review
  rescue Zakat::AssessmentReview::InvalidDetails
    @review_error = t("zakat.errors.invalid_details")
    render :review, status: :unprocessable_entity
  end

  private
    def prepare_review
      @demo_available = Rails.env.development? || Rails.env.test? || demo_host_match?
      @demo = params[:demo] == "1"
      raise ActiveRecord::RecordNotFound if @demo && !@demo_available

      example = JSON.parse(Rails.root.join("docs/zakat/examples/assessment-v1.json").read).fetch("cases").fetch("calculated") if @demo
      policy = params[:policy_id]
      if policy.present? && policy != Zakat::AssessmentReview::POLICY_ID
        return invalid_setup("invalid_policy")
      end

      date = assessment_date(example)
      return invalid_setup("invalid_date") unless date

      account_ids = requested_account_ids
      raise ActiveRecord::RecordNotFound if @demo && account_ids.present?

      @review = Zakat::AssessmentReview.new(user: Current.user, family: Current.family, date: date, account_ids: account_ids, example: example)
      @review_params = { policy_id: @review.policy_id, assessment_date: date.iso8601, locale: locale_from_param, demo: ("1" if @demo), account_ids: account_ids }.compact
    end

    def assessment_date(example)
      value = params[:assessment_date]
      return example ? Date.iso8601(example.fetch("assessment_date")) : Date.current if value.nil?
      return unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      Date.iso8601(value)
    rescue Date::Error
      nil
    end

    def requested_account_ids
      ids = params[:account_ids]
      return if ids.nil?
      raise ActiveRecord::RecordNotFound unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(String) }

      ids.uniq.presence
    end

    def review_details
      details = params[:asset_reviews]
      return {} if details.nil?
      raise Zakat::AssessmentReview::InvalidDetails unless details.is_a?(ActionController::Parameters)

      details.each_pair.to_h do |id, fields|
        raise Zakat::AssessmentReview::InvalidDetails unless fields.is_a?(ActionController::Parameters)
        keys = %i[purpose ownership_percent acquired_on acquisition purpose_since]
        unless keys.all? { |key| fields[key].nil? || fields[key].is_a?(String) }
          raise Zakat::AssessmentReview::InvalidDetails
        end

        [ id, fields.permit(*keys) ]
      end
    end

    def invalid_setup(error)
      @setup_error = t("zakat.errors.#{error}")
      @review = Zakat::AssessmentReview.new(user: Current.user, family: Current.family, date: Date.current)
      @review_params = { locale: locale_from_param }.compact
      render :show, status: :unprocessable_entity
    end
end
