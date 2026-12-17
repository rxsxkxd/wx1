# frozen_string_literal: true

RSpec.describe Order do
  it "adds tax to the price" do
    expect(described_class.new(price: 1000).total).to eq(1100)
  end

  it "requires a positive price" do
    expect(described_class.new(price: 0)).not_to be_valid
  end
end
