require 'openssl'
require 'securerandom'

# Public (guest) checkout + online payment.
#
# Security: the browser never sets the payable amount. Every order is priced
# on the server from the DB `products` table by slug, and after payment the
# amount the gateway reports is checked back against that price before the
# order is marked paid.
#
# Two online gateways are supported, selected by PAYMENT_GATEWAY:
#
#   hdfc      HDFC SmartGateway — a REDIRECT checkout. The customer leaves the
#             site, pays on HDFC's page and is sent back to /checkout/return.
#             Because the browser may never come back, `show` re-checks status
#             with the bank rather than trusting what the redirect said.
#   razorpay  The original modal checkout. Kept so the switch is reversible
#             with an env var if HDFC onboarding stalls.
class App::Services::Checkout < App::Services::Base
  RAZORPAY_BASE = 'https://api.razorpay.com/v1'.freeze

  # POST /api/checkout/create-order
  # params[:data] => { items: [{slug, qty}], customer: {name,email,phone,address,city,state,pincode} }
  def create_order
    cust = customer_data!
    line_items, total = price_items!  # total in rupees
    amount = total * 100              # paise

    case App.payment_gateway
    when 'hdfc'     then create_hdfc_order(cust, line_items, total, amount)
    when 'razorpay' then create_razorpay_order(cust, line_items, total, amount)
    else
      return_errors!('Online payment is not configured. Please choose Cash on Delivery.', 503)
    end
  end

  # ── HDFC SmartGateway ────────────────────────────────────────────────────

  # Register the order with HDFC and hand the browser a URL to redirect to.
  # Nothing is "paid" here — payment happens off-site.
  def create_hdfc_order(cust, line_items, total, amount)
    unless App::Gateways::HdfcSmartGateway.configured?
      return_errors!('Online payment is not configured. Please choose Cash on Delivery.', 503)
    end

    order = build_order(cust, line_items, total, amount,
                        payment_method: 'hdfc', payment_status: 'created',
                        gateway: 'hdfc')
    return_errors!(order.errors, 400) unless order.save
    code = gen_code(order.id)
    # The order code is our reference AND HDFC's — one id to trace through
    # their dashboard, our admin and the logs.
    order.update(code: code, gateway_order_id: code)

    gw = App::Gateways::HdfcSmartGateway.new
    begin
      session = gw.create_session(order: order, return_url: hdfc_return_url)
    rescue App::Gateways::HdfcSmartGateway::ConfigError => e
      order.update(payment_status: 'failed', gateway_status: 'SESSION_FAILED')
      App.logger.error("[hdfc] session for #{order.code}: #{e.message}")
      return_errors!('Could not reach the payment gateway. Please try again, or choose Cash on Delivery.', 502)
    end

    order.update(gateway_payload: Sequel.pg_jsonb('session' => session[:raw]))

    return_success(
      gateway:     'hdfc',
      order_code:  order.code,
      token:       order_token(order.code),
      payment_url: session[:payment_url],
      amount:      total,
      currency:    order.currency || 'INR',
      # Surfaced so the checkout page can say "test mode" out loud rather than
      # letting a UAT gateway pass for a live one.
      test_mode:   gw.uat?
    )
  end

  # GET/POST /api/checkout/return — where HDFC sends the customer's browser
  # after payment. Verifies provenance, then asks HDFC directly what happened,
  # then bounces the customer to the storefront's confirmation page.
  #
  # Never renders JSON: a human is looking at this URL.
  def payment_return
    incoming = qs.to_h  # HDFC posts form fields / query params, not our {data:…}
    code = (incoming['order_id'] || incoming['orderId']).to_s
    order = code.empty? ? nil : Order.first(code: code)

    unless order
      App.logger.error("[hdfc] return for unknown order #{code.inspect}")
      request.redirect("#{App.storefront_url}/checkout/success?status=unknown")
    end

    gw = App::Gateways::HdfcSmartGateway.new
    signature_ok = gw.verify_signature(incoming)
    App.logger.warn("[hdfc] return signature FAILED for #{order.code}") unless signature_ok

    reconcile!(order, gw)

    request.redirect(
      "#{App.storefront_url}/checkout/success" \
      "?code=#{CGI.escape(order.code)}&token=#{CGI.escape(order_token(order.code))}"
    )
  end

  # Ask HDFC what happened and apply it. This — not the redirect, and not the
  # browser — is what marks an order paid.
  #
  # Idempotent: safe to call on every status poll, and it will not re-send
  # confirmation emails for an order that was already paid.
  def reconcile!(order, gw = nil)
    gw ||= App::Gateways::HdfcSmartGateway.new
    body = gw.order_status(order.code)
    return order if body.nil?

    was_paid = order.payment_status == 'paid'
    attrs = {
      gateway_status: body['status'].to_s.upcase,
      gateway_payload: Sequel.pg_jsonb(body),
      payment_verified_at: Time.now
    }
    txn = body['txn_id'] || body['txn_uuid'] || body['transaction_id']
    attrs[:gateway_payment_id] = txn if txn

    if gw.charged?(body)
      if amount_matches?(order, body)
        attrs[:payment_status] = 'paid'
        attrs[:status] = 'Processing'
      else
        # Paid, but not the amount we priced. Never auto-fulfil this — it is
        # either a tampered request or a pricing bug, and both need a human.
        App.logger.error(
          "[hdfc] AMOUNT MISMATCH on #{order.code}: gateway=#{body['amount'].inspect} expected=#{order.total}"
        )
        attrs[:payment_status] = 'review'
        attrs[:status] = 'On Hold'
      end
    elsif gw.pending?(body)
      attrs[:payment_status] = 'pending'
    else
      attrs[:payment_status] = 'failed'
      # Otherwise a declined payment sits in the admin list looking like work
      # in progress. Nothing was collected, so there is nothing to fulfil.
      attrs[:status] = 'Cancelled'
    end

    order.update(attrs)

    # Only on the transition into paid, so a refresh doesn't email twice.
    if !was_paid && order.payment_status == 'paid'
      upsert_customer(order)
      send_order_emails(order)
    end

    order
  end

  # ── Razorpay (legacy, kept for rollback) ─────────────────────────────────

  def create_razorpay_order(cust, line_items, total, amount)
    order = build_order(cust, line_items, total, amount,
                        payment_method: 'razorpay', payment_status: 'created',
                        gateway: 'razorpay')
    return_errors!(order.errors, 400) unless order.save
    order.update(code: gen_code(order.id))

    status, body = razorpay_post('/orders', {
      amount: amount, currency: 'INR', receipt: order.code,
      notes: { order_code: order.code }
    })

    unless status && status >= 200 && status < 300 && body && body['id']
      order.update(payment_status: 'failed')
      msg = (body && body.dig('error', 'description')) ||
            'Payment gateway error. Please check the store payment configuration.'
      return_errors!(msg, 502)
    end

    order.update(razorpay_order_id: body['id'], gateway_order_id: body['id'])

    return_success(
      order_code: order.code,
      token: order_token(order.code),
      key_id: App.razorpay_key_id,
      razorpay_order_id: body['id'],
      amount: amount,
      currency: 'INR',
      prefill: { name: cust[:customer], email: cust[:email], contact: cust[:phone] }
    )
  end

  # POST /api/checkout/verify
  # params[:data] => { razorpay_order_id, razorpay_payment_id, razorpay_signature }
  def verify
    rzp_order_id = params[:razorpay_order_id]
    payment_id   = params[:razorpay_payment_id]
    signature    = params[:razorpay_signature]
    check_presence!(:razorpay_order_id, :razorpay_payment_id, :razorpay_signature)

    order = Order.first(razorpay_order_id: rzp_order_id)
    return_errors!('Order not found', 404) unless order

    expected = OpenSSL::HMAC.hexdigest(
      'SHA256', App.razorpay_key_secret.to_s, "#{rzp_order_id}|#{payment_id}"
    )

    unless Rack::Utils.secure_compare(expected, signature.to_s)
      order.update(payment_status: 'failed',
                   razorpay_payment_id: payment_id,
                   razorpay_signature: signature)
      return_errors!('Payment signature verification failed', 400)
    end

    order.update(payment_status: 'paid', status: 'Processing',
                 razorpay_payment_id: payment_id, razorpay_signature: signature,
                 gateway_payment_id: payment_id, gateway_signature: signature,
                 payment_verified_at: Time.now)
    upsert_customer(order)
    send_order_emails(order)

    return_success(order_code: order.code, token: order_token(order.code), payment_status: 'paid')
  end

  # GET /api/checkout/order?code=…&token=…  — public order detail lookup.
  # The token is an HMAC of the code, handed to the buyer at checkout, so only
  # someone with the confirmation link can view the order (no login needed).
  def show
    code  = qs[:code].to_s
    token = qs[:token].to_s
    order = Order.first(code: code)
    return_errors!('Order not found', 404) unless order
    unless Rack::Utils.secure_compare(order_token(code), token)
      return_errors!('Invalid or missing order token', 403)
    end

    # A redirect checkout can strand an order: the customer pays, then closes
    # the tab before HDFC's redirect fires, so nothing ever told us. Whenever
    # the confirmation page asks about an unsettled HDFC order, re-check with
    # the bank instead of reporting our own stale guess.
    if order.gateway == 'hdfc' && %w[created pending].include?(order.payment_status.to_s)
      begin
        reconcile!(order)
      rescue => e
        App.logger.error("[hdfc] status refresh for #{order.code} failed: #{e.message}")
      end
    end

    return_success(public_order(order))
  end

  # POST /api/checkout/cod — place a Cash-on-Delivery order (no gateway).
  def place_cod
    cust = customer_data!
    line_items, total = price_items!
    amount = total * 100

    order = build_order(cust, line_items, total, amount,
                        payment_method: 'cod', payment_status: 'cod_pending',
                        status: 'Processing', gateway: 'cod')
    return_errors!(order.errors, 400) unless order.save
    order.update(code: gen_code(order.id))
    upsert_customer(order)
    send_order_emails(order)

    return_success(order_code: order.code, token: order_token(order.code), payment_method: 'cod')
  end

  private

  # Stateless per-order token (no DB column needed). Unguessable without the
  # server secret, so it gates public order lookup.
  def order_token(code)
    OpenSSL::HMAC.hexdigest('SHA256', ENV['JWT_SECRET'].to_s, "order:#{code}")
  end

  # Where HDFC sends the customer back to. This is an API URL, not a storefront
  # one — the signature has to be checked server-side before anyone sees a
  # confirmation page. HDFC generally requires it to be whitelisted, so it must
  # match what the bank has on file exactly.
  def hdfc_return_url
    "#{App.api_public_url}/api/checkout/return"
  end

  # Does the amount the gateway says it collected match what we priced?
  #
  # HDFC reports rupees as a number ("54990.00"); our `total` is an integer
  # rupee value. Compared in paise to sidestep float equality.
  def amount_matches?(order, body)
    charged = (body['amount'].to_f * 100).round
    expected = (order.total.to_f * 100).round
    charged == expected
  end

  # Whitelisted, buyer-facing view of an order.
  def public_order(o)
    li = o.line_items
    li = JSON.parse(li) if li.is_a?(String)
    {
      code: o.code, status: o.status, date: o.date,
      payment_method: o.payment_method, payment_status: o.payment_status,
      gateway: o.gateway, gateway_status: o.gateway_status,
      total: o.total, amount: o.amount, currency: o.currency, items: o.items,
      line_items: li,
      customer: {
        name: o.customer, phone: o.phone, email: o.email,
        address: o.address, city: o.city, state: o.state, pincode: o.pincode
      }
    }
  end

  # Validate + normalize the buyer details from params[:customer].
  def customer_data!
    c = params[:customer] || {}
    name    = c[:name].to_s.strip
    phone   = c[:phone].to_s.strip
    address = c[:address].to_s.strip
    if name.empty? || phone.empty? || address.empty?
      return_errors!({ customer: 'Name, phone and address are required' }, 400)
    end
    {
      customer: name, email: c[:email].to_s.strip, phone: phone,
      address: address, city: c[:city].to_s.strip,
      state: c[:state].to_s.strip, pincode: c[:pincode].to_s.strip
    }
  end

  # Price the cart from the DB. Returns [line_items(Array), total(Integer ₹)].
  def price_items!
    raw = params[:items]
    return_errors!({ items: 'Cart is empty' }, 400) if raw.nil? || raw.empty?

    line_items = []
    total = 0
    raw.each do |it|
      slug = it[:slug].to_s
      qty  = it[:qty].to_i
      qty  = 1 if qty < 1
      product = Product.first(slug: slug)
      return_errors!({ items: "Unknown product: #{slug}" }, 400) unless product
      return_errors!({ items: "Out of stock: #{product.name}" }, 400) unless product.in_stock
      return_errors!({ items: "Not available for online purchase: #{product.name}" }, 400) if product.price.to_i <= 0

      line_total = product.price.to_i * qty
      total += line_total
      line_items << { slug: product.slug, name: product.name, price: product.price.to_i, qty: qty }
    end

    [line_items, total]
  end

  def build_order(cust, line_items, total, amount, attrs)
    Order.new({
      customer: cust[:customer], email: cust[:email], phone: cust[:phone],
      address: cust[:address], city: cust[:city], state: cust[:state], pincode: cust[:pincode],
      line_items: line_items, items: line_items.sum { |li| li[:qty] },
      total: total, amount: amount, currency: 'INR',
      date: Time.now.strftime('%Y-%m-%d')
    }.merge(attrs))
  end

  # Sequential, human-friendly order number derived from the (unique,
  # auto-incrementing) row id — so codes never collide and read in order.
  def gen_code(id)
    "HFM-#{1000 + id.to_i}"
  end

  # Maintain the admin `customers` aggregate (by email when present, else name).
  def upsert_customer(order)
    return if order.email.to_s.empty? && order.customer.to_s.empty?
    existing = order.email.to_s.empty? ? Customer.first(name: order.customer)
                                       : Customer.first(email: order.email)
    if existing
      existing.update(
        orders: existing.orders.to_i + 1,
        spent: existing.spent.to_i + order.total.to_i
      )
    else
      Customer.create(
        name: order.customer, email: order.email, city: order.city,
        orders: 1, spent: order.total.to_i,
        since: Time.now.strftime('%Y-%m-%d')
      )
    end
  rescue => e
    App.logger.error("customer upsert failed: #{e.message}")
  end

  def razorpay_post(path, payload)
    resp = HTTPX.plugin(:basic_auth)
                .basic_auth(App.razorpay_key_id.to_s, App.razorpay_key_secret.to_s)
                .post("#{RAZORPAY_BASE}#{path}", json: payload)
    if resp.respond_to?(:error) && resp.error
      App.logger.error("Razorpay request failed: #{resp.error.message}")
      return [nil, nil]
    end
    body = begin
      JSON.parse(resp.body.to_s)
    rescue StandardError
      nil
    end
    [resp.status, body]
  end

  # ── Order confirmation emails ───────────────────────────────────────────
  # On a confirmed order (online payment verified, or COD placed) send a
  # receipt to the customer and a notification to the store owner. Never
  # raises: a mail failure must not roll back an order that is already saved.
  def send_order_emails(order)
    buyer = order.email.to_s.strip
    unless buyer.empty?
      deliver_mail(buyer, "Your Himalayan Mart order #{order.code}",
                   customer_email_html(order))
    end

    owner = owner_email
    unless owner.empty?
      deliver_mail(owner, "New order #{order.code} — #{order.customer}",
                   owner_email_html(order))
    end
  rescue => e
    App.logger.error("order email failed for #{order.code}: #{e.message}")
  end

  # Owner / notification recipient: store settings email first, then env
  # overrides, so a notice still goes out even if settings are blank.
  def owner_email
    [Setting.first&.email, ENV['ORDER_NOTIFICATION_EMAIL'], ENV['EMAIL_FROM']]
      .map { |c| c.to_s.strip }
      .find { |c| !c.empty? }
      .to_s
  end

  def deliver_mail(to_addr, subject_line, html_body)
    App::Mailer.deliver(to: to_addr, subject: subject_line, html: html_body)
  end

  def payment_label(order)
    case order.payment_method
    when 'cod'      then 'Cash on Delivery'
    when 'hdfc'     then 'Paid Online (HDFC)'
    when 'razorpay' then 'Paid Online (Razorpay)'
    else order.payment_method.to_s
    end
  end

  # Buyer-facing wording for the payment state. The raw column values
  # ('cod_pending', 'created') are internal and were leaking into receipts.
  def payment_state_label(order)
    case order.payment_status
    when 'paid'        then 'Paid'
    when 'cod_pending' then 'Payable on delivery'
    when 'pending'     then 'Payment processing'
    when 'created'     then 'Awaiting payment'
    when 'review'      then 'Under review'
    when 'failed'      then 'Payment failed'
    else order.payment_status.to_s
    end
  end

  # Indian digit grouping: ₹1,40,970 rather than ₹140,970.
  def rupees(value)
    digits = value.to_i.abs.to_s
    grouped =
      if digits.length <= 3
        digits
      else
        last3 = digits[-3..]
        rest  = digits[0..-4]
        rest.reverse.scan(/\d{1,2}/).join(',').reverse + ',' + last3
      end
    "&#8377;#{'-' if value.to_i.negative?}#{grouped}"
  end

  # Shared items table + total + delivery block, used in both emails.
  def order_summary_html(order)
    li = order.line_items
    li = JSON.parse(li) if li.is_a?(String)
    rows = (li || []).map do |it|
      it    = it.transform_keys(&:to_s)
      qty   = it['qty'].to_i
      price = it['price'].to_i
      "<tr><td style='padding:8px 0;border-bottom:1px solid #{RULE};'>#{it['name']}" \
      "<span style='color:#{MUTED};'> &times; #{qty}</span></td>" \
      "<td style='padding:8px 0;border-bottom:1px solid #{RULE};text-align:right;white-space:nowrap;'>" \
      "#{rupees(price * qty)}</td></tr>"
    end.join
    address = [order.address, order.city, order.state, order.pincode]
              .map { |x| x.to_s.strip }.reject(&:empty?).join(', ')
    <<-HTML
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0"
             style="border-collapse:collapse;font-size:14px;color:#{CHARCOAL};">
        #{rows}
        <tr>
          <td style="padding:12px 0 0;font-weight:bold;font-size:15px;">Total</td>
          <td style="padding:12px 0 0;text-align:right;font-weight:bold;font-size:15px;color:#{BRAND};white-space:nowrap;">
            #{rupees(order.total)}
          </td>
        </tr>
      </table>
      <p style="margin:18px 0 0;font-size:14px;color:#{MUTED};line-height:1.7;">
        <strong style="color:#{CHARCOAL};">Payment:</strong> #{payment_label(order)} — #{payment_state_label(order)}<br/>
        <strong style="color:#{CHARCOAL};">Deliver to:</strong> #{order.customer}, #{order.phone}<br/>
        #{address}
      </p>
    HTML
  end

  # Brand colours, matching the storefront (tailwind `brand` / `charcoal`).
  BRAND    = '#c54a11'.freeze
  CHARCOAL = '#1c2b2e'.freeze
  MUTED    = '#6b7b7e'.freeze
  RULE     = '#e4dfd4'.freeze

  # The masthead. This reproduces the site's wordmark in HTML rather than
  # linking an image on purpose: Gmail and Outlook block remote images until
  # the reader clicks "display images", so an image logo shows as a broken box
  # on first open — exactly the moment the receipt needs to look legitimate.
  def email_header
    <<-HTML
      <tr><td style="padding:28px 32px 20px;border-bottom:1px solid #{RULE};">
        <div style="font-family:Georgia,'Times New Roman',serif;font-size:24px;font-weight:bold;letter-spacing:-0.4px;">
          <span style="color:#{BRAND};">Himalayan</span>
          <span style="color:#{CHARCOAL};">Furniture</span>
        </div>
        <div style="margin-top:3px;font-size:10px;font-weight:bold;letter-spacing:5px;color:#{MUTED};text-transform:uppercase;">
          Mart
        </div>
      </td></tr>
    HTML
  end

  def email_footer
    s = Setting.first
    store = s&.store_name.to_s.strip
    store = 'Himalayan Furniture Mart' if store.empty?
    bits = [s&.phone, s&.email].map { |x| x.to_s.strip }.reject(&:empty?)

    <<-HTML
      <tr><td style="padding:20px 32px 28px;border-top:1px solid #{RULE};font-size:12px;color:#{MUTED};line-height:1.7;">
        <strong style="color:#{CHARCOAL};">#{store}</strong><br/>
        #{bits.join(' &nbsp;·&nbsp; ')}
      </td></tr>
    HTML
  end

  # Shared shell. Tables and inline styles, not divs and classes — Outlook
  # still renders mail with Word's engine and drops most modern CSS.
  def email_layout(inner)
    <<-HTML
      <html><body style="margin:0;padding:0;background:#f6f4ef;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f6f4ef;padding:24px 12px;">
          <tr><td align="center">
            <table role="presentation" width="100%" cellpadding="0" cellspacing="0"
                   style="max-width:560px;background:#ffffff;border:1px solid #{RULE};border-radius:12px;
                          font-family:Arial,Helvetica,sans-serif;color:#{CHARCOAL};">
              #{email_header}
              <tr><td style="padding:24px 32px;">#{inner}</td></tr>
              #{email_footer}
            </table>
          </td></tr>
        </table>
      </body></html>
    HTML
  end

  def customer_email_html(order)
    email_layout(<<-HTML)
      <h1 style="margin:0 0 6px;font-size:20px;color:#{CHARCOAL};">Thank you for your order!</h1>
      <p style="margin:0 0 18px;font-size:14px;line-height:1.6;color:#{MUTED};">
        Hi #{order.customer}, we've received your order
        <strong style="color:#{CHARCOAL};">#{order.code}</strong>. Here are the details:
      </p>
      #{order_summary_html(order)}
      <p style="margin:20px 0 0;font-size:14px;line-height:1.6;color:#{MUTED};">
        We'll keep you updated as your order is processed. Questions? Just reply to this email.
      </p>
    HTML
  end

  def owner_email_html(order)
    email_layout(<<-HTML)
      <h1 style="margin:0 0 6px;font-size:20px;color:#{CHARCOAL};">New order — #{order.code}</h1>
      <p style="margin:0 0 18px;font-size:14px;line-height:1.6;color:#{MUTED};">
        Placed by <strong style="color:#{CHARCOAL};">#{order.customer}</strong><br/>
        #{[order.email, order.phone].map(&:to_s).reject(&:empty?).join(' &nbsp;·&nbsp; ')}
      </p>
      #{order_summary_html(order)}
    HTML
  end
end
