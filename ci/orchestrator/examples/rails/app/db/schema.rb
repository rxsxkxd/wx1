# frozen_string_literal: true

ActiveRecord::Schema[8.0].define(version: 1) do
  create_table "orders", force: :cascade do |t|
    t.integer "price", null: false
    t.timestamps
  end
end
