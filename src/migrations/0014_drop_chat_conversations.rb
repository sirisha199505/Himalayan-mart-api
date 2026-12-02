Sequel.migration do
  # The storefront AI chat was removed, so its transcript table (0013) goes too.
  up do
    drop_table?(:chat_conversations)
  end

  down do
    create_table(:chat_conversations) do
      primary_key :id
      String  :session_id, null: false, unique: true
      foreign_key :customer_id, :customers, on_delete: :set_null
      String  :customer_name
      String  :first_message, text: true
      jsonb   :messages, default: '[]'
      Integer :message_count, default: 0
      Boolean :handoff, default: false
      Boolean :active, default: true
      Integer :created_by
      Integer :updated_by
      DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
      DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
      index :updated_at
    end
  end
end
