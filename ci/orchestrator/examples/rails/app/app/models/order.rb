# frozen_string_literal: true

class Order < ApplicationRecord
  TAX_PERCENT = 10

  validates :price, numericality: { greater_than: 0 }

  def total = price + (price * TAX_PERCENT / 100)
end
