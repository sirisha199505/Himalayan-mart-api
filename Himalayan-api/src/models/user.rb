class App::Models::User < Sequel::Model
  include BCrypt

  # The two built-in full-access roles, as literals: models load by glob, so
  # this file can't rely on role.rb having been loaded first. A handful of call
  # sites still need to name these specifically (seeding, the "don't lock
  # everyone out" guards); every *access* decision goes through `can?` instead.
  ROLES = {
    super_admin: 1,
    admin:       2
  }.freeze

  # `users.role` holds a roles.id. It can't be a Sequel association named
  # `role` — that's the column — so the row is reached through `role_obj`.
  def role_obj
    return nil if role.nil?

    if !defined?(@role_obj_for) || @role_obj_for != role
      @role_obj_for = role
      @role_obj = App::Models::Role[role]
    end
    @role_obj
  end

  def super_admin?
    role == ROLES[:super_admin]
  end

  def admin?
    role == ROLES[:admin]
  end

  # Super Admin and Admin are deliberately identical: both hold every module,
  # every action, including the restricted ones (users, roles, settings).
  def full_access?
    !!role_obj&.full_access
  end

  # Anyone allowed into the admin console at all: an active account holding an
  # active role that grants at least one thing.
  def staff?
    return false unless active
    return false if role_obj.nil? || !role_obj.active

    full_access? || effective_permissions.any? { |_, actions| actions.any? }
  end

  # A per-user permissions map overrides the role's when present; NULL (the
  # normal case) inherits the role, so re-permissioning a role reaches everyone
  # holding it.
  def custom_permissions?
    !self[:permissions].nil?
  end

  def effective_permissions
    return App::Permissions.full_map if full_access?
    return App::Permissions.sanitize(App::Models::Role.normalize(self[:permissions])) if custom_permissions?

    role_obj&.permissions_map || {}
  end

  def permissions_override=(map)
    self[:permissions] = map.nil? ? nil : Sequel.pg_jsonb(App::Permissions.sanitize(map))
  end

  # The single authority for "may this account do X to Y". Both the route
  # guards and the payload the admin console gates its UI on derive from it.
  def can?(mod, action)
    return false unless active
    return false if role_obj.nil? || !role_obj.active
    return true if full_access?
    return false if App::Permissions.restricted?(mod)

    effective_permissions.fetch(mod.to_s, []).include?(action.to_s)
  end

  def validate
    super
    validates_presence [:full_name, :email]
    validates_unique(:email) { |ds| ds.where(active: true) }
    if role.present? && App::Models::Role[role].nil?
      errors.add(:role, 'is not a known role')
    end
  end

  def password
    @password ||= Password.new(encoded_password)
  end

  def password=(new_password)
    @password = Password.create(new_password)
    self.encoded_password = @password
  end

  def name
    full_name
  end

  def role_name
    role_obj&.name || 'Unassigned'
  end

  def role_slug
    role_obj&.slug
  end

  def generate_reset_token!
    self.reset_token = SecureRandom.urlsafe_base64
    self.reset_sent_at = Time.now
    save
  end

  def send_password_reset_email(base_url)
    generate_reset_token!

    user_email = self.email
    user_name = self.full_name
    reset_url = "#{base_url}/reset_password?token=#{CGI.escape(reset_token)}"

    mail = Mail.new do
      from    ENV.fetch('EMAIL_FROM', 'noreply@example.com')
      to      user_email
      subject 'Reset your password'
      html_part do
        content_type 'text/html; charset=UTF-8'
        body <<-HTML
          <html>
          <body>
            <h1>Reset your password</h1>
            <p>Hello #{user_name},</p>
            <p>We received a request to reset your password. Click the link below to reset your password:</p>
            <p><a href="#{reset_url}">Reset your password</a></p>
            <p>If you did not request a password reset, please ignore this email.</p>
            <p>Thank you,<br/>Support Team</p>
          </body>
          </html>
        HTML
      end
    end

    mail.deliver!
  end

  def as_pos
    as_json(only:
      [:email, :full_name, :phone_number, :role, :id, :active, :created_at, :updated_at, :last_logged_in_at]
    ).merge!(
      role_name:   role_name,
      role_slug:   role_slug,
      full_access: full_access?,
      # The effective map is what the admin console gates its menus and buttons
      # on, so it must be the same thing `can?` answers from — not the role's
      # raw map, which a per-user override may have replaced.
      permissions:        effective_permissions,
      custom_permissions: custom_permissions?
    )
  end
end
