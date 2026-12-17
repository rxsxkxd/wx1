# frozen_string_literal: true

RSpec.describe Order do
  it "is saved to and read from the database" do
    order = described_class.create!(price: 500)
    expect(described_class.find(order.id).total).to eq(550)
  end

  it "starts with an empty table" do
    expect(described_class.count).to eq(0)
  end
end
