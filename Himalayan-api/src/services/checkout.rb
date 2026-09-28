require 'openssl'
require 'securerandom'

# Public (guest) checkout — Cash on Delivery only.
#
# Security: the browser never sets the payable amount. Every order is priced
# on the server from the DB `products` table by slug.
class App::Services::Checkout < App::Services::Base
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

    return_success(public_order(order))
  end


  # POST /api/checkout/cod — place a Cash-on-Delivery order.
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

  # Whitelisted, buyer-facing view of an order.
  def public_order(o)
    li = o.line_items
    li = JSON.parse(li) if li.is_a?(String)
    {
      code: o.code, status: o.status, date: o.date,
      payment_method: o.payment_method, payment_status: o.payment_status,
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
    unless phone.match?(MOBILE_RE)
      return_errors!({ phone: 'Enter a valid 10-digit mobile number' }, 400)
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

  # ── Order confirmation emails ───────────────────────────────────────────
  # When a COD order is placed, send a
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

  def payment_label(_order)
    'Cash on Delivery'
  end

  # Buyer-facing wording for the payment state. The raw column values
  # ('cod_pending') are internal and must not leak into receipts.
  def payment_state_label(order)
    case order.payment_status
    when 'paid'        then 'Paid'
    when 'cod_pending' then 'Payable on delivery'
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
