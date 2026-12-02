class App::Services::Leads < App::Services::Base
  def model; Lead; end

  def list
    ds = model.order(Sequel.desc(:created_at))
    if qs[:search].present?
      term = "%#{qs[:search]}%"
      ds = ds.where(Sequel.ilike(:name, term)).or(Sequel.ilike(:phone, term))
    end
    return_success(ds.all.map(&:to_pos))
  end

  # The `product` value the footer newsletter form sends. Newsletter rows are a
  # mailing list rather than an enquiry, so they get the de-dup rule below.
  NEWSLETTER_PRODUCT = 'Newsletter Signup'.freeze

  # Public storefront enquiry (Enquire Now / Book Consultation / Contact form).
  # No auth. Status is forced to 'New' and the date defaults to today so a
  # visitor can't set arbitrary internal fields.
  def public_create
    check_presence!(:name)
    data = data_for(:save)

    # One row per subscriber. Ordinary enquiries may legitimately repeat (the
    # same person can ask about several products), so this only applies to the
    # newsletter. Matching is case-insensitive — Ravi@x.com is already Ravi.
    if data[:product] == NEWSLETTER_PRODUCT
      email = data[:email].to_s.strip.downcase
      data[:email] = email
      # The form has no name field, so it sends the address as the name too.
      data[:name] = email
      if subscribed?(email)
        return_errors!({ email: 'Already subscribed' }, 409)
      end
    end

    # Newsletter rows carry no phone; every other enquiry form asks for one.
    unless data[:product] == NEWSLETTER_PRODUCT
      phone = data[:phone].to_s.strip
      unless phone.match?(MOBILE_RE)
        return_errors!({ phone: 'Enter a valid 10-digit mobile number' }, 400)
      end
      data[:phone] = phone
    end

    obj = model.new(data)
    obj.status = 'New'
    obj.active = true
    obj.date ||= Time.now.strftime('%Y-%m-%d')
    save(obj)
  end

  def self.fields
    { save: [:name, :phone, :email, :message, :product, :status, :date, :city] }
  end

  private

  # Any existing newsletter row for this address, whatever case it was stored
  # in — rows created before this de-dup rule aren't normalised.
  def subscribed?(email)
    return false if email.empty?

    model.
      where(product: NEWSLETTER_PRODUCT).
      where(Sequel.function(:lower, :email) => email).
      count.positive?
  end
end
