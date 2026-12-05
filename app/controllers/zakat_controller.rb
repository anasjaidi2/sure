require "digest"

class ZakatController < ApplicationController
  before_action :require_preview_features!
  before_action :prepare_review, except: :history, unless: :assistant_fragment?

  def show
    if request.path == zakat_path && request.query_parameters.except("locale").empty?
      redirect_to calculator_zakat_path(locale: locale_from_param)
    end
  end

  def review
    @review.items
  end

  def result
    no_store
    if params[:select_scope] == "1" && @review.account_ids.blank?
      return redirect_to review_zakat_path(@review_params), status: :see_other, alert: t("zakat.review.select_required")
    end

    @result = @demo ? demo_result : sure_result
  rescue Zakat::SureAssessment::UnavailableAccountSelection
    raise ActiveRecord::RecordNotFound
  end

  def publish_result
    raise ActiveRecord::RecordNotFound if @demo

    no_store
    revision = params[:snapshot_revision].to_s
    result = sure_result(publish_revision: revision)
    alert = t("zakat.result.revision_changed") unless result.dig(:snapshot, :revision) == revision
    redirect_to result_zakat_path(@review_params), status: :see_other, alert: alert
  rescue Zakat::SureAssessment::UnavailableAccountSelection
    raise ActiveRecord::RecordNotFound
  end

  def history
    no_store
    @history = Zakat::AssessmentHistory.new(user: Current.user, family: Current.family)
    @revisions = @history.revisions

    respond_to do |format|
      format.html do
        if params[:savings_revision].present? || params[:target_on].present?
          @savings = @history.savings_plan(@revisions, revision_id: params[:savings_revision], target_on: params[:target_on])
        end
      end
      format.csv do
        send_data @history.csv(@revisions), filename: "zakat-assessment-history.csv", type: "text/csv"
      end
    end
  end

  def explanation
    no_store
    @explanation = @demo ? demo_explanation : sure_explanation
  rescue Zakat::SureAssessment::UnavailableAccountSelection
    raise ActiveRecord::RecordNotFound
  end

  def assistant
    question = params[:question]
    raise ActionController::BadRequest unless question.nil? || question.is_a?(String)

    no_store
    if question
      @assistant_answer = Zakat::Assistant.ask(question)
      @assistant_question = question.strip.first(1000)
    end
    if assistant_fragment?
      return render partial: "zakat/assistant_answer", locals: { answer: @assistant_answer }, status: question.present? ? :ok : :unprocessable_entity
    end
    render :show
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
    def assistant_fragment?
      action_name == "assistant" && params[:chat_fragment] == "1"
    end

    def prepare_review
      @demo_available = Rails.env.development? || Rails.env.test? || demo_host_match?
      @demo = params[:demo] == "1"
      raise ActiveRecord::RecordNotFound if @demo && !@demo_available

      if @demo
        @demo_cases = JSON.parse(Rails.root.join("docs/zakat/examples/assessment-v1.json").read).fetch("cases")
        example = @demo_cases.fetch("calculated")
      end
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

    def demo_result
      @demo_case = params.fetch(:demo_case, "calculated")
      example = @demo_cases[@demo_case]
      raise ActiveRecord::RecordNotFound unless example && @review.date == @review.example_date

      example.deep_symbolize_keys
    end

    def demo_explanation
      @demo_case = params.fetch(:demo_case, "calculated_after_correction")
      example = @demo_cases[@demo_case]
      raise ActiveRecord::RecordNotFound unless example && @review.date == @review.example_date

      current = example.deep_symbolize_keys
      explain(previous: previous_demo_result(current), current:, scope: "demo")
    end

    def previous_demo_result(current)
      revision = current.dig(:comparison, :previous_revision)
      return unless revision

      @demo_cases.each_value do |candidate|
        return candidate.deep_symbolize_keys if candidate.dig("snapshot", "revision") == revision
      end
      nil
    end

    def sure_explanation
      current = sure_result
      comparison = current[:comparison]
      return withheld(:updating) if current[:processing_state].to_s.in?(%w[calculating updating])
      return withheld(:unavailable) unless comparison&.fetch(:previous_revision, nil) && comparison[:previous_amount]

      # The revision key binds the stored amount to the same user, family, scope
      # and policy, so the shared context can come from the current result.
      previous = current.slice(:assessment_date, :base_currency, :scope, :policy).merge(
        processing_state: :ready, assessment_status: current[:assessment_status],
        amount: comparison.fetch(:previous_amount), snapshot: { revision: comparison.fetch(:previous_revision) }
      )
      explain(previous:, current:, scope: "owner")
    end

    def explain(previous:, current:, scope:)
      Zakat::ResultExplanation.new(previous:, current:, authorized: true, previous_scope: scope, current_scope: scope).call
    end

    def withheld(status)
      Zakat::ResultExplanation::Explanation.new(status, nil, nil, nil, nil, [])
    end

    def sure_result(publish_revision: nil)
      # Authorize the review scope again. Review-only inputs do not establish
      # ownership, dated prices, or an attestation for calculation.
      @review.items if @review.account_ids
      request = { policy_id: @review.policy_id, assessment_date: @review.date.iso8601,
        time_zone: @review.time_zone, base_currency: @review.currency, account_ids: @review.account_ids }.compact
      evidence = Zakat::CashEvidence.for_demo(user: Current.user, family: Current.family, request:) if @demo_available
      @demo_cash_evidence = evidence.present?
      identity = [ Current.user.id, Current.family.id, request ]
      if evidence
        identity << "demo_cash_evidence"
        request = request.merge(attestation: evidence.attestation)
      end
      assessment_id = Digest::SHA256.hexdigest(identity.to_json)
      assessment = Zakat::SureAssessment.new(request:, assessment_id:, verified_shares: evidence&.verified_shares || {},
        silver_prices: evidence&.silver_prices || {}, demo_cash_evidence: @demo_cash_evidence,
        precision: Money::Currency.new(@review.currency).default_precision, eligible_owner: !Current.user.guest?,
        total_loss_status: :unknown)
      publish_revision.nil? ? assessment.call : assessment.publish(expected_revision: publish_revision)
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
        keys = %i[purpose ownership_percent acquired_on acquisition purpose_since closing_balance]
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
