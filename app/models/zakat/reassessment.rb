require "set"

module Zakat
  class Reassessment
    Change = Data.define(:account_id, :date)
    State = Data.define(:revision, :windows, :status, :result)

    def self.invalidate(state, before: [], after: [])
      changes = before + after
      return state if changes.empty?

      windows = state.windows.dup
      changes.each do |change|
        windows[change.account_id] = [ windows[change.account_id], change.date ].compact.min
      end
      State.new(state.revision + 1, windows.freeze, :updating, nil)
    end

    def self.complete(state, revision:, rebuilt:, authorized_account_ids:, result:)
      return state unless state.status == :updating && state.revision == revision

      required_ids = state.windows.keys
      result_ids = result.fetch(:account_ids)
      permitted_ids = authorized_account_ids.to_set
      return State.new(state.revision, state.windows, :access_changed, nil) unless
        (required_ids + result_ids).all? { |id| permitted_ids.include?(id) }

      return state unless state.windows.all? do |account_id, date|
        rebuilt[account_id] && rebuilt[account_id] <= date
      end

      State.new(state.revision, {}.freeze, :ready, result)
    end

    def self.visible_result(state, authorized_account_ids:)
      return unless state.status == :ready

      state.result if (state.result.fetch(:account_ids) - authorized_account_ids.to_a).empty?
    end
  end
end
