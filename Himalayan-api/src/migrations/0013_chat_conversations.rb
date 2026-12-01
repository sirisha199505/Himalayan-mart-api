Sequel.migration do
  # Storefront AI-chat transcripts, so staff can read what shoppers ask
  # (Admin → AI Chats). One row per chat session, rewritten as it grows.
  # Written only by the storefront's chat server with a shared key; shoppers
  # never write here directly.
  up do
    create_table(:chat_conversations) do
      primary_key :id
      String  :session_id, null: false, unique: true
      foreign_key :customer_id, :customers, on_delete: :set_null
      String  :customer_name
      String  :first_message, text: true
      jsonb   :messages, default: '[]'
      Integer :message_count, default: 0
      Boolean :handoff, default: false   # shopper asked for a person
      Boolean :active, default: true
      Integer :created_by
      Integer :updated_by
      DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
      DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
      index :updated_at
    end
  end

  down do
    drop_table(:chat_conversations)
  end
end
