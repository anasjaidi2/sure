class ZakatAssetsController < ApplicationController
  before_action :require_preview_features!
  before_action :no_store
  before_action :load_asset, only: %i[edit calculate]

  def show
    @hanafi = params[:school] == "hanafi"
  end

  def edit
    @inputs = {}
    render :edit
  end

  def calculate
    raise ActiveRecord::RecordNotFound unless @scenario

    inputs = params[:assessment]
    allowed = Zakat::AssetCalculator.fields(@scenario.mode, receipt_recorded: "no")
    @inputs = inputs.is_a?(ActionController::Parameters) ? inputs.permit(*allowed).to_h.symbolize_keys : {}
    if Zakat::AssetCalculator::RECEIPT_MODES.include?(@scenario.mode) &&
        @inputs[:receipt_recorded] == "no" && !@inputs.key?(:started_on)
      return render :edit
    end

    @result = calculate_result
    render :edit, status: @result.status == :incomplete ? :unprocessable_entity : :ok
  end

  private

    def load_asset
      # Resolve known route values without interning untrusted input or accepting
      # a calculation policy directly from the form.
      @asset = Zakat::AssetCalculator::CHOICES.keys.find { |key| key.to_s == params[:kind] }
      raise ActiveRecord::RecordNotFound unless @asset

      @scenarios = Zakat::AssetCalculator::CHOICES.fetch(@asset)
      @scenario_key = @scenarios.keys.find { |key| key.to_s == params[:scenario] }
      raise ActiveRecord::RecordNotFound if params.key?(:scenario) && !@scenario_key

      @scenario = @scenarios[@scenario_key]
      @currency = Current.family.currency
      if @scenario && Zakat::AssetCalculator::INSTANT_MODES.include?(@scenario.mode)
        @inputs = {}
        @result = calculate_result
      end
    end

    def calculate_result
      Zakat::AssetCalculator.new(scenario: @scenario, inputs: @inputs, today: Date.current,
        currency: @currency, precision: Money::Currency.new(@currency).default_precision).call
    end
end
