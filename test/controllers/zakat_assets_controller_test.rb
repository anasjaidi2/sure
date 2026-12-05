require "test_helper"

class ZakatAssetsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    ensure_tailwind_build
  end

  test "schools and assets are reachable from the signed in preview" do
    get calculator_zakat_url
    assert_redirected_to new_session_url

    sign_in @user
    get zakat_url, params: { locale: "ar" }
    assert_redirected_to calculator_zakat_url(locale: "ar")
    follow_redirect!
    assert_response :success
    %w[الحنفي المالكي الشافعي الحنبلي].each { |name| assert_includes response.body, name }

    get calculator_zakat_url, params: { school: "maliki" }
    assert_select "a[href*='kind=gold']", count: 0
    get calculator_zakat_url, params: { school: "hanafi" }
    assert_select "a[data-turbo-frame='modal'][href*='kind=gold']", 1
    assert_select "a[data-turbo-frame='modal'][href*='kind=external_cash']", 1
    assert_select "a[href^='/zakat/cash']", 1
    get asset_zakat_url, params: { kind: "external_cash", scenario: "cash_available" }
    assert_response :success
    assert_select "input[name='assessment[opening_amount]']"
    assert_select "input[name='assessment[received_on]']", count: 0
  end

  test "the selected gold mode asks only its inputs and calculates in the modal" do
    sign_in @user
    get asset_zakat_url, params: { kind: "gold", scenario: "owned_weight" }
    assert_response :success
    assert_select "turbo-frame#modal input[name='assessment[opening_weight]']"
    assert_select "input[name='assessment[opening_amount]']", count: 0

    travel_to Date.new(2026, 12, 5).noon do
      post calculate_asset_zakat_url, params: { kind: "gold", scenario: "owned_weight",
        assessment: { opening_weight: "120", closing_weight: "120", purity: "18", started_on: "2025-12-14",
          assessed_on: "2026-12-04", share_percent: "100", continuity: "yes", debt: "no" } }
      assert_response :success
      assert_select "turbo-frame#modal [data-asset-zakat-amount]", text: /2.25/
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
    end
  end

  test "cash already recorded redirects the user to its existing scope without an amount" do
    sign_in @user
    post calculate_asset_zakat_url, params: { kind: "vehicle", scenario: "sold",
      assessment: { receipt_recorded: "yes", closing_amount: "100000" } }
    assert_response :success
    assert_select "[data-asset-zakat-amount]", count: 0
    assert_select "a[data-turbo-frame='_top'][href^='/zakat']", minimum: 1

    post calculate_asset_zakat_url, params: { kind: "vehicle", scenario: "sold", locale: "ar",
      assessment: { receipt_recorded: "no" } }
    assert_response :success
    assert_select "input[name='assessment[received_on]']"
    assert_select "label", text: /رصيد النقد المؤهّل/
    assert_select "label", text: /سعر غرام الفضة الخالصة/
    assert_includes response.body, "يُستخدم سعر الفضة لتحديد نصاب النقد فقط."
    assert_not_includes response.body, "سعر غرام الذهب"

    get asset_zakat_url, params: { kind: "gold", scenario: "owned_value", locale: "ar" }
    assert_response :success
    assert_select "label", text: /سعر غرام الذهب الخالص/
    assert_not_includes response.body, "سعر غرام الفضة"
  end

  test "recurring work and rent ask for cash balances without a single receipt date" do
    sign_in @user
    [ [ "vehicle", "work" ], [ "vehicle", "rental" ], [ "property", "rental" ] ].each do |kind, scenario|
      post calculate_asset_zakat_url, params: { kind:, scenario:, locale: "ar", assessment: { receipt_recorded: "no" } }
      assert_response :success
      assert_select "input[name='assessment[received_on]']", count: 0
      assert_select "input[name='assessment[opening_amount]']"
      assert_select "label", text: /رصيد النقد المؤهّل/
      assert_select "label", text: /سعر غرام الفضة الخالصة/
      assert_not_includes response.body, "سعر غرام الذهب"
    end
  end

  test "trade, silver and gold use distinct labels" do
    sign_in @user
    get asset_zakat_url, params: { kind: "gold", scenario: "trader", locale: "ar" }
    assert_response :success
    assert_select "label", text: /القيمة السوقية للبضاعة/
    assert_select "label", text: /سعر غرام الفضة الخالصة/
    assert_select "input[name='assessment[purity]']", count: 0

    get asset_zakat_url, params: { kind: "silver", scenario: "owned_weight", locale: "ar" }
    assert_response :success
    assert_select "label", text: /نقاوة الفضة في التاريخين/
    assert_select "input[name='assessment[opening_price]']", count: 0
  end

  test "every advertised scenario opens and handles missing inputs without reporting a total" do
    sign_in @user
    Zakat::AssetCalculator::CHOICES.each do |kind, scenarios|
      scenarios.each do |scenario, policy|
        description = "#{kind}/#{scenario}"
        get asset_zakat_url, params: { kind:, scenario:, locale: "ar" }
        assert_response :success, description
        assert_select "turbo-frame#modal", { minimum: 1 }, description

        post calculate_asset_zakat_url, params: { kind:, scenario:, locale: "ar" }
        instant = Zakat::AssetCalculator::INSTANT_MODES.include?(policy.mode)
        assert_response(instant ? :ok : :unprocessable_entity, description)
        assert_select "[data-asset-zakat-amount]", count: 0
      end
    end
  end

  test "an unknown asset or a mismatched case cannot select a policy" do
    sign_in @user
    get asset_zakat_url, params: { kind: "gold", scenario: "sold" }
    assert_response :not_found
    get asset_zakat_url, params: { kind: "unknown" }
    assert_response :not_found
  end
end
