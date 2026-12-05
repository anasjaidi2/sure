require "bigdecimal"

module Zakat
  class ResultExplanation
    Explanation = Data.define(:status, :previous_amount, :current_amount, :delta, :currency, :reference_ids)
    CONTEXT_FIELDS = %i[assessment_date base_currency scope].freeze
    DEFINITIVE_STATUSES = %w[calculated not_due].freeze

    # The caller must authorize both snapshots and supply server-resolved scope
    # signatures covering the owner and exact account selection.
    def initialize(previous:, current:, authorized:, previous_scope:, current_scope:)
      @previous = previous
      @current = current
      @authorized = authorized
      @previous_scope = previous_scope
      @current_scope = current_scope
    end

    def call
      return message(:unavailable) unless @authorized == true && matching_context?
      return message(:updating) if @current[:processing_state].to_s.in?(%w[calculating updating])
      return message(:unavailable) unless definitive?(@previous) && definitive?(@current)

      before = decimal(@previous[:amount])
      after = decimal(@current[:amount])
      return message(:unavailable) unless before && after

      delta = after - before
      references = correction_references(before, delta)
      Explanation.new(references.empty? ? :cause_unknown : :duplicate_entry_removed,
                      before, after, delta, @current[:base_currency], references)
    end

    private
      def matching_context?
        return false unless @previous && @current && @previous_scope.present? && @previous_scope == @current_scope

        CONTEXT_FIELDS.all? { |key| @previous[key].present? && @previous[key] == @current[key] } &&
          %i[id version].all? { |key| @previous.dig(:policy, key).present? && @previous.dig(:policy, key) == @current.dig(:policy, key) }
      end

      def definitive?(result)
        result[:processing_state].to_s == "ready" && DEFINITIVE_STATUSES.include?(result[:assessment_status].to_s) &&
          result.dig(:snapshot, :revision).present?
      end

      def correction_references(before, delta)
        comparison = @current[:comparison]
        return [] unless comparison && comparison[:reason_code].to_s == "duplicate_entry_removed" &&
          comparison[:previous_revision] == @previous.dig(:snapshot, :revision) &&
          decimal(comparison[:previous_amount]) == before && decimal(comparison[:delta_amount]) == delta && delta.negative?

        Array(comparison[:reference_ids]).select { |reference| Array(@current[:reference_ids]).include?(reference) }
      end

      def decimal(value)
        return unless value.is_a?(String) && value.match?(/\A-?\d+(?:\.\d+)?\z/)

        BigDecimal(value)
      end

      def message(status)
        Explanation.new(status, nil, nil, nil, nil, [])
      end
  end
end
