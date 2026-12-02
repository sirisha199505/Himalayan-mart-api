Sequel.migration do
  up do
    # The checkout was built around Razorpay, with the gateway's names baked
    # into the schema (razorpay_order_id, razorpay_signature). The store is
    # moving to HDFC SmartGateway, so payment identity becomes generic:
    # `gateway` says which provider handled it and the rest are that
    # provider's references.
    #
    # The razorpay_* columns are kept and backfilled from, not dropped — 19
    # historical orders reference them and the admin view still reads them.
    alter_table(:orders) do
      add_column :gateway,            String  # 'hdfc' | 'razorpay' | 'cod'
      add_column :gateway_order_id,   String  # our reference as the gateway knows it
      add_column :gateway_payment_id, String  # the gateway's transaction id
      add_column :gateway_signature,  String, text: true
      add_column :gateway_status,     String  # the gateway's own status string, verbatim
      # Full status response, kept for reconciliation and dispute evidence.
      add_column :gateway_payload,    :jsonb
      # Set when the server last confirmed status with the gateway (not when
      # the browser said so) — a redirect checkout can't trust the browser.
      add_column :payment_verified_at, DateTime
    end

    # Carry the existing Razorpay orders over so reporting doesn't split in two.
    from(:orders).exclude(razorpay_order_id: nil).update(
      gateway: 'razorpay',
      gateway_order_id:   Sequel[:razorpay_order_id],
      gateway_payment_id: Sequel[:razorpay_payment_id],
      gateway_signature:  Sequel[:razorpay_signature]
    )
    # Orders that failed before the gateway ever issued an id have no
    # razorpay_order_id to copy, so tag those (and COD) from payment_method —
    # otherwise `gateway` is null on exactly the rows worth investigating.
    from(:orders).where(gateway: nil).exclude(payment_method: nil).
      update(gateway: Sequel[:payment_method])

    add_index :orders, :gateway_order_id
  end

  down do
    alter_table(:orders) do
      drop_index :gateway_order_id
      drop_column :gateway
      drop_column :gateway_order_id
      drop_column :gateway_payment_id
      drop_column :gateway_signature
      drop_column :gateway_status
      drop_column :gateway_payload
      drop_column :payment_verified_at
    end
  end
end
