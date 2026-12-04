require "test_helper"

class ZakatCashSnapshotTest < ActiveSupport::TestCase
  setup do
    @account = accounts(:depository)
    @owner = users(:family_admin)
    @first_day = Date.new(2025, 4, 1)
    @last_day = @first_day + 1
    @account.balances.where(date: @first_day..@last_day).delete_all
    @account.balances.create!(date: @first_day, currency: @account.currency, balance: 9_999,
      start_cash_balance: 500, cash_outflows: 100)
    @account.balances.create!(date: @last_day, currency: @account.currency, balance: 9_999,
      start_cash_balance: 400, cash_inflows: 50)
  end

  test "reads generated closing cash and applies only the verified share" do
    history = snapshot_for(@owner, share: BigDecimal("0.5"))
    assert_equal :complete, history.status
    assert_equal({ @first_day => 200, @last_day => 225 }, history.balances)
  end

  test "reports a historical gap without substituting the current balance" do
    @account.balances.find_by!(date: @last_day, currency: @account.currency).destroy!
    history = snapshot_for(@owner, share: 1)
    assert_equal :missing_balances, history.status
    assert_equal [ @last_day ], history.missing_dates
    assert_equal({ @first_day => 400 }, history.balances)
  end

  test "requires affirmative ownership evidence and does not infer it from access" do
    assert_equal :unproven_ownership_share, snapshot_for(@owner, share: nil).status
    member = users(:family_member)
    assert_includes member.accessible_accounts, @account
    assert_nil snapshot_for(member, share: nil)
  end

  test "rejects other-family evidence and evidence without account access" do
    other_family_user = users(:josh)
    refute_equal @owner.family_id, other_family_user.family_id
    assert_nil snapshot_for(other_family_user, share: 1)

    member = users(:family_member)
    account_shares(:depository_shared_with_member).destroy!
    refute_includes member.accessible_accounts, @account
    assert_nil snapshot_for(member, share: 1)
  end

  private

    def snapshot_for(user, share:)
      Current.set(session: user.sessions.create!) do
        Zakat::CashSnapshot.new(from: @first_day, as_of: @last_day, verified_shares: { [ user.id, @account.id ] => share })
          .call.find { |history| history.account_id == @account.id }
      end
    end
end
