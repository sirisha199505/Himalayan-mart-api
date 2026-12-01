Sequel.migration do
  # Shopper accounts. The storefront moves from guest checkout to signed-in
  # checkout so a buyer can see and track their orders.
  #
  # `customers` already exists as the admin's buyer aggregate (name, email,
  # orders, spent), so an account is that same row plus credentials — one
  # record per buyer rather than two tables that drift apart. Rows created by
  # past guest checkouts have no password and simply can't sign in until the
  # buyer registers with that email, which claims the row.
  up do
    alter_table(:customers) do
      add_column :phone,           String
      add_column :password_digest, String
      add_column :reset_token,     String
      add_column :reset_sent_at,   DateTime
      add_column :last_login_at,   DateTime
      add_index  :reset_token
    end
    # Case-insensitive email lookup for sign-in. Not unique: legacy guest rows
    # may already share an email, and failing the migration on old data would
    # take the API down on boot.
    run 'CREATE INDEX IF NOT EXISTS customers_lower_email_idx ON customers (lower(email))'

    alter_table(:orders) do
      add_foreign_key :customer_id, :customers, on_delete: :set_null
      add_index :customer_id
    end
  end

  down do
    alter_table(:orders) do
      drop_index :customer_id
      drop_foreign_key :customer_id
    end
    run 'DROP INDEX IF EXISTS customers_lower_email_idx'
    alter_table(:customers) do
      drop_index  :reset_token
      drop_column :phone
      drop_column :password_digest
      drop_column :reset_token
      drop_column :reset_sent_at
      drop_column :last_login_at
    end
  end
end
