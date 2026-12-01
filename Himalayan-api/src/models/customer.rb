class App::Models::Customer < Sequel::Model
  include BCrypt

  # Credentials never leave the server — not to the admin list, not to the
  # shopper's own profile.
  SECRET_FIELDS = %w[password_digest reset_token reset_sent_at created_ip updated_ip].freeze
  RESET_TTL = 2 * 60 * 60 # seconds

  def validate
    super
    validates_presence [:name]
  end

  def self.by_email(email)
    where(Sequel.function(:lower, :email) => email.to_s.strip.downcase)
  end

  # The row a shopper signs in to. Legacy guest rows have no password, so
  # they're ignored here and claimed on registration instead.
  def self.account_for(email)
    by_email(email).exclude(password_digest: nil).first
  end

  def account?
    !password_digest.to_s.empty?
  end

  def password=(plain)
    self.password_digest = Password.create(plain)
  end

  def password_matches?(plain)
    account? && Password.new(password_digest) == plain.to_s
  end

  def issue_reset_token!
    update(reset_token: SecureRandom.urlsafe_base64(32), reset_sent_at: Time.now)
    reset_token
  end

  def reset_token_fresh?
    reset_sent_at && (Time.now - reset_sent_at) < RESET_TTL
  end

  def to_pos
    as_json.except(*SECRET_FIELDS)
  end

  # What the shopper sees about themselves.
  def profile
    { id: id, name: name, email: email, phone: phone, city: city, since: since }
  end
end
