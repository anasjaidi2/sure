module Zakat
  class ImportIdentity
    Entry = Data.define(:account_id, :source, :external_id, :amount, :currency, :date)
    Result = Data.define(:entries, :conflicts, :unverified)

    def self.call(entries)
      identified, unverified = entries.partition do |entry|
        [ entry.account_id, entry.source, entry.external_id ].all? { |value| !value.to_s.strip.empty? }
      end
      groups = identified.group_by { |entry| [ entry.account_id, entry.source, entry.external_id ] }
      confirmed = []
      conflicts = []
      groups.each_value do |group|
        distinct = group.uniq
        if distinct.one?
          confirmed << distinct.first
        else
          conflicts << distinct
        end
      end
      Result.new(confirmed, conflicts, unverified)
    end
  end
end
