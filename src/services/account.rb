# Storefront shopper accounts: register, sign in, password reset, and the
# signed-in shopper's own orders (order history + tracking).
class App::Services::Account < App::Services::Base
  EMAIL_RE = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/
  MIN_PASSWORD = 8

  # Orders the shopper should see. 'created' / 'failed' are payment attempts
  # that never completed — nothing was bought, so they aren't orders to them.
  HIDDEN_PAYMENT_STATES = %w[created failed].freeze

  def model; Customer; end

  # POST /api/account/register
  def register
    name     = params[:name].to_s.strip
    email    = params[:email].to_s.strip.downcase
    phone    = params[:phone].to_s.strip
    password = params[:password].to_s

    errors = {}
    errors[:name]     = 'Enter your name' if name.empty?
    errors[:email]    = 'Enter a valid email address' unless email.match?(EMAIL_RE)
    errors[:phone]    = 'Enter a valid 10-digit mobile number' unless phone.match?(MOBILE_RE)
    errors[:password] = "Use at least #{MIN_PASSWORD} characters" if password.length < MIN_PASSWORD
    return_errors!(errors, 400) unless errors.empty?

    if Customer.account_for(email)
      return_errors!({ email: 'An account with this email already exists. Please sign in.' }, 409)
    end

    # A past guest checkout may already have left a row for this email —
    # claim it so their earlier orders and totals stay on one record.
    customer = Customer.by_email(email).first ||
               Customer.new(email: email, orders: 0, spent: 0, since: Date.today.to_s)
    customer.set(name: name, phone: phone, active: true)
    customer.password = password
    return_errors!(customer.errors, 400) unless customer.save

    signed_in(customer)
  end

  # POST /api/account/login
  def login
    customer = Customer.account_for(params[:email])
    unless customer&.active && customer.password_matches?(params[:password])
      return_errors!('Incorrect email or password', 401)
    end

    signed_in(customer)
  end

  # GET /api/account/me
  def me
    return_success(require_customer!.profile)
  end

  # POST /api/account/forgot-password
  # Always answers the same way, so the form can't be used to discover which
  # emails have accounts.
  def forgot_password
    customer = Customer.account_for(params[:email])
    send_reset_email(customer) if customer&.active
    return_success('If an account exists for that email, a reset link is on its way.')
  end

  # POST /api/account/reset-password
  def reset_password
    token    = params[:token].to_s
    password = params[:password].to_s
    return_errors!({ password: "Use at least #{MIN_PASSWORD} characters" }, 400) if password.length < MIN_PASSWORD

    customer = token.empty? ? nil : Customer.first(reset_token: token)
    return_errors!('This reset link is invalid or has expired.', 400) unless customer&.reset_token_fresh?

    customer.password = password
    customer.set(reset_token: nil, reset_sent_at: nil)
    customer.save
    signed_in(customer)
  end

  # GET /api/account/orders
  def orders
    rows = visible_orders.order(Sequel.desc(:created_at)).all
    return_success(rows.map { |o| order_summary(o) })
  end

  # GET /api/account/orders/:code
  def order(code)
    o = visible_orders.first(code: code.to_s)
    return_errors!('Order not found', 404) unless o

    return_success(App::OrderView.detail(o))
  end

  private

  def require_customer!
    @customer ||= App::CustomerAuth.customer_for(request.env['HTTP_AUTHORIZATION']) ||
                  request.halt(401, { status: 'error', data: 'Please sign in to continue.' })
  end

  def visible_orders
    Order.where(customer_id: require_customer!.id)
         .exclude(payment_status: HIDDEN_PAYMENT_STATES)
  end

  def signed_in(customer)
    customer.update(last_login_at: Time.now)
    return_success(token: App::CustomerAuth.issue(customer), customer: customer.profile)
  end

  def order_summary(o)
    {
      code: o.code, date: o.date, status: o.status, items: o.items,
      total: o.total, payment_status: o.payment_status,
      first_item: Array(App::OrderView.line_items(o)).first&.dig('name')
    }
  end

  def send_reset_email(customer)
    link = "#{App.storefront_url}/account/reset-password?token=#{CGI.escape(customer.issue_reset_token!)}"
    html = <<~HTML
      <p>Hi #{CGI.escapeHTML(customer.name.to_s)},</p>
      <p>We received a request to reset your Himalayan Furniture Mart password.
         This link works for 2 hours:</p>
      <p><a href="#{link}">Reset my password</a></p>
      <p>If you didn't ask for this, you can ignore this email.</p>
    HTML
    App::Mailer.deliver(to: customer.email, subject: 'Reset your password', html: html)
  rescue => e
    App.logger.error("customer reset email failed: #{e.message}")
  end
end
