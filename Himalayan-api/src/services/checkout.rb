require 'openssl'
require 'securerandom'

# Signed-in checkout with online payment through Razorpay.
#
#   1. create_order — prices the cart from the DB, saves the order as
#      payment_status 'created', and opens a matching Razorpay order.
#   2. The browser runs Razorpay's checkout popup against that order.
#   3. verify — checks Razorpay's HMAC signature and marks the order paid.
#
# Security: the browser never sets the payable amount (every line is priced
# from the `products` table), and only a valid signature — or Razorpay's own
# API, see reconcile! — can mark an order paid.
class App::Services::Checkout < App::Services::Base
  RAZORPAY_BASE = 'https://api.razorpay.com/v1'.freeze

  # POST /api/checkout/create-order
  def create_order
    unless App.razorpay_configured? || App.payment_test_mode?
      return_errors!('Online payment is not configured yet. Please try again later.', 503)
    end

    customer = require_customer!
    ship = shipping_data!
    line_items, total = price_items!
    amount = total * 100 # Razorpay works in paise

    order = build_order(customer, ship, line_items, total, amount)
    return_errors!(order.errors, 400) unless order.save
    order.update(code: gen_code(order.id))

    return place_test_order(order) unless App.razorpay_configured?

    status, body = razorpay(:post, '/orders',
                            amount: amount, currency: 'INR', receipt: order.code,
                            notes: { order_code: order.code })
    unless status.to_i.between?(200, 299) && body&.dig('id')
      order.update(payment_status: 'failed')
      App.logger.error("[razorpay] create order #{order.code}: #{status} #{body.inspect}")
      return_errors!('Could not reach the payment gateway. Please try again.', 502)
    end

    order.update(razorpay_order_id: body['id'], gateway_order_id: body['id'])

    return_success(
      order_code: order.code,
      token: order_token(order.code),
      key_id: App.razorpay_key_id,
      razorpay_order_id: body['id'],
      amount: amount,
      currency: 'INR',
      prefill: { name: ship[:customer], email: customer.email, contact: ship[:phone] }
    )
  end

  # POST /api/checkout/verify
  # data: { razorpay_order_id, razorpay_payment_id, razorpay_signature }
  def verify
    check_presence!(:razorpay_order_id, :razorpay_payment_id, :razorpay_signature)
    rzp_order_id = params[:razorpay_order_id].to_s
    payment_id   = params[:razorpay_payment_id].to_s
    signature    = params[:razorpay_signature].to_s

    order = Order.first(razorpay_order_id: rzp_order_id)
    return_errors!('Order not found', 404) unless order

    expected = OpenSSL::HMAC.hexdigest('SHA256', App.razorpay_key_secret.to_s,
                                       "#{rzp_order_id}|#{payment_id}")
    unless Rack::Utils.secure_compare(expected, signature)
      App.logger.warn("[razorpay] signature mismatch on #{order.code}")
      return_errors!('Payment could not be verified. If money was deducted, it will be reconciled automatically.', 400)
    end

    mark_paid!(order, payment_id: payment_id, signature: signature)
    return_success(order_code: order.code, token: order_token(order.code), payment_status: 'paid')
  end

  # GET /api/checkout/order?code=…&token=… — the confirmation page's lookup.
  # The token is an HMAC of the code handed over at checkout, so the link
  # works without a session but can't be guessed.
  def show
    code  = qs[:code].to_s
    order = Order.first(code: code)
    return_errors!('Order not found', 404) unless order
    unless Rack::Utils.secure_compare(order_token(code), qs[:token].to_s)
      return_errors!('Invalid or missing order token', 403)
    end

    reconcile!(order) if order.payment_status == 'created'
    return_success(App::OrderView.detail(order))
  end

  private

  # PAYMENT_TEST_MODE (development only): no gateway, nothing charged. The
  # order is kept and trackable but marked 'test', which revenue ignores and
  # which sends no emails.
  def place_test_order(order)
    order.update(payment_method: 'test', payment_status: 'test', gateway: 'test', status: 'Processing')
    return_success(order_code: order.code, token: order_token(order.code), test_mode: true)
  end

  def require_customer!
    App::CustomerAuth.customer_for(request.env['HTTP_AUTHORIZATION']) ||
      request.halt(401, { status: 'error', data: 'Please sign in to place an order.' })
  end

  # A buyer can close the tab after paying but before `verify` runs. Asking
  # Razorpay directly settles those orders the next time anyone looks.
  def reconcile!(order)
    return if order.razorpay_order_id.to_s.empty?

    status, body = razorpay(:get, "/orders/#{order.razorpay_order_id}/payments")
    return unless status.to_i.between?(200, 299)

    captured = Array(body&.dig('items')).find do |p|
      p['status'] == 'captured' && p['amount'].to_i == order.amount.to_i
    end
    mark_paid!(order, payment_id: captured['id']) if captured
  rescue => e
    App.logger.error("[razorpay] reconcile #{order.code}: #{e.message}")
  end

  # Idempotent: a second call (verify after reconcile, a double submit) does
  # not re-count the customer's totals or re-send emails.
  def mark_paid!(order, payment_id:, signature: nil)
    return if order.payment_status == 'paid'

    order.update(payment_status: 'paid', status: 'Processing',
                 razorpay_payment_id: payment_id, gateway_payment_id: payment_id,
                 razorpay_signature: signature, gateway_signature: signature,
                 payment_verified_at: Time.now)
    record_purchase(order)
    send_order_emails(order)
  end

  def razorpay(verb, path, payload = nil)
    http = HTTPX.plugin(:basic_auth)
                .basic_auth(App.razorpay_key_id.to_s, App.razorpay_key_secret.to_s)
                .with(timeout: { request_timeout: 15 })
    resp = payload ? http.send(verb, "#{RAZORPAY_BASE}#{path}", json: payload)
                   : http.send(verb, "#{RAZORPAY_BASE}#{path}")
    # Only a connection failure has no response; a 4xx/5xx still carries
    # Razorpay's own error JSON, which callers log and act on.
    if resp.is_a?(HTTPX::ErrorResponse)
      App.logger.error("[razorpay] #{verb.upcase} #{path} failed: #{resp.error.message}")
      return [nil, nil]
    end
    [resp.status, (JSON.parse(resp.body.to_s) rescue nil)]
  end

  # Stateless per-order token (no DB column needed). Unguessable without the
  # server secret, so it gates the confirmation-page lookup.
  def order_token(code)
    OpenSSL::HMAC.hexdigest('SHA256', ENV['JWT_SECRET'].to_s, "order:#{code}")
  end

  # Validate + normalize the delivery details from params[:shipping].
  def shipping_data!
    s = params[:shipping] || {}
    name, phone, address = s[:name].to_s.strip, s[:phone].to_s.strip, s[:address].to_s.strip
    pincode = s[:pincode].to_s.strip

    errors = {}
    errors[:name]    = 'Enter the recipient name' if name.empty?
    errors[:phone]   = 'Enter a valid 10-digit mobile number' unless phone.match?(MOBILE_RE)
    errors[:address] = 'Enter the delivery address' if address.empty?
    errors[:pincode] = 'Enter a valid 6-digit pincode' unless pincode.match?(/\A[1-9]\d{5}\z/)
    return_errors!(errors, 400) unless errors.empty?

    { customer: name, phone: phone, address: address, pincode: pincode,
      city: s[:city].to_s.strip, state: s[:state].to_s.strip }
  end

  def price_items!
    raw = params[:items]
    return_errors!({ items: 'Cart is empty' }, 400) if raw.nil? || raw.empty?

    line_items = []
    total = 0
    raw.each do |it|
      slug = it[:slug].to_s
      qty  = it[:qty].to_i
      qty  = 1 if qty < 1
      # Same rule as the storefront: only products that are on the store.
      product = Product.first(slug: slug, active: true)
      return_errors!({ items: "This product is no longer available: #{slug}" }, 400) unless product
      return_errors!({ items: "Out of stock: #{product.name}" }, 400) unless product.in_stock
      return_errors!({ items: "Not available for online purchase: #{product.name}" }, 400) if product.price.to_i <= 0

      line_total = product.price.to_i * qty
      total += line_total
      line_items << { slug: product.slug, name: product.name, price: product.price.to_i, qty: qty }
    end

    [line_items, total]
  end

  def build_order(customer, ship, line_items, total, amount)
    Order.new(ship.merge(
      customer_id: customer.id, email: customer.email,
      line_items: line_items, items: line_items.sum { |li| li[:qty] },
      total: total, amount: amount, currency: 'INR',
      payment_method: 'razorpay', payment_status: 'created', gateway: 'razorpay',
      date: Time.now.strftime('%Y-%m-%d')
    ))
  end

  # Sequential, human-friendly order number derived from the (unique,
  # auto-incrementing) row id — so codes never collide and read in order.
  def gen_code(id)
    "HFM-#{1000 + id.to_i}"
  end

  # Keep the admin's per-customer totals current. Runs once per paid order.
  def record_purchase(order)
    customer = Customer[order.customer_id]
    return unless customer

    customer.update(orders: customer.orders.to_i + 1,
                    spent: customer.spent.to_i + order.total.to_i,
                    city: customer.city.to_s.empty? ? order.city : customer.city)
  rescue => e
    App.logger.error("customer totals update failed for #{order.code}: #{e.message}")
  end

  # ── Order confirmation emails ───────────────────────────────────────────
  # Once payment is confirmed, send a receipt to the customer and a
  # notification to the store owner. Never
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

  def payment_label(_order)
    'Paid online (Razorpay)'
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
        <strong style="color:#{CHARCOAL};">Payment:</strong> #{payment_label(order)}<br/>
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
