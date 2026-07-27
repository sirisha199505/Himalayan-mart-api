class App::Services::Users < App::Services::Base
  def model; User; end

  RESET_TOKEN_EXPIRATION_TIME = 2 * 60 * 60

  def list
    ds = model.order(Sequel.desc(:created_at))
    ds = ds.where(role: qs[:role].to_i) if qs[:role].present?
    ds = ds.where(active: qs[:status].to_s == 'active') if qs[:status].present?
    if qs[:search].present?
      search_term = "%#{qs[:search]}%"
      ds = ds.where(Sequel.ilike(:full_name, search_term)).or(Sequel.ilike(:email, search_term))
    end
    count = ds.count
    return_success(ds.offset(offset).limit(limit).all.map(&:as_pos), total_pages: (count / page_size.to_f).ceil)
  end

  def get
    return_success(item.as_pos)
  end

  # Super Admin and Admin are deliberately identical, so there is no role-based
  # asymmetry left to guard here. What remains are the two ways this module can
  # break the console for everyone, neither of which is about who you are:
  #
  #   1. locking yourself out of the account you are signed in to, and
  #   2. removing the last account that can still administer the system.
  #
  # Both are enforced below, and both are checked against the *database*, not
  # against whatever the client claims.

  def guard_self!(target, action)
    return unless target && target.id == App.cu.id

    return_errors!("You can't #{action} your own account. Ask another administrator.", 422)
  end

  # True when this account is the only remaining active full-access user, so
  # demoting/deactivating/deleting it would leave nobody able to manage roles,
  # users or settings.
  def last_full_access?(target)
    return false unless target&.full_access?

    full_access_ids = App::Models::Role.where(full_access: true).select_map(:id)
    remaining = model.
      where(active: true, role: full_access_ids).
      exclude(id: target.id).
      count
    remaining.zero?
  end

  def guard_last_admin!(target, message)
    return_errors!(message, 422) if last_full_access?(target)
  end

  def resolve_role!(value, required:)
    if value.blank?
      return nil unless required

      return_errors!({ role: 'Please choose a role for this user.' }, 400)
    end

    role = App::Models::Role[value.to_i]
    return_errors!({ role: 'That role does not exist.' }, 422) if role.nil?
    return_errors!({ role: "#{role.name} is deactivated and can't be assigned." }, 422) unless role.active

    role
  end

  # A per-user permission map is an override of the role's, so it is only
  # meaningful for roles that have a map at all — a full-access role already
  # holds everything. `permissions: null` clears the override and puts the
  # account back on its role.
  def apply_permissions_override!(user, role)
    return unless params.key?(:permissions)

    map = params[:permissions]

    if map.nil?
      user.permissions_override = nil
      return
    end

    if role&.full_access
      return_errors!("#{role.name} already has full access — a custom permission set would have no effect.", 422)
    end

    user.permissions_override = map
  end

  def create
    data = data_for(:save)
    if data[:password].blank?
      return_errors!({ password: 'Password is required for a new user' }, 400)
    end

    role = resolve_role!(data[:role], required: true)
    data[:role] = role.id

    obj = model.new(data.except(:permissions))
    apply_permissions_override!(obj, role)
    save(obj) { |u| return_success(u.as_pos) }
  end

  def update(data = nil)
    data ||= data_for(:save)
    target = item

    role = data.key?(:role) ? resolve_role!(data[:role], required: false) : nil

    if role && role.id != target.role
      guard_self!(target, 'change the role on')
      guard_last_admin!(target, "#{target.full_name} is the last active administrator. Give another user a full-access role first.")
      data[:role] = role.id
    else
      data = data.except(:role)
    end

    if data.key?(:active) && !truthy?(data[:active])
      guard_self!(target, 'deactivate')
      guard_last_admin!(target, "#{target.full_name} is the last active administrator and can't be deactivated.")
    end

    # Don't overwrite the password with a blank value on edit.
    data = data.reject { |k, v| k.to_s == 'password' && v.to_s.strip.empty? }

    target.set_fields(data.except(:permissions), data.except(:permissions).keys)
    apply_permissions_override!(target, role || target.role_obj)
    save(target) { |u| return_success(u.as_pos) }
  end

  def delete
    target = item
    guard_self!(target, 'delete')
    guard_last_admin!(target, "#{target.full_name} is the last active administrator and can't be deleted.")
    super
  end

  # What the admin console gates its menus, pages and buttons on. Served fresh
  # on every load so a role change takes effect on the user's next page view
  # rather than at their next login.
  def info
    user = App.cu.user_obj
    return_success(
      user.as_json(only: [:email, :id, :full_name, :role, :active, :updated_at]).merge!(
        role_name:          user.role_name,
        role_slug:          user.role_slug,
        full_access:        user.full_access?,
        custom_permissions: user.custom_permissions?,
        permissions:        user.effective_permissions
      )
    )
  end

  def truthy?(value)
    ![false, 'false', 'f', 0, '0', 'no', nil].include?(value)
  end

  def update_password
    if App.cu.user_obj.password == params[:current_password]
      u = App.cu.user_obj
      u.password = params[:new_password]
      save(u) do |_u|
        return_success("successfully updated password!!")
      end
    else
      return_errors!("Invalid password!!")
    end
  end

  def forgot_password
    email = params[:email]
    if email.present?
      user = App::Models::User.where(email: email).first
      if user
        user.send_password_reset_email(ENV.fetch('RESET_BASE_URL', 'https://himalayanfurnituremart.in'))
        return_success("Password reset email sent to #{user.email}")
      else
        return_errors!("User not found with email: #{email}", 404)
      end
    else
      return_errors!("User email is required!", 400)
    end
  end

  def validate_password_token
    token = params['token']
    if token.nil? || token.empty?
      return_errors!('Token is missing.', 400)
    else
      user = App::Models::User.where(reset_token: token).first
      if user && token_valid?(user)
        return_success('Token is valid.')
      else
        return_errors!('Invalid or expired token.')
      end
    end
  end

  def token_valid?(user)
    return false if user.reset_sent_at.nil?
    (Time.now - user.reset_sent_at) < RESET_TOKEN_EXPIRATION_TIME
  end

  def reset_password
    token = params['token']
    new_password = params['password']
    if token.nil? || new_password.nil?
      return_errors!('Token and new password are required.', 400)
    else
      user = App::Models::User.where(reset_token: token).first
      if user && token_valid?(user)
        user.update(password: new_password, reset_token: nil, reset_sent_at: nil)
        return_success('Password has been reset.')
      else
        return_errors!('Invalid or expired token.', 400)
      end
    end
  end

  def self.fields
    { save: [:full_name, :password, :email, :role, :active] }
  end
end
