require "date"

module Zakat
  module CivilHijri
    VERSION = "civil_hijri_30_year_cycle_v1"
    EPOCH_JD = 1_948_440

    def self.anniversary(date)
      return if date.jd < EPOCH_JD

      year = (30 * (date.jd - EPOCH_JD) + 10_646).div(10_631)
      month = (1..12).reverse_each.find { |candidate| first_day(year, candidate) <= date.jd }
      day_offset = date.jd - first_day(year, month)
      next_month = month == 12 ? first_day(year + 2, 1) : first_day(year + 1, month + 1)
      anniversary_jd = first_day(year + 1, month) + day_offset
      Date.jd(anniversary_jd, Date::GREGORIAN) if anniversary_jd < next_month
    end

    def self.first_day(year, month)
      EPOCH_JD + (year - 1) * 354 + (3 + 11 * year).div(30) + (59 * (month - 1) + 1).div(2)
    end
    private_class_method :first_day
  end
end
