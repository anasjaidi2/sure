require "test_helper"

class ZakatHistoricalStatementTest < ActiveSupport::TestCase
  test "returns exact-date closing evidence for the owner and preserves manual provenance" do
    account = accounts(:depository)
    owner = users(:family_admin)
    date = Date.new(2025, 1, 31)
    upload = ActionDispatch::Http::UploadedFile.new(
      tempfile: Tempfile.new([ "zk-statement", ".csv" ]), filename: "zk-statement.csv", type: "text/csv"
    )
    upload.tempfile.write("date,description,amount\n2025-01-31,Deposit,100.00\n")
    upload.tempfile.rewind

    statement = AccountStatement.create_from_upload!(family: owner.family, account:, file: upload)
    statement.update!(period_end_on: date, currency: "USD", closing_balance: 500)
    statement.update_column(:sanitized_parser_output, { "pdf" => { "edited_balances" => [ "closing_balance" ] } })

    observations = evidence(owner, account, date)
    assert_equal 1, observations.size
    assert_equal 500, observations.first.amount
    assert_equal :manual, observations.first.source
    assert_equal statement.id, observations.first.reference
    assert_empty evidence(owner, account, date + 1)
    assert_empty evidence(users(:family_member), account, date)
    assert_empty evidence(users(:josh), account, date)
  ensure
    upload&.tempfile&.close!
  end

  private

    def evidence(user, account, date)
      Zakat::HistoricalEvidence.statement_observations(user:, account_id: account.id, date:, currency: "USD")
    end
end
