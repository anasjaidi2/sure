class Transactions::BulkDeletionsController < ApplicationController
  def create
    # Exclude split children from bulk delete - they must be deleted via unsplit on parent
    # Only allow deletion from accounts where user has owner or full_control permission
    writable_account_ids = writable_accounts.pluck(:id)
    entries_scope = Current.family.entries
                      .where(account_id: writable_account_ids)
                      .where(parent_entry_id: nil)
    kept = []
    destroyed = Entry.transaction do
      entries = entries_scope.where(id: bulk_delete_params[:entry_ids]).filter_map do |entry|
        entry.destroy_unless_split_part_transferred!
      rescue Entry::SplitPartTransferredError
        kept << entry
        nil
      end
      entries.map(&:account).uniq.sort_by(&:id).each { |account| account.sync_later(after_running: true) }
      entries
    end

    flash[:alert] = t(".part_transferred", count: kept.size) if kept.any?
    redirect_back_or_to transactions_url, notice: "#{destroyed.count} transaction#{destroyed.count == 1 ? "" : "s"} deleted"
  end

  private
    def bulk_delete_params
      params.require(:bulk_delete).permit(entry_ids: [])
    end

    def writable_accounts
      Current.family.accounts.writable_by(Current.user)
    end
end
